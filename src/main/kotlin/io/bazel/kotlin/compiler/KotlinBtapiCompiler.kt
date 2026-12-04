/*
 * Copyright 2026 The Bazel Authors. All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *    http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package io.bazel.kotlin.compiler

import java.io.PrintStream

/** What to compile and where the output goes. */
interface CompilationUnit {
  val sources: List<String>
  val classpath: List<String>
  val friendPaths: List<String>
  val destination: String
}

/** The compiler configuration the rules manage for the compilation. */
interface CompilerConfiguration {
  val moduleName: String
  val jvmTarget: String
  val apiVersion: String
  val languageVersion: String

  /** The user's pass-through compiler flags. */
  val passthroughArguments: List<String>
  val verbose: Boolean
}

/** One configured compiler plugin; each option is a `key=value` string. */
interface CompilerPluginSpec {
  val id: String
  val classpath: List<String>
  val options: List<String>
}

/**
 * The incremental state of a compilation, and the changes of its inputs since the compilation
 * that wrote the state.
 */
interface IncrementalCompilationSpec {
  /** The directory that holds the incremental caches of the compiler. */
  val workingDirectory: String

  /**
   * True when [modifiedSources] and [removedSources] hold each change of the sources. If false,
   * the compiler compiles each source.
   */
  val sourceChangesKnown: Boolean
  val modifiedSources: List<String>
  val removedSources: List<String>

  /** The snapshot files of the classpath entries that have a snapshot, in classpath order. */
  val classpathSnapshots: List<String>

  /** True when each of [classpathSnapshots] has the content that the state was written with. */
  val classpathSnapshotsUnchanged: Boolean
}

/**
 * The typed Build Tools API compilation contract between the worker and the compiler classloader.
 * Provides structured API to invoke compiler as an in-process utility.
 */
interface KotlinBtapiCompiler {
  fun exec(
    errStream: PrintStream,
    compilationUnit: CompilationUnit,
    configuration: CompilerConfiguration,
    plugins: List<CompilerPluginSpec>,
  ): Int

  /**
   * Compiles with incremental state. The compiler compiles the sources that the changes affect,
   * and it keeps the class files of the other sources in the destination. It restores the
   * destination and the state when the sources have an error.
   */
  fun execIncremental(
    errStream: PrintStream,
    compilationUnit: CompilationUnit,
    configuration: CompilerConfiguration,
    plugins: List<CompilerPluginSpec>,
    incrementalCompilation: IncrementalCompilationSpec,
  ): Int

  /**
   * Writes the snapshot of a classpath entry to a file. The snapshot holds the members of each
   * class, so that a changed member recompiles only the sources that use this member.
   */
  fun snapshotClasspathEntry(
    classpathEntry: String,
    snapshot: String,
  )
}
