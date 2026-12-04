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
import io.bazel.kotlin.compiler.CompilationUnit
import io.bazel.kotlin.compiler.CompilerConfiguration
import io.bazel.kotlin.compiler.CompilerPluginSpec
import io.bazel.kotlin.compiler.IncrementalCompilationSpec
import io.bazel.kotlin.compiler.KotlinBtapiCompiler
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.PrintStream
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.attribute.FileTime
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

class ClasspathSnapshotStoreTest {
  @get:Rule
  val tmp = TemporaryFolder()

  private val directory: Path by lazy { tmp.root.toPath().resolve("classpath-snapshots") }
  private val runtime = "0123456789abcdef0123456789abcdef"

  private val first = ClasspathEntry("bazel-out/bin/first.abi.jar", "d1")
  private val second = ClasspathEntry("bazel-out/bin/second.abi.jar", "d2")

  /** Writes the path of the classpath entry as the snapshot, and counts the snapshots. */
  private class SnapshotCompiler(
    private val beforeSnapshot: () -> Unit = {},
  ) : KotlinBtapiCompiler {
    val snapshots = AtomicInteger()

    override fun exec(
      errStream: PrintStream,
      compilationUnit: CompilationUnit,
      configuration: CompilerConfiguration,
      plugins: List<CompilerPluginSpec>,
    ): Int = error("not a part of the test")

    override fun execIncremental(
      errStream: PrintStream,
      compilationUnit: CompilationUnit,
      configuration: CompilerConfiguration,
      plugins: List<CompilerPluginSpec>,
      incrementalCompilation: IncrementalCompilationSpec,
    ): Int = error("not a part of the test")

    override fun snapshotClasspathEntry(
      classpathEntry: String,
      snapshot: String,
    ) {
      snapshots.incrementAndGet()
      beforeSnapshot()
      Files.write(Paths.get(snapshot), classpathEntry.toByteArray(StandardCharsets.UTF_8))
    }
  }

  private fun store() = ClasspathSnapshotStore(directory, threads = 2)

  private fun text(file: Path) = String(Files.readAllBytes(file), StandardCharsets.UTF_8)

  private fun setAge(
    file: Path,
    days: Long,
  ) {
    Files.setLastModifiedTime(
      file,
      FileTime.fromMillis(System.currentTimeMillis() - TimeUnit.DAYS.toMillis(days)),
    )
  }

  private fun ageInDays(file: Path): Long =
    TimeUnit.MILLISECONDS.toDays(
      System.currentTimeMillis() - Files.getLastModifiedTime(file).toMillis(),
    )

  @Test
  fun `the digest of an entry is the name of its snapshot file`() {
    val compiler = SnapshotCompiler()

    val files = store().snapshots(runtime, compiler, listOf(first, second))

    assertThat(files.map { it.fileName.toString() }).containsExactly("d1", "d2").inOrder()
    assertThat(files.map { it.parent }.distinct())
      .containsExactly(directory.resolve("v1-0123456789abcdef"))
    assertThat(files.map(::text)).containsExactly(first.path, second.path).inOrder()
    // A computation leaves no other file.
    Files.newDirectoryStream(files[0].parent).use { present ->
      assertThat(present.map { it.fileName.toString() }).containsExactly("d1", "d2")
    }
  }

  @Test
  fun `the snapshots of another compiler have another directory`() {
    val files = store().snapshots(runtime, SnapshotCompiler(), listOf(first))
    val otherFiles = store().snapshots(runtime.reversed(), SnapshotCompiler(), listOf(first))

    assertThat(otherFiles[0].parent).isNotEqualTo(files[0].parent)
  }

  @Test
  fun `the store does not compute a snapshot that it has`() {
    val compiler = SnapshotCompiler()
    val store = store()
    val files = store.snapshots(runtime, compiler, listOf(first, second))

    assertThat(store.snapshots(runtime, compiler, listOf(second, first)))
      .containsExactly(files[1], files[0])
      .inOrder()
    // Another worker process uses the files of this one.
    assertThat(store().snapshots(runtime, compiler, listOf(first, second)))
      .containsExactly(files[0], files[1])
      .inOrder()
    assertThat(compiler.snapshots.get()).isEqualTo(2)
  }

  @Test
  fun `two entries with the same content have one snapshot`() {
    val compiler = SnapshotCompiler()
    val copy = ClasspathEntry("bazel-out/bin/copy.abi.jar", first.digest)

    val files = store().snapshots(runtime, compiler, listOf(first, copy))

    assertThat(files[1]).isEqualTo(files[0])
    assertThat(compiler.snapshots.get()).isEqualTo(1)
  }

  @Test
  fun `two requests that need the same snapshot compute it one time`() {
    val started = CountDownLatch(1)
    val proceed = CountDownLatch(1)
    val compiler =
      SnapshotCompiler {
        started.countDown()
        check(proceed.await(1, TimeUnit.MINUTES))
      }
    val store = store()
    val results = List(2) { AtomicReference<List<Path>>() }
    val requests =
      results.map { result ->
        Thread { result.set(store.snapshots(runtime, compiler, listOf(first))) }
      }

    requests[0].start()
    assertThat(started.await(1, TimeUnit.MINUTES)).isTrue()
    requests[1].start()
    // The second request waits for the computation that the first request started.
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30)
    while (requests[1].state != Thread.State.WAITING && System.nanoTime() < deadline) {
      Thread.sleep(10)
    }
    proceed.countDown()
    requests.forEach { it.join(TimeUnit.MINUTES.toMillis(1)) }

    assertThat(results[0].get()).isNotNull()
    assertThat(results[1].get()).isEqualTo(results[0].get())
    assertThat(compiler.snapshots.get()).isEqualTo(1)
  }

  @Test
  fun `a failed computation fails the request and leaves no file`() {
    val store = store()
    val failing = SnapshotCompiler { throw IllegalStateException("no snapshot") }

    try {
      store.snapshots(runtime, failing, listOf(first, second))
      fail("the request did not fail")
    } catch (e: IllegalStateException) {
      assertThat(e).hasMessageThat().isEqualTo("no snapshot")
    }
    Files.newDirectoryStream(directory.resolve("v1-0123456789abcdef")).use { present ->
      assertThat(present.toList()).isEmpty()
    }

    // The next request computes the snapshots again.
    val compiler = SnapshotCompiler()
    val files = store.snapshots(runtime, compiler, listOf(first, second))
    assertThat(files.map(::text)).containsExactly(first.path, second.path).inOrder()
    assertThat(compiler.snapshots.get()).isEqualTo(2)
  }

  @Test
  fun `the store deletes a snapshot that no compilation used in the retention period`() {
    val compiler = SnapshotCompiler()
    val store = store()
    val files = store.snapshots(runtime, compiler, listOf(first, second))
    setAge(files[0], days = 4)

    store().deleteUnused()

    assertThat(Files.exists(files[0])).isFalse()
    assertThat(Files.exists(files[1])).isTrue()
  }

  @Test
  fun `a snapshot that a compilation uses is not old`() {
    val compiler = SnapshotCompiler()
    val files = store().snapshots(runtime, compiler, listOf(first, second))
    setAge(files[0], days = 2)
    setAge(files[1], days = 2)

    // Another worker process uses the first snapshot only.
    val store = store()
    store.snapshots(runtime, compiler, listOf(first))

    assertThat(ageInDays(files[0])).isEqualTo(0)
    assertThat(ageInDays(files[1])).isEqualTo(2)
    // Two days later, the second snapshot is older than the retention period.
    store.deleteUnused(System.currentTimeMillis() + TimeUnit.DAYS.toMillis(2))
    assertThat(Files.exists(files[0])).isTrue()
    assertThat(Files.exists(files[1])).isFalse()
    assertThat(compiler.snapshots.get()).isEqualTo(2)
  }

  @Test
  fun `the store computes a snapshot again after its deletion`() {
    val compiler = SnapshotCompiler()
    val store = store()
    val files = store.snapshots(runtime, compiler, listOf(first))
    setAge(files[0], days = 4)
    store.deleteUnused()
    assertThat(Files.exists(files[0])).isFalse()

    store.snapshots(runtime, compiler, listOf(first))

    assertThat(Files.exists(files[0])).isTrue()
    assertThat(compiler.snapshots.get()).isEqualTo(2)
  }

  @Test
  fun `the store computes a snapshot that went away after it forgets the file`() {
    val compiler = SnapshotCompiler()
    val store = store()
    val files = store.snapshots(runtime, compiler, listOf(first, second))
    // A user deletes the file.
    Files.delete(files[0])

    store.forget(files)
    store.snapshots(runtime, compiler, listOf(first, second))

    assertThat(text(files[0])).isEqualTo(first.path)
    assertThat(compiler.snapshots.get()).isEqualTo(3)
  }

  @Test
  fun `the deletion of unused snapshots needs no directory`() {
    store().deleteUnused()

    assertThat(Files.exists(directory)).isFalse()
  }
}
