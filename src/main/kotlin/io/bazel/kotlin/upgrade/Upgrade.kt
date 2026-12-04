package io.bazel.kotlin.upgrade

import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors

/**
 * Upgrades the JVM compiler, the Build Tools API and Kotlin/Native of the rules_kotlin checkout at
 * [workspace], or Kotlin/Native alone. Everything is fetched and validated before anything is
 * written; [log] reports what an upgrade leaves as it is.
 */
class Upgrade(
  private val workspace: Path,
  private val source: ReleaseSource,
  private val log: (String) -> Unit = {},
  private val replacer: FileReplacer = FileReplacer.ATOMIC,
) {
  /**
   * The new content of each changed file, by workspace-relative path, for the release train of
   * [version]: the JVM compiler, the Build Tools API, and Kotlin/Native unless rules_kotlin pins a
   * newer one (see [planNative]), which stays as it is.
   *
   * @param keep the older releases that stay in the docs, and pinned for Kotlin/Native if they
   *   have a Kotlin/Native Build Tools API; by default the current release.
   */
  fun plan(
    version: String,
    keep: List<String> = emptyList(),
  ): Map<String, String> {
    val files = Checkout(workspace)
    val current = Rewrites.currentRelease(files.versions)
    val releases = (listOf(version) + keep.ifEmpty { listOf(current) }).distinct()
    releases.forEach(::checkRelease)
    val pinnedNative = Rewrites.nativeVersion(files.native)
    val movesNative = Rewrites.VERSION_ORDER.compare(version, pinnedNative) >= 0
    if (movesNative) KotlinRelease.checkNativeBtapi(version)
    // A kept release without a Kotlin/Native Build Tools API stays for the JVM compiler only.
    val nativeReleases = releases.filter(KotlinRelease::hasNativeBtapi)

    val konanHosts = Rewrites.konanHosts(files.targets)
    val metadata = releases.associateWith { source.release(it, konanHosts.keys) }
    val native =
      if (movesNative) {
        (releases - nativeReleases.toSet()).forEach {
          log(
            "Kotlin/Native $it has no Build Tools API: Kotlin $it is kept for the JVM compiler, " +
              "with Kotlin/Native $version",
          )
        }
        planNativeFiles(files, version, nativeReleases, konanHosts)
      } else {
        log(
          "Kotlin/Native stays on $pinnedNative, which is newer than $version: " +
            "scripts/upgrade_kotlin.sh upgrade-native moves it",
        )
        emptyMap()
      }
    val nativeDefault = if (movesNative) version else pinnedNative
    val nativePinned =
      if (movesNative) nativeReleases.toSet() else Rewrites.nativePrebuilt(files.native).keys

    val target = metadata.getValue(version)
    val level = Rewrites.languageLevel(version)
    val older = releases.filter { it != version }.sortedWith(Rewrites.VERSION_ORDER.reversed())
    var doc =
      Rewrites.rewriteDocRegion(
        files.read(KMP_DOC),
        older.joinToString("\n") {
          docSection(version, metadata.getValue(it), nativeDefault, it in nativePinned)
        },
      )
    // Kotlin/Native follows the release train again: the sections above cover the kept releases.
    if (movesNative) {
      doc = Rewrites.rewriteDocRegion(doc, "", Rewrites.NATIVE_DOC_BEGIN, Rewrites.NATIVE_DOC_END)
    }
    val updated =
      mapOf(
        VERSIONS to Rewrites.rewriteVersions(files.versions, target),
        TOOLCHAINS to Rewrites.rewriteToolchains(files.read(TOOLCHAINS), level),
        KOTLINC_OPTIONS_TEST to
          Rewrites.rewriteKotlincOptionsTest(files.read(KOTLINC_OPTIONS_TEST), level),
        KMP_DOC to doc,
      ) + native +
        files.kotlinModules().associateWith {
          Rewrites.rewriteKotlinArtifacts(files.read(it), version)
        }
    return updated.filter { (path, content) -> files.read(path) != content }
  }

  /**
   * The new content of each changed file, by workspace-relative path, for Kotlin/Native [version]
   * alone, a release or a dev build: the Kotlin/Native tables of native_compiler.bzl, the
   * konan.properties excerpts of the tests, and the Kotlin/Native region of docs/kmp.md. [version]
   * and every kept release must have a Kotlin/Native Build Tools API, which is checked before
   * anything is read. The sections of the older releases docs/kmp.md has for the JVM compiler follow
   * the new tables.
   *
   * @param keep the older Kotlin/Native releases that stay pinned and documented; by default none.
   */
  fun planNative(
    version: String,
    keep: List<String> = emptyList(),
  ): Map<String, String> {
    val files = Checkout(workspace)
    val releases = (listOf(version) + keep).distinct()
    releases.forEach(::checkRelease)
    releases.forEach(KotlinRelease::checkNativeBtapi)

    val konanHosts = Rewrites.konanHosts(files.targets)
    // The sections of the older releases say whether the Kotlin/Native tables pin them, and name
    // the default. Their metadata is read before the distributions, which are large downloads.
    val documented =
      Rewrites.documentedReleases(files.read(KMP_DOC)).map { source.release(it, konanHosts.keys) }
    val native = planNativeFiles(files, version, releases, konanHosts)
    val older = releases.filter { it != version }.sortedWith(Rewrites.VERSION_ORDER.reversed())
    var doc =
      Rewrites.rewriteDocRegion(
        files.read(KMP_DOC),
        older.joinToString("\n") { nativeDocSection(version, it) },
        Rewrites.NATIVE_DOC_BEGIN,
        Rewrites.NATIVE_DOC_END,
      )
    if (documented.isNotEmpty()) {
      val current = Rewrites.currentRelease(files.versions)
      doc =
        Rewrites.rewriteDocRegion(
          doc,
          documented.joinToString("\n") {
            docSection(current, it, version, it.version in releases)
          },
        )
    }
    return (native + (KMP_DOC to doc)).filter { (path, content) -> files.read(path) != content }
  }

  /**
   * The new Kotlin/Native files, by workspace-relative path: they pin exactly [releases] in the
   * Kotlin/Native tables, [default] as KOTLIN_NATIVE_VERSION, after
   * checking the published checksums against the pinned ones and the `konan.properties` of every
   * distribution against KOTLIN_NATIVE_DEPS.
   */
  private fun planNativeFiles(
    files: Checkout,
    default: String,
    releases: List<String>,
    konanHosts: Map<String, String>,
  ): Map<String, String> {
    val deps = Rewrites.nativeDeps(files.native)
    if (deps.keys != konanHosts.keys) {
      throw UpgradeException(
        "KOTLIN_NATIVE_DEPS has exec hosts ${deps.keys}, EXEC_HOSTS has ${konanHosts.keys}",
      )
    }
    val pinned = Rewrites.nativePrebuilt(files.native)
    val pinnedBtapi = Rewrites.nativeBtapi(files.native)
    val archives = Rewrites.nativeArchives(files.native)

    val metadata = releases.associateWith { source.nativeRelease(it, konanHosts.keys) }
    val problems = mutableListOf<String>()
    for ((release, data) in metadata) {
      for ((host, sha256) in pinned[release].orEmpty()) {
        val published = data.prebuiltSha256[host]
        if (published != sha256) {
          problems += "KOTLIN_NATIVE_PREBUILT pins $sha256 for $release $host, " +
            "the release publishes $published"
        }
      }
      pinnedBtapi[release]?.let {
        if (it != data.btapiSha256) {
          problems += "KOTLIN_NATIVE_BTAPI pins $it for $release, published: ${data.btapiSha256}"
        }
      }
    }
    fail(problems)

    // Each distribution is a large download: read them in parallel.
    val pool = Executors.newFixedThreadPool(metadata.size * konanHosts.size)
    val properties =
      try {
        metadata
          .mapValues { (release, data) ->
            konanHosts.keys.associateWith { host ->
              CompletableFuture.supplyAsync({
                source.konanProperties(release, host, data.prebuiltSha256.getValue(host))
              }, pool)
            }
          }.mapValues { (_, hosts) -> hosts.mapValues { KonanProperties.parse(await(it.value)) } }
      } finally {
        pool.shutdownNow()
      }
    val llvm =
      properties.mapValues { (_, hosts) ->
        hosts.mapValues { (host, props) -> props.userLlvm(konanHosts.getValue(host)) }
      }
    for ((release, hosts) in properties) {
      for ((host, props) in hosts) {
        val hostDeps = deps.getValue(host)
        for ((target, targetDeps) in hostDeps.targets) {
          val staged =
            (hostDeps.host + llvm.getValue(release).getValue(host) + targetDeps).sorted()
          val required = props.linkDependencies(konanHosts.getValue(host), target)
          (required - staged.toSet()).forEach {
            problems += "$release $host $target: konan.properties requires $it, which " +
              "KOTLIN_NATIVE_DEPS does not stage"
          }
          (staged - required.toSet()).forEach {
            problems += "$release $host $target: KOTLIN_NATIVE_DEPS stages $it, which " +
              "konan.properties does not require"
          }
        }
      }
    }
    if (problems.isNotEmpty()) {
      problems += "update KOTLIN_NATIVE_DEPS and KOTLIN_NATIVE_ARCHIVES of native_compiler.bzl " +
        "by hand; the tool does not rewrite them"
    }
    fail(problems)

    val newArchives = archives.filterKeys { !it.startsWith("llvm-") }.toMutableMap()
    for (name in llvm.values.flatMap { it.values }.toSortedSet()) {
      val path = Rewrites.llvmPath(name)
      val sha256 = source.dependencySha256(path)
      val existing = archives[name]
      if (existing != null && existing != NativeArchive(path, sha256)) {
        problems += "KOTLIN_NATIVE_ARCHIVES pins $existing for $name, published: $path $sha256"
      }
      newArchives[name] = NativeArchive(path, sha256)
    }
    val used = deps.values.flatMap { it.host + it.targets.values.flatten() }.toSet()
    for (name in newArchives.keys.filter { !it.startsWith("llvm-") }) {
      if (name !in used) {
        problems += "KOTLIN_NATIVE_ARCHIVES pins $name, which KOTLIN_NATIVE_DEPS does not use"
      }
    }
    fail(problems)

    val excerptHosts =
      deps.entries.associate { (host, hostDeps) ->
        konanHosts.getValue(host) to hostDeps.targets.keys.toList()
      }
    val excerpts =
      properties.mapValues { (_, hosts) -> hosts.mapValues { it.value.excerpt(excerptHosts) } }
    return mapOf(
      NATIVE to
        Rewrites.rewriteNative(
          files.native,
          default,
          metadata.mapValues { it.value.prebuiltSha256 },
          llvm,
          metadata.mapValues { it.value.btapiSha256 },
          newArchives,
        ),
      KONAN_TESTDATA to Rewrites.rewriteKonanTestdata(files.read(KONAN_TESTDATA), excerpts),
    )
  }

  /**
   * The Maven lock files that pin `org.jetbrains.kotlin` artifacts, as `<module directory>
   * <repository>` lines: `REPIN=1 bazel run @<repository>//:pin` in the directory moves them to
   * the artifacts [plan] wrote.
   */
  fun repins(): List<String> {
    val files = Checkout(workspace)
    return files.kotlinModules().flatMap { module ->
      Rewrites.lockedKotlinRepositories(files.read(module)).map {
        "${module.removeSuffix("/$MODULE_BAZEL")} $it"
      }
    }
  }

  /**
   * The root MODULE.bazel snippet that selects [version], with every checksum: for the JVM compiler
   * and the Build Tools API implementation, and for Kotlin/Native if the Kotlin/Native tables pin
   * [version]; otherwise Kotlin/Native stays on the default. A release this checkout pins must
   * match the published checksums.
   */
  fun overrides(version: String): String {
    checkRelease(version)
    val files = Checkout(workspace)
    val hosts = Rewrites.konanHosts(files.targets).keys
    val release = source.release(version, hosts)
    val problems = mutableListOf<String>()
    if (Rewrites.currentRelease(files.versions) == version) {
      val pins = Rewrites.currentPins(files.versions)
      if (pins.copy(nativePrebuiltSha256 = release.nativePrebuiltSha256) != release) {
        problems += "versions.bzl pins other checksums for $version than the release publishes"
      }
    }
    val nativePinned = Rewrites.nativePrebuilt(files.native)[version]
    if (nativePinned != null && nativePinned != release.nativePrebuiltSha256) {
      problems += "KOTLIN_NATIVE_PREBUILT pins $nativePinned for $version, published: " +
        "${release.nativePrebuiltSha256}"
    }
    fail(problems)
    return overridesSnippet(release, native = nativePinned != null)
  }

  /**
   * Writes [changes] as one unit: the new content and a backup of each file are staged next to it,
   * then each file is replaced atomically. On a failure the files already replaced are restored;
   * only the backup of a file that could not be restored is left behind.
   */
  fun write(changes: Map<String, String>) {
    val temporaries = mutableListOf<Path>()
    val staged = mutableListOf<Staged>()
    try {
      for ((path, content) in changes.toSortedMap()) {
        val file = workspace.resolve(path)
        val update = stage(file, content.toByteArray(Charsets.UTF_8)).also(temporaries::add)
        val backup = stage(file, Files.readAllBytes(file)).also(temporaries::add)
        staged += Staged(path, file, update, backup)
      }
    } catch (e: Exception) {
      temporaries.forEach(::deleteQuietly)
      throw UpgradeException("cannot stage the changes next to their files: ${describe(e)}")
    }

    val replaced = mutableListOf<Staged>()
    for (change in staged) {
      try {
        replacer.replace(change.update, change.file)
        replaced += change
      } catch (e: Exception) {
        val unrestored =
          replaced.asReversed().filter { done ->
            try {
              replacer.replace(done.backup, done.file)
              false
            } catch (restoreFailure: Exception) {
              true
            }
          }
        val kept = unrestored.map { it.backup }.toSet()
        temporaries.filter { it !in kept }.forEach(::deleteQuietly)
        val failure = "cannot replace ${change.path}: ${describe(e)}"
        if (unrestored.isEmpty()) {
          throw UpgradeException("$failure; the files already replaced were restored")
        }
        throw UpgradeException(
          "$failure; could not restore " +
            unrestored
              .sortedBy {
                it.path
              }.joinToString { "${it.path} (original at ${it.backup})" },
          partial = true,
        )
      }
    }
    staged.forEach { deleteQuietly(it.backup) }
  }

  /** Replaceable so that tests can make [write] fail midway. */
  fun interface FileReplacer {
    @Throws(IOException::class)
    fun replace(
      staged: Path,
      file: Path,
    )

    companion object {
      val ATOMIC =
        FileReplacer { staged, file ->
          Files.move(
            staged,
            file,
            StandardCopyOption.REPLACE_EXISTING,
            StandardCopyOption.ATOMIC_MOVE,
          )
        }
    }
  }

  private class Staged(
    val path: String,
    val file: Path,
    val update: Path,
    val backup: Path,
  )

  private class Checkout(
    private val workspace: Path,
  ) {
    val versions = read(VERSIONS)
    val native = read(NATIVE)
    val targets = read(TARGETS)

    /**
     * The `examples/<name>/MODULE.bazel` files that pin an `org.jetbrains.kotlin` artifact. They
     * are found, not listed, so that an example that adds one follows the release too.
     */
    fun kotlinModules(): List<String> {
      val examples = workspace.resolve(EXAMPLES)
      val modules =
        try {
          Files.list(examples).use { entries ->
            entries
              .map { "$EXAMPLES/${it.fileName}/$MODULE_BAZEL" }
              .filter { Files.isRegularFile(workspace.resolve(it)) }
              .sorted()
              .toList()
          }
        } catch (e: IOException) {
          throw UpgradeException("cannot list $examples: ${describe(e)}")
        }.filter { Rewrites.kotlinArtifacts(read(it)).isNotEmpty() }
      if (modules.isEmpty()) {
        throw UpgradeException("$EXAMPLES: no $MODULE_BAZEL pins an org.jetbrains.kotlin artifact")
      }
      return modules
    }

    fun read(path: String): String {
      val file = workspace.resolve(path)
      if (!Files.isRegularFile(file)) {
        throw UpgradeException("$file does not exist: run the tool in a rules_kotlin checkout")
      }
      return try {
        Files.readString(file)
      } catch (e: IOException) {
        throw UpgradeException("cannot read $file: ${describe(e)}")
      }
    }
  }

  companion object {
    const val VERSIONS = "src/main/starlark/core/repositories/versions.bzl"
    const val NATIVE = "src/main/starlark/core/repositories/native_compiler.bzl"
    const val TARGETS = "kotlin/internal/native/targets.bzl"
    const val KONAN_TESTDATA = "src/test/starlark/native_konan_properties.bzl"
    const val TOOLCHAINS = "kotlin/internal/toolchains.bzl"
    const val KOTLINC_OPTIONS_TEST = "src/test/starlark/internal/jvm/kotlinc_options_test.bzl"
    const val EXAMPLES = "examples"
    const val MODULE_BAZEL = "MODULE.bazel"
    const val KMP_DOC = "docs/kmp.md"

    private const val BZLMOD_SETUP =
      "@rules_kotlin//src/main/starlark/core/repositories:bzlmod_setup.bzl"
    private const val NATIVE_EXTENSION =
      "@rules_kotlin//src/main/starlark/core/repositories:native.bzl"

    private fun checkRelease(version: String) {
      if (!Rewrites.isRelease(version)) throw UpgradeException("$version is not a Kotlin release")
    }

    private fun <T> await(future: CompletableFuture<T>): T =
      try {
        future.get()
      } catch (e: ExecutionException) {
        throw e.cause ?: e
      }

    /** A temporary file next to [file] with [content] and the permissions of [file]. */
    private fun stage(
      file: Path,
      content: ByteArray,
    ): Path {
      val temporary = Files.createTempFile(file.parent, ".${file.fileName}.", ".tmp")
      try {
        Files.write(temporary, content)
        if (Files.getFileStore(file).supportsFileAttributeView("posix")) {
          Files.setPosixFilePermissions(temporary, Files.getPosixFilePermissions(file))
        }
      } catch (e: Exception) {
        deleteQuietly(temporary)
        throw e
      }
      return temporary
    }

    private fun deleteQuietly(file: Path) {
      try {
        Files.deleteIfExists(file)
      } catch (ignored: IOException) {
        // A leftover temporary file next to a written file is harmless.
      }
    }

    internal fun describe(e: Exception): String =
      listOfNotNull(e::class.simpleName, e.message).joinToString(": ")

    private fun fail(problems: List<String>) {
      if (problems.isNotEmpty()) throw UpgradeException(problems.joinToString("\n"))
    }

    /** @param native whether the snippet selects Kotlin/Native [release] too. */
    fun overridesSnippet(
      release: KotlinRelease,
      native: Boolean,
    ): String {
      val v = release.version
      val btapi =
        KotlinRelease.BTAPI_IMPL_ARTIFACTS.keys.joinToString("") {
          "    ${it}_sha256 = \"${release.btapiImplSha256.getValue(it)}\",\n"
        }
      val selected =
        if (native) {
          "the JVM compiler, the Build Tools API implementation and Kotlin/Native"
        } else {
          "the JVM compiler and the Build Tools API implementation"
        }
      val jvm =
        """
        |# Kotlin $v: $selected.
        |# Generated by `scripts/upgrade_kotlin.sh`.
        |kotlin_release = use_extension("$BZLMOD_SETUP", "rules_kotlin_extensions")
        |kotlin_release.kotlinc_version(
        |    sha256 = "${release.compilerSha256}",
        |    version = "$v",
        |)
        |kotlin_release.btapi_impl_version(
        |    name = "btapi_impl",
        |    version = "$v",
        |${btapi.trimEnd('\n')}
        |)
        |
        """.trimMargin()
      if (!native) return jvm
      val prebuilt =
        release.nativePrebuiltSha256.toSortedMap().entries.joinToString("") { (host, sha256) ->
          "        \"$host\": \"$sha256\",\n"
        }
      return jvm +
        """
        |
        |kotlin_native_release = use_extension("$NATIVE_EXTENSION", "kotlin_native")
        |kotlin_native_release.version(
        |    sha256 = {
        |${prebuilt.trimEnd('\n')}
        |    },
        |    version = "$v",
        |)
        |
        """.trimMargin()
    }

    /**
     * @param nativeDefault the Kotlin/Native release rules_kotlin defaults to.
     * @param nativePinned whether the Kotlin/Native tables pin [release], which its section then
     *   selects; otherwise Kotlin/Native stays on [nativeDefault].
     */
    private fun docSection(
      current: String,
      release: KotlinRelease,
      nativeDefault: String,
      nativePinned: Boolean,
    ): String {
      val v = release.version
      val currentLevel = Rewrites.languageLevel(current)
      val level = Rewrites.languageLevel(v)
      val selection =
        if (nativePinned) {
          "$v selects it for the JVM compiler, the Build Tools API implementation and\n" +
            "|Kotlin/Native in its `MODULE.bazel`; rules_kotlin pins the Kotlin/Native " +
            "distributions and\n|the LLVM of $v."
        } else {
          val reason =
            if (KotlinRelease.hasNativeBtapi(v)) {
              "rules_kotlin\n|does not pin Kotlin/Native $v."
            } else {
              "Kotlin/Native\n|$v has no Build Tools API, which rules_kotlin compiles klibs with."
            }
          "$v selects it for the JVM compiler and the Build Tools API implementation in its\n" +
            "|`MODULE.bazel`. Kotlin/Native stays on $nativeDefault, the default: $reason"
        }
      return """
        |### Staying on Kotlin $v
        |
        |rules_kotlin defaults to Kotlin $current. A root module that stays on Kotlin
        |$selection
        |
        |```starlark
        |${overridesSnippet(release, nativePinned).trimEnd('\n')}
        |```
        |
        |A toolchain that sets no `api_version` or `language_version`, such as the default one, then
        |compiles at version $level, the one of Kotlin $v, instead of $currentLevel,
        |which that compiler treats as experimental. A toolchain that sets them keeps its values.
        |
        |The Build Tools API jar stays the one of $current: the worker of rules_kotlin is compiled
        |against it, and it runs implementations from three version lines back, so the
        |`btapi_impl` record above runs the compiler of $v.
        |
        """.trimMargin()
    }

    private fun nativeDocSection(
      default: String,
      version: String,
    ): String =
      """
      |### Staying on Kotlin/Native $version
      |
      |rules_kotlin defaults to Kotlin/Native $default. A root module that stays on Kotlin/Native
      |$version selects it in its `MODULE.bazel`; rules_kotlin pins the distributions, the LLVM
      |and the Kotlin/Native Build Tools API of $version, so the tag needs no checksums.
      |
      |```starlark
      |kotlin_native = use_extension("$NATIVE_EXTENSION", "kotlin_native")
      |kotlin_native.version(version = "$version")
      |```
      |
      """.trimMargin()
  }
}
