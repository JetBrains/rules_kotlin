/*
 * Copyright 2026 The Bazel Authors. All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *   http://www.apache.org/licenses/LICENSE-2.0
 *
 *  Unless required by applicable law or agreed to in writing, software
 *  distributed under the License is distributed on an "AS IS" BASIS,
 *  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 *  See the License for the specific language governing permissions and
 *  limitations under the License.
 *
 */
package io.bazel.kotlin.builder.tasks.jvm.btapi

import com.google.common.truth.Truth.assertThat
import com.google.devtools.build.lib.view.proto.Deps
import io.bazel.kotlin.builder.KotlinJvmTestBuilder
import io.bazel.kotlin.builder.toolchain.CompilationStatusException
import io.bazel.kotlin.builder.toolchain.CompilationTaskContext
import io.bazel.kotlin.builder.utils.jars.SourceDependenciesFile
import io.bazel.kotlin.model.Common
import io.bazel.kotlin.model.CompilationTaskInfo
import io.bazel.kotlin.model.Directories
import io.bazel.kotlin.model.Inputs
import io.bazel.kotlin.model.Jvm
import io.bazel.kotlin.model.JvmCompilationTask
import io.bazel.kotlin.model.KotlinToolchainInfo
import io.bazel.kotlin.model.Outputs
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.PrintStream
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.security.MessageDigest
import java.util.zip.ZipFile

private const val NO_STATE = "|  each source: the target has no state"
private const val OTHER_CONFIGURATION = "|  each source: the configuration changed"
private const val OTHER_CLASSPATH_STRUCTURE = "|  each source: the classpath structure changed"
private const val STATE_LOSS_WARNING = "warning: incremental compilation is off for this worker."

/** The first characters of the fingerprint of the compiler, as the snapshot store uses them. */
private const val RUNTIME = "0123456789abcdef"

/**
 * Compiles targets through [IncrementalBtapiTaskExecutor], each one more than one time, as a
 * persistent worker does for the builds of one output tree.
 */
class IncrementalBtapiTaskExecutorTest {
  companion object {
    // One compiler for all tests: the load of the compiler takes more time than a compilation.
    private val plain by lazy {
      BtapiTaskExecutor(KotlinJvmTestBuilder.btapiClassLoaderForTest())
    }
    private val runtime by lazy {
      KotlinJvmTestBuilder.btapiRuntimeForTest().copy(classpathFingerprint = RUNTIME)
    }
    private val stdlib: String by lazy { KotlinJvmTestBuilder.KOTLIN_STDLIB.singleCompileJar() }
  }

  /** The execution root of the build. */
  private val root: Path =
    Files.createTempDirectory(Paths.get(System.getenv("TEST_TMPDIR")), "incremental")
  private val outputTree = OutputTree(root.resolve("bazel-out"))
  private val executor = IncrementalBtapiTaskExecutor(plain) { outputTree }
  private var requestCount = 0

  private fun digestOf(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

  private fun digestOf(file: Path): String = digestOf(Files.readAllBytes(file))

  /** The digest of each entry of the jar by the name of the entry, in the order of the jar. */
  private fun entriesOf(jar: Path): Map<String, String> =
    ZipFile(jar.toFile()).use { zip ->
      zip.entries().asSequence().associate { entry ->
        entry.name to digestOf(zip.getInputStream(entry).use { it.readBytes() })
      }
    }

  /** The names of the snapshot files of the output tree. */
  private fun snapshotFiles(): List<String> {
    val directory = outputTree.stateRoot.resolve("classpath-snapshots").resolve("v1-$RUNTIME")
    if (!Files.isDirectory(directory)) {
      return emptyList()
    }
    return Files.newDirectoryStream(directory).use { files ->
      files.map { it.fileName.toString() }
    }
  }

  /** One request to the worker. */
  private inner class Request(
    task: JvmCompilationTask,
    /** The lines that the request printed. */
    val output: List<String>,
    /** The failure of the compilation, or null. */
    val failure: CompilationStatusException?,
  ) {
    val state: TargetState = TargetState.of(outputTree.stateRoot, task)

    /** The file names of the Kotlin sources that the compiler compiled. */
    val compiled: Set<String> =
      SourceDependenciesFile
        .read(state.sourceDependenciesRound)
        .keys
        .filter { it.isNotEmpty() }
        .mapTo(sortedSetOf()) { Paths.get(it).fileName.toString() }
  }

  /** A target of the build. Each compilation of the target is one request to the worker. */
  private inner class Target(
    private val name: String,
    /** False puts the outputs outside the output tree, where the jar of a library is. */
    project: Boolean = true,
  ) {
    private val outputs: Path =
      Files.createDirectories(
        root
          .resolve(if (project) Paths.get("bazel-out", "bin") else Paths.get("external"))
          .resolve(name),
      )
    private val sourceRoot: Path = Files.createDirectories(root.resolve("src").resolve(name))

    /** The text of each source by its file name. */
    val sources = linkedMapOf<String, String>()
    val classpath = mutableListOf(stdlib)
    val passthroughFlags = mutableListOf<String>()

    /** The digest of each input that is not a source or a classpath entry, by its path. */
    val otherInputs = linkedMapOf<String, String>()

    /** True removes the classes that are not public from the ABI jar. */
    var publicAbi = false
    var incrementalCompilationIncompatible = false

    /** False makes requests without digests, as Bazel does without a persistent worker. */
    var sendsDigests = true

    val jar: Path = outputs.resolve("$name.jar")
    val abiJar: Path = outputs.resolve("$name.abi.jar")
    val jdeps: Path = outputs.resolve("$name.jdeps")

    /** The task of a new request, which has new directories, as each request of a worker has. */
    private fun task(outputDirectory: Path): JvmCompilationTask {
      Files.newDirectoryStream(sourceRoot).use { present ->
        present.filter { it.fileName.toString() !in sources }.forEach { Files.delete(it) }
      }
      val sourcePaths =
        sources.map { (file, text) ->
          Files.write(sourceRoot.resolve(file), text.toByteArray(StandardCharsets.UTF_8)).toString()
        }
      requestCount += 1
      val request = root.resolve("requests").resolve(requestCount.toString())

      fun directory(directoryName: String): String =
        Files.createDirectories(request.resolve(directoryName)).toString()
      return JvmCompilationTask(
        info =
          CompilationTaskInfo(
            label = "//test:$name",
            moduleName = name,
            passthroughFlagsList = passthroughFlags.toList(),
            toolchainInfo =
              KotlinToolchainInfo(
                common = Common(languageVersion = "2.5", apiVersion = "2.5"),
                jvm = Jvm(jvmTarget = "11"),
                btapi = runtime,
              ),
            debugList = listOf("trace"),
            treatInternalAsPrivateInAbiJar = publicAbi,
            removePrivateClassesInAbiJar = publicAbi,
            incrementalCompilationIncompatible = incrementalCompilationIncompatible,
          ),
        directories =
          Directories(
            classes = directory("classes"),
            generatedClasses = directory("generated_classes"),
            generatedSources = directory("generated_sources"),
            temp = directory("temp"),
            generatedStubClasses = directory("stubs"),
            abiClasses = directory("abi_classes"),
            generatedJavaSources = directory("generated_java_sources"),
            javaClasses = directory("java_classes"),
            coverageMetadataClasses = directory("coverage-metadata"),
          ),
        outputs =
          Outputs(
            jar = outputDirectory.resolve(jar.fileName).toString(),
            jdeps = outputDirectory.resolve(jdeps.fileName).toString(),
            abijar = outputDirectory.resolve(abiJar.fileName).toString(),
          ),
        inputs =
          Inputs(
            classpathList = classpath.toList(),
            directDependenciesList = classpath.toList(),
            kotlinSourcesList = sourcePaths.filter { it.endsWith(".kt") },
            javaSourcesList = sourcePaths.filter { it.endsWith(".java") },
          ),
        compileKotlin = true,
      )
    }

    private fun run(
      task: JvmCompilationTask,
      compile: (CompilationTaskContext) -> Unit,
    ): Request {
      val inputs = task.inputs.run { classpathList + kotlinSourcesList + javaSourcesList }
      val digests =
        if (sendsDigests) {
          inputs.associateWith { digestOf(Paths.get(it)) } + otherInputs
        } else {
          emptyMap()
        }
      val out = ByteArrayOutputStream()
      val context =
        CompilationTaskContext(
          task.info,
          PrintStream(out, true),
          root.toString() + File.separator,
          digests,
        )
      val failure =
        try {
          compile(context)
          null
        } catch (e: CompilationStatusException) {
          e
        }
      return Request(task, out.toString().lines(), failure)
    }

    /** Compiles the target through the executor with incremental state. */
    fun compile(): Request {
      // Bazel deletes the outputs of an action before it runs the action.
      listOf(jar, abiJar, jdeps).forEach { Files.deleteIfExists(it) }
      val task = task(outputs)
      return run(task) { context -> executor.execute(context, task) }
    }

    /**
     * Asserts that the outputs of the last compilation are the outputs of a compilation of the
     * target without incremental state.
     */
    fun assertOutputsOfCompilationWithoutState() {
      val expected = Files.createDirectories(outputs.resolve("without-state"))
      val task = task(expected)
      val request = run(task) { context -> plain.execute(context, task) }
      check(request.failure == null) { request.output.joinToString("\n") }

      for (file in listOf(jar, abiJar)) {
        val expectedFile = expected.resolve(file.fileName)
        assertThat(entriesOf(file)).containsExactlyEntriesIn(entriesOf(expectedFile)).inOrder()
        assertThat(digestOf(file)).isEqualTo(digestOf(expectedFile))
      }
      assertThat(dependencies()).isEqualTo(dependenciesIn(expected.resolve(jdeps.fileName)))
      assertThat(digestOf(jdeps)).isEqualTo(digestOf(expected.resolve(jdeps.fileName)))
    }

    private fun dependenciesIn(jdeps: Path): Deps.Dependencies =
      Deps.Dependencies.parseFrom(Files.readAllBytes(jdeps))

    private fun dependencies(): Deps.Dependencies = dependenciesIn(jdeps)

    /** The kind of the jar in the jdeps of the last compilation. */
    fun dependencyKindOf(jar: Path): Deps.Dependency.Kind =
      dependencies().dependencyList.single { it.path == jar.toString() }.kind
  }

  private fun library(
    name: String,
    project: Boolean = true,
  ): Target {
    val library = Target(name, project)
    library.sources["Library.kt"] =
      """
      package $name

      class Library {
        fun first(): Int = 1

        fun second(): Int = 2
      }
      """
    library.compile()
    return library
  }

  /** A target with a source for each member of the library, and a source that uses no library. */
  private fun applicationOf(library: Target): Target {
    val app = Target("app")
    app.classpath += library.abiJar.toString()
    app.sources["UsesFirst.kt"] = "package app\n\nfun usesFirst() = lib.Library().first()\n"
    app.sources["UsesSecond.kt"] = "package app\n\nfun usesSecond() = lib.Library().second()\n"
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 0\n"
    return app
  }

  @Test
  fun `a compilation without a change compiles no source`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nclass A {\n  fun value(): Int = 1\n}\n"
    app.sources["Functions.kt"] = "package app\n\nfun value(): Int = A().value()\n"

    val first = app.compile()
    assertThat(first.compiled).containsExactly("A.kt", "Functions.kt")
    assertThat(first.output).contains(NO_STATE)
    app.assertOutputsOfCompilationWithoutState()

    val second = app.compile()
    assertThat(second.failure).isNull()
    assertThat(second.compiled).isEmpty()
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a changed source compiles with the sources that use its changed declaration`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nclass A {\n  fun value(): Int = 1\n}\n"
    app.sources["UsesA.kt"] = "package app\n\nfun usesA() = A().value()\n"
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 0\n"
    app.compile()

    // A change of a body.
    app.sources["A.kt"] = "package app\n\nclass A {\n  fun value(): Int = 2\n}\n"
    assertThat(app.compile().compiled).containsExactly("A.kt")
    app.assertOutputsOfCompilationWithoutState()

    // A change of a signature.
    app.sources["A.kt"] = "package app\n\nclass A {\n  fun value(): Long = 2\n}\n"
    assertThat(app.compile().compiled).containsExactly("A.kt", "UsesA.kt")
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a new source compiles alone`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(): Int = 1\n"
    app.compile()

    app.sources["B.kt"] = "package app\n\nfun b(): Int = a()\n"

    assertThat(app.compile().compiled).containsExactly("B.kt")
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a removed source takes its classes out of the outputs`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nclass A\n\nfun a(): Int = 1\n"
    app.sources["Removed.kt"] = "package app\n\nclass Removed\n\nfun removed(): Int = 2\n"
    app.compile()
    assertThat(entriesOf(app.jar).keys).containsAtLeast("app/Removed.class", "app/RemovedKt.class")
    assertThat(entriesOf(app.abiJar).keys)
      .containsAtLeast("app/Removed.class", "app/RemovedKt.class")

    app.sources.remove("Removed.kt")
    val request = app.compile()

    assertThat(request.failure).isNull()
    assertThat(request.compiled).isEmpty()
    assertThat(entriesOf(app.jar).keys).containsNoneOf("app/Removed.class", "app/RemovedKt.class")
    assertThat(entriesOf(app.abiJar).keys)
      .containsNoneOf("app/Removed.class", "app/RemovedKt.class")
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a changed Java source compiles the Kotlin sources that use its class`() {
    val app = Target("app")
    app.sources["J.java"] =
      "package app;\n\npublic class J {\n  public static int value() {\n    return 1;\n  }\n}\n"
    app.sources["UsesJ.kt"] = "package app\n\nfun usesJ() = J.value()\n"
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 0\n"
    assertThat(app.compile().compiled).containsExactly("UsesJ.kt", "Other.kt")

    app.sources["J.java"] =
      "package app;\n\npublic class J {\n  public static long value() {\n    return 1;\n  }\n}\n"

    assertThat(app.compile().compiled).containsExactly("UsesJ.kt")
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a changed member of a project jar compiles the sources that use the member`() {
    val library = library("lib")
    val app = applicationOf(library)
    assertThat(app.compile().compiled)
      .containsExactly("UsesFirst.kt", "UsesSecond.kt", "Other.kt")
    // The project jar has a snapshot. The standard library is an external jar and has none.
    val firstSnapshot = digestOf(library.abiJar)
    assertThat(snapshotFiles()).containsExactly(firstSnapshot)

    library.sources["Library.kt"] =
      library.sources.getValue("Library.kt").replace("first(): Int", "first(): Long")
    library.compile()
    val request = app.compile()

    assertThat(request.compiled).containsExactly("UsesFirst.kt")
    assertThat(snapshotFiles()).containsExactly(firstSnapshot, digestOf(library.abiJar))
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a new member of a project jar compiles no source`() {
    val library = library("lib")
    val app = applicationOf(library)
    app.compile()

    library.sources["Library.kt"] =
      library.sources
        .getValue("Library.kt")
        .replace("fun first", "fun third(): Int = 3\n\nfun first")
    library.compile()
    val request = app.compile()

    assertThat(request.failure).isNull()
    assertThat(request.compiled).isEmpty()
    assertThat(snapshotFiles()).hasSize(2)
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a project jar with the same ABI compiles no source`() {
    val library = library("lib")
    val app = applicationOf(library)
    app.compile()

    library.sources["Library.kt"] =
      library.sources.getValue("Library.kt").replace("Int = 1", "Int = 10")
    library.compile()
    val request = app.compile()

    assertThat(request.compiled).isEmpty()
    assertThat(snapshotFiles()).hasSize(1)
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a changed member of a project class compiles its users through an external subclass`() {
    val base = Target("base")
    base.sources["Base.kt"] = "package base\n\nopen class Base {\n  fun member(): Int = 1\n}\n"
    base.compile()
    val ext = Target("ext", project = false)
    ext.classpath += base.abiJar.toString()
    ext.sources["Derived.kt"] = "package ext\n\nclass Derived : base.Base()\n"
    ext.compile()
    val app = Target("app")
    app.classpath += listOf(base.abiJar.toString(), ext.jar.toString())
    app.sources["UsesMember.kt"] = "package app\n\nfun usesMember() = ext.Derived().member()\n"
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 0\n"
    app.compile()

    base.sources["Base.kt"] = "package base\n\nopen class Base {\n  fun member(): Long = 1\n}\n"
    base.compile()
    val request = app.compile()

    assertThat(request.compiled).containsExactly("UsesMember.kt")
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `the targets that use a project jar use one snapshot of it`() {
    val library = library("lib")
    val app = applicationOf(library)
    val other = Target("other")
    other.classpath += library.abiJar.toString()
    other.sources["Other.kt"] = "package other\n\nfun other() = lib.Library().second()\n"

    app.compile()
    other.compile()

    assertThat(snapshotFiles()).containsExactly(digestOf(library.abiJar))
  }

  @Test
  fun `a changed external jar compiles each source`() {
    val library = library("lib", project = false)
    val app = Target("app")
    app.classpath += library.jar.toString()
    app.sources["UsesLibrary.kt"] = "package app\n\nfun usesLibrary() = lib.Library().first()\n"
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 0\n"
    app.compile()
    assertThat(app.compile().compiled).isEmpty()

    library.sources["Library.kt"] =
      library.sources.getValue("Library.kt").replace("Int = 1", "Int = 10")
    library.compile()
    val request = app.compile()

    assertThat(request.compiled).containsExactly("UsesLibrary.kt", "Other.kt")
    assertThat(request.output).contains(OTHER_CLASSPATH_STRUCTURE)
    // An external jar has no snapshot.
    assertThat(snapshotFiles()).isEmpty()
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a classpath with another order or another count of entries compiles each source`() {
    val first = library("first")
    val second = library("second")
    val app = Target("app")
    app.sources["UsesFirst.kt"] = "package app\n\nfun usesFirst() = first.Library().first()\n"
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 0\n"
    app.classpath += listOf(first.abiJar.toString(), second.abiJar.toString())
    app.compile()

    fun assertCompilesEachSource() {
      val request = app.compile()
      assertThat(request.compiled).containsExactly("UsesFirst.kt", "Other.kt")
      assertThat(request.output).contains(OTHER_CLASSPATH_STRUCTURE)
      app.assertOutputsOfCompilationWithoutState()
    }

    // Another order.
    app.classpath.remove(first.abiJar.toString())
    app.classpath += first.abiJar.toString()
    assertCompilesEachSource()

    // One entry less.
    app.classpath.remove(second.abiJar.toString())
    assertCompilesEachSource()

    // One entry more.
    app.classpath += second.abiJar.toString()
    assertCompilesEachSource()

    assertThat(app.compile().compiled).isEmpty()
  }

  @Test
  fun `a compilation after an error in a source continues from the last success`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(): Int = 1\n"
    app.sources["B.kt"] = "package app\n\nfun b(): Int = 2\n"
    app.compile()

    app.sources["A.kt"] = "package app\n\nfun a(): Int = missing()\n"
    val failed = app.compile()

    assertThat(failed.failure!!.status).isEqualTo(1)
    assertThat(failed.output.filter { "Unresolved reference" in it }).hasSize(1)
    assertThat(Files.exists(app.jar)).isFalse()
    assertThat(failed.state.lastCompilation()).isNotNull()

    app.sources["A.kt"] = "package app\n\nfun a(): Int = 3\n"
    val fixed = app.compile()

    assertThat(fixed.failure).isNull()
    assertThat(fixed.compiled).containsExactly("A.kt")
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a compilation after an error uses the change of a project jar`() {
    val library = library("lib")
    val app = applicationOf(library)
    app.compile()

    library.sources["Library.kt"] =
      library.sources.getValue("Library.kt").replace("first(): Int", "first(): Long")
    library.compile()
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = missing()\n"
    assertThat(app.compile().failure!!.status).isEqualTo(1)

    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 1\n"
    val fixed = app.compile()

    assertThat(fixed.compiled).containsExactly("UsesFirst.kt", "Other.kt")
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `an error in the first compilation of a target leaves no state`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(): Int = missing()\n"
    app.sources["B.kt"] = "package app\n\nfun b(): Int = 2\n"

    val failed = app.compile()
    assertThat(failed.failure!!.status).isEqualTo(1)
    assertThat(failed.state.lastCompilation()).isNull()

    app.sources["A.kt"] = "package app\n\nfun a(): Int = 1\n"
    val fixed = app.compile()

    assertThat(fixed.compiled).containsExactly("A.kt", "B.kt")
    assertThat(fixed.output).contains(NO_STATE)
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `the output of the compiler shows one time`() {
    val app = Target("app")
    app.sources["A.kt"] =
      "package app\n\n@Deprecated(\"old\")\nfun old(): Int = 1\n\nfun a(): Int = old()\n"

    val request = app.compile()

    assertThat(request.failure).isNull()
    assertThat(request.output.filter { "'fun old(): Int' is deprecated" in it }).hasSize(1)
  }

  @Test
  fun `a class that goes out of the ABI goes out of the ABI jar`() {
    val app = Target("app")
    app.publicAbi = true
    app.sources["A.kt"] = "package app\n\nclass A {\n  fun value(): Int = 1\n}\n"
    app.sources["B.kt"] = "package app\n\nclass B\n"
    app.compile()
    assertThat(entriesOf(app.abiJar).keys).containsAtLeast("app/A.class", "app/B.class")

    app.sources["A.kt"] = "package app\n\ninternal class A {\n  fun value(): Int = 1\n}\n"
    val request = app.compile()

    assertThat(request.compiled).containsExactly("A.kt")
    assertThat(entriesOf(app.abiJar).keys).contains("app/B.class")
    assertThat(entriesOf(app.abiJar).keys).doesNotContain("app/A.class")
    assertThat(entriesOf(app.jar).keys).contains("app/A.class")
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `the jdeps hold the jars that the sources of all compilations use`() {
    val library = library("lib")
    val app = Target("app")
    app.classpath += library.abiJar.toString()
    app.sources["UsesLibrary.kt"] = "package app\n\nfun usesLibrary() = lib.Library().first()\n"
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 0\n"
    app.compile()
    assertThat(app.dependencyKindOf(library.abiJar)).isEqualTo(Deps.Dependency.Kind.EXPLICIT)

    // The source that uses the library does not compile again.
    app.sources["Other.kt"] = "package app\n\nfun other(): Int = 1\n"
    assertThat(app.compile().compiled).containsExactly("Other.kt")
    assertThat(app.dependencyKindOf(library.abiJar)).isEqualTo(Deps.Dependency.Kind.EXPLICIT)
    app.assertOutputsOfCompilationWithoutState()

    // No source uses the library any more.
    app.sources["UsesLibrary.kt"] = "package app\n\nfun usesLibrary(): Int = 2\n"
    assertThat(app.compile().compiled).containsExactly("UsesLibrary.kt")
    assertThat(app.dependencyKindOf(library.abiJar)).isEqualTo(Deps.Dependency.Kind.UNUSED)
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a compilation that did not end leaves a state that the next compilation does not use`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(): Int = 1\n"
    app.sources["B.kt"] = "package app\n\nfun b(): Int = 2\n"
    val first = app.compile()

    // The worker process ended in the compilation.
    Files.write(first.state.inProgress, ByteArray(0))
    val second = app.compile()

    assertThat(second.compiled).containsExactly("A.kt", "B.kt")
    assertThat(second.output).contains(NO_STATE)
    app.assertOutputsOfCompilationWithoutState()
    assertThat(app.compile().compiled).isEmpty()
  }

  @Test
  fun `a snapshot file that goes away fails one compilation only`() {
    val first = library("first")
    val second = library("second")
    val app = Target("app")
    app.classpath += listOf(first.abiJar.toString(), second.abiJar.toString())
    app.sources["UsesFirst.kt"] = "package app\n\nfun usesFirst() = first.Library().first()\n"
    app.sources["UsesSecond.kt"] = "package app\n\nfun usesSecond() = second.Library().second()\n"
    app.compile()

    // A user deletes the snapshot files while the worker runs.
    val snapshots = outputTree.stateRoot.resolve("classpath-snapshots").resolve("v1-$RUNTIME")
    snapshotFiles().forEach { Files.delete(snapshots.resolve(it)) }
    first.sources["Library.kt"] =
      first.sources.getValue("Library.kt").replace("first(): Int", "first(): Long")
    first.compile()
    // The worker knows the snapshot of the second library as present, and the compiler reads it.
    val failure = runCatching { app.compile() }.exceptionOrNull()
    assertThat(failure).isInstanceOf(IOException::class.java)

    val next = app.compile()

    assertThat(next.failure).isNull()
    assertThat(next.output).contains(NO_STATE)
    assertThat(snapshotFiles()).containsExactly(digestOf(first.abiJar), digestOf(second.abiJar))
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `another compiler option compiles each source`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(text: String): Int = text.length\n"
    app.sources["B.kt"] = "package app\n\nfun b(): Int = 2\n"
    app.compile()

    app.passthroughFlags += "-Xno-param-assertions"
    val request = app.compile()

    assertThat(request.compiled).containsExactly("A.kt", "B.kt")
    assertThat(request.output).contains(OTHER_CONFIGURATION)
    app.assertOutputsOfCompilationWithoutState()
    assertThat(app.compile().compiled).isEmpty()
  }

  @Test
  fun `another content of an input without change tracking compiles each source`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(): Int = 1\n"
    app.otherInputs["external/plugin/plugin.jar"] = "0a"
    app.compile()
    assertThat(app.compile().compiled).isEmpty()

    app.otherInputs["external/plugin/plugin.jar"] = "0b"
    val request = app.compile()

    assertThat(request.compiled).containsExactly("A.kt")
    assertThat(request.output).contains(OTHER_CONFIGURATION)
  }

  @Test
  fun `a target with the incompatible tag compiles without state`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(): Int = 1\n"
    app.incrementalCompilationIncompatible = true

    val request = app.compile()

    assertThat(request.failure).isNull()
    assertThat(request.output)
      .contains("|  the target has the tag kt_incremental_compilation_incompatible")
    assertThat(Files.exists(request.state.directory)).isFalse()
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a request without digests compiles without state`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(): Int = 1\n"
    app.sendsDigests = false

    val request = app.compile()

    assertThat(request.failure).isNull()
    assertThat(request.output).contains("|  the request has no input digests")
    assertThat(Files.exists(outputTree.stateRoot)).isFalse()
    app.assertOutputsOfCompilationWithoutState()
  }

  @Test
  fun `a state directory that loses its content stops the use of the state`() {
    val app = Target("app")
    app.sources["A.kt"] = "package app\n\nfun a(): Int = 1\n"
    app.compile()

    // Bazel empties the directory of a sandboxed worker before each request.
    assertThat(outputTree.stateRoot.toFile().deleteRecursively()).isTrue()
    val request = app.compile()

    assertThat(request.failure).isNull()
    assertThat(request.output.filter { it.startsWith(STATE_LOSS_WARNING) }).hasSize(1)
    app.assertOutputsOfCompilationWithoutState()

    val next = app.compile()
    assertThat(next.failure).isNull()
    assertThat(next.output.filter { it.startsWith(STATE_LOSS_WARNING) }).isEmpty()
    assertThat(Files.exists(outputTree.stateRoot)).isFalse()
  }
}
