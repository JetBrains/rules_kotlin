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
import io.bazel.kotlin.model.JvmCompilationTask
import io.bazel.kotlin.model.Outputs
import org.junit.Test
import java.nio.file.Paths

class OutputTreeTest {
  private fun taskWithJar(jar: String) = JvmCompilationTask(outputs = Outputs(jar = jar))

  @Test
  fun `the first name of the path of the output jar is the output tree`() {
    val tree = OutputTree.of(taskWithJar("bazel-out/k8-fastbuild/bin/app/app-kt.jar"))!!

    assertThat(tree.contains("bazel-out/k8-fastbuild/bin/lib/lib.abi.jar")).isTrue()
    assertThat(tree.contains("bazel-out/k8-opt-exec/bin/external/maven/header_library.jar"))
      .isTrue()
    assertThat(tree.contains("external/maven/library.jar")).isFalse()
    assertThat(tree.contains("third_party/library.jar")).isFalse()
    assertThat(tree.contains("bazel-out/../external/maven/library.jar")).isFalse()
    assertThat(tree.contains(Paths.get("bazel-out/bin/lib.jar").toAbsolutePath().toString()))
      .isTrue()
  }

  @Test
  fun `the state root is a directory of the output tree`() {
    val tree = OutputTree.of(taskWithJar("bazel-out/k8-fastbuild/bin/app/app-kt.jar"))!!

    assertThat(tree.stateRoot).isEqualTo(Paths.get("bazel-out/_kotlin_ic").toAbsolutePath())
    assertThat(tree.contains(tree.stateRoot.toString())).isTrue()
  }

  @Test
  fun `a path that is not relative to the execution root shows no output tree`() {
    val absoluteJar = Paths.get("bazel-out/bin/app.jar").toAbsolutePath().toString()

    assertThat(OutputTree.of(taskWithJar(absoluteJar))).isNull()
    assertThat(OutputTree.of(taskWithJar("app.jar"))).isNull()
  }
}
