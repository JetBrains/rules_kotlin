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
import io.bazel.kotlin.builder.utils.jars.SourceDependencies
import io.bazel.kotlin.builder.utils.jars.SourceDependenciesFile
import io.bazel.kotlin.model.CompilationTaskInfo
import io.bazel.kotlin.model.JvmCompilationTask
import io.bazel.kotlin.model.Outputs
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path

class TargetStateTest {
  @get:Rule
  val tmp = TemporaryFolder()

  private val root: Path by lazy { tmp.root.toPath() }
  private val state by lazy { TargetState(root.resolve("state")) }
  private val sourceA: Path by lazy { root.resolve("src").resolve("A.kt") }
  private val sourceB: Path by lazy { root.resolve("src").resolve("B.kt") }

  private fun record(configuration: String = "configuration") =
    CompilationRecord(
      configuration,
      "structure",
      "jars",
      mapOf(sourceA.toString() to "a1", sourceB.toString() to "b1"),
    )

  private fun write(
    directory: Path,
    name: String,
    content: String = name,
  ) {
    val file = directory.resolve(name)
    Files.createDirectories(file.parent)
    Files.write(file, content.toByteArray(StandardCharsets.UTF_8))
  }

  /** The content of each file below the directory, by its path relative to the directory. */
  private fun files(directory: Path): Map<String, String> {
    val files = sortedMapOf<String, String>()
    Files.walk(directory).use { paths ->
      paths.filter { Files.isRegularFile(it) }.forEach {
        files[directory.relativize(it).joinToString("/")] =
          String(Files.readAllBytes(it), StandardCharsets.UTF_8)
      }
    }
    return files
  }

  /** A successful compilation that compiles each given class and writes its ABI class. */
  private fun compile(
    vararg classes: String,
    keepState: Boolean = true,
    record: CompilationRecord = record(),
  ) {
    state.begin(keepState)
    classes.forEach {
      write(state.classes, it)
      write(state.abiRound, it)
    }
    state.commit(record, setOf(sourceA, sourceB))
  }

  @Test
  fun `a target without a compilation has no record`() {
    assertThat(state.lastCompilation()).isNull()
  }

  @Test
  fun `a successful compilation leaves its record`() {
    compile("app/A.class", keepState = false, record = record("first"))

    assertThat(state.lastCompilation()!!.configuration).isEqualTo("first")
    assertThat(state.lastCompilation()!!.sources).containsExactlyEntriesIn(record().sources)
  }

  @Test
  fun `a compilation that did not end leaves no usable record`() {
    compile("app/A.class", keepState = false)

    state.begin(keepState = true)

    assertThat(state.lastCompilation()).isNull()
  }

  @Test
  fun `a compilation that failed on a source leaves the record of the last success`() {
    compile("app/A.class", keepState = false, record = record("first"))

    state.begin(keepState = true)
    // The compiler restores a class file with a new time.
    write(state.classes, "app/A.class")
    state.rollBack()

    assertThat(state.lastCompilation()!!.configuration).isEqualTo("first")
    assertThat(Files.getLastModifiedTime(state.classes.resolve("app/A.class")))
      .isEqualTo(TargetState.CLASS_TIME)
  }

  @Test
  fun `a compilation that starts with no state deletes the results of the last compilation`() {
    compile("app/A.class", keepState = false)
    SourceDependenciesFile.append(
      state.sourceDependencies,
      mapOf(sourceA.toString() to SourceDependencies(setOf("a.jar"), emptySet())),
    )

    state.begin(keepState = false)

    assertThat(files(state.classes)).isEmpty()
    assertThat(files(state.abiClasses)).isEmpty()
    assertThat(Files.exists(state.sourceDependencies)).isFalse()
    assertThat(Files.exists(state.record)).isFalse()
  }

  @Test
  fun `a discarded state has no file`() {
    compile("app/A.class", keepState = false)

    state.discard()

    assertThat(Files.exists(state.directory)).isFalse()
    assertThat(state.lastCompilation()).isNull()
  }

  @Test
  fun `each class file has the class time after a compilation`() {
    compile("app/A.class", "app/B.class", keepState = false)
    compile("app/A.class")

    Files.walk(state.classes).use { paths ->
      paths.filter { Files.isRegularFile(it) }.forEach {
        assertThat(Files.getLastModifiedTime(it)).isEqualTo(TargetState.CLASS_TIME)
      }
    }
  }

  @Test
  fun `the ABI class of a class that the compilation compiled replaces the earlier one`() {
    compile("app/A.class", "app/B.class", keepState = false)

    state.begin(keepState = true)
    write(state.classes, "app/A.class", "A, compiled again")
    write(state.abiRound, "app/A.class", "ABI of A, compiled again")
    state.commit(record(), setOf(sourceA, sourceB))

    assertThat(files(state.abiClasses))
      .containsExactly("app/A.class", "ABI of A, compiled again", "app/B.class", "app/B.class")
    assertThat(files(state.abiRound)).isEmpty()
  }

  @Test
  fun `the ABI class goes away when the compilation writes the class without an ABI class`() {
    compile("app/A.class", "app/B.class", keepState = false)

    state.begin(keepState = true)
    write(state.classes, "app/A.class", "A, not a part of the ABI any more")
    state.commit(record(), setOf(sourceA, sourceB))

    assertThat(files(state.abiClasses)).containsExactly("app/B.class", "app/B.class")
  }

  @Test
  fun `the ABI class goes away when the compilation deletes the class`() {
    compile("app/A.class", "app/B.class", keepState = false)

    state.begin(keepState = true)
    Files.delete(state.classes.resolve("app/A.class"))
    state.commit(record(), setOf(sourceA, sourceB))

    assertThat(files(state.abiClasses)).containsExactly("app/B.class", "app/B.class")
  }

  @Test
  fun `an ABI class without a class does not go into the state`() {
    state.begin(keepState = false)
    write(state.classes, "app/A.class")
    write(state.abiRound, "app/A.class")
    write(state.abiRound, "app/Other.class")
    state.commit(record(), setOf(sourceA, sourceB))

    assertThat(files(state.abiClasses)).containsExactly("app/A.class", "app/A.class")
  }

  @Test
  fun `a directory without a file goes away`() {
    compile("app/a/A.class", "app/b/B.class", keepState = false)

    state.begin(keepState = true)
    Files.delete(state.classes.resolve("app/a/A.class"))
    state.commit(record(), setOf(sourceA, sourceB))

    assertThat(Files.exists(state.classes.resolve("app/a"))).isFalse()
    assertThat(Files.exists(state.abiClasses.resolve("app/a"))).isFalse()
    assertThat(Files.exists(state.classes.resolve("app/b/B.class"))).isTrue()
  }

  @Test
  fun `the dependencies of a source that the compilation did not compile stay`() {
    state.begin(keepState = false)
    SourceDependenciesFile.append(
      state.sourceDependenciesRound,
      mapOf(
        sourceA.toString() to SourceDependencies(setOf("a.jar"), setOf("implicit.jar")),
        sourceB.toString() to SourceDependencies(setOf("b.jar"), emptySet()),
        "" to SourceDependencies(setOf("first.jar"), emptySet()),
      ),
    )
    state.commit(record(), setOf(sourceA, sourceB))

    state.begin(keepState = true)
    assertThat(Files.exists(state.sourceDependenciesRound)).isFalse()
    SourceDependenciesFile.append(
      state.sourceDependenciesRound,
      mapOf(
        // The same source, with a path in another form.
        root.resolve("src").resolve("..").resolve("src").resolve("A.kt").toString() to
          SourceDependencies(setOf("other.jar"), emptySet()),
        "" to SourceDependencies(setOf("second.jar"), emptySet()),
      ),
    )
    state.commit(record(), setOf(sourceA, sourceB))

    assertThat(SourceDependenciesFile.read(state.sourceDependencies))
      .containsExactly(
        sourceA.toString(),
        SourceDependencies(setOf("other.jar"), emptySet()),
        sourceB.toString(),
        SourceDependencies(setOf("b.jar"), emptySet()),
        "",
        SourceDependencies(setOf("first.jar", "second.jar"), emptySet()),
      )
  }

  @Test
  fun `the dependencies of a removed source go away`() {
    state.begin(keepState = false)
    SourceDependenciesFile.append(
      state.sourceDependenciesRound,
      mapOf(
        sourceA.toString() to SourceDependencies(setOf("a.jar"), emptySet()),
        sourceB.toString() to SourceDependencies(setOf("b.jar"), emptySet()),
      ),
    )
    state.commit(record(), setOf(sourceA, sourceB))

    state.begin(keepState = true)
    state.commit(record(), setOf(sourceA))

    assertThat(SourceDependenciesFile.read(state.sourceDependencies))
      .containsExactly(sourceA.toString(), SourceDependencies(setOf("a.jar"), emptySet()))
  }

  @Test
  fun `the output jar and the name of the target give the directory of the state`() {
    fun stateOf(
      label: String,
      jar: String,
    ) = TargetState.of(
      root,
      JvmCompilationTask(info = CompilationTaskInfo(label = label), outputs = Outputs(jar = jar)),
    )

    val label = "//some/package:app"
    val jar = "bazel-out/k8-fastbuild/bin/some/package/app.jar"
    val state = stateOf(label, jar)

    assertThat(state.directory.parent).isEqualTo(root.resolve("targets"))
    assertThat(state.directory.fileName.toString()).startsWith("app-")
    assertThat(stateOf(label, jar).directory).isEqualTo(state.directory)
    // The same target in another configuration.
    assertThat(stateOf(label, "bazel-out/k8-opt/bin/some/package/app.jar").directory)
      .isNotEqualTo(state.directory)
    assertThat(stateOf("//some:a b/c+d", "bazel-out/bin/x.jar").directory.fileName.toString())
      .startsWith("c_d-")
  }
}
