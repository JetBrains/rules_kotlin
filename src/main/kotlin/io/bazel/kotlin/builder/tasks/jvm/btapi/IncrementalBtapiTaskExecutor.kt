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

import io.bazel.kotlin.builder.tasks.BtapiRuntime
import io.bazel.kotlin.builder.tasks.JvmTaskExecutor
import io.bazel.kotlin.builder.tasks.jvm.JDepsGenerator.writeJdeps
import io.bazel.kotlin.builder.tasks.jvm.createAbiJar
import io.bazel.kotlin.builder.tasks.jvm.createOutputJar
import io.bazel.kotlin.builder.tasks.toRuntime
import io.bazel.kotlin.builder.toolchain.CompilationStatusException
import io.bazel.kotlin.builder.toolchain.CompilationTaskContext
import io.bazel.kotlin.builder.utils.jars.SourceDependenciesFile
import io.bazel.kotlin.compiler.CompilationUnit
import io.bazel.kotlin.compiler.IncrementalCompilationSpec
import io.bazel.kotlin.model.Directories
import io.bazel.kotlin.model.JvmCompilationTask
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** The exit code of the compiler for an error in the sources. */
private const val SOURCE_ERROR_EXIT_CODE = 1

private val HEXADECIMAL = Regex("[0-9a-f]+")

/**
 * Executes JVM compilation tasks through the Build Tools API with incremental state. A task that
 * cannot compile with state goes to [plain].
 *
 * A compilation with state compiles only the sources that a change affects. The results of the
 * other sources stay in the state of the target ([TargetState]). The first compilation of a
 * target writes the state. The worker finds the changes without a comparison of files:
 *
 * - A source changed when its digest is not the digest of the last successful compilation.
 * - A project jar ([OutputTree]) has a snapshot ([ClasspathSnapshotStore]). The compiler compares
 *   it with the snapshot of the last successful compilation, down to the members of each class.
 * - An external jar has no snapshot. Its digest is a part of the classpath structure digest
 *   ([classpathStructureDigest]).
 *
 * A compilation compiles each source when the classpath structure digest or the configuration
 * digest is not the one of the last successful compilation ([CompilationRecord]).
 *
 * The digests come from the work request, so only a persistent worker compiles with state.
 */
class IncrementalBtapiTaskExecutor(
  private val plain: BtapiTaskExecutor,
  private val outputTreeOf: (JvmCompilationTask) -> OutputTree? = { OutputTree.of(it) },
) : JvmTaskExecutor {
  private val stateRoots = ConcurrentHashMap<Path, StateRoot>()

  private class StateCompilationUnit(
    override val sources: List<String>,
    override val classpath: List<String>,
    override val friendPaths: List<String>,
    override val destination: String,
  ) : CompilationUnit

  private class StateSpec(
    override val workingDirectory: String,
    override val sourceChangesKnown: Boolean,
    override val modifiedSources: List<String>,
    override val removedSources: List<String>,
    override val classpathSnapshots: List<String>,
    override val classpathSnapshotsUnchanged: Boolean,
  ) : IncrementalCompilationSpec

  override fun execute(
    context: CompilationTaskContext,
    task: JvmCompilationTask,
  ) {
    val obstacle = compileWithState(context, task)
    if (obstacle != null) {
      context.whenTracing {
        printLines("compilation without incremental state", listOf(obstacle))
      }
      plain.execute(context, task)
    }
  }

  /**
   * Compiles the task with incremental state and writes its outputs. Returns null after that. If
   * the task cannot compile with state, the function returns the reason and writes no output.
   */
  private fun compileWithState(
    context: CompilationTaskContext,
    task: JvmCompilationTask,
  ): String? {
    obstacleOf(task)?.let { return it }
    if (context.inputDigests.isEmpty()) {
      return "the request has no input digests"
    }
    val outputTree =
      outputTreeOf(task) ?: return "the path of the output jar does not show the output tree"
    val stateRoot = stateRoots.computeIfAbsent(outputTree.stateRoot) { StateRoot(it) }
    if (!stateRoot.keepsContent(context)) {
      return "the directory ${stateRoot.directory} does not keep its content"
    }
    val runtime =
      requireNotNull(task.info.toolchainInfo.btapi) {
        "the Build Tools API compilation requires the toolchain-supplied runtime " +
          "(the --btapi_* and --internal_* worker flags)"
      }.toRuntime()
    if (runtime.classpathFingerprint.isEmpty()) {
      return "the compiler runtime has no fingerprint"
    }
    val classpath =
      with(plain) { task.computeClasspath() }.map { entry ->
        val digest = digestOf(context, entry) ?: return "the request has no digest for $entry"
        ClasspathEntry(entry, digest)
      }
    val sources = linkedMapOf<String, String>()
    for (source in task.inputs.javaSourcesList + task.inputs.kotlinSourcesList) {
      sources[absolutePathOf(source).toString()] =
        digestOf(context, source) ?: return "the request has no digest for $source"
    }
    val projectJars = classpath.filter { outputTree.contains(it.path) }
    val record =
      CompilationRecord(
        configuration = configurationDigest(context, task),
        classpathStructure = classpathStructureDigest(classpath, projectJars.toSet()::contains),
        projectJars = sha256(projectJars.map { it.digest }),
        sources = sources,
      )
    val state = TargetState.of(stateRoot.directory, task)
    return stateRoot.withLock(state) {
      compileWithState(context, task, runtime, stateRoot, state, record, classpath, projectJars)
    }
  }

  private fun compileWithState(
    context: CompilationTaskContext,
    task: JvmCompilationTask,
    runtime: BtapiRuntime,
    stateRoot: StateRoot,
    state: TargetState,
    record: CompilationRecord,
    classpath: List<ClasspathEntry>,
    projectJars: List<ClasspathEntry>,
  ): String? {
    val compiler =
      plain.getCompilerInvoker(runtime.apiImplClasspath, runtime.classpathFingerprint)
    val plugins =
      with(plain) {
        task.compilePluginDescriptors(
          context,
          runtime,
          state.sourceDependenciesRound,
          state.abiRound.toString(),
        )
      }
    // The outputs of such a plugin are not a part of the state. The stubs directory is in temp.
    val requestDirectories =
      task.directories
        .run { listOf(temp, generatedClasses, generatedSources) }
        .filter { it.isNotEmpty() }
    if (plugins.any { it.options.any { option -> requestDirectories.any { it in option } } }) {
      return "an option of a compiler plugin names a directory of the request"
    }

    val previous = state.lastCompilation()
    val changes = record.changesSince(previous)
    context.whenTracing {
      printLines(
        "compilation with incremental state in ${state.directory}",
        listOf(scopeOf(record, previous, changes)),
      )
    }

    state.begin(keepState = changes != null)
    val snapshots =
      try {
        context.execute("classpath snapshots") {
          stateRoot.snapshots.snapshots(runtime.classpathFingerprint, compiler, projectJars)
        }
      } catch (e: Exception) {
        state.discard()
        return "the snapshot of a classpath entry failed: $e"
      }
    try {
      context.execute("kotlinc") {
        context.executeCompilerTask(
          { out ->
            compiler.execIncremental(
              errStream = out,
              compilationUnit =
                StateCompilationUnit(
                  sources = record.sources.keys.toList(),
                  classpath = classpath.map { it.path },
                  friendPaths = task.info.friendPathsList,
                  destination = state.classes.toString(),
                ),
              configuration =
                with(plain) { task.compilerConfiguration(context, task.info.passthroughFlagsList) },
              plugins = plugins,
              incrementalCompilation =
                StateSpec(
                  workingDirectory = state.caches.toString(),
                  sourceChangesKnown = changes != null,
                  modifiedSources = changes?.modifiedSources.orEmpty(),
                  removedSources = changes?.removedSources.orEmpty(),
                  classpathSnapshots = snapshots.map { it.toString() },
                  classpathSnapshotsUnchanged = changes != null && !changes.projectJarsChanged,
                ),
            )
          },
          printOnFail = false,
        )
      }
      context.execute("update incremental state") {
        state.commit(record, record.sources.keys.mapTo(hashSetOf()) { Paths.get(it) })
      }
    } catch (e: Throwable) {
      try {
        if (e is CompilationStatusException && e.status == SOURCE_ERROR_EXIT_CODE) {
          state.rollBack()
        } else {
          // The cause can be a snapshot file that went away.
          stateRoot.snapshots.forget(snapshots)
          state.discard()
        }
      } catch (suppressed: IOException) {
        e.addSuppressed(suppressed)
      }
      if (e is CompilationStatusException) {
        context.printCompilerOutput(e.lines)
      }
      throw e
    }

    val stateTask =
      task.copy(
        directories =
          task.directories.copy(
            classes = state.classes.toString(),
            abiClasses = state.abiClasses.toString(),
          ),
      )
    if (task.outputs.jdeps.isNotEmpty()) {
      context.execute("write jdeps") {
        writeJdeps(context, task, SourceDependenciesFile.read(state.sourceDependencies).values)
      }
    }
    context.execute("create jar") { stateTask.createOutputJar() }
    if (task.outputs.abijar.isNotEmpty()) {
      context.execute("create abi jar") { stateTask.createAbiJar() }
    }
    return null
  }

  /** The text of the trace that tells which sources the compilation compiles. */
  private fun scopeOf(
    record: CompilationRecord,
    previous: CompilationRecord?,
    changes: CompilationRecord.Changes?,
  ): String =
    when {
      changes != null -> {
        "${changes.modifiedSources.size} modified sources, " +
          "${changes.removedSources.size} removed sources, " +
          "a project jar changed: ${changes.projectJarsChanged}"
      }

      previous == null -> {
        "each source: the target has no state"
      }

      previous.configuration != record.configuration -> {
        "each source: the configuration changed"
      }

      else -> {
        "each source: the classpath structure changed"
      }
    }

  /** The reason why the task cannot compile with state, or null. */
  private fun obstacleOf(task: JvmCompilationTask): String? {
    val processorOutputs =
      task.outputs.run {
        listOf(
          generatedJavaSrcJar,
          generatedJavaStubJar,
          generatedClassJar,
          generatedKspSrcJar,
          generatedKspClassesJar,
        )
      }
    return when {
      task.info.incrementalCompilationIncompatible -> {
        "the target has the tag kt_incremental_compilation_incompatible"
      }

      !task.compileKotlin || task.inputs.kotlinSourcesList.isEmpty() -> {
        "the task compiles no Kotlin source"
      }

      task.outputs.jar.isEmpty() -> {
        "the task has no output jar"
      }

      // The worker extracts a source jar for each request, so its sources have no digest.
      task.inputs.sourceJarsList.isNotEmpty() -> {
        "the task has a source jar"
      }

      processorOutputs.any { it.isNotEmpty() } -> {
        "the task has an output of an annotation processor"
      }

      task.instrumentCoverage -> {
        "the task instruments its classes for coverage"
      }

      else -> {
        null
      }
    }
  }

  /** The digest of the input, or null when the request has no usable digest for it. */
  private fun digestOf(
    context: CompilationTaskContext,
    path: String,
  ): String? = context.inputDigests[path]?.takeIf(HEXADECIMAL::matches)

  /**
   * The digest of each input of the task that has no change tracking. When it changes, the
   * compilation compiles each source.
   *
   * The digest holds three parts:
   * - The task without its sources, its classpath and the directories of the request.
   * - The Java runtime of the worker.
   * - Each input file that is not a source or a classpath entry. Examples of such files are the
   *   jars of the compiler and of a compiler plugin.
   */
  private fun configurationDigest(
    context: CompilationTaskContext,
    task: JvmCompilationTask,
  ): String {
    val tracked = hashSetOf<String>()
    task.inputs.run {
      tracked.addAll(kotlinSourcesList)
      tracked.addAll(javaSourcesList)
      tracked.addAll(classpathList)
      tracked.addAll(directDependenciesList)
      // The files with the dependencies of other targets only select the classpath entries.
      tracked.addAll(depsArtifactsList)
    }
    val untrackedTask =
      task.copy(
        directories = Directories(),
        inputs =
          task.inputs.copy(
            kotlinSourcesList = emptyList(),
            javaSourcesList = emptyList(),
            classpathList = emptyList(),
            directDependenciesList = emptyList(),
            depsArtifactsList = emptyList(),
          ),
      )
    return sha256(
      listOf(untrackedTask.toString(), Runtime.version().toString()) +
        context.inputDigests
          .filterKeys { it !in tracked }
          .toSortedMap()
          .flatMap { (path, digest) -> listOf(path, digest) },
    )
  }
}

/** The incremental state of all targets of one output tree, as one worker process uses it. */
private class StateRoot(
  val directory: Path,
) {
  val snapshots = ClasspathSnapshotStore(directory.resolve("classpath-snapshots"))

  private val targetLocks = ConcurrentHashMap<Path, ReentrantLock>()

  /** A file of this worker process. Its absence shows that the directory lost its content. */
  private val marker: Path =
    directory.resolve("workers").resolve("${ProcessHandle.current().pid()}-${UUID.randomUUID()}")
  private var markerWritten = false
  private var contentLost = false

  /**
   * Runs [action] while no other request uses the state of the target. Bazel does not run the
   * action of a target two times at the same time. But the worker continues with a request that
   * Bazel does not wait for any more. The next request for the target can come before the end of
   * that request.
   */
  fun <T> withLock(
    state: TargetState,
    action: () -> T,
  ): T = targetLocks.computeIfAbsent(state.directory) { ReentrantLock() }.withLock(action)

  /**
   * False when the directory lost its content between two requests. Bazel empties the directory
   * of a sandboxed worker before each request, so such a worker cannot keep the state. The worker
   * then stops the use of the state, and the first request that finds the loss gets a warning.
   */
  @Synchronized
  fun keepsContent(context: CompilationTaskContext): Boolean {
    if (!markerWritten) {
      Files.createDirectories(marker.parent)
      Files.write(marker, ByteArray(0))
      marker.toFile().deleteOnExit()
      markerWritten = true
      startMaintenance()
    } else if (!contentLost && !Files.exists(marker)) {
      contentLost = true
      context.printCompilerOutput(
        listOf(
          "warning: incremental compilation is off for this worker. The directory $directory " +
            "lost its content between two requests, as it does for a sandboxed worker.",
        ),
      )
    }
    return !contentLost
  }

  /** Deletes the files that are not in use, one time for each day that the worker runs. */
  private fun startMaintenance() {
    Executors
      .newSingleThreadScheduledExecutor { task ->
        Thread(task, "kotlin-incremental-state").apply { isDaemon = true }
      }.scheduleWithFixedDelay(
        {
          runCatching { snapshots.deleteUnused() }
          runCatching { deleteMarkersOfEndedWorkers() }
        },
        0,
        1,
        TimeUnit.DAYS,
      )
  }

  /** A worker process that Bazel kills cannot delete its marker. */
  private fun deleteMarkersOfEndedWorkers() {
    Files.newDirectoryStream(marker.parent).use { markers ->
      for (other in markers) {
        val name = other.fileName.toString()
        val processId = name.substringBefore('-').toLongOrNull()
        if (other != marker && (processId == null || !ProcessHandle.of(processId).isPresent)) {
          Files.deleteIfExists(other)
        }
      }
    }
  }
}
