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

import io.bazel.kotlin.compiler.KotlinBtapiCompiler
import java.io.IOException
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.FileTime
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * The snapshot files of classpath entries. A file belongs to one content digest of an entry. All
 * targets and all worker processes of an output tree thus use one file for one jar content.
 *
 * The compiler keeps each loaded snapshot in a cache with the path of the file as the key. One
 * path for one digest lets this cache serve all targets.
 *
 * @param threads the count of threads that compute snapshots. The default is half of the
 *   processors, because the build runs other actions at the same time.
 */
class ClasspathSnapshotStore(
  private val directory: Path,
  threads: Int = maxOf(1, Runtime.getRuntime().availableProcessors() / 2),
) {
  /** The modification time of each snapshot file that the store found or wrote. */
  private val knownTimes = ConcurrentHashMap<Path, Long>()

  /** The computations that run. A snapshot that two requests need has one computation. */
  private val computations = ConcurrentHashMap<Path, CompletableFuture<Unit>>()

  private val computationThreads: ExecutorService by lazy {
    Executors.newFixedThreadPool(threads) { task ->
      Thread(task, "kotlin-classpath-snapshot").apply { isDaemon = true }
    }
  }

  /** Guards the file lock: a process cannot hold the lock of one file two times. */
  private val fileLockGuard = Any()

  /**
   * The snapshot file of each entry, in the order of [entries]. The store computes each snapshot
   * that it does not have.
   *
   * The call returns only after each computation that it started has ended. Bazel can thus not
   * change an entry while a computation reads it.
   *
   * @param runtime the fingerprint of the compiler. The snapshots of each compiler have their
   *   own directory, because the file format belongs to the compiler.
   */
  fun snapshots(
    runtime: String,
    compiler: KotlinBtapiCompiler,
    entries: List<ClasspathEntry>,
  ): List<Path> {
    val runtimeDirectory =
      Files.createDirectories(directory.resolve("$FORMAT-${runtime.take(RUNTIME_NAME_LENGTH)}"))
    val files = entries.map { runtimeDirectory.resolve(it.digest) }
    val now = System.currentTimeMillis()
    val needed = mutableListOf<CompletableFuture<Unit>>()
    entries.forEachIndexed { index, entry ->
      if (!isPresent(files[index], now)) {
        needed.add(computation(compiler, entry.path, files[index]))
      }
    }
    var failure: Throwable? = null
    for (computation in needed) {
      try {
        computation.join()
      } catch (e: CompletionException) {
        failure = failure ?: e.cause ?: e
      }
    }
    failure?.let { throw it }
    return files
  }

  /**
   * Deletes each file that no compilation used in the retention period. The files of a compiler
   * that the build does not use any more thus go away.
   */
  fun deleteUnused(now: Long = System.currentTimeMillis()) {
    if (!Files.isDirectory(directory)) {
      return
    }
    exclusively {
      Files.newDirectoryStream(directory).use { runtimeDirectories ->
        for (runtimeDirectory in runtimeDirectories.filter { Files.isDirectory(it) }) {
          Files.newDirectoryStream(runtimeDirectory).use { files ->
            for (file in files) {
              val time = modificationTime(file)
              if (time != null && now - time > RETENTION_MILLIS) {
                knownTimes.remove(file)
                try {
                  Files.deleteIfExists(file)
                } catch (_: IOException) {
                  // A file that a process has open stays on some systems. The next run deletes it.
                }
              }
            }
          }
        }
      }
    }
  }

  /**
   * Makes the store read the file system at the next use of each of [files]. A file can go away
   * without an action of a store, for example when a user deletes it. The caller tells the store
   * about a compilation that failed, because such a loss can be the cause.
   */
  fun forget(files: List<Path>) {
    files.forEach { knownTimes.remove(it) }
  }

  /**
   * True when the store has the file and no process deletes it during a compilation that starts
   * now. A file that is younger than [TOUCH_INTERVAL_MILLIS] satisfies this without a change,
   * because [deleteUnused] deletes only a file that is older than [RETENTION_MILLIS]. An older
   * file gets the current time. The store reads the file system only when the time that it knows
   * is too old.
   */
  private fun isPresent(
    file: Path,
    now: Long,
  ): Boolean {
    val knownTime = knownTimes[file]
    if (knownTime != null && now - knownTime < TOUCH_INTERVAL_MILLIS) {
      return true
    }
    val time = modificationTime(file)
    // The deletion holds the same lock as the change of the time. It sees the old time and deletes
    // the file before this change, or it sees the new time and keeps the file.
    val currentTime =
      when {
        time == null -> null
        now - time < TOUCH_INTERVAL_MILLIS -> time
        else -> exclusively { touch(file, now) }
      }
    if (currentTime == null) {
      knownTimes.remove(file)
    } else {
      knownTimes[file] = currentTime
    }
    return currentTime != null
  }

  /** The computation of the snapshot [file], which is a new one only if none runs for the file. */
  private fun computation(
    compiler: KotlinBtapiCompiler,
    entry: String,
    file: Path,
  ): CompletableFuture<Unit> {
    val created = CompletableFuture<Unit>()
    val running = computations.putIfAbsent(file, created)
    if (running != null) {
      return running
    }
    computationThreads.execute {
      try {
        compute(compiler, entry, file)
        created.complete(Unit)
      } catch (e: Throwable) {
        created.completeExceptionally(e)
      } finally {
        computations.remove(file, created)
      }
    }
    return created
  }

  private fun compute(
    compiler: KotlinBtapiCompiler,
    entry: String,
    file: Path,
  ) {
    // Another thread or another process can have written the file in the meantime.
    if (modificationTime(file) == null) {
      val temporary = Files.createTempFile(file.parent, "${file.fileName}.", ".tmp")
      try {
        compiler.snapshotClasspathEntry(entry, temporary.toString())
        try {
          Files.move(temporary, file, StandardCopyOption.ATOMIC_MOVE)
        } catch (e: IOException) {
          // Some systems do not replace a file that another process wrote in the meantime. That
          // file has the same content, because it has the same digest in its name.
          if (!Files.exists(file)) {
            throw e
          }
        }
      } finally {
        Files.deleteIfExists(temporary)
      }
    }
    knownTimes[file] = checkNotNull(modificationTime(file)) { "$file is not present" }
  }

  private fun modificationTime(file: Path): Long? =
    try {
      Files.getLastModifiedTime(file).toMillis()
    } catch (_: NoSuchFileException) {
      null
    }

  /** Gives the file the time [now]. Returns null when the file is not present. */
  private fun touch(
    file: Path,
    now: Long,
  ): Long? =
    try {
      Files.setLastModifiedTime(file, FileTime.fromMillis(now))
      now
    } catch (_: NoSuchFileException) {
      null
    }

  /**
   * Runs [action] while no other thread and no other worker process deletes a file or gives a
   * file a new time.
   */
  private fun <T> exclusively(action: () -> T): T =
    synchronized(fileLockGuard) {
      FileChannel
        .open(directory.resolve(LOCK_FILE), StandardOpenOption.CREATE, StandardOpenOption.WRITE)
        .use { channel -> channel.lock().use { action() } }
    }

  companion object {
    /** The version of the directory layout. */
    private const val FORMAT = "v1"

    /** The count of fingerprint characters in a directory name. It keeps the paths short. */
    private const val RUNTIME_NAME_LENGTH = 16
    private const val LOCK_FILE = "lock"

    /** A file that a compilation uses gets a new time when its time is older than this. */
    val TOUCH_INTERVAL_MILLIS: Long = TimeUnit.DAYS.toMillis(1)

    /** The store deletes a file that no compilation used for this time. */
    val RETENTION_MILLIS: Long = TimeUnit.DAYS.toMillis(3)
  }
}
