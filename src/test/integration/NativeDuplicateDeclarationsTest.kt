package io.bazel.kotlin.integration

import io.bazel.kotlin.test.BazelIntegrationTestBase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.Path
import kotlin.io.path.createDirectories
import kotlin.io.path.writeText

/**
 * Checks duplicate declaration links and a per-binary `label_flag` swap with the real compiler.
 *
 * Two libraries declare `layout.Base` with different fields, `derived` is compiled against the one
 * without a field, and the binaries list the other first. A static cache of `derived` has the
 * layout of the `Base` it was compiled against, so a link that tolerates the duplicate and reads
 * that cache gives a binary that reads the field out of its object. Such a link must read no
 * cache: the binary prints what it prints in a build without caches.
 *
 * In the package `names`, two libraries have the module name `foo`, as two versions of one library
 * have, and `lib1` and `lib2` are each compiled against one of them. konanc fails on the two klibs
 * of one `unique_name` unless an option accepts them, and finds a static cache by that name: a
 * link with the option must read no cache either, or it runs the other `foo` than without caches.
 * The launcher follows the failure with its hint for such klibs, once per action that reports them.
 */
class NativeDuplicateDeclarationsTest : BazelIntegrationTestBase() {
  @Test
  fun duplicateGuardAndBackendSwapWorkWithAndWithoutStaticCaches() {
    val release = unpackRelease(env("RULES_KOTLIN_RELEASE"))
    val workspace = root.resolve("workspace").createDirectories()
    val repositoryCache = System.getenv("RULES_KOTLIN_REPOSITORY_CACHE")
    val hostTarget =
      if (System
          .getProperty(
            "os.name",
          ).lowercase()
          .contains("mac")
      ) {
        "macos_arm64"
      } else {
        "linux_x64"
      }
    val baseFlags =
      listOf(
        "--jobs=2",
        "--noshow_progress",
        "--color=no",
        "--override_module=rules_kotlin=$release",
        // The KonanLauncher runs on Java 17 or later, as in examples/native.
        "--java_runtime_version=remotejdk_21",
        "--tool_java_runtime_version=remotejdk_21",
      ) + listOfNotNull(repositoryCache?.let { "--repository_cache=$it" })

    workspace.resolve("MODULE.bazel").writeText(
      """
      module(name = "native_duplicate_declarations")
      bazel_dep(name = "rules_kotlin", version = "2.2.0")
      kotlin_native = use_extension("@rules_kotlin//src/main/starlark/core/repositories:native.bzl", "kotlin_native")
      kotlin_native.targets(targets = ["$hostTarget"])
      """.trimIndent(),
    )
    workspace.resolve("BUILD.bazel").writeText(
      """
      load("@rules_kotlin//kotlin:native.bzl", "kt_native_binary", "kt_native_library")
      load(":defs.bzl", "with_backend")

      label_flag(
          name = "backend",
          build_setting_default = ":backend_v1",
      )

      kt_native_library(
          name = "backend_v1",
          srcs = ["BackendV1.kt"],
      )

      kt_native_library(
          name = "backend_v2",
          srcs = ["BackendV2.kt"],
      )

      kt_native_library(
          name = "consumer",
          srcs = ["Consumer.kt"],
          deps = [":backend"],
      )

      kt_native_binary(
          name = "app",
          srcs = ["Main.kt"],
          deps = [":backend", ":consumer"],
      )

      with_backend(
          name = "app_v2",
          backend = ":backend_v2",
          binary = ":app",
      )

      kt_native_binary(
          name = "duplicate",
          srcs = ["Main.kt"],
          deps = [":backend_v1", ":backend_v2", ":consumer"],
      )

      kt_native_binary(
          name = "duplicate_override",
          srcs = ["Main.kt"],
          deps = [":backend_v1", ":backend_v2", ":consumer"],
          link_opts = ["-Xwarning-level=IR_LINKER_WARNING:warning"],
      )

      kt_native_library(
          name = "layout_empty",
          srcs = ["LayoutEmpty.kt"],
      )

      kt_native_library(
          name = "layout_field",
          srcs = ["LayoutField.kt"],
      )

      kt_native_library(
          name = "derived",
          srcs = ["Derived.kt"],
          deps = [":layout_empty"],
      )

      kt_native_binary(
          name = "layout",
          srcs = ["LayoutMain.kt"],
          deps = [":layout_field", ":derived"],
      )

      kt_native_binary(
          name = "layout_override",
          srcs = ["LayoutMain.kt"],
          deps = [":layout_field", ":derived"],
          link_opts = ["-Xwarning-level=IR_LINKER_WARNING:warning"],
      )

      kt_native_binary(
          name = "layout_nowarn",
          srcs = ["LayoutMain.kt"],
          deps = [":layout_field", ":derived"],
          link_opts = ["-nowarn"],
      )
      """.trimIndent(),
    )
    workspace.resolve("defs.bzl").writeText(
      """
      _BACKEND_FLAG = "//:backend"

      def _backend_transition_impl(settings, attr):
          return {_BACKEND_FLAG: str(attr.backend)}

      _backend_transition = transition(
          implementation = _backend_transition_impl,
          inputs = [],
          outputs = [_BACKEND_FLAG],
      )

      def _with_backend_impl(ctx):
          binary = ctx.executable.binary
          executable = ctx.actions.declare_file(ctx.label.name)
          ctx.actions.symlink(output = executable, target_file = binary)
          return [DefaultInfo(executable = executable, runfiles = ctx.runfiles(files = [executable]))]

      with_backend = rule(
          implementation = _with_backend_impl,
          attrs = {
              "backend": attr.label(mandatory = True),
              "binary": attr.label(cfg = _backend_transition, executable = True, mandatory = True),
              "_allowlist_function_transition": attr.label(
                  default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
              ),
          },
          executable = True,
      )
      """.trimIndent(),
    )
    workspace.resolve("BackendV1.kt").writeText(
      """
      package duplicate

      fun backendVersion() = "v1"
      """.trimIndent(),
    )
    workspace.resolve("BackendV2.kt").writeText(
      """
      package duplicate

      fun backendVersion() = "v2"
      """.trimIndent(),
    )
    workspace.resolve("Consumer.kt").writeText(
      """
      package duplicate

      fun consumerVersion() = backendVersion()
      """.trimIndent(),
    )
    workspace.resolve("Main.kt").writeText(
      """
      import duplicate.backendVersion
      import duplicate.consumerVersion

      fun main() {
          println(backendVersion())
          println(consumerVersion())
      }
      """.trimIndent(),
    )
    workspace.resolve("LayoutEmpty.kt").writeText(
      """
      package layout

      open class Base
      """.trimIndent(),
    )
    workspace.resolve("LayoutField.kt").writeText(
      """
      package layout

      open class Base {
          var x: Long = 42L
      }
      """.trimIndent(),
    )
    workspace.resolve("Derived.kt").writeText(
      """
      package layout

      class Derived(val y: Any) : Base()
      """.trimIndent(),
    )
    workspace.resolve("LayoutMain.kt").writeText(
      """
      import layout.Derived

      fun main() {
          val derived = Derived("hello")
          println("y=${'$'}{derived.y}, x=${'$'}{derived.x}")
      }
      """.trimIndent(),
    )
    writeNamesPackage(workspace.resolve("names").createDirectories())

    fun bazel(
      command: String,
      vararg args: String,
    ): Result<ProcessResult> =
      bazel.run(
        workspace,
        "--batch",
        "--ignore_all_rc_files",
        "--host_jvm_args=-Djava.net.preferIPv6Addresses=system",
        "--output_user_root=${root.resolve("bazel")}",
        "--output_base=${root.resolve("output")}",
        command,
        *args,
      )

    val duplicatePattern =
      Regex("e: Libraries .* declare \\d+ top-level declarations? with the same signature")
    val warningPattern =
      Regex("w: Libraries .* declare \\d+ top-level declarations? with the same signature")
    val hint = "konan_launcher: Duplicate top-level declarations"
    val warningSetting = "$SETTINGS:experimental_native_duplicate_declarations=warning"
    val cachesSetting = "$SETTINGS:experimental_native_static_caches=true"

    fun failureOutput(
      result: Result<ProcessResult>,
      context: String,
    ): String {
      assertTrue("$context should fail", result.isFailure)
      return result.exceptionOrNull()?.message.orEmpty()
    }

    fun output(result: ProcessResult): String =
      result.stdOut.toString(UTF_8) + result.stdErr.toString(UTF_8)

    fun assertDuplicateFailure(
      context: String,
      result: Result<ProcessResult>,
    ) {
      val log = failureOutput(result, context)
      assertTrue("$context: duplicate error: $log", duplicatePattern.containsMatchIn(log))
      assertTrue("$context: launcher hint: $log", hint in log)
      assertTrue("$context: warning setting in hint: $log", warningSetting in log)
    }

    assertDuplicateFailure(
      "default duplicate link",
      bazel("build", *baseFlags.toTypedArray(), "//:duplicate"),
    )
    assertDuplicateFailure(
      "duplicate link with static caches",
      bazel("build", *baseFlags.toTypedArray(), cachesSetting, "//:duplicate"),
    )

    val warningBuild =
      output(
        bazel("build", *baseFlags.toTypedArray(), warningSetting, "//:duplicate").getOrThrow(),
      )
    assertTrue(
      "warning setting reports the duplicate: $warningBuild",
      warningPattern.containsMatchIn(warningBuild),
    )
    assertTrue("warning setting appends the launcher hint: $warningBuild", hint in warningBuild)

    val overrideBuild =
      output(bazel("build", *baseFlags.toTypedArray(), "//:duplicate_override").getOrThrow())
    assertTrue(
      "link_opts warning override reports the duplicate: $overrideBuild",
      warningPattern.containsMatchIn(overrideBuild),
    )
    assertTrue(
      "link_opts warning override appends the launcher hint: $overrideBuild",
      hint in overrideBuild,
    )

    // A link that tolerates the duplicate, by the build setting or by its link_opts, reads no
    // cache: with caches on, its binary is the one of the build without them.
    val tolerantLinks =
      mapOf("//:layout" to listOf(warningSetting), "//:layout_override" to emptyList())
    for ((target, tolerance) in tolerantLinks) {
      for (caches in listOf(emptyList(), listOf(cachesSetting))) {
        val mode = if (caches.isEmpty()) "without static caches" else "with static caches"
        assertEquals(
          "$target $mode",
          "y=hello, x=42",
          bazel(
            "run",
            *baseFlags.toTypedArray(),
            *tolerance.toTypedArray(),
            *caches.toTypedArray(),
            target,
          ).getOrThrow().stdOut.toString(UTF_8).trim(),
        )
      }
      val link =
        actions(
          bazel(
            "aquery",
            *baseFlags.toTypedArray(),
            *tolerance.toTypedArray(),
            cachesSetting,
            "mnemonic(\"KotlinNativeLink\", $target)",
          ).getOrThrow().stdOut.toString(UTF_8),
        ).single()
      assertEquals(
        "$target reads no cache with static caches",
        emptyList<String>(),
        arguments(link).filter { it.startsWith(CACHE_DIRECTORY) },
      )
    }

    // An option that hides warnings does not make a link tolerate the duplicate.
    assertDuplicateFailure(
      "duplicate link with -nowarn and static caches",
      bazel("build", *baseFlags.toTypedArray(), cachesSetting, "//:layout_nowarn"),
    )

    for (flags in listOf(emptyList(), listOf(cachesSetting))) {
      val mode = if (flags.isEmpty()) "without static caches" else "with static caches"
      assertEquals(
        "$mode default backend",
        "v1\nv1",
        bazel(
          "run",
          *baseFlags.toTypedArray(),
          *flags.toTypedArray(),
          "//:app",
        ).getOrThrow().stdOut.toString(UTF_8).trim(),
      )
      assertEquals(
        "$mode swapped backend",
        "v2\nv2",
        bazel(
          "run",
          *baseFlags.toTypedArray(),
          *flags.toTypedArray(),
          "//:app_v2",
        ).getOrThrow().stdOut.toString(UTF_8).trim(),
      )
    }

    val swappedLinkActions =
      actions(
        bazel(
          "aquery",
          *baseFlags.toTypedArray(),
          cachesSetting,
          "mnemonic(\"KotlinNativeLink\", deps(//:app_v2))",
        ).getOrThrow().stdOut.toString(UTF_8),
      )
    val swappedLink = swappedLinkActions.single { "  Target: //:app\n" in it }
    val swappedLibraries = libraries(arguments(swappedLink))
    assertTrue(
      "swapped link uses backend_v2: $swappedLibraries",
      "backend_v2.klib" in swappedLibraries,
    )
    assertFalse(
      "swapped link omits backend_v1: $swappedLibraries",
      "backend_v1.klib" in swappedLibraries,
    )

    val cacheActions =
      actions(
        bazel(
          "aquery",
          *baseFlags.toTypedArray(),
          cachesSetting,
          "--include_aspects",
          "mnemonic(\"KotlinNativeStaticCache\", deps(//:app_v2))",
        ).getOrThrow().stdOut.toString(UTF_8),
      )

    // The link that fails on a duplicate reads the caches, where the host target has them.
    assertEquals(
      "swapped link reads caches: $swappedLink",
      cacheActions.isNotEmpty(),
      arguments(swappedLink).any { it.startsWith(CACHE_DIRECTORY) },
    )
    if (cacheActions.isNotEmpty()) {
      val consumerCache = cacheActions.single { "  Target: //:consumer\n" in it }
      val cachedLibraries = libraries(arguments(consumerCache))
      assertTrue(
        "consumer cache uses backend_v2: $cachedLibraries",
        "backend_v2.klib" in cachedLibraries,
      )
      assertFalse(
        "consumer cache omits backend_v1: $cachedLibraries",
        "backend_v1.klib" in cachedLibraries,
      )
    }

    fun assertUniqueNameFailure(
      context: String,
      result: Result<ProcessResult>,
    ): String {
      val log = failureOutput(result, context)
      assertTrue("$context: unique_name error: $log", UNIQUE_NAME_ERROR in log)
      return log
    }

    // By default konanc fails on two klibs of one unique_name, with caches and without: in the
    // compilation of the sources of the binary, which the Build Tools API reports, and in a link
    // whose compilation accepted them, which konanc reports. The launcher appends its hint for
    // the klibs once to an action that reports them, also as the warning of the compilation that
    // accepted them. The compilation compares no declaration. The link reports the one both klibs
    // have as well, so the hint for duplicate declarations follows there, once.
    val failedActions =
      mapOf(
        "//names:app" to ("Compiling Kotlin/Native sources of //names:app" to 0),
        "//names:strict_link" to ("Linking Kotlin/Native binary //names:strict_link" to 1),
      )
    for (caches in listOf(emptyList(), listOf(cachesSetting))) {
      val mode = if (caches.isEmpty()) "without static caches" else "with static caches"
      for ((target, failedAction) in failedActions) {
        val (progressMessage, declarationReports) = failedAction
        val context = "$target $mode"
        val log =
          assertUniqueNameFailure(
            context,
            bazel("build", *baseFlags.toTypedArray(), *caches.toTypedArray(), target),
          )

        fun count(
          text: String,
          output: String,
        ) = output.split(text).size - 1
        assertEquals(
          "$context: a hint per action that reports the klibs: $log",
          count(UNIQUE_NAME_ERROR, log),
          count(UNIQUE_NAME_HINT, log),
        )
        val failure = log.substringAfter("$progressMessage ($hostTarget) failed", "")
        assertEquals("$context: reports of the failure: $log", 1, count(UNIQUE_NAME_ERROR, failure))
        assertEquals("$context: hints of the failure: $log", 1, count(UNIQUE_NAME_HINT, failure))
        assertEquals(
          "$context: duplicate declarations reports: $log",
          declarationReports,
          duplicatePattern.findAll(failure).count(),
        )
        assertEquals(
          "$context: duplicate declarations hints: $log",
          declarationReports,
          count(hint, failure),
        )
      }
    }

    // A link that accepts them keeps one foo, and a cache of the other has the same name. It
    // reads no cache: with caches on, its binary is the one of the build without them, whichever
    // library comes first, also when a library is above both klibs.
    val oneFoo = setOf("lib1=1.0.0, lib2=1.0.0", "lib1=2.0.0, lib2=2.0.0")
    for (target in listOf(
      "//names:allow_first",
      "//names:allow_first_lib2_first",
      "//names:via_library",
    )) {
      val (withoutCaches, withCaches) =
        listOf(emptyList(), listOf(cachesSetting)).map { caches ->
          bazel("run", *baseFlags.toTypedArray(), *caches.toTypedArray(), target)
            .getOrThrow()
            .stdOut
            .toString(UTF_8)
            .trim()
        }
      assertTrue("$target links one foo: $withoutCaches", withoutCaches in oneFoo)
      assertEquals("$target with static caches", withoutCaches, withCaches)
      val link =
        actions(
          bazel(
            "aquery",
            *baseFlags.toTypedArray(),
            cachesSetting,
            "mnemonic(\"KotlinNativeLink\", $target)",
          ).getOrThrow().stdOut.toString(UTF_8),
        ).single()
      assertEquals(
        "$target reads no cache with static caches",
        emptyList<String>(),
        arguments(link).filter { it.startsWith(CACHE_DIRECTORY) },
      )
    }
  }

  /** Writes the package of the two klibs of the `unique_name` `foo` and the binaries above them. */
  private fun writeNamesPackage(directory: Path) {
    directory.resolve("BUILD.bazel").writeText(
      """
      load("@rules_kotlin//kotlin:native.bzl", "kt_native_binary", "kt_native_library")

      ALLOW_FIRST = ["-Xklib-duplicated-unique-name-strategy=allow-first-with-warning"]

      kt_native_library(
          name = "foo_v1",
          srcs = ["FooV1.kt"],
          module_name = "foo",
      )

      kt_native_library(
          name = "foo_v2",
          srcs = ["FooV2.kt"],
          module_name = "foo",
      )

      kt_native_library(
          name = "lib1",
          srcs = ["Lib1.kt"],
          deps = [":foo_v1"],
      )

      kt_native_library(
          name = "lib2",
          srcs = ["Lib2.kt"],
          deps = [":foo_v2"],
      )

      kt_native_binary(
          name = "app",
          srcs = ["Main.kt"],
          deps = [":lib1", ":lib2"],
      )

      kt_native_binary(
          name = "strict_link",
          srcs = ["Main.kt"],
          opts = ALLOW_FIRST,
          deps = [":lib1", ":lib2"],
      )

      kt_native_binary(
          name = "allow_first",
          srcs = ["Main.kt"],
          link_opts = ALLOW_FIRST,
          opts = ALLOW_FIRST,
          deps = [":lib1", ":lib2"],
      )

      kt_native_binary(
          name = "allow_first_lib2_first",
          srcs = ["Main.kt"],
          link_opts = ALLOW_FIRST,
          opts = ALLOW_FIRST,
          deps = [":lib2", ":lib1"],
      )

      kt_native_library(
          name = "shared",
          srcs = ["Shared.kt"],
          opts = ALLOW_FIRST,
          deps = [":lib1", ":lib2"],
      )

      kt_native_binary(
          name = "via_library",
          srcs = ["SharedMain.kt"],
          link_opts = ALLOW_FIRST,
          opts = ALLOW_FIRST,
          deps = [":shared"],
      )
      """.trimIndent(),
    )
    for (version in 1..2) {
      directory.resolve("FooV$version.kt").writeText(
        """
        package foo

        fun version() = "$version.0.0"
        """.trimIndent(),
      )
      directory.resolve("Lib$version.kt").writeText(
        """
        package lib$version

        fun lib${version}Foo() = foo.version()
        """.trimIndent(),
      )
    }
    directory.resolve("Shared.kt").writeText(
      """
      package shared

      fun report() = "lib1=${'$'}{lib1.lib1Foo()}, lib2=${'$'}{lib2.lib2Foo()}"
      """.trimIndent(),
    )
    directory.resolve("Main.kt").writeText(
      """
      fun main() {
          println("lib1=${'$'}{lib1.lib1Foo()}, lib2=${'$'}{lib2.lib2Foo()}")
      }
      """.trimIndent(),
    )
    directory.resolve("SharedMain.kt").writeText(
      """
      fun main() {
          println(shared.report())
      }
      """.trimIndent(),
    )
  }

  private fun actions(aquery: String): List<String> =
    aquery.split(Regex("(?m)^(?=action ')")).filter { it.startsWith("action '") }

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

  private fun libraries(arguments: List<String>): List<String> =
    arguments
      .filterIndexed { index, _ -> index > 0 && arguments[index - 1] == "-l" }
      .map { it.substringAfterLast('/') }

  companion object {
    private const val SETTINGS = "--@rules_kotlin//kotlin/settings"
    private const val CACHE_DIRECTORY = "-Xcache-directory="
    private const val UNIQUE_NAME_ERROR =
      "The same 'unique_name=foo' found in more than one library"
    private const val UNIQUE_NAME_HINT = "konan_launcher: Two klibs of one unique_name"
  }
}
