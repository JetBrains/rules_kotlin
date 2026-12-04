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

import io.bazel.kotlin.builder.utils.jars.SourceDependencies
import io.bazel.kotlin.builder.utils.jars.SourceDependenciesFile
import io.bazel.kotlin.model.JvmCompilationTask
import java.io.IOException
import java.nio.file.DirectoryNotEmptyException
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.SimpleFileVisitor
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.BasicFileAttributes
import java.nio.file.attribute.FileTime
import java.time.Instant

/**
 * The incremental state of one target: a directory with the results of the last successful
 * compilation of the target.
 *
 * A compilation changes the state in more than one step. The file [inProgress] exists from the
 * first step to the last step. If a compilation finds this file, an earlier compilation did not
 * end, and the state is not usable.
 */
class TargetState(
  val directory: Path,
) {
  /** The inputs of the last successful compilation. */
  val record: Path = directory.resolve("record")
  val inProgress: Path = directory.resolve("in-progress")

  /** The incremental caches of the compiler. */
  val caches: Path = directory.resolve("caches")

  /** The class files of all sources. The compiler replaces the files of the sources it compiles. */
  val classes: Path = directory.resolve("classes")

  /** The ABI class files of all sources. */
  val abiClasses: Path = directory.resolve("abi-classes")

  /** The ABI class files that the ABI plugin wrote in the current compilation. */
  val abiRound: Path = directory.resolve("abi-round")

  /** The jars that each source uses, see [SourceDependenciesFile]. */
  val sourceDependencies: Path = directory.resolve("source-deps")

  /**
   * The records that the jdeps plugin wrote in the last compilation. They name the sources that
   * the compiler compiled.
   */
  val sourceDependenciesRound: Path = directory.resolve("source-deps-round")

  /** The record of the last successful compilation, or null when the state is not usable. */
  fun lastCompilation(): CompilationRecord? =
    if (Files.exists(inProgress)) null else CompilationRecord.read(record)

  /**
   * Starts a compilation.
   *
   * @param keepState false deletes the state, so that the compilation starts with no state.
   */
  fun begin(keepState: Boolean) {
    Files.createDirectories(directory)
    Files.write(inProgress, ByteArray(0))
    if (!keepState) {
      Files.newDirectoryStream(directory).use { parts ->
        parts.filter { it != inProgress }.forEach(::deleteRecursively)
      }
    }
    deleteRecursively(abiRound)
    Files.deleteIfExists(sourceDependenciesRound)
    listOf(caches, classes, abiClasses, abiRound).forEach { Files.createDirectories(it) }
  }

  /**
   * Ends a successful compilation: brings the results of the compilation into the state and
   * writes the record.
   *
   * @param sources the sources of the compilation, as absolute normalized paths.
   */
  fun commit(
    record: CompilationRecord,
    sources: Set<Path>,
  ) {
    val classTimes = fileTimes(classes)
    mergeAbiClasses(classTimes)
    mergeSourceDependencies(sources)
    setClassTime(classTimes)
    deleteEmptyDirectories(classes)
    deleteEmptyDirectories(abiClasses)
    record.write(this.record)
    Files.delete(inProgress)
  }

  /**
   * Ends a compilation that failed because of an error in the sources. The compiler restored the
   * class files and did not change its caches. The state is thus the result of the last
   * successful compilation again.
   */
  fun rollBack() {
    setClassTime(fileTimes(classes))
    Files.delete(inProgress)
  }

  /** Deletes the state. The next compilation of the target starts with no state. */
  fun discard() {
    deleteRecursively(directory)
  }

  /**
   * Brings the ABI class files of the current compilation into [abiClasses].
   *
   * The ABI plugin writes the ABI class file of each class that the compilation compiled, if the
   * class has one. An earlier ABI class file is thus obsolete in two cases. In the first case the
   * compilation deleted the class file. In the second case the compilation wrote the class file
   * again and wrote no ABI class file for it.
   */
  private fun mergeAbiClasses(classTimes: Map<Path, FileTime>) {
    val round = fileTimes(abiRound).keys
    for (abiClass in fileTimes(abiClasses).keys) {
      val classTime = classTimes[abiClass]
      if (classTime == null || (classTime != CLASS_TIME && abiClass !in round)) {
        Files.delete(abiClasses.resolve(abiClass))
      }
    }
    for (abiClass in round.filter(classTimes::containsKey)) {
      val target = abiClasses.resolve(abiClass)
      Files.createDirectories(target.parent)
      Files.move(abiRound.resolve(abiClass), target, StandardCopyOption.REPLACE_EXISTING)
    }
  }

  /**
   * Brings the records of the current compilation into [sourceDependencies]. The record of a
   * source that the compilation did not compile stays. The record of a source that is not in
   * [sources] goes away.
   */
  private fun mergeSourceDependencies(sources: Set<Path>) {
    val merged = linkedMapOf<String, SourceDependencies>()
    SourceDependenciesFile.read(sourceDependencies).forEach { (source, dependencies) ->
      if (source.isEmpty() || Paths.get(source) in sources) {
        merged[source] = dependencies
      }
    }
    SourceDependenciesFile.read(sourceDependenciesRound).forEach { (reported, dependencies) ->
      // The compiler can report a path in another form than the one it got.
      val source = if (reported.isEmpty()) reported else absolutePathOf(reported).toString()
      val kept = merged[source]
      merged[source] =
        if (source.isEmpty() && kept != null) {
          // No source owns these jars, so the worker cannot tell when one goes away.
          SourceDependencies(
            kept.explicitJars + dependencies.explicitJars,
            kept.implicitJars + dependencies.implicitJars,
          )
        } else {
          dependencies
        }
    }
    Files.deleteIfExists(sourceDependencies)
    SourceDependenciesFile.append(sourceDependencies, merged)
  }

  /**
   * Gives each class file the time [CLASS_TIME]. The compiler writes a class file with the
   * current time. A class file with another time than [CLASS_TIME] is thus a file that the
   * compilation after this call wrote.
   */
  private fun setClassTime(classTimes: Map<Path, FileTime>) {
    classTimes.forEach { (classFile, time) ->
      if (time != CLASS_TIME) {
        Files.setLastModifiedTime(classes.resolve(classFile), CLASS_TIME)
      }
    }
  }

  /** The modification time of each file below [root], by the path relative to [root]. */
  private fun fileTimes(root: Path): Map<Path, FileTime> {
    val times = hashMapOf<Path, FileTime>()
    if (!Files.isDirectory(root)) {
      return times
    }
    Files.walkFileTree(
      root,
      object : SimpleFileVisitor<Path>() {
        override fun visitFile(
          file: Path,
          attributes: BasicFileAttributes,
        ): FileVisitResult {
          times[root.relativize(file)] = attributes.lastModifiedTime()
          return FileVisitResult.CONTINUE
        }
      },
    )
    return times
  }

  /**
   * Deletes each directory below [root] that holds no file. The output jar gets an entry for each
   * directory, and a compilation without state has no such directory.
   */
  private fun deleteEmptyDirectories(root: Path) {
    if (!Files.isDirectory(root)) {
      return
    }
    Files.walkFileTree(
      root,
      object : SimpleFileVisitor<Path>() {
        override fun postVisitDirectory(
          directory: Path,
          exception: IOException?,
        ): FileVisitResult {
          if (directory != root) {
            try {
              Files.delete(directory)
            } catch (_: DirectoryNotEmptyException) {
              // The directory holds a file.
            }
          }
          return super.postVisitDirectory(directory, exception)
        }
      },
    )
  }

  private fun deleteRecursively(path: Path) {
    if (Files.exists(path)) {
      Files.walk(path).use { paths ->
        paths.sorted(Comparator.reverseOrder()).forEach(Files::delete)
      }
    }
  }

  companion object {
    /** The modification time of each class file of the state between two compilations. */
    val CLASS_TIME: FileTime = FileTime.from(Instant.parse("2010-01-01T00:00:00Z"))

    private val UNSAFE_NAME_CHARACTER = Regex("[^A-Za-z0-9._-]")
    private const val NAME_LENGTH = 40
    private const val HASH_LENGTH = 16

    /**
     * The state of the target of [task] below [stateRoot]. The hash of the path of the output jar
     * identifies the target and its configuration. The name of the target makes the directory easy
     * to find.
     */
    fun of(
      stateRoot: Path,
      task: JvmCompilationTask,
    ): TargetState {
      val name =
        task.info.label
          .substringAfterLast(':')
          .substringAfterLast('/')
          .replace(UNSAFE_NAME_CHARACTER, "_")
          .take(NAME_LENGTH)
      val hash = sha256(listOf(task.outputs.jar)).take(HASH_LENGTH)
      return TargetState(stateRoot.resolve("targets").resolve("$name-$hash"))
    }
  }
}
