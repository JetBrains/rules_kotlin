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
package io.bazel.kotlin.native

import com.google.common.truth.Truth.assertThat
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.junit.runners.JUnit4
import java.io.IOException
import java.nio.charset.StandardCharsets.US_ASCII
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.Files
import java.nio.file.Path
import java.util.stream.Collectors

/** Runs [StaticCache] on cache trees with the layout konanc writes. */
@RunWith(JUnit4::class)
class StaticCacheTest {
  @get:Rule
  val temp = TemporaryFolder()

  private lateinit var caches: Path

  @Before
  fun setUp() {
    caches = temp.newFolder("lib.kncache").toPath()
  }

  @Test
  fun givesEveryArchiveMemberTheSameMode() {
    // The members Apple's archiver writes: the symbol table and an object file, both with a BSD
    // long name, whose data starts with the name. An odd size is padded.
    val members =
      listOf(
        Member("__.SYMDEF SORTED", "100600", byteArrayOf(1, 2, 3)),
        Member("libgreeter-cache.a.o", "100777", "object code".toByteArray(US_ASCII)),
        Member("short.o", "100000", byteArrayOf(4, 5)),
      )
    val archive = write("greeter-cache/bin/libgreeter-cache.a", archive(members))

    StaticCache.normalize(caches, host = null)

    assertThat(Files.readAllBytes(archive).toList())
      .isEqualTo(archive(members.map { it.copy(mode = "100644") }).toList())
  }

  @Test
  fun leavesAnArchiveWithTheModeAsItIs() {
    val bytes = archive(listOf(Member("libgreeter-cache.a.o", "100644", byteArrayOf(1, 2, 3, 4))))
    val archive = write("greeter-cache/bin/libgreeter-cache.a", bytes)

    StaticCache.normalize(caches, host = null)

    assertThat(Files.readAllBytes(archive).toList()).isEqualTo(bytes.toList())
  }

  @Test
  fun leavesFilesThatAreNoArchives() {
    val text = "not an archive, but longer than the header of one".toByteArray(US_ASCII)
    val named = write("greeter-cache/bin/libtext.a", text)
    val short = write("greeter-cache/bin/libshort.a", byteArrayOf(1))
    // An archive under another name is no static library of a cache.
    val members = archive(listOf(Member("short.o", "100600", byteArrayOf(1, 2))))
    val other = write("greeter-cache/bin/bitcode_deps", members)

    StaticCache.normalize(caches, host = null)

    assertThat(Files.readAllBytes(named).toList()).isEqualTo(text.toList())
    assertThat(Files.readAllBytes(short).toList()).isEqualTo(listOf<Byte>(1))
    assertThat(Files.readAllBytes(other).toList()).isEqualTo(members.toList())
  }

  @Test
  fun failsOnAnArchiveItCannotRead() {
    val broken = archive(listOf(Member("short.o", "100600", byteArrayOf(1, 2))))
    // The size of the member is no number.
    broken[ARCHIVE_MAGIC.length + 48] = 'x'.code.toByte()
    write("greeter-cache/bin/libgreeter-cache.a", broken)

    val failure = assertThrows(IOException::class.java) { StaticCache.normalize(caches, null) }

    assertThat(failure)
      .hasMessageThat()
      .contains("libgreeter-cache.a has no archive member at offset 8")
  }

  @Test
  fun namesTheGivenHostInTheMetadataOfEveryCache() {
    val metadata =
      listOf("greeter-cache", "app-cache").map { cache ->
        write(
          "$cache/metadata.properties",
          "hash=1dmtx2v5ttpo1\nhost=linux_x64\ntarget=macos_arm64\n".toByteArray(UTF_8),
        )
      }

    StaticCache.normalize(caches, host = "macos_arm64")

    for (file in metadata) {
      assertThat(String(Files.readAllBytes(file), UTF_8))
        .isEqualTo("hash=1dmtx2v5ttpo1\nhost=macos_arm64\ntarget=macos_arm64\n")
    }
  }

  @Test
  fun keepsTheHostOfTheMetadataWithoutAHost() {
    val metadata = write("greeter-cache/metadata.properties", "host=linux_x64\n".toByteArray(UTF_8))

    StaticCache.normalize(caches, host = null)

    assertThat(String(Files.readAllBytes(metadata), UTF_8)).isEqualTo("host=linux_x64\n")
  }

  @Test
  fun writesTheAbiOfEveryCacheWithoutItsCode() {
    for (cache in listOf("greeter-cache", "app-cache")) {
      write("$cache/metadata.properties", "host=linux_x64\n".toByteArray(UTF_8))
      write("$cache/ir/class_fields", byteArrayOf(1, 2, 3))
      write("$cache/ir/nested/inline_bodies", byteArrayOf(4))
      write("$cache/bin/bitcode_deps", "stdlib|kotlin\n".toByteArray(UTF_8))
      write("$cache/bin/lib$cache.a", "object code".toByteArray(US_ASCII))
    }
    val abi = temp.root.toPath().resolve("lib.kncache_abi")

    StaticCache.writeAbi(caches, abi)

    assertThat(tree(abi))
      .containsExactly(
        "app-cache/bin/bitcode_deps=stdlib|kotlin\n",
        "app-cache/bin/libapp-cache.a=",
        "app-cache/ir/class_fields=\u0001\u0002\u0003",
        "app-cache/ir/nested/inline_bodies=\u0004",
        "greeter-cache/bin/bitcode_deps=stdlib|kotlin\n",
        "greeter-cache/bin/libgreeter-cache.a=",
        "greeter-cache/ir/class_fields=\u0001\u0002\u0003",
        "greeter-cache/ir/nested/inline_bodies=\u0004",
      ).inOrder()
    // The caches are as they were.
    assertThat(String(Files.readAllBytes(caches.resolve("app-cache/bin/libapp-cache.a")), US_ASCII))
      .isEqualTo("object code")
  }

  @Test
  fun writesAnEmptyAbiForNoCache() {
    val abi = temp.root.toPath().resolve("lib.kncache_abi")

    StaticCache.writeAbi(caches, abi)

    assertThat(Files.isDirectory(abi)).isTrue()
    assertThat(tree(abi)).isEmpty()
  }

  @Test
  fun failsOnACacheWithoutCode() {
    write("greeter-cache/ir/class_fields", byteArrayOf(1))

    val failure =
      assertThrows(IllegalArgumentException::class.java) {
        StaticCache.writeAbi(caches, temp.root.toPath().resolve("lib.kncache_abi"))
      }

    assertThat(failure).hasMessageThat().contains("greeter-cache has no bin directory")
  }

  private data class Member(
    val name: String,
    val mode: String,
    val data: ByteArray,
  )

  /**
   * The bytes of an archive of [members], in the BSD format: a name of more than 16 bytes or with
   * a space is the start of the data.
   */
  private fun archive(members: List<Member>): ByteArray =
    members.fold(ARCHIVE_MAGIC.toByteArray(US_ASCII)) { archive, member ->
      val long = member.name.length > 16 || ' ' in member.name
      val data = if (long) member.name.toByteArray(US_ASCII) + member.data else member.data
      val header =
        (if (long) "#1/${member.name.length}" else member.name).padEnd(16) +
          "0".padEnd(12) +
          "0".padEnd(6) +
          "0".padEnd(6) +
          member.mode.padEnd(8) +
          data.size.toString().padEnd(10) +
          "`\n"
      val padding = if (data.size % 2 == 1) byteArrayOf('\n'.code.toByte()) else byteArrayOf()
      archive + header.toByteArray(US_ASCII) + data + padding
    }

  private fun write(
    path: String,
    content: ByteArray,
  ): Path {
    val file = caches.resolve(path)
    Files.createDirectories(file.parent)
    return Files.write(file, content)
  }

  /** The files under [root], as `<path>=<content>`, in the order of their paths. */
  private fun tree(root: Path): List<String> =
    Files.walk(root).use { paths ->
      paths
        .filter { Files.isRegularFile(it) }
        .map { "${root.relativize(it)}=${String(Files.readAllBytes(it), UTF_8)}" }
        .sorted()
        .collect(Collectors.toList())
    }

  private companion object {
    const val ARCHIVE_MAGIC = "!<arch>\n"
  }
}
