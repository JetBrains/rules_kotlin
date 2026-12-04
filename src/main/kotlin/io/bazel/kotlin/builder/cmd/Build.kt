/*
 * Copyright 2021 The Bazel Authors. All rights reserved.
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

package io.bazel.kotlin.builder.cmd

import io.bazel.kotlin.builder.tasks.CompileKotlin
import io.bazel.kotlin.builder.tasks.JvmTaskExecutor
import io.bazel.kotlin.builder.tasks.KotlinBuilder
import io.bazel.kotlin.builder.tasks.jvm.InternalCompilerPlugins
import io.bazel.kotlin.builder.tasks.jvm.KotlinJvmTaskExecutor
import io.bazel.kotlin.builder.tasks.jvm.btapi.BtapiTaskExecutor
import io.bazel.kotlin.builder.tasks.jvm.btapi.IncrementalBtapiTaskExecutor
import io.bazel.kotlin.builder.toolchain.CompilationTaskContext
import io.bazel.kotlin.builder.toolchain.KotlinToolchain
import io.bazel.kotlin.model.JvmCompilationTask
import io.bazel.worker.Worker
import kotlin.system.exitProcess

/**
 * A startup argument of the worker. With it, the worker compiles through the Build Tools API with
 * incremental state, see [IncrementalBtapiTaskExecutor]. Bazel passes it with
 * `--worker_extra_flag=KotlinCompile=--experimental_incremental_compilation`.
 */
private const val INCREMENTAL_COMPILATION_FLAG = "--experimental_incremental_compilation"

private class DispatchingTaskExecutor(
  private val legacyExecutor: KotlinJvmTaskExecutor,
  btapiFactory: () -> JvmTaskExecutor,
) : JvmTaskExecutor {
  private val btapiExecutor: JvmTaskExecutor by lazy(btapiFactory)

  override fun execute(
    context: CompilationTaskContext,
    task: JvmCompilationTask,
  ) {
    if (task.info.toolchainInfo.btapi != null) {
      btapiExecutor.execute(context, task)
    } else {
      legacyExecutor.execute(context, task)
    }
  }
}

object Build {
  @JvmStatic
  fun main(args: Array<String>) {
    Worker
      .from(args.toList()) { workerArgs ->
        val toolchain = KotlinToolchain.createToolchain()
        val plugins =
          InternalCompilerPlugins(
            toolchain.jvmAbiGen,
            toolchain.kapt3Plugin,
            toolchain.jdepsGen,
          )
        val jvmTaskExecutor =
          DispatchingTaskExecutor(
            legacyExecutor = KotlinJvmTaskExecutor(toolchain, plugins),
            btapiFactory = {
              val executor = BtapiTaskExecutor(toolchain.btapiClassLoader)
              if (INCREMENTAL_COMPILATION_FLAG in workerArgs) {
                IncrementalBtapiTaskExecutor(executor)
              } else {
                executor
              }
            },
          )
        val builder = KotlinBuilder(jvmTaskExecutor)
        start(CompileKotlin(builder))
      }.run(::exitProcess)
  }
}
