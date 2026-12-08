package io.bazel.kotlin.integration

import io.bazel.kotlin.test.BazelIntegrationTestBase
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.Files
import java.nio.file.Path
import kotlin.io.path.createDirectories
import kotlin.io.path.writeText

/** Checks partial linkage of a prebuilt klib with the real Kotlin/Native compiler. */
class NativePartialLinkageTest : BazelIntegrationTestBase() {
  @Test
  fun partialLinkageFailsByDefaultAndCanBeLoweredToWarning() {
    val release = unpackRelease(env("RULES_KOTLIN_RELEASE"))
    val repositoryCache = System.getenv("RULES_KOTLIN_REPOSITORY_CACHE")
    val hostTarget =
      if (System.getProperty("os.name").lowercase().contains("mac")) "macos_arm64" else "linux_x64"
    val baseFlags =
      listOf(
        "--jobs=2",
        "--noshow_progress",
        "--color=no",
        "--override_module=rules_kotlin=$release",
        "--java_runtime_version=remotejdk_21",
        "--tool_java_runtime_version=remotejdk_21",
      ) + listOfNotNull(repositoryCache?.let { "--repository_cache=$it" })

    fun bazel(
      workspace: Path,
      outputBase: String,
      command: String,
      vararg args: String,
    ): Result<ProcessResult> =
      bazel.run(
        workspace,
        "--batch",
        "--ignore_all_rc_files",
        "--host_jvm_args=-Djava.net.preferIPv6Addresses=system",
        "--output_user_root=${root.resolve("bazel")}",
        "--output_base=${root.resolve(outputBase)}",
        command,
        *args,
      )

    fun writeModule(
      workspace: Path,
      module: String,
    ) {
      workspace.resolve("MODULE.bazel").writeText(
        """
        module(name = "$module")
        bazel_dep(name = "rules_kotlin", version = "2.2.0")
        kotlin_native = use_extension("@rules_kotlin//src/main/starlark/core/repositories:native.bzl", "kotlin_native")
        kotlin_native.targets(targets = ["$hostTarget"])
        """.trimIndent(),
      )
    }

    val sourceWorkspace = root.resolve("source").createDirectories()
    writeModule(sourceWorkspace, "partial_linkage_source")
    sourceWorkspace.resolve("BUILD.bazel").writeText(
      """
      load("@rules_kotlin//kotlin:native.bzl", "kt_native_library")

      kt_native_library(
          name = "foo",
          module_name = "foo",
          srcs = ["Foo.kt"],
      )

      kt_native_library(
          name = "bar",
          module_name = "bar",
          srcs = ["Bar.kt"],
          deps = [":foo"],
      )
      """.trimIndent(),
    )
    sourceWorkspace.resolve("Foo.kt").writeText(
      """
      package foo

      fun x(): String = "from foo"
      """.trimIndent(),
    )
    sourceWorkspace.resolve("Bar.kt").writeText(
      """
      package bar

      import foo.x

      fun callFoo(): String = x()
      """.trimIndent(),
    )
    bazel(
      sourceWorkspace,
      "source-output",
      "build",
      *baseFlags.toTypedArray(),
      "//:bar",
    ).getOrThrow()
    val klibPath =
      bazel(
        sourceWorkspace,
        "source-output",
        "cquery",
        *baseFlags.toTypedArray(),
        "--output=files",
        "//:bar",
      ).getOrThrow().stdOut.toString(UTF_8).lineSequence().single { it.endsWith("bar.klib") }

    val workspace = root.resolve("consumer").createDirectories()
    writeModule(workspace, "partial_linkage_consumer")
    Files.copy(sourceWorkspace.resolve(klibPath), workspace.resolve("bar.klib"))
    workspace.resolve("BUILD.bazel").writeText(
      """
      load("@rules_kotlin//kotlin:native.bzl", "kt_klib_import", "kt_native_binary", "kt_native_library")

      kt_native_library(
          name = "foo_replacement",
          module_name = "foo",
          srcs = ["FooMissing.kt"],
      )

      kt_klib_import(
          name = "bar",
          klib = "bar.klib",
          konan_target = "$hostTarget",
          deps = [":foo_replacement"],
      )

      kt_native_binary(
          name = "strict",
          srcs = ["Main.kt"],
          deps = [":bar"],
      )

      kt_native_binary(
          name = "warning_override",
          srcs = ["Main.kt"],
          deps = [":bar"],
          link_opts = ["-Xpartial-linkage-loglevel=warning"],
      )

      kt_klib_import(
          name = "bar_without_foo_dep",
          klib = "bar.klib",
          konan_target = "$hostTarget",
      )

      kt_native_binary(
          name = "missing_dependency",
          srcs = ["Main.kt"],
          deps = [":bar_without_foo_dep"],
      )
      """.trimIndent(),
    )
    workspace.resolve("FooMissing.kt").writeText(
      """
      package foo

      fun unrelated(): String = "replacement"
      """.trimIndent(),
    )
    workspace.resolve("Main.kt").writeText(
      """
      import bar.callFoo

      fun main() {
          println(callFoo())
      }
      """.trimIndent(),
    )

    fun output(result: ProcessResult): String =
      result.stdOut.toString(UTF_8) + result.stdErr.toString(UTF_8)

    fun assertPartialLinkageFailure(
      context: String,
      result: Result<ProcessResult>,
    ): String {
      assertTrue("$context should fail", result.isFailure)
      val log = result.exceptionOrNull()?.message.orEmpty()
      assertTrue(
        "$context reports the missing symbol: $log",
        "No function found for symbol 'foo/x" in log,
      )
      assertTrue("$context appends the partial linkage hint: $log", PARTIAL_LINKAGE_HINT in log)
      return log
    }

    val cachesSetting = "--@rules_kotlin//kotlin/settings:experimental_native_static_caches=true"
    val partialLinkageWarning =
      "--@rules_kotlin//kotlin/settings:experimental_native_partial_linkage=warning"
    for (caches in listOf(emptyList(), listOf(cachesSetting))) {
      val mode = if (caches.isEmpty()) "without static caches" else "with static caches"
      assertPartialLinkageFailure(
        "default partial linkage $mode",
        bazel(
          workspace,
          "consumer-output",
          "build",
          *baseFlags.toTypedArray(),
          *caches.toTypedArray(),
          "//:strict",
        ),
      )

      val warning =
        output(
          bazel(
            workspace,
            "consumer-output",
            "build",
            *baseFlags.toTypedArray(),
            partialLinkageWarning,
            *caches.toTypedArray(),
            "//:strict",
          ).getOrThrow(),
        )
      assertTrue(
        "partial linkage warning $mode reports the issue: $warning",
        "No function found for symbol 'foo/x" in warning,
      )
      assertTrue(
        "partial linkage warning $mode appends the hint: $warning",
        PARTIAL_LINKAGE_HINT in warning,
      )
    }

    val overrideWarning =
      output(
        bazel(
          workspace,
          "consumer-output",
          "build",
          *baseFlags.toTypedArray(),
          "//:warning_override",
        ).getOrThrow(),
      )
    assertTrue(
      "link_opts warning override reports the issue: $overrideWarning",
      "No function found for symbol 'foo/x" in overrideWarning,
    )
    assertTrue(
      "link_opts warning override appends the hint: $overrideWarning",
      PARTIAL_LINKAGE_HINT in overrideWarning,
    )

    val missingDependencyLog =
      assertPartialLinkageFailure(
        "missing dependency",
        bazel(
          workspace,
          "consumer-output",
          "build",
          *baseFlags.toTypedArray(),
          "//:missing_dependency",
        ),
      )
    val missingDependencyHint =
      missingDependencyLog.lineSequence().single {
        it.startsWith("konan_launcher: Unmet klib dependencies:")
      }
    assertTrue(
      "missing dependency hint names bar and foo: $missingDependencyHint",
      "bar depends on foo" in missingDependencyHint,
    )
    assertTrue("stdlib is exempt: $missingDependencyHint", "stdlib" !in missingDependencyHint)
    assertTrue(
      "platform libraries are exempt: $missingDependencyHint",
      "platform." !in missingDependencyHint,
    )
    assertTrue("source klib remains present", Files.exists(workspace.resolve("bar.klib")))
  }

  private companion object {
    const val PARTIAL_LINKAGE_HINT =
      "konan_launcher: A linked klib refers to a declaration that no linked klib provides."
  }
}
