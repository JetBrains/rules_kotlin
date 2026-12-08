/*
 * Copyright 2026 The Bazel Authors. All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *    http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package io.bazel.kotlin.native

import com.google.devtools.build.lib.worker.ProtoWorkerMessageProcessor
import com.google.devtools.build.lib.worker.WorkRequestHandler
import com.google.devtools.build.lib.worker.WorkerProtocol.WorkRequest
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.PrintStream
import java.io.PrintWriter
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.net.URLClassLoader
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.SimpleFileVisitor
import java.nio.file.attribute.BasicFileAttributes
import java.util.Properties
import java.util.zip.ZipFile
import kotlin.system.exitProcess

/**
 * Runs a tool of a Kotlin/Native distribution (konanc, cinterop or klib) for one Bazel action.
 *
 * The Kotlin/Native rules (kotlin/internal/native/klib.bzl) run it with a params file of
 *
 * ```
 * --tool konanc|cinterop|klib --konan-home <dir> --data-dir <dir> --auto-cache-dir <dir>
 *   [--temp-dir <dir>] [--dsym-output <dir>]
 *   [--staged-deps <dir>]...
 *   [--klib-output <file> [--source <file>]... [--btapi-classpath <jar>]...]
 *   [--cache-output <dir> [--cache-abi-output <dir>] [--cache-host <konan target>]]
 *   -- <tool arguments>
 * ```
 *
 * It recreates the action-local konan data and auto-cache directories, and `--temp-dir` when given.
 * It links every staged dependency directory into `<data-dir>/dependencies`, listed in the
 * `.extracted` marker there, so the tool finds the link dependencies instead of downloading them. It
 * replaces [EXECROOT_PLACEHOLDER] in the tool arguments with the absolute working directory, and
 * runs the tool in-process: `MainKt.daemonMain` of the compiler jar of the distribution, the entry point
 * the Kotlin Gradle plugin uses too, in a class loader isolated from the launcher, with
 * `konan.home` set to the distribution in the sandbox. It deletes the scratch directories when the
 * tool is done. What the tool prints to `System.err` and what a klib compilation reports, such as
 * the diagnostics, goes to the error stream with the paths under the working directory relative to
 * it, as in the sandbox they would name the sandbox.
 *
 * A klib compilation gives its output (`--klib-output`, with `--tool konanc` only) and its sources
 * apart from the konanc flags, and both entry points get the absolute paths of a [KlibCompilation].
 * With the jars of the Kotlin/Native Build Tools API implementation of the release
 * (`--btapi-classpath`), it runs a `NativeKlibCompilationOperation` of the Build Tools API
 * in-process ([BtapiKlibCompiler]). Without them, which is how the rules run it when the build
 * setting `experimental_native_build_tools_api` is off, `daemonMain` compiles it with
 * `-produce library`, the flags, `-o` and the sources.
 *
 * An action that builds static caches (`-produce static_cache`, with `--tool konanc` only) names
 * the directory konanc writes them to (`--cache-output`). Once konanc succeeded, the launcher makes
 * the caches there independent of the executor and, with `--cache-host`, of the exec host, and
 * writes what the caches of dependents are built from to `--cache-abi-output` (see [StaticCache]).
 *
 * A program link with `--dsym-output` replaces the dSYM directory before konanc runs, requires
 * debug symbols in it after konanc succeeds, and removes `Contents/Resources/Relocations`.
 *
 * When the compiler reports duplicate top-level declarations, two klibs of one `unique_name`, or
 * partial linkage, the launcher appends a Bazel-specific hint after the tool output, once per
 * action.
 *
 * It exits with [EXIT_OK] when the tool succeeds, [EXIT_COMPILATION_ERROR] when the tool reports
 * errors in its input, and [EXIT_INTERNAL_ERROR] for a usage error or a failure of the tool.
 *
 * With `--persistent_worker` instead of a params file, which is how Bazel starts it for the actions
 * of the build setting `experimental_native_persistent_workers`, it serves the work requests of
 * Bazel until its input ends (see [KonanLauncher.serve]).
 */
object KonanLauncher {
  /** Replaced in the tool arguments with the absolute working directory of the action. */
  const val EXECROOT_PLACEHOLDER = "__EXECROOT__"

  const val EXIT_OK = 0
  const val EXIT_COMPILATION_ERROR = 1
  const val EXIT_INTERNAL_ERROR = 2

  const val COMPILER_JAR = "konan/lib/kotlin-native-compiler-embeddable.jar"

  private const val PERSISTENT_WORKER = "--persistent_worker"
  private const val KONANC = "konanc"
  private val TOOLS = listOf("cinterop", "klib", KONANC)
  private const val MAIN_CLASS = "org.jetbrains.kotlin.cli.utilities.MainKt"
  private const val ENTRY_POINT = "daemonMain"
  private const val FRAGMENT_SOURCES = "-Xfragment-sources="
  private val DUPLICATE_DECLARATIONS =
    Regex(
      """declare \d+ top-level declarations? with the same signature""",
    )

  private val DUPLICATE_UNIQUE_NAMES =
    Regex(
      """The same 'unique_name=.*' found in more than one library""",
    )
  private val PARTIAL_LINKAGE = Regex("""No \w+ found for symbol""")

  const val DUPLICATE_DECLARATIONS_HINT =
    "konan_launcher: Duplicate top-level declarations can resolve differently " +
      "with deps order. Keep one of the libraries that declare them in the link: " +
      "drop a dep; for Maven deps, leave a library out with excluded_artifacts or " +
      "replace it by another library with substitutions in kmp_maven.install, or keep " +
      "the graphs in separate installs that do not meet in one link; for per-binary " +
      "first-party variants, use a label_flag. To keep the current warning behavior, set " +
      "--@rules_kotlin//kotlin/settings:experimental_native_duplicate_declarations=warning " +
      "(a link that tolerates duplicates reads no static cache). " +
      "See the Duplicate declarations section of docs/kmp.md."

  const val DUPLICATE_UNIQUE_NAMES_HINT =
    "konan_launcher: Two klibs of one unique_name are two versions or two imports " +
      "of one library, or two libraries with one module_name. Give each link one klib " +
      "of a name. For Maven deps, take the libraries of a link from one " +
      "kmp_maven.install: two installs import a klib each, also of the same version. " +
      "To raise a version, list the higher one in the artifacts of that install; " +
      "substitutions replaces a library by another library, not by a version of itself. " +
      "For first-party libraries, set distinct module_name values, or select one per " +
      "binary with a label_flag. If the link also reports duplicate declarations of " +
      "these klibs, one klib of the name resolves both. " +
      "-Xklib-duplicated-unique-name-strategy chooses no version, and a link that " +
      "accepts the klibs with it reads no static cache. See Module names in " +
      "docs/kmp.md and Conflicting libraries in docs/kmp_dependencies.md."

  const val PARTIAL_LINKAGE_HINT =
    "konan_launcher: A linked klib refers to a declaration that no linked klib provides. Add the " +
      "library that provides it to this link. To keep this as a warning, set " +
      "--@rules_kotlin//kotlin/settings:experimental_native_partial_linkage=warning or set " +
      "-Xpartial-linkage-loglevel=warning in the target's link_opts. For Maven deps, include the " +
      "library in the same kmp_maven.install graph or substitute a compatible library. See " +
      "Partial linkage in docs/kmp.md."

  const val UNMET_KLIB_DEPENDENCIES_HINT_PREFIX =
    "konan_launcher: Unmet klib dependencies: "

  // The exceptions the tools throw for errors in their input, which they have reported already.
  private val COMPILATION_ERRORS =
    setOf(
      "org.jetbrains.kotlin.analyzer.CompilationErrorException",
      "org.jetbrains.kotlin.backend.konan.KonanCompilationException",
    )

  private const val USAGE =
    "usage: konan_launcher --tool konanc|cinterop|klib --konan-home <dir> --data-dir <dir> " +
      "--auto-cache-dir <dir> [--staged-deps <dir>]... " +
      "[--temp-dir <dir>] [--dsym-output <dir>] " +
      "[--klib-output <file> [--source <file>]... [--btapi-classpath <jar>]...] " +
      "[--cache-output <dir> [--cache-abi-output <dir>] [--cache-host <konan target>]] " +
      "-- <tool arguments>"

  @JvmStatic
  fun main(args: Array<String>) {
    val workingDir = Paths.get("").toAbsolutePath()
    if (PERSISTENT_WORKER in args) {
      // The standard output carries the responses: what prints to it between two requests goes to
      // the log of the worker, the standard error, instead.
      val responses = System.out
      System.setOut(System.err)
      exitProcess(serve(workingDir, System.`in`, responses, System.err))
    }
    exitProcess(run(expandParamFiles(args.asList()), workingDir, System.err))
  }

  /**
   * Serves the work requests Bazel writes to [input] as a singleplex persistent worker, one after
   * another, until [input] ends, and returns the exit code of the worker.
   *
   * A request gets what [run] gives a process with its arguments in [workingDir], where Bazel puts
   * the inputs of each request: the exit code, and as the output of the response, written to
   * [output], what the run prints, also to `System.out`. [err] gets what belongs to no request.
   * The compiler stays loaded from one request to the next one that comes with the same compiler
   * jars, by path and digest, unless the request between them failed for another reason than an
   * error in its input.
   */
  fun serve(
    workingDir: Path,
    input: InputStream,
    output: OutputStream,
    err: PrintStream,
    klibCompiler: KlibCompiler = BtapiKlibCompiler,
  ): Int {
    val handler =
      WorkRequestHandler
        .WorkRequestHandlerBuilder(
          WorkRequestHandler.WorkRequestCallback { request: WorkRequest, out: PrintWriter ->
            respond(request, workingDir, out, klibCompiler)
          },
          err,
          ProtoWorkerMessageProcessor(input, output),
        ).build()
    try {
      handler.processRequests()
    } catch (e: IOException) {
      err.println("konan_launcher: $e")
      return EXIT_INTERNAL_ERROR
    }
    return EXIT_OK
  }

  // System.err, System.out and konan.home are process-wide, so the requests run one at a time.
  @Synchronized
  private fun respond(
    request: WorkRequest,
    workingDir: Path,
    out: PrintWriter,
    klibCompiler: KlibCompiler,
  ): Int {
    val log = ByteArrayOutputStream()
    val printed = PrintStream(log, true, "UTF-8")
    val standardOut = System.out
    System.setOut(printed)
    var exitCode = EXIT_INTERNAL_ERROR
    try {
      if (request.requestId != 0) {
        printed.println(
          "konan_launcher: a multiplex work request, which the launcher does not serve",
        )
      } else {
        val digests = request.inputsList.associate { it.path to it.digest.toStringUtf8() }
        exitCode = run(request.argumentsList, workingDir, printed, klibCompiler, digests)
      }
    } catch (e: Throwable) {
      // As a process ends: with the stack trace, and with a response, which Bazel waits for.
      e.printStackTrace(printed)
    } finally {
      System.setOut(standardOut)
      if (exitCode != EXIT_OK && exitCode != EXIT_COMPILATION_ERROR) {
        forgetCompilers()
      }
      printed.flush()
      out.print(log.toString("UTF-8"))
    }
    return exitCode
  }

  private fun forgetCompilers() {
    loadedEntryPoint = null
    BtapiKlibCompiler.forget()
  }

  /** The arguments, with every `@<file>` replaced by the lines of the (multiline) params file. */
  fun expandParamFiles(args: List<String>): List<String> =
    args.flatMap { arg ->
      if (arg.startsWith("@")) {
        Files.readAllLines(Paths.get(arg.substring(1)), UTF_8)
      } else {
        listOf(arg)
      }
    }

  /**
   * Runs the tool of [args] as the action in [workingDir] would, and returns the exit code.
   *
   * Relative paths in the launcher arguments are relative to [workingDir]; the tool arguments go
   * to the tool as they are, but for [EXECROOT_PLACEHOLDER] and, in a klib compilation, the paths
   * of `-Xfragment-sources`, which become absolute like the sources. [klibCompiler] compiles a klib
   * with a Build Tools API implementation. With [inputDigests], the digests of the inputs of the
   * action by their path under [workingDir], which a persistent worker gets with a request, the
   * compiler stays loaded for the next run whose compiler jars have the same paths and digests.
   */
  fun run(
    args: List<String>,
    workingDir: Path,
    err: PrintStream,
    klibCompiler: KlibCompiler = BtapiKlibCompiler,
    inputDigests: Map<String, String>? = null,
  ): Int {
    val root = workingDir.toAbsolutePath().normalize()
    val invocation =
      try {
        Invocation.parse(args)
      } catch (e: IllegalArgumentException) {
        err.println("konan_launcher: ${e.message}")
        err.println(USAGE)
        return EXIT_INTERNAL_ERROR
      }
    var scratch = emptyList<Path>()
    try {
      val konanHome = root.resolve(invocation.konanHome).normalize()
      val compilerJar = konanHome.resolve(COMPILER_JAR)
      require(Files.isRegularFile(compilerJar)) { "no Kotlin/Native compiler at $compilerJar" }
      scratch =
        listOf(invocation.dataDir, invocation.autoCacheDir, invocation.tempDir)
          .filterNotNull()
          .map { scratchDir(root, it) }
      scratch.forEach { dir ->
        deleteRecursively(dir)
        Files.createDirectories(dir)
      }
      val dsym = invocation.dsymOutput?.let { outputDir(root, it) }
      dsym?.let(::deleteRecursively)
      if (invocation.stagedDeps.isNotEmpty()) {
        stage(root, scratch[0], invocation.stagedDeps)
      }
      val toolArgs = invocation.toolArgs.map { it.replace(EXECROOT_PLACEHOLDER, root.toString()) }
      val output = invocation.klibOutput
      if (output == null) {
        val caches =
          invocation.cacheOutput?.let { Files.createDirectories(root.resolve(it).normalize()) }
        val partialLinkageHint =
          if (invocation.tool == KONANC && invocation.cacheOutput == null) {
            { partialLinkageDependenciesHint(toolArgs, root, konanHome) }
          } else {
            null
          }
        val exitCode =
          withRelativeErr(root, err, partialLinkageHint) {
            runTool(
              invocation.tool,
              toolArgs,
              konanHome,
              compilerJar,
              compilerKey(root, listOf(compilerJar), inputDigests),
              err,
            )
          }
        if (exitCode == EXIT_OK && dsym != null) {
          val dwarf = dsym.resolve("Contents/Resources/DWARF")
          val hasDebugSymbols =
            Files.isDirectory(dwarf) &&
              Files.walk(dwarf).use { files -> files.anyMatch { Files.isRegularFile(it) } }
          if (!hasDebugSymbols) {
            err.println("konan_launcher: konanc wrote no debug symbols to $dsym")
            return EXIT_INTERNAL_ERROR
          }
          deleteRecursively(dsym.resolve("Contents/Resources/Relocations"))
        }
        if (exitCode == EXIT_OK && caches != null) {
          StaticCache.normalize(caches, invocation.cacheHost)
          invocation.cacheAbiOutput?.let {
            StaticCache.writeAbi(caches, root.resolve(it).normalize())
          }
        }
        return exitCode
      }
      val runtimeClasspath = invocation.btapiClasspath.map { root.resolve(it).normalize() }
      val compilation =
        KlibCompilation(
          workingDir = root,
          konanHome = konanHome,
          compilerJar = compilerJar,
          sources = invocation.sources.map { root.resolve(it).normalize() },
          output = root.resolve(output).normalize(),
          flags = absoluteFragmentSources(toolArgs, root),
          compilerKey = compilerKey(root, runtimeClasspath + listOf(compilerJar), inputDigests),
        )
      if (invocation.btapiClasspath.isEmpty()) {
        val konancArgs =
          listOf("-produce", "library") + compilation.flags +
            listOf("-o", compilation.output.toString()) + compilation.sources.map { it.toString() }
        return withRelativeErr(root, err) {
          runTool(KONANC, konancArgs, konanHome, compilerJar, compilation.compilerKey, err)
        }
      }
      System.setProperty("konan.home", konanHome.toString())
      return withRelativeErr(root, err) { reports ->
        klibCompiler.compile(compilation, runtimeClasspath, reports)
      }
    } catch (e: IllegalArgumentException) {
      err.println("konan_launcher: ${e.message}")
      return EXIT_INTERNAL_ERROR
    } catch (e: IOException) {
      err.println("konan_launcher: $e")
      return EXIT_INTERNAL_ERROR
    } finally {
      scratch.forEach(::deleteRecursively)
    }
  }

  /**
   * The [flags] with the path of every `-Xfragment-sources=<fragment>:<path>` resolved against
   * [root], as the sources of a [KlibCompilation] are.
   *
   * The compiler assigns a source to the K2 fragment whose -Xfragment-sources names the same path.
   * The rules pass the sources of the fragments of a multiplatform compilation relative to the
   * working directory, and the Build Tools API passes the sources to the compiler as absolute paths.
   * Relative paths do not work on the command line either: konanc 2.5.20 dev builds then compile no
   * source of the fragments, without a diagnostic. Other flags are unchanged.
   */
  fun absoluteFragmentSources(
    flags: List<String>,
    root: Path,
  ): List<String> =
    flags.map { flag ->
      val fragmentSource = flag.removePrefix(FRAGMENT_SOURCES)
      val separator = fragmentSource.indexOf(':')
      if (fragmentSource.length == flag.length || separator < 0) {
        flag
      } else {
        val path = root.resolve(fragmentSource.substring(separator + 1)).normalize()
        "$FRAGMENT_SOURCES${fragmentSource.substring(0, separator)}:$path"
      }
    }

  /** [message] with the paths under [root], also as `file://` URIs, relative to it. */
  fun relativeTo(
    message: String,
    root: Path,
  ): String = message.replace("file://$root/", "").replace("$root/", "")

  fun reportsDuplicateDeclarations(line: String): Boolean =
    DUPLICATE_DECLARATIONS.containsMatchIn(line)

  fun reportsDuplicateUniqueNames(line: String): Boolean =
    DUPLICATE_UNIQUE_NAMES.containsMatchIn(line)

  fun reportsPartialLinkage(line: String): Boolean = PARTIAL_LINKAGE.containsMatchIn(line)

  private data class KlibManifest(
    val path: Path,
    val uniqueName: String,
    val depends: List<String>,
  )

  private fun partialLinkageDependenciesHint(
    args: List<String>,
    root: Path,
    konanHome: Path,
  ): String? {
    return try {
      val manifests =
        linkedKlibPaths(args).mapNotNull { path ->
          readKlibManifest(root.resolve(path).normalize())
        }
      if (manifests.isEmpty()) {
        return null
      }

      val distributionLibraries = distributionKlibUniqueNames(konanHome)
      val linkedLibraries = manifests.map { it.uniqueName }.toSet()
      val unmet =
        manifests
          .filterNot { isDistributionKlib(it.path, konanHome) }
          .flatMap { manifest ->
            manifest.depends
              .filterNot { it in linkedLibraries || it in distributionLibraries }
              .map { dependency ->
                "${manifest.uniqueName} depends on $dependency"
              }
          }.distinct()
      val unmetDependencies = unmet.joinToString(separator = "; ")
      if (unmet.isEmpty()) {
        null
      } else {
        "$UNMET_KLIB_DEPENDENCIES_HINT_PREFIX$unmetDependencies. Add the named libraries to " +
          "the link's deps, unless an equivalent library has been substituted."
      }
    } catch (_: Exception) {
      null
    }
  }

  private fun linkedKlibPaths(args: List<String>): List<String> {
    val libraries = mutableListOf<String>()
    var index = 0
    while (index < args.size) {
      when {
        args[index] == "-l" || args[index] == "-Xinclude" -> {
          if (index + 1 < args.size) {
            libraries += args[index + 1]
            index += 2
          } else {
            index++
          }
        }

        args[index].startsWith("-Xinclude=") -> {
          libraries += args[index].substringAfter('=')
          index++
        }

        else -> {
          index++
        }
      }
    }
    return libraries
  }

  private fun readKlibManifest(path: Path): KlibManifest? {
    return try {
      val properties = Properties()
      if (Files.isDirectory(path)) {
        val manifest = path.resolve("default/manifest")
        if (!Files.isRegularFile(manifest)) {
          return null
        }
        Files.newInputStream(manifest).use { properties.load(it) }
      } else {
        ZipFile(path.toFile()).use { archive ->
          val entry = archive.getEntry("default/manifest") ?: return null
          archive.getInputStream(entry).use { properties.load(it) }
        }
      }
      val uniqueName =
        properties
          .getProperty("unique_name")
          ?.takeIf(String::isNotBlank)
          ?: return null
      val depends =
        properties
          .getProperty("depends")
          .orEmpty()
          .split(Regex("[,\\s]+"))
          .map { it.trim() }
          .filter { it.isNotEmpty() }
      KlibManifest(path, uniqueName, depends)
    } catch (_: Exception) {
      null
    }
  }

  private fun distributionKlibUniqueNames(konanHome: Path): Set<String> {
    val libraries = mutableSetOf<String>()
    val stdlib = readKlibManifest(konanHome.resolve("klib/common/stdlib"))
    stdlib?.let { libraries += it.uniqueName }

    val platforms = konanHome.resolve("klib/platform")
    if (Files.isDirectory(platforms)) {
      try {
        Files.walk(platforms).use { paths ->
          paths
            .filter(::isKlibArchiveOrManifest)
            .forEach { path ->
              val klib = if (path.fileName.toString() == "manifest") path.parent.parent else path
              readKlibManifest(klib)?.let { libraries += it.uniqueName }
            }
        }
      } catch (_: Exception) {
        // Distribution libraries are exemptions, so an unavailable manifest adds no failure of its own.
      }
    }
    return libraries
  }

  private fun isKlibArchiveOrManifest(path: Path): Boolean {
    if (!Files.isRegularFile(path)) {
      return false
    }
    val fileName = path.fileName.toString()
    return fileName.endsWith(".klib") ||
      (fileName == "manifest" && path.parent.fileName.toString() == "default")
  }

  private fun isDistributionKlib(
    path: Path,
    konanHome: Path,
  ): Boolean {
    val stdlib = konanHome.resolve("klib/common/stdlib").normalize()
    val platforms = konanHome.resolve("klib/platform").normalize()
    return path.startsWith(stdlib) || path.startsWith(platforms)
  }

  /**
   * Runs [tool] with `System.err` and the stream it gets writing to [err], with the paths under
   * [root] relative to it, and appends the hints for what the tool reported there.
   *
   * A klib compilation of the Build Tools API reports through a logger, not through `System.err`,
   * so it gets the stream: one stream sees every report of the action, whichever way it comes, and
   * a hint is printed once.
   */
  private fun <T> withRelativeErr(
    root: Path,
    err: PrintStream,
    partialLinkageDetails: (() -> String?)? = null,
    tool: (PrintStream) -> T,
  ): T {
    val original = System.err
    val lines = RelativeLines(err, root)
    val toolErr = PrintStream(lines, true, "UTF-8")
    System.setErr(toolErr)
    try {
      return tool(toolErr)
    } finally {
      try {
        toolErr.flush()
        lines.finish()
        if (lines.sawDuplicateUniqueNames) {
          err.println(DUPLICATE_UNIQUE_NAMES_HINT)
        }
        if (lines.sawDuplicateDeclarations) {
          err.println(DUPLICATE_DECLARATIONS_HINT)
        }
        if (lines.sawPartialLinkage) {
          err.println(PARTIAL_LINKAGE_HINT)
          partialLinkageDetails?.invoke()?.let(err::println)
        }
      } finally {
        System.setErr(original)
      }
    }
  }

  /** Writes to [out] line by line, with the paths under [root] relative to it (see [relativeTo]). */
  private class RelativeLines(
    private val out: PrintStream,
    private val root: Path,
  ) : OutputStream() {
    private val line = ByteArrayOutputStream()
    var sawDuplicateDeclarations = false
      private set
    var sawDuplicateUniqueNames = false
      private set
    var sawPartialLinkage = false
      private set

    @Synchronized
    override fun write(b: Int) {
      line.write(b)
      if (b == '\n'.code) {
        emit()
      }
    }

    @Synchronized
    override fun flush() {
      out.flush()
    }

    /** Writes the last line, also without a line break. */
    @Synchronized
    fun finish() {
      emit()
      out.flush()
    }

    private fun emit() {
      if (line.size() > 0) {
        val text = relativeTo(String(line.toByteArray(), UTF_8), root)
        if (reportsDuplicateDeclarations(text)) {
          sawDuplicateDeclarations = true
        }
        if (reportsDuplicateUniqueNames(text)) {
          sawDuplicateUniqueNames = true
        }
        if (reportsPartialLinkage(text)) {
          sawPartialLinkage = true
        }
        out.print(text)
        line.reset()
      }
    }
  }

  /** A scratch directory of the action, which must be under (and not be) the working directory. */
  private fun scratchDir(
    root: Path,
    path: String,
  ): Path {
    val dir = root.resolve(path).normalize()
    require(dir.startsWith(root) && dir != root) {
      "the scratch directory $path is not under the working directory $root"
    }
    return dir
  }

  /** An output directory of the action, which must be under (and not be) the working directory. */
  private fun outputDir(
    root: Path,
    path: String,
  ): Path {
    val dir = root.resolve(path).normalize()
    require(dir.startsWith(root) && dir != root) {
      "the dSYM output $path is not under the working directory $root"
    }
    return dir
  }

  /**
   * Links each dependency directory into `<dataDir>/dependencies` under its name, and lists the
   * names in the `.extracted` marker there, which tells konan the dependencies are in place.
   */
  private fun stage(
    root: Path,
    dataDir: Path,
    dependencies: List<String>,
  ) {
    val staged = Files.createDirectories(dataDir.resolve("dependencies"))
    val names =
      dependencies.map { dependency ->
        val dir = root.resolve(dependency).normalize()
        require(Files.isDirectory(dir)) { "the staged dependency $dependency is not a directory" }
        val name = dir.fileName.toString()
        val link = staged.resolve(name)
        require(!Files.exists(link, NOFOLLOW_LINKS)) {
          "more than one staged dependency is named $name"
        }
        Files.createSymbolicLink(link, dir)
        name
      }
    Files.write(staged.resolve(".extracted"), names.joinToString("") { "$it\n" }.toByteArray(UTF_8))
  }

  /**
   * What tells the compiler of [classpath] from every other one, or null when it is not to stay
   * loaded: the jars with their digests among [inputDigests], which has all of them.
   */
  private fun compilerKey(
    root: Path,
    classpath: List<Path>,
    inputDigests: Map<String, String>?,
  ): Any? {
    if (inputDigests == null) {
      return null
    }
    return classpath.map { jar ->
      val digest = inputDigests[root.relativize(jar).toString()] ?: return null
      "$jar $digest"
    }
  }

  // The entry point of the compiler a persistent worker keeps loaded, with its key.
  private var loadedEntryPoint: Pair<Any, Method>? = null

  private fun entryPoint(
    compilerJar: Path,
    compilerKey: Any?,
  ): Method {
    loadedEntryPoint?.let { (key, entryPoint) ->
      if (key == compilerKey) {
        return entryPoint
      }
    }
    // The platform class loader as the parent keeps the classes of the launcher, e.g. its Kotlin
    // standard library, from the compiler, which bundles its own. The loader stays open: the tool
    // may still load classes, e.g. in shutdown hooks, until the process exits.
    val loader =
      URLClassLoader(arrayOf(compilerJar.toUri().toURL()), ClassLoader.getPlatformClassLoader())
    val entryPoint = loader.loadClass(MAIN_CLASS).getMethod(ENTRY_POINT, Array<String>::class.java)
    loadedEntryPoint = compilerKey?.let { it to entryPoint }
    return entryPoint
  }

  private fun runTool(
    tool: String,
    toolArgs: List<String>,
    konanHome: Path,
    compilerJar: Path,
    compilerKey: Any?,
    err: PrintStream,
  ): Int {
    System.setProperty("konan.home", konanHome.toString())

    val entryPoint =
      try {
        entryPoint(compilerJar, compilerKey)
      } catch (e: ReflectiveOperationException) {
        err.println("konan_launcher: $compilerJar has no $MAIN_CLASS.$ENTRY_POINT: $e")
        return EXIT_INTERNAL_ERROR
      }

    val thread = Thread.currentThread()
    val contextLoader = thread.contextClassLoader
    thread.contextClassLoader = entryPoint.declaringClass.classLoader
    try {
      entryPoint.invoke(null, (listOf(tool) + toolArgs).toTypedArray())
      return EXIT_OK
    } catch (e: InvocationTargetException) {
      val failure = e.targetException
      if (failure.isCompilationError()) {
        err.println("$tool: ${failure.message ?: "compilation failed"}")
        return EXIT_COMPILATION_ERROR
      }
      err.println("konan_launcher: $tool failed")
      failure.printStackTrace(err)
      return EXIT_INTERNAL_ERROR
    } finally {
      thread.contextClassLoader = contextLoader
    }
  }

  private fun Throwable.isCompilationError(): Boolean =
    generateSequence<Class<*>>(javaClass) { it.superclass }.any { it.name in COMPILATION_ERRORS }

  /** Deletes [path] and, unless it is a link, everything under it. Links are not followed. */
  private fun deleteRecursively(path: Path) {
    if (!Files.exists(path, NOFOLLOW_LINKS)) {
      return
    }
    Files.walkFileTree(
      path,
      object : SimpleFileVisitor<Path>() {
        override fun visitFile(
          file: Path,
          attrs: BasicFileAttributes,
        ): FileVisitResult {
          Files.delete(file)
          return FileVisitResult.CONTINUE
        }

        override fun postVisitDirectory(
          dir: Path,
          exc: IOException?,
        ): FileVisitResult {
          if (exc != null) {
            throw exc
          }
          Files.delete(dir)
          return FileVisitResult.CONTINUE
        }
      },
    )
  }

  internal class Invocation(
    val tool: String,
    val konanHome: String,
    val dataDir: String,
    val autoCacheDir: String,
    val tempDir: String?,
    val dsymOutput: String?,
    val stagedDeps: List<String>,
    val klibOutput: String?,
    val sources: List<String>,
    val btapiClasspath: List<String>,
    val cacheOutput: String?,
    val cacheAbiOutput: String?,
    val cacheHost: String?,
    val toolArgs: List<String>,
  ) {
    companion object {
      private val REQUIRED = listOf("--tool", "--konan-home", "--data-dir", "--auto-cache-dir")
      private val CACHE_DETAILS = listOf("--cache-abi-output", "--cache-host")
      private val SINGLE_VALUED =
        REQUIRED +
          "--temp-dir" +
          "--dsym-output" +
          "--klib-output" +
          "--cache-output" +
          CACHE_DETAILS

      fun parse(args: List<String>): Invocation {
        val separator = args.indexOf("--")
        require(separator >= 0) { "missing -- before the tool arguments" }
        val values = mutableMapOf<String, String>()
        val stagedDeps = mutableListOf<String>()
        val sources = mutableListOf<String>()
        val btapiClasspath = mutableListOf<String>()
        var index = 0
        while (index < separator) {
          val flag = args[index]
          require(index + 1 < separator) { "$flag needs a value" }
          val value = args[index + 1]
          when (flag) {
            "--staged-deps" -> stagedDeps += value
            "--source" -> sources += value
            "--btapi-classpath" -> btapiClasspath += value
            in SINGLE_VALUED -> require(values.put(flag, value) == null) { "$flag is given twice" }
            else -> throw IllegalArgumentException("unknown flag $flag")
          }
          index += 2
        }
        val missing = REQUIRED.filter { it !in values }
        require(missing.isEmpty()) { "missing ${missing.joinToString()}" }
        val tool = values.getValue("--tool")
        require(tool in TOOLS) { "unknown tool $tool, expected one of ${TOOLS.joinToString()}" }
        val klibOutput = values["--klib-output"]
        require(klibOutput == null || tool == KONANC) { "--klib-output needs --tool $KONANC" }
        require(klibOutput != null || sources.isEmpty()) { "--source needs --klib-output" }
        require(klibOutput != null || btapiClasspath.isEmpty()) {
          "--btapi-classpath needs --klib-output"
        }
        val cacheOutput = values["--cache-output"]
        require(cacheOutput == null || tool == KONANC) { "--cache-output needs --tool $KONANC" }
        require(cacheOutput == null || klibOutput == null) {
          "--cache-output and --klib-output are given together"
        }
        val dsymOutput = values["--dsym-output"]
        require(dsymOutput == null || tool == KONANC) { "--dsym-output needs --tool $KONANC" }
        require(dsymOutput == null || klibOutput == null) {
          "--dsym-output and --klib-output are given together"
        }
        require(dsymOutput == null || cacheOutput == null) {
          "--dsym-output and --cache-output are given together"
        }
        for (flag in CACHE_DETAILS) {
          require(cacheOutput != null || flag !in values) { "$flag needs --cache-output" }
        }
        return Invocation(
          tool = tool,
          konanHome = values.getValue("--konan-home"),
          dataDir = values.getValue("--data-dir"),
          autoCacheDir = values.getValue("--auto-cache-dir"),
          tempDir = values["--temp-dir"],
          dsymOutput = dsymOutput,
          stagedDeps = stagedDeps,
          klibOutput = klibOutput,
          sources = sources,
          btapiClasspath = btapiClasspath,
          cacheOutput = cacheOutput,
          cacheAbiOutput = values["--cache-abi-output"],
          cacheHost = values["--cache-host"],
          toolArgs = args.subList(separator + 1, args.size),
        )
      }
    }
  }
}

/** One klib compilation; every path is absolute, from the working directory of the launcher. */
class KlibCompilation(
  /** The working directory of the action, which the paths the compiler reports are relative to. */
  val workingDir: Path,
  val konanHome: Path,
  /** The compiler jar of the distribution, [KonanLauncher.COMPILER_JAR] under [konanHome]. */
  val compilerJar: Path,
  val sources: List<Path>,
  val output: Path,
  /** The konanc flags, without `-produce`, `-o` and the sources. */
  val flags: List<String>,
  /**
   * What tells the compiler of this compilation from every other one, for a persistent worker that
   * keeps it loaded between compilations; null when the compiler is loaded for this one only.
   */
  val compilerKey: Any? = null,
)

/** Compiles a klib with the Kotlin/Native Build Tools API implementation of a runtime class path. */
fun interface KlibCompiler {
  /**
   * Compiles [compilation] with the implementation jars of [runtimeClasspath], reporting to [err],
   * and returns the exit code of the launcher.
   */
  fun compile(
    compilation: KlibCompilation,
    runtimeClasspath: List<Path>,
    err: PrintStream,
  ): Int
}
