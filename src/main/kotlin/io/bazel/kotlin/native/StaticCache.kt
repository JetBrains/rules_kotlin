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

import java.io.IOException
import java.io.RandomAccessFile
import java.nio.charset.StandardCharsets.US_ASCII
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.Files
import java.nio.file.Path
import java.util.stream.Collectors
import kotlin.io.path.name

/**
 * What [KonanLauncher] does to the static caches konanc wrote for one action
 * (`-produce static_cache`), so that they are outputs of a Bazel action.
 *
 * konanc writes the cache of a library to `<unique name>-cache` under a cache directory:
 *
 * ```
 * <unique name>-cache/metadata.properties   the hash of the klib, its host, target and compiler
 * <unique name>-cache/ir/                   what the code of a dependent is generated from
 * <unique name>-cache/bin/bitcode_deps      the files of other libraries the code refers to
 * <unique name>-cache/bin/lib<name>-cache.a the code
 * ```
 *
 * [normalize] makes the tree the same on every executor and exec host. [writeAbi] writes the part
 * of it that the cache of a dependent is built from.
 */
object StaticCache {
  private const val METADATA = "metadata.properties"
  private const val HOST = "host="
  private const val BITCODE_DEPS = "bitcode_deps"

  // An archive is this line, then its members: a header of 60 bytes, and the data, padded to an
  // even size. A header ends with MEMBER_END, and has the mode and the size of the data as text.
  // The data of a member with a long name (`#1/<length>`, the BSD format of Apple's tools) starts
  // with the name, which its size includes.
  private val ARCHIVE_MAGIC = "!<arch>\n".toByteArray(US_ASCII)
  private const val MEMBER_HEADER_SIZE = 60
  private const val MODE_OFFSET = 40
  private const val SIZE_OFFSET = 48
  private const val SIZE_LENGTH = 10
  private const val MEMBER_END_OFFSET = 58
  private const val MEMBER_END = "`\n"
  private val MODE = "100644  ".toByteArray(US_ASCII)

  /**
   * Makes the caches under [caches] independent of where they were built.
   *
   * Every member of their static libraries gets the mode 644: the archiver zeroes the dates and
   * the owners of the members but keeps the modes of the object files, which follow the umask of
   * the executor. With a [host], it replaces the host konanc ran on in the metadata of every
   * cache: konanc records it and never reads it, and the caches of one target are otherwise the
   * same on every host.
   */
  fun normalize(
    caches: Path,
    host: String?,
  ) {
    Files.walk(caches).use { files ->
      files
        .filter { it.name.endsWith(".a") && Files.isRegularFile(it) }
        .sorted()
        .forEach(::normalizeArchiveModes)
    }
    if (host != null) {
      for (cache in directories(caches)) {
        val metadata = cache.resolve(METADATA)
        if (Files.isRegularFile(metadata)) {
          val lines =
            String(Files.readAllBytes(metadata), UTF_8).split("\n").map { line ->
              if (line.startsWith(HOST)) HOST + host else line
            }
          Files.write(metadata, lines.joinToString("\n").toByteArray(UTF_8))
        }
      }
    }
  }

  /**
   * Writes to [abi] what konanc reads of the caches under [caches] when it builds the cache of a
   * dependent: `ir/` and `bin/bitcode_deps`, and an empty file for every other file of `bin/`, the
   * code, of which konanc only checks that it is there.
   *
   * The result changes only when something the code of a dependent is generated from does, so the
   * cache of a dependent that is built from it stays valid when the code alone changes.
   */
  fun writeAbi(
    caches: Path,
    abi: Path,
  ) {
    Files.createDirectories(abi)
    for (cache in directories(caches)) {
      val bin = cache.resolve("bin")
      require(Files.isDirectory(bin)) { "the static cache $cache has no bin directory" }
      val target = abi.resolve(cache.name)
      val ir = cache.resolve("ir")
      if (Files.isDirectory(ir)) {
        copyTree(ir, target.resolve("ir"))
      }
      val targetBin = Files.createDirectories(target.resolve("bin"))
      for (file in entries(bin)) {
        if (file.name == BITCODE_DEPS) {
          Files.copy(file, targetBin.resolve(file.name))
        } else {
          Files.createFile(targetBin.resolve(file.name))
        }
      }
    }
  }

  private fun normalizeArchiveModes(archive: Path) {
    RandomAccessFile(archive.toFile(), "rw").use { file ->
      val magic = ByteArray(ARCHIVE_MAGIC.size)
      if (file.length() < magic.size) {
        return
      }
      file.readFully(magic)
      if (!magic.contentEquals(ARCHIVE_MAGIC)) {
        return
      }
      val header = ByteArray(MEMBER_HEADER_SIZE)
      var position = magic.size.toLong()
      while (position + header.size <= file.length()) {
        file.seek(position)
        file.readFully(header)
        val size = String(header, SIZE_OFFSET, SIZE_LENGTH, US_ASCII).trim().toLongOrNull()
        val end = String(header, MEMBER_END_OFFSET, MEMBER_END.length, US_ASCII)
        if (size == null || size < 0 || end != MEMBER_END) {
          throw IOException("$archive has no archive member at offset $position")
        }
        file.seek(position + MODE_OFFSET)
        file.write(MODE)
        position += header.size + size + size % 2
      }
    }
  }

  private fun copyTree(
    from: Path,
    to: Path,
  ) {
    Files.walk(from).use { paths ->
      paths.sorted().forEach { path ->
        val target = to.resolve(from.relativize(path).toString())
        if (Files.isDirectory(path)) {
          Files.createDirectories(target)
        } else {
          Files.copy(path, target)
        }
      }
    }
  }

  private fun directories(dir: Path): List<Path> = entries(dir).filter { Files.isDirectory(it) }

  private fun entries(dir: Path): List<Path> =
    Files.list(dir).use { it.sorted().collect(Collectors.toList()) }
}
