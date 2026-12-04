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

import io.bazel.kotlin.model.JvmCompilationTask
import java.nio.file.Path
import java.nio.file.Paths

/**
 * The directory of the build outputs, which is `bazel-out` in a Bazel build.
 *
 * A classpath entry below this directory is a project jar: an action of the build wrote it. Each
 * other classpath entry is an external jar.
 */
class OutputTree(
  root: Path,
) {
  private val root: Path = root.toAbsolutePath().normalize()

  /**
   * The directory of the incremental state of all targets. It is below the output tree, so that
   * `bazel clean` deletes it together with the outputs.
   */
  val stateRoot: Path = this.root.resolve("_kotlin_ic")

  fun contains(path: String): Boolean = absolutePathOf(path).startsWith(root)

  companion object {
    /**
     * The output tree of the build that runs [task]. The path of the output jar is relative to the
     * execution root, and its first name is the output tree. The result is null for another path.
     */
    fun of(task: JvmCompilationTask): OutputTree? {
      val jar = Paths.get(task.outputs.jar)
      return if (jar.isAbsolute || jar.nameCount < 2) null else OutputTree(jar.getName(0))
    }
  }
}

/** The absolute normalized form of [path]. The state compares paths in this form. */
internal fun absolutePathOf(path: String): Path = Paths.get(path).toAbsolutePath().normalize()
