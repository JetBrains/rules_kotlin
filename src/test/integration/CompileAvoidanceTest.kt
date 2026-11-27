package io.bazel.kotlin.integration

import com.google.protobuf.Struct
import com.google.protobuf.util.JsonFormat
import io.bazel.kotlin.test.BazelIntegrationTestBase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.Path
import java.nio.file.Paths
import kotlin.io.path.createDirectories
import kotlin.io.path.exists
import kotlin.io.path.readBytes
import kotlin.io.path.useLines
import kotlin.io.path.writeText

/**
 * Builds a Kotlin Multiplatform library and its JVM and Kotlin/Native dependents with
 * `experimental_use_abi_jars` on the Kotlin toolchain and `experimental_native_header_klibs`
 * enabled, edits the library and builds them again. An edit to a private body leaves the ABI jar
 * and the header klib of the library unchanged, so the compilations of the dependents stay cached;
 * a public signature edit changes both, and the dependents recompile.
 *
 * A Kotlin/Native binary links the dependent with `experimental_native_static_caches` enabled.
 * Where the konan target of the host has static caches, an edit to a private body that uses the
 * same declarations compiles the cache of the library again and keeps the one of the dependent,
 * which is built on the header klib and on the ABI tree of the cache of the library; the binary
 * prints what the edit changed.
 */
class CompileAvoidanceTest : BazelIntegrationTestBase() {
  /** The actions a build ran, as (mnemonic, label), and the files of its targets by name. */
  private class Build(
    private val actions: Set<Pair<String, String>>,
    private val files: Map<String, Path>,
  ) {
    fun ran(action: Pair<String, String>): Boolean = action in actions

    fun file(name: String): Path =
      requireNotNull(files[name]) { "No file $name among the outputs: ${files.keys}" }

    override fun toString(): String =
      actions.sortedBy { it.second }.joinToString { "${it.first} ${it.second}" }
  }

  private fun Struct.struct(name: String): Struct? = fieldsMap[name]?.structValue

  private fun Struct.string(name: String): String? = fieldsMap[name]?.stringValue

  /**
   * Reads the build event log of a build. With --build_event_publish_all_actions, it lists every
   * action that ran, and none whose result came from the action cache.
   */
  private fun read(log: Path): Build {
    val actions = mutableSetOf<Pair<String, String>>()
    val files = mutableMapOf<String, Path>()
    var complete = false
    log.useLines { lines ->
      lines.forEach { line ->
        val event = Struct.newBuilder().also { JsonFormat.parser().merge(line, it) }.build()
        complete = complete || event.fieldsMap["lastMessage"]?.boolValue == true
        event.struct("action")?.let { action ->
          val label =
            event.struct("id")?.struct("actionCompleted")?.string("label")
              ?: action.string("label")
          val mnemonic = action.string("type")
          if (label != null && mnemonic != null) {
            actions.add(mnemonic to label.removePrefix("@@").removePrefix("@"))
          }
        }
        val namedSet = event.struct("namedSetOfFiles")
        namedSet?.fieldsMap?.get("files")?.listValue?.valuesList?.forEach { file ->
          file.structValue.string("uri")?.let { uri ->
            val path = Paths.get(URI.create(uri))
            files[path.fileName.toString()] = path
          }
        }
      }
    }
    assertTrue("Missing final BEP event in $log", complete)
    return Build(actions, files)
  }

  @Test
  fun privateEditsDoNotRecompileDependents() {
    val release = unpackRelease(env("RULES_KOTLIN_RELEASE"))
    val workspace = root.resolve("workspace").createDirectories()
    val output = root.resolve("output")
    val logs = Paths.get(env("TEST_UNDECLARED_OUTPUTS_DIR"), "nested_bazel").createDirectories()

    // A persistent repository cache keeps the compilers and the Kotlin/Native distribution.
    val repositoryCache = System.getenv("RULES_KOTLIN_REPOSITORY_CACHE")

    // Link dependencies are staged for the konan target of the host only.
    val hostTarget =
      if (System.getProperty("os.name").lowercase().contains("mac")) "macos_arm64" else "linux_x64"

    workspace.resolve("MODULE.bazel").writeText(
      """
      module(name = "compile_avoidance")
      bazel_dep(name = "rules_kotlin", version = "2.2.0")
      register_toolchains("//:kotlin_toolchain")
      kotlin_native = use_extension("@rules_kotlin//src/main/starlark/core/repositories:native.bzl", "kotlin_native")
      kotlin_native.targets(targets = ["$hostTarget"])
      """.trimIndent(),
    )
    workspace.resolve("BUILD.bazel").writeText(
      """
      load("@rules_kotlin//kotlin:core.bzl", "define_kt_toolchain")
      load("@rules_kotlin//kotlin:jvm.bzl", "kt_jvm_library")
      load("@rules_kotlin//kotlin:kmp.bzl", "kt_multiplatform_library")
      load("@rules_kotlin//kotlin:native.bzl", "kt_native_binary", "kt_native_library")

      define_kt_toolchain(
          name = "kotlin_toolchain",
          experimental_use_abi_jars = True,
      )

      # Greeter.kt is a fragment of the JVM and of the konan targets of the exec hosts: lib_jvm
      # compiles it with kmp_fragments, and lib_native for the konan target of the host.
      kt_multiplatform_library(
          name = "lib",
          platforms = [
              "jvm",
              "linux_x64",
              "macos_arm64",
          ],
          srcs = ["Greeter.kt"],
      )

      kt_jvm_library(
          name = "app_jvm",
          srcs = ["App.kt"],
          deps = [":lib"],
      )

      kt_native_library(
          name = "app_native",
          srcs = ["App.kt"],
          deps = [":lib"],
      )

      # Links app_native and lib_native, from their static caches where the host target has them.
      kt_native_binary(
          name = "hello",
          srcs = ["Hello.kt"],
          deps = [":app_native"],
      )
      """.trimIndent(),
    )
    workspace.resolve("App.kt").writeText(
      """
      package app

      import lib.farewell
      import lib.greet

      fun conversation(name: String): String = greet(name) + " " + farewell(name)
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
    val greeter = workspace.resolve("Greeter.kt")
    var source = GREETER
    greeter.writeText(source)

    fun build(
      phase: String,
      vararg flags: String,
    ): Build {
      val log = logs.resolve("$phase.json")
      bazel
        .run(
          workspace,
          "--batch",
          "--ignore_all_rc_files",
          "--host_jvm_args=-Djava.net.preferIPv6Addresses=system",
          "--output_user_root=${root.resolve("bazel")}",
          "--output_base=$output",
          "build",
          "--jobs=2",
          "--noshow_progress",
          "--color=no",
          "--override_module=rules_kotlin=$release",
          // The KonanLauncher runs on Java 17 or later, as in examples/native.
          "--java_runtime_version=remotejdk_21",
          "--tool_java_runtime_version=remotejdk_21",
          *listOfNotNull(repositoryCache?.let { "--repository_cache=$it" }).toTypedArray(),
          "--@rules_kotlin//kotlin/settings:experimental_native_header_klibs=true",
          "--@rules_kotlin//kotlin/settings:experimental_native_static_caches=true",
          "--build_event_json_file=$log",
          "--build_event_publish_all_actions",
          *flags,
          *TARGETS,
        ).getOrThrow()
      return read(log).also { println("$phase ran: $it") }
    }

    val baseline = build("baseline")
    for (action in LIBRARY_COMPILES + DEPENDENT_COMPILES) {
      assertTrue("The baseline should run $action: $baseline", baseline.ran(action))
    }
    val klib = baseline.file("lib_native.klib")
    val header = klib.resolveSibling("lib_native.header.klib")
    val jar = baseline.file("lib_jvm.jar")
    val abiJar = jar.resolveSibling("lib_jvm.abi.jar")
    assertTrue(
      "lib_jvm should write an ABI jar",
      jar.resolveSibling("lib_jvm-kt.abi.jar").exists(),
    )
    val baselineKlib = klib.readBytes()
    val baselineHeader = header.readBytes()
    val baselineAbiJar = abiJar.readBytes()

    // The distribution of a macOS host has static caches for its own target. The one of a Linux
    // host may have none: the link then compiles every klib, and there is no cache to keep.
    val hello = baseline.file("hello.kexe")
    val cached = baseline.ran(LIBRARY_CACHE)
    if (hostTarget == "macos_arm64") {
      assertTrue("The baseline should run $LIBRARY_CACHE: $baseline", cached)
    }
    assertEquals(
      "The baseline should run $DEPENDENT_CACHE with $LIBRARY_CACHE: $baseline",
      cached,
      baseline.ran(DEPENDENT_CACHE),
    )
    assertEquals("Hello, NATIVE! Goodbye, native.", run(hello))

    // Another body of a private function, of the same length: the library recompiles and its
    // cache with it, while its dependents and the cache of the Kotlin/Native one stay, and the
    // link reads both caches.
    source = source.replace("name.uppercase()", "name.lowercase()")
    greeter.writeText(source)
    val sameLengthEdit = build("same_length_private_body")
    for (action in LIBRARY_COMPILES + LINK) {
      assertTrue(
        "An edit to a private body should rerun $action: $sameLengthEdit",
        sameLengthEdit.ran(action),
      )
    }
    for (action in DEPENDENT_COMPILES + DEPENDENT_CACHE) {
      assertFalse(
        "An edit to a private body should not rerun $action: $sameLengthEdit",
        sameLengthEdit.ran(action),
      )
    }
    assertEquals(
      "An edit to a private body should rerun $LIBRARY_CACHE where it ran: $sameLengthEdit",
      cached,
      sameLengthEdit.ran(LIBRARY_CACHE),
    )
    assertEquals("Hello, native! Goodbye, native.", run(hello))

    // A longer body of a private function: the library recompiles, its dependents do not. Its
    // Kotlin/Native compilation runs outside the sandbox this time, which must not change the
    // header klib either. The body now calls a function of another file of the standard library,
    // which the cache of the library lists for the caches built on it (bin/bitcode_deps): the
    // cache of the dependent may be compiled again, so only what the binary prints is checked.
    source = source.replace("name.lowercase()", "name.trim().uppercase()")
    greeter.writeText(source)
    val privateEdit = build("private_body", "--strategy=KotlinNativeKlibCompile=local")
    for (action in LIBRARY_COMPILES) {
      assertTrue(
        "An edit to a private body should rerun $action: $privateEdit",
        privateEdit.ran(action),
      )
    }
    for (action in DEPENDENT_COMPILES) {
      assertFalse(
        "An edit to a private body should not rerun $action: $privateEdit",
        privateEdit.ran(action),
      )
    }
    assertFalse(
      "An edit to a private body should change lib_native.klib",
      baselineKlib.contentEquals(klib.readBytes()),
    )
    assertTrue(
      "An edit to a private body should not change lib_native.header.klib",
      baselineHeader.contentEquals(header.readBytes()),
    )
    assertTrue(
      "An edit to a private body should not change lib_jvm.abi.jar",
      baselineAbiJar.contentEquals(abiJar.readBytes()),
    )
    assertEquals("Hello, NATIVE! Goodbye, native.", run(hello))

    // A public signature: the header klib and the ABI jar change, and the dependents recompile,
    // and so do the caches.
    source =
      source.replace(
        "fun farewell(name: String): String = \"Goodbye, \" + name + \".\"",
        "fun farewell(name: String, mark: String = \".\"): String = \"Goodbye, \" + name + mark",
      )
    greeter.writeText(source)
    val publicEdit = build("public_signature")
    for (action in LIBRARY_COMPILES + DEPENDENT_COMPILES + LINK) {
      assertTrue(
        "A public signature edit should rerun $action: $publicEdit",
        publicEdit.ran(action),
      )
    }
    for (action in listOf(LIBRARY_CACHE, DEPENDENT_CACHE)) {
      assertEquals(
        "A public signature edit should rerun $action where it ran: $publicEdit",
        cached,
        publicEdit.ran(action),
      )
    }
    assertEquals("Hello, NATIVE! Goodbye, native.", run(hello))
    assertFalse(
      "A public signature edit should change lib_native.header.klib",
      baselineHeader.contentEquals(header.readBytes()),
    )
    assertFalse(
      "A public signature edit should change lib_jvm.abi.jar",
      baselineAbiJar.contentEquals(abiJar.readBytes()),
    )
  }

  /** Runs the Kotlin/Native program [binary], and returns the line it prints. */
  private fun run(binary: Path): String {
    val process = ProcessBuilder(binary.toString()).redirectErrorStream(true).start()
    val output = process.inputStream.readBytes().toString(UTF_8)
    assertEquals("The exit code of $binary, which printed: $output", 0, process.waitFor())
    return output.trim()
  }

  companion object {
    private val GREETER =
      """
      package lib

      fun greet(name: String): String = "Hello, " + decorate(name) + "!"

      private fun decorate(name: String): String = name.uppercase()

      fun farewell(name: String): String = "Goodbye, " + name + "."
      """.trimIndent() + "\n"

    private val TARGETS =
      arrayOf("//:lib_jvm", "//:lib_native", "//:app_jvm", "//:app_native", "//:hello")

    private val LIBRARY_COMPILES =
      listOf(
        "KotlinCompile" to "//:lib_jvm",
        "KotlinNativeKlibCompile" to "//:lib_native",
      )

    private val DEPENDENT_COMPILES =
      listOf(
        "KotlinCompile" to "//:app_jvm",
        "KotlinNativeKlibCompile" to "//:app_native",
      )

    // The static caches of the two Kotlin/Native libraries, and the link that reads them.
    private val LIBRARY_CACHE = "KotlinNativeStaticCache" to "//:lib_native"
    private val DEPENDENT_CACHE = "KotlinNativeStaticCache" to "//:app_native"
    private val LINK = "KotlinNativeLink" to "//:hello"
  }
}
