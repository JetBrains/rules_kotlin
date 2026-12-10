package io.bazel.kotlin.integration

import io.bazel.kotlin.test.BazelIntegrationTestBase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.Files
import java.nio.file.Path
import java.security.MessageDigest
import java.util.UUID
import kotlin.io.path.createDirectories
import kotlin.io.path.writeText

/**
 * Compiles Kotlin/Native klibs, links a binary and a test runner from them and runs both, once for
 * each way the Kotlin/Native rules compile and link a klib: by default (the Build Tools API, no
 * header klibs, no static caches), with `experimental_native_build_tools_api=false` (the konanc
 * command line), with `experimental_native_header_klibs=true` (dependents compile against header
 * klibs), with `experimental_native_static_caches=true` (a link reads the static cache of each
 * library), with header klibs and static caches, and with static caches and
 * `experimental_native_optimized_static_caches=true` (a link with `-opt` reads the cache of
 * optimized code of each library), and with both kinds of caches and
 * `experimental_native_persistent_workers=true` (klib compilations and cache actions run in
 * persistent workers, here sandboxed and with path mapping). The build settings choose how a klib
 * is compiled and linked, not what the program does, so every mode has to print the same line,
 * also from the binary linked with `-opt`, and pass the same tests. The persistent workers do not
 * even choose that: the klibs, caches and binaries they give are those of a build without them,
 * byte for byte.
 *
 * A static cache is compiled by an action of an aspect, which no analysis test reads: the test
 * checks the arguments of the cache actions here, and those of the links that read the caches.
 */
class NativeCompilationModesTest : BazelIntegrationTestBase() {
  private class Mode(
    val name: String,
    val flags: List<String>,
    val buildToolsApi: Boolean,
    val headerKlibs: Boolean,
    val staticCaches: Boolean = false,
    val optimizedCaches: Boolean = false,
    val persistentWorkers: Boolean = false,
  )

  @Test
  fun everyModeBuildsTheSameProgram() {
    val release = unpackRelease(env("RULES_KOTLIN_RELEASE"))
    val workspace = root.resolve("workspace").createDirectories()

    // A persistent repository cache keeps the Kotlin/Native distribution.
    val repositoryCache = System.getenv("RULES_KOTLIN_REPOSITORY_CACHE")

    // Link dependencies are staged for the konan target of the host only.
    val hostTarget =
      if (System.getProperty("os.name").lowercase().contains("mac")) "macos_arm64" else "linux_x64"
    workspace.resolve("MODULE.bazel").writeText(
      """
      module(name = "native_compilation_modes")
      bazel_dep(name = "rules_kotlin", version = "2.2.0")
      kotlin_native = use_extension("@rules_kotlin//src/main/starlark/core/repositories:native.bzl", "kotlin_native")
      kotlin_native.targets(targets = ["$hostTarget"])
      """.trimIndent(),
    )
    workspace.resolve("BUILD.bazel").writeText(
      """
      load("@rules_kotlin//kotlin:native.bzl", "kt_native_binary", "kt_native_library", "kt_native_test")

      kt_native_library(
          name = "greeter",
          srcs = ["Greeter.kt"],
      )

      # A library of tests of greeter, which greeter_test runs with its own.
      kt_native_library(
          name = "greeter_test_lib",
          testonly = True,
          srcs = ["GreeterLibraryTest.kt"],
          associates = [":greeter"],
      )

      # With header klibs, app compiles against the header klib of greeter.
      kt_native_library(
          name = "app",
          srcs = ["App.kt"],
          deps = [":greeter"],
      )

      kt_native_binary(
          name = "hello",
          srcs = ["Hello.kt"],
          deps = [":app"],
      )

      # With the caches of optimized code, the link takes the code of app and greeter from them.
      kt_native_binary(
          name = "hello_opt",
          srcs = ["Hello.kt"],
          link_opts = ["-opt"],
          deps = [":app"],
      )

      kt_native_binary(
          name = "debug_trace",
          srcs = ["DebugTrace.kt"],
          link_opts = ["-g"],
      )

      kt_native_test(
          name = "debug_trace_test",
          srcs = ["DebugTrace.kt", "DebugTraceTest.kt"],
          link_opts = ["-g"],
      )

      # decorate is internal to greeter: with header klibs, the test reads it from a header klib.
      kt_native_test(
          name = "greeter_test",
          srcs = ["GreeterTest.kt"],
          associates = [":greeter"],
          test_libraries = [":greeter_test_lib"],
      )
      """.trimIndent(),
    )
    workspace.resolve("Greeter.kt").writeText(
      """
      package greeter

      fun greet(name: String): String = "Hello, " + decorate(name) + "!"

      internal fun decorate(name: String): String = name.uppercase()

      // The code of app is generated from the body of the one and the fields of the other: with
      // static caches, from what the cache of greeter has of them.
      inline fun twice(text: String, transform: (String) -> String): String =
          transform(transform(text))

      open class Counter {
          private var count = 0

          fun next(): Int = ++count
      }
      """.trimIndent(),
    )
    workspace.resolve("App.kt").writeText(
      """
      package app

      import greeter.Counter
      import greeter.greet
      import greeter.twice

      class Visits : Counter() {
          var last = 0
              private set

          fun visit(): Int {
              last = next()
              return last
          }
      }

      fun conversation(name: String): String {
          val visits = Visits()
          visits.visit()
          visits.visit()
          val farewell = " Goodbye, " + twice(name) { it + "!" }
          return greet(name) + farewell + " Visit " + visits.last + "."
      }
      """.trimIndent(),
    )
    workspace.resolve("Hello.kt").writeText(
      """
      import app.conversation

      fun main() {
          println(conversation("native"))
      }
      """.trimIndent(),
    )
    workspace.resolve("GreeterTest.kt").writeText(
      """
      package greeter

      import kotlin.test.Test
      import kotlin.test.assertEquals

      class GreeterTest {
          @Test
          fun greets() {
              assertEquals("Hello, NATIVE!", greet("native"))
          }

          @Test
          fun decorates() {
              assertEquals("NATIVE", decorate("native"))
          }
      }
      """.trimIndent(),
    )

    workspace.resolve("GreeterLibraryTest.kt").writeText(
      """
      package greeter

      import kotlin.test.Test
      import kotlin.test.assertEquals

      class GreeterLibraryTest {
          @Test
          fun decoratesFromALibrary() {
              assertEquals("LIBRARY", decorate("library"))
          }
      }
      """.trimIndent(),
    )

    fun bazel(
      command: String,
      vararg args: String,
    ): String =
      bazel
        .run(
          workspace,
          "--batch",
          "--ignore_all_rc_files",
          "--host_jvm_args=-Djava.net.preferIPv6Addresses=system",
          "--output_user_root=${root.resolve("bazel")}",
          "--output_base=${root.resolve("output")}",
          command,
          *args,
        ).getOrThrow()
        .stdOut
        .toString(UTF_8)

    var previousDebugUuid: String? = null
    for (mode in MODES) {
      val nonce = UUID.randomUUID().toString()
      workspace.resolve("DebugTrace.kt").writeText(
        """
        fun failWithDebugTrace() {
            error("debug-$nonce")
        }

        fun main() {
            failWithDebugTrace()
        }
        """.trimIndent(),
      )
      workspace.resolve("DebugTraceTest.kt").writeText(
        """
        import kotlin.test.Test
        import kotlin.test.assertTrue

        class DebugTraceTest {
            @Test
            fun caughtExceptionHasSourceLine() {
                val trace = try {
                    failWithDebugTrace()
                    ""
                } catch (failure: Throwable) {
                    failure.stackTraceToString()
                }
                assertTrue(Regex("DebugTrace\\.kt:\\d+").containsMatchIn(trace), trace)
            }
        }
        """.trimIndent(),
      )

      val flags =
        arrayOf(
          "--jobs=2",
          "--noshow_progress",
          "--color=no",
          "--override_module=rules_kotlin=$release",
          // The KonanLauncher runs on Java 17 or later, as in examples/native.
          "--java_runtime_version=remotejdk_21",
          "--tool_java_runtime_version=remotejdk_21",
          *listOfNotNull(repositoryCache?.let { "--repository_cache=$it" }).toTypedArray(),
          *mode.flags.toTypedArray(),
        )

      // Klibs are reproducible, so without this the links of a later mode could be action cache
      // hits of an earlier one. A clean output tree makes every mode compile and link on its own.
      bazel("clean")

      val compilation =
        bazel("aquery", *flags, "mnemonic(\"KotlinNativeKlibCompile\", //:greeter)")
      assertEquals(
        "${mode.name}: greeter compiled with the Build Tools API: $compilation",
        mode.buildToolsApi,
        "--btapi-classpath" in compilation,
      )
      assertEquals(
        "${mode.name}: greeter writes a header klib: $compilation",
        mode.headerKlibs,
        "greeter.header.klib" in compilation,
      )
      checkExecutionRequirements(mode, actions(compilation), worker = mode.persistentWorkers)

      assertEquals(
        "${mode.name}: the output of //:hello",
        "Hello, NATIVE! Goodbye, native!! Visit 2.",
        bazel("run", *flags, "//:hello").trim(),
      )
      assertEquals(
        "${mode.name}: the output of //:hello_opt",
        "Hello, NATIVE! Goodbye, native!! Visit 2.",
        bazel("run", *flags, "//:hello_opt").trim(),
      )
      // A runner without the tests of a klib passes: the names of the tests it ran are in its
      // log, those of the srcs of the test and those of its test library.
      val greeterTestLog = bazel("test", *flags, "--test_output=all", "//:greeter_test")
      for (test in listOf(
        "GreeterTest.greets",
        "GreeterTest.decorates",
        "GreeterLibraryTest.decoratesFromALibrary",
      )) {
        assertTrue(
          "${mode.name}: //:greeter_test ran $test: $greeterTestLog",
          "[       OK ] greeter.$test" in greeterTestLog,
        )
      }

      bazel("build", *flags, "//:debug_trace", "//:debug_trace_test")
      val debugBinary = workspace.resolve("bazel-bin/debug_trace.kexe")
      val debugDsym = workspace.resolve("bazel-bin/debug_trace.kexe.dSYM")
      if (hostTarget == "macos_arm64") {
        assertTrue("${mode.name}: dSYM Info.plist", Files.isRegularFile(debugDsym.resolve("Contents/Info.plist")))
        assertTrue(
          "${mode.name}: dSYM DWARF binary",
          Files.isRegularFile(debugDsym.resolve("Contents/Resources/DWARF/debug_trace.kexe")),
        )
        assertFalse(
          "${mode.name}: no dSYM Relocations",
          Files.exists(debugDsym.resolve("Contents/Resources/Relocations")),
        )

        val binaryTrace = runFailing(debugBinary)
        assertTrue("${mode.name}: fresh exception nonce: $binaryTrace", nonce in binaryTrace)
        assertTrue(
          "${mode.name}: source line in executable trace: $binaryTrace",
          DEBUG_SOURCE_LINE.containsMatchIn(binaryTrace),
        )
        val uuid = uuidOf(debugBinary)
        assertNotEquals("${mode.name}: each run has a distinct UUID", previousDebugUuid, uuid)
        previousDebugUuid = uuid

        val testResult =
          bazel.run(
            workspace,
            "--batch",
            "--ignore_all_rc_files",
            "--host_jvm_args=-Djava.net.preferIPv6Addresses=system",
            "--output_user_root=${root.resolve("bazel")}",
            "--output_base=${root.resolve("output")}",
            "test",
            *flags,
            "--test_output=all",
            "//:debug_trace_test",
          )
        val testRunfiles = workspace.resolve("bazel-bin/debug_trace_test.kexe.runfiles")
        assertTrue("${mode.name}: test runfiles tree exists", Files.isDirectory(testRunfiles))
        val runfilesDsym =
          Files.walk(testRunfiles).use { paths ->
            paths
              .filter { it.fileName?.toString() == "debug_trace_test.kexe.dSYM" }
              .findFirst()
              .orElse(null)
          }
        assertTrue(
          "${mode.name}: dSYM is in the test runfiles tree ($testRunfiles)",
          runfilesDsym != null && Files.isDirectory(runfilesDsym),
        )
        if (testResult.isFailure) {
          val failingRun =
            bazel.run(
              workspace,
              "--batch",
              "--ignore_all_rc_files",
              "--host_jvm_args=-Djava.net.preferIPv6Addresses=system",
              "--output_user_root=${root.resolve("bazel")}",
              "--output_base=${root.resolve("output")}",
              "run",
              *flags,
              "//:debug_trace",
            )
          val runLog = failingRun.exceptionOrNull()?.message.orEmpty()
          assertTrue(
            "${mode.name}: neither the caught exception nor failing-run log exposed a source line; " +
              "test=${testResult.exceptionOrNull()?.message}, run=$runLog",
            DEBUG_SOURCE_LINE.containsMatchIn(runLog),
          )
        }
      } else {
        assertFalse("${mode.name}: Linux has no dSYM", Files.exists(debugDsym))
        assertTrue("${mode.name}: Linux binary exists", Files.isRegularFile(debugBinary))
      }

      // The libraries below the link with -opt are those below the other two, whose actions for
      // the caches of optimized code are registered with them.
      val (optimizedCacheActions, cacheActions) =
        actions(
          bazel(
            "aquery",
            *flags,
            "--include_aspects",
            "mnemonic(\"KotlinNativeStaticCache\", deps(//:hello) + deps(//:greeter_test))",
          ),
        ).partition { "Kotlin/Native optimized static cache of" in it }
      val links =
        actions(
          bazel("aquery", *flags, "mnemonic(\"KotlinNativeLink\", //:hello + //:greeter_test)"),
        )
      assertEquals("${mode.name}: the links: $links", 2, links.size)
      val optimizedLink =
        actions(bazel("aquery", *flags, "mnemonic(\"KotlinNativeLink\", //:hello_opt)")).single()
      checkExecutionRequirements(
        mode,
        cacheActions + optimizedCacheActions,
        worker = mode.persistentWorkers,
      )
      checkExecutionRequirements(mode, links + optimizedLink, worker = false)
      // The distribution of a macOS host has a system cache for its own target. The one of a Linux
      // host may have none, and the links then compile every klib, as without the setting.
      val cached = cacheActions.isNotEmpty()
      if (!mode.staticCaches) {
        assertFalse("${mode.name}: no library is cached: $cacheActions", cached)
      } else if (hostTarget == "macos_arm64") {
        assertTrue("${mode.name}: the libraries are cached", cached)
      }
      for (link in links) {
        assertEquals(
          "${mode.name}: a link reads caches when the libraries have one: $link",
          cached,
          "-Xcache-directory=" in link,
        )
      }
      if (cached) {
        checkCaches(
          mode,
          hostTarget,
          cacheActions,
          hello = links.single { "  Target: //:hello\n" in it },
          greeterTest = links.single { "  Target: //:greeter_test\n" in it },
          optimized = false,
        )
      }

      // The caches of optimized code are those of the libraries with a cache, in a build with
      // their setting, and only the link with -opt reads them.
      val optimizedCached = optimizedCacheActions.isNotEmpty()
      if (!mode.optimizedCaches) {
        assertFalse(
          "${mode.name}: no library has a cache of optimized code: $optimizedCacheActions",
          optimizedCached,
        )
      } else if (hostTarget == "macos_arm64") {
        assertTrue("${mode.name}: the libraries have a cache of optimized code", optimizedCached)
      }
      for (option in listOf("-Xcache-directory=", RELEASE_BINARY_CACHE)) {
        assertEquals(
          "${mode.name}: the link with -opt reads caches when the libraries have one of " +
            "optimized code ($option): $optimizedLink",
          optimizedCached,
          option in optimizedLink,
        )
      }
      if (optimizedCached) {
        checkCaches(
          mode,
          hostTarget,
          optimizedCacheActions,
          hello = optimizedLink,
          greeterTest = null,
          optimized = true,
        )
      }

      if (mode.persistentWorkers) {
        val targets =
          arrayOf(
            "//:hello",
            "//:hello_opt",
            "//:greeter_test",
            "//:debug_trace",
            "//:debug_trace_test",
          )
        bazel("build", *flags, *targets)
        val withWorkers = nativeOutputs(workspace.resolve("bazel-out"))
        val kinds =
          NATIVE_FILES +
            listOf(".dSYM").filter { hostTarget == "macos_arm64" } +
            listOf(".kncache", ".kncache_abi").filter { cached } +
            listOf(".kncache_opt", ".kncache_opt_abi").filter { optimizedCached }
        for (kind in kinds) {
          assertTrue(
            "${mode.name}: a $kind among the outputs: ${withWorkers.keys}",
            withWorkers.keys.any { path -> path.split('/').any { it.endsWith(kind) } },
          )
        }
        bazel("clean")
        bazel("build", *flags.filterNot { it in WORKERS_ONLY }.toTypedArray(), *targets)
        assertEquals(
          "${mode.name}: the outputs are those of a build without persistent workers",
          nativeOutputs(workspace.resolve("bazel-out")),
          withWorkers,
        )
      }
    }
  }

  /**
   * Checks that each of [actions] supports path mapping, and runs in a singleplex persistent
   * worker when [worker], and otherwise as a process.
   */
  private fun checkExecutionRequirements(
    mode: Mode,
    actions: List<String>,
    worker: Boolean,
  ) {
    for (action in actions) {
      val requirements = action.lines().single { it.trim().startsWith("ExecutionInfo:") }
      assertTrue("${mode.name}: path mapping: $action", "supports-path-mapping: 1" in requirements)
      for (requirement in listOf("supports-workers: 1", "requires-worker-protocol: proto")) {
        assertEquals("${mode.name}: $requirement: $action", worker, requirement in requirements)
      }
      assertFalse("${mode.name}: no multiplex worker: $action", "multiplex" in requirements)
    }
  }

  /**
   * The SHA-256 of every file of the klibs, executables, dSYMs and static caches under [out], the
   * output tree of every configuration, by its path there.
   */
  private fun nativeOutputs(out: Path): Map<String, String> {
    val root = out.toRealPath()
    return Files.walk(root).use { paths ->
      paths
        .filter { Files.isRegularFile(it) }
        .map { root.relativize(it).toString() }
        .filter { path ->
          val names = path.split('/')
          val native =
            NATIVE_FILES.any { names.last().endsWith(it) } ||
              names.any { name -> NATIVE_DIRECTORIES.any { name.endsWith(it) } }
          native && names.none { it.endsWith(".runfiles") }
        }.sorted()
        .toList()
        .associateWith { path ->
          MessageDigest
            .getInstance("SHA-256")
            .digest(Files.readAllBytes(root.resolve(path)))
            .joinToString("") { "%02x".format(it) }
        }
    }
  }

  /** The actions of the text output of an aquery, each from its `action` line to the next one. */
  private fun actions(aquery: String): List<String> =
    aquery.split(Regex("(?m)^(?=action ')")).filter { it.startsWith("action '") }

  /** The arguments of the command line of an [action] of an aquery, without its executable. */
  private fun arguments(action: String): List<String> =
    action
      .substringAfter("Command Line: (exec ")
      .substringBefore(")\n")
      .lines()
      .drop(1)
      .map { line ->
        line
          .trim()
          .removeSuffix("\\")
          .trim()
          .removeSurrounding("'")
      }

  /**
   * Checks the cache actions of greeter and of app, which depends on it, and the links of [hello],
   * which links both, and of [greeterTest], whose associate is greeter: those of the caches of
   * debug code or, with [optimized], of optimized code, which a link with `-opt` reads. The test
   * library of greeterTest has a cache action too, which its link does not use.
   */
  private fun checkCaches(
    mode: Mode,
    hostTarget: String,
    cacheActions: List<String>,
    hello: String,
    greeterTest: String?,
    optimized: Boolean,
  ) {
    fun cacheOf(library: String): List<String> =
      arguments(cacheActions.single { "  Target: //:$library\n" in it })

    fun List<String>.cacheDirectories(): List<String> =
      filter { it.startsWith("-Xcache-directory=") }.map { it.substringAfterLast('/') }

    fun List<String>.libraries(): List<String> =
      filterIndexed { index, _ -> index > 0 && this[index - 1] == "-l" }
        .map { it.substringAfterLast('/') }

    val kncache = if (optimized) "kncache_opt" else "kncache"
    val systemCache = "$hostTarget-${if (optimized) "opt" else "g"}STATIC-system"
    val greeter = cacheOf("greeter")
    val app = cacheOf("app")

    // The aspect registers the cache action of the test library, as of any library below a link.
    cacheOf("greeter_test_lib")
    assertEquals("${mode.name}: the cache actions: $cacheActions", 3, cacheActions.size)

    // The launcher finishes the cache konanc writes, and writes its ABI tree.
    for ((library, arguments) in mapOf("greeter" to greeter, "app" to app)) {
      val launcher = arguments.subList(0, arguments.indexOf("--"))
      val tool = arguments.subList(arguments.indexOf("--") + 1, arguments.size)
      val message = "${mode.name}: the cache action of $library: $arguments"
      assertTrue(message, launcher.any { it.endsWith("/$library.$kncache") })
      assertTrue(message, launcher.any { it.endsWith("/$library.${kncache}_abi") })
      assertEquals(message, hostTarget, launcher[launcher.indexOf("--cache-host") + 1])
      assertTrue(message, "--staged-deps" in launcher)
      assertEquals(message, "static_cache", tool[tool.indexOf("-produce") + 1])
      // The code of the system cache it is built on, which konanc writes for -opt with its
      // binary option alone.
      assertEquals(message, !optimized, "-g" in tool)
      assertEquals(message, optimized, "-opt" in tool)
      assertEquals(message, optimized, RELEASE_BINARY_CACHE in tool)
      assertTrue(message, "-Xpartial-linkage-loglevel=error" in tool)
      // The klib of the library itself, in full, by its absolute path.
      val cachedKlib = tool.single { it.startsWith("-Xadd-cache=") }
      assertTrue(message, cachedKlib.startsWith("-Xadd-cache=__EXECROOT__/"))
      assertTrue(message, cachedKlib.endsWith("/$library.klib"))
    }

    // konanc writes to the first cache directory. It builds the cache of app on the system cache
    // and on the ABI tree of the cache of greeter, with the klib its compilation reads: the cache
    // action of app has neither the code of the cache of greeter nor, with header klibs, its klib.
    assertEquals(
      "${mode.name}: the caches of greeter: $greeter",
      listOf("greeter.$kncache", systemCache),
      greeter.cacheDirectories(),
    )
    assertEquals("${mode.name}: the libraries of greeter", emptyList<String>(), greeter.libraries())
    assertEquals(
      "${mode.name}: the caches of app: $app",
      listOf("app.$kncache", systemCache, "greeter.${kncache}_abi"),
      app.cacheDirectories(),
    )
    assertEquals(
      "${mode.name}: the libraries of app: $app",
      listOf(if (mode.headerKlibs) "greeter.header.klib" else "greeter.klib"),
      app.libraries(),
    )
    val appAction = cacheActions.single { "  Target: //:app\n" in it }
    assertFalse(
      "${mode.name}: the cache action of app reads the code of greeter: $appAction",
      Regex("greeter\\.$kncache(?!_abi)").containsMatchIn(appAction.substringAfter("  Inputs: ")),
    )

    // A link reads the system cache, then the cache of every library below it, with their klibs.
    val helloLink = arguments(hello)
    assertEquals(
      "${mode.name}: the system cache of hello: $helloLink",
      systemCache,
      helloLink.cacheDirectories().first(),
    )
    assertEquals(
      "${mode.name}: the caches of hello: $helloLink",
      setOf("greeter.$kncache", "app.$kncache"),
      helloLink.cacheDirectories().drop(1).toSet(),
    )
    assertEquals(
      "${mode.name}: the libraries of hello: $helloLink",
      setOf("greeter.klib", "app.klib"),
      helloLink.libraries().toSet(),
    )
    if (greeterTest != null) {
      val greeterTestLink = arguments(greeterTest)
      assertEquals(
        "${mode.name}: the caches of greeter_test: $greeterTestLink",
        listOf(systemCache, "greeter.$kncache"),
        greeterTestLink.cacheDirectories(),
      )
    }
  }

  private fun runFailing(binary: Path): String {
    val process = ProcessBuilder(binary.toString()).redirectErrorStream(true).start()
    val output = process.inputStream.readBytes().toString(UTF_8)
    assertNotEquals("$binary should fail", 0, process.waitFor())
    return output
  }

  private fun uuidOf(binary: Path): String {
    val process = ProcessBuilder("dwarfdump", "--uuid", binary.toString()).redirectErrorStream(true).start()
    val output = process.inputStream.readBytes().toString(UTF_8)
    assertEquals("dwarfdump --uuid $binary: $output", 0, process.waitFor())
    return requireNotNull(UUID_PATTERN.find(output)?.groupValues?.get(1)) { output }
  }

  companion object {
    private const val SETTINGS = "--@rules_kotlin//kotlin/settings"
    private const val RELEASE_BINARY_CACHE = "-Xbinary=enableReleaseBinaryCache=true"
    private const val PERSISTENT_WORKERS = "$SETTINGS:experimental_native_persistent_workers=true"

    // No other strategy: an action that no worker can run fails.
    private val WORKERS_ONLY =
      listOf(
        PERSISTENT_WORKERS,
        "--strategy=KotlinNativeKlibCompile=worker",
        "--strategy=KotlinNativeStaticCache=worker",
      )
    private val NATIVE_FILES = listOf(".klib", ".kexe")
    private val NATIVE_DIRECTORIES =
      listOf(".dSYM", ".kncache", ".kncache_abi", ".kncache_opt", ".kncache_opt_abi")
    private val DEBUG_SOURCE_LINE = Regex("""DebugTrace\.kt:\d+""")
    private val UUID_PATTERN = Regex("""UUID: ([A-Fa-f0-9-]+)""")

    private val MODES =
      listOf(
        Mode("default", emptyList(), buildToolsApi = true, headerKlibs = false),
        Mode(
          "konanc command line",
          listOf("$SETTINGS:experimental_native_build_tools_api=false"),
          buildToolsApi = false,
          headerKlibs = false,
        ),
        Mode(
          "header klibs",
          listOf("$SETTINGS:experimental_native_header_klibs=true"),
          buildToolsApi = true,
          headerKlibs = true,
        ),
        Mode(
          "static caches",
          listOf("$SETTINGS:experimental_native_static_caches=true"),
          buildToolsApi = true,
          headerKlibs = false,
          staticCaches = true,
        ),
        Mode(
          "static caches and header klibs",
          listOf(
            "$SETTINGS:experimental_native_static_caches=true",
            "$SETTINGS:experimental_native_header_klibs=true",
          ),
          buildToolsApi = true,
          headerKlibs = true,
          staticCaches = true,
        ),
        Mode(
          "optimized static caches",
          listOf(
            "$SETTINGS:experimental_native_static_caches=true",
            "$SETTINGS:experimental_native_optimized_static_caches=true",
          ),
          buildToolsApi = true,
          headerKlibs = false,
          staticCaches = true,
          optimizedCaches = true,
        ),
        Mode(
          "persistent workers",
          listOf(
            "$SETTINGS:experimental_native_static_caches=true",
            "$SETTINGS:experimental_native_optimized_static_caches=true",
            *WORKERS_ONLY.toTypedArray(),
            // As in examples/native: a sandbox for each request, and path mapping, which a
            // multiplex worker of another rule does not support.
            "--worker_sandboxing",
            "--noworker_multiplex",
            "--experimental_output_paths=strip",
          ),
          buildToolsApi = true,
          headerKlibs = false,
          staticCaches = true,
          optimizedCaches = true,
          persistentWorkers = true,
        ),
      )
  }
}
