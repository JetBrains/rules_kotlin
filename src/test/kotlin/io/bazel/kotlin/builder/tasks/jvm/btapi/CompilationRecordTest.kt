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
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.nio.file.Files

class CompilationRecordTest {
  @get:Rule
  val tmp = TemporaryFolder()

  private val sources = mapOf("/src/A.kt" to "a1", "/src/B.kt" to "b1")

  private fun record(
    configuration: String = "configuration",
    classpathStructure: String = "structure",
    projectJars: String = "jars",
    sources: Map<String, String> = this.sources,
  ) = CompilationRecord(configuration, classpathStructure, projectJars, sources)

  private val project = ClasspathEntry("bazel-out/bin/project.abi.jar", "p1")
  private val external = ClasspathEntry("external/library.jar", "e1")
  private val otherExternal = ClasspathEntry("external/other.jar", "o1")

  private fun structure(vararg classpath: ClasspathEntry): String =
    classpathStructureDigest(classpath.toList()) { it.path.startsWith("bazel-out/") }

  @Test
  fun `a target without a previous compilation compiles each source`() {
    assertThat(record().changesSince(null)).isNull()
  }

  @Test
  fun `another configuration compiles each source`() {
    assertThat(record().changesSince(record(configuration = "other"))).isNull()
  }

  @Test
  fun `another classpath structure compiles each source`() {
    assertThat(record().changesSince(record(classpathStructure = "other"))).isNull()
  }

  @Test
  fun `equal inputs have no change`() {
    val changes = record().changesSince(record())!!

    assertThat(changes.modifiedSources).isEmpty()
    assertThat(changes.removedSources).isEmpty()
    assertThat(changes.projectJarsChanged).isFalse()
  }

  @Test
  fun `the changes hold the modified, the new and the removed sources`() {
    val previous = record()
    val current =
      record(sources = mapOf("/src/A.kt" to "a2", "/src/C.kt" to "c1"))

    val changes = current.changesSince(previous)!!

    assertThat(changes.modifiedSources).containsExactly("/src/A.kt", "/src/C.kt").inOrder()
    assertThat(changes.removedSources).containsExactly("/src/B.kt")
    assertThat(changes.projectJarsChanged).isFalse()
  }

  @Test
  fun `another content of a project jar is a change`() {
    val changes = record().changesSince(record(projectJars = "other"))!!

    assertThat(changes.projectJarsChanged).isTrue()
    assertThat(changes.modifiedSources).isEmpty()
  }

  @Test
  fun `a written record reads back`() {
    val file = tmp.root.toPath().resolve("record")
    val written = record(sources = mapOf("/src/with space/A.kt" to "a1", "/src/B.kt" to "b1"))

    written.write(file)
    val read = CompilationRecord.read(file)!!

    assertThat(read.configuration).isEqualTo(written.configuration)
    assertThat(read.classpathStructure).isEqualTo(written.classpathStructure)
    assertThat(read.projectJars).isEqualTo(written.projectJars)
    assertThat(read.sources).containsExactlyEntriesIn(written.sources).inOrder()
    assertThat(written.changesSince(read)!!.modifiedSources).isEmpty()
  }

  @Test
  fun `an absent file gives no record`() {
    assertThat(CompilationRecord.read(tmp.root.toPath().resolve("absent"))).isNull()
  }

  @Test
  fun `a file with another format gives no record`() {
    val file = tmp.root.toPath().resolve("record")
    record().write(file)
    val lines = Files.readAllLines(file)

    Files.write(file, listOf("another format") + lines.drop(1))
    assertThat(CompilationRecord.read(file)).isNull()

    // A record without one of its values.
    Files.write(file, lines.filterNot { it.startsWith("classpath-structure ") })
    assertThat(CompilationRecord.read(file)).isNull()
  }

  @Test
  fun `the classpath structure changes when an entry comes, goes or moves`() {
    val structure = structure(project, external, otherExternal)

    assertThat(structure(project, external)).isNotEqualTo(structure)
    assertThat(structure(external, otherExternal)).isNotEqualTo(structure)
    assertThat(structure(project, otherExternal, external)).isNotEqualTo(structure)
    assertThat(structure(external, project, otherExternal)).isNotEqualTo(structure)
    assertThat(structure(project, external, otherExternal)).isEqualTo(structure)
  }

  @Test
  fun `the classpath structure changes with the path of an entry`() {
    assertThat(structure(ClasspathEntry("bazel-out/bin/moved.abi.jar", project.digest), external))
      .isNotEqualTo(structure(project, external))
    assertThat(structure(project, ClasspathEntry("external/moved.jar", external.digest)))
      .isNotEqualTo(structure(project, external))
  }

  @Test
  fun `the classpath structure changes with the content of an external jar`() {
    assertThat(structure(project, ClasspathEntry(external.path, "e2")))
      .isNotEqualTo(structure(project, external))
  }

  @Test
  fun `the classpath structure does not change with the content of a project jar`() {
    assertThat(structure(ClasspathEntry(project.path, "p2"), external))
      .isEqualTo(structure(project, external))
  }

  @Test
  fun `the path and the digest of an entry do not run together`() {
    assertThat(structure(ClasspathEntry("external/ab", "c")))
      .isNotEqualTo(structure(ClasspathEntry("external/a", "bc")))
  }
}
