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

import java.io.IOException
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import java.security.MessageDigest

/** A classpath entry and the digest of its content. */
class ClasspathEntry(
  val path: String,
  val digest: String,
)

/**
 * The inputs of one compilation of a target with incremental state. The state holds the record of
 * the last successful compilation. The comparison of that record with the record of the current
 * compilation tells what the current compilation must compile.
 */
class CompilationRecord(
  /**
   * The digest of each input that has no change tracking, for example the compiler options and
   * the plugins.
   */
  val configuration: String,
  /** See [classpathStructureDigest]. */
  val classpathStructure: String,
  /** The digest of the content digests of the project jars, in classpath order. */
  val projectJars: String,
  /** The content digest of each source by the path of the source. */
  val sources: Map<String, String>,
) {
  /**
   * The changes between two compilations that have the same configuration and the same classpath
   * structure.
   */
  class Changes(
    val modifiedSources: List<String>,
    val removedSources: List<String>,
    /** True when the content of a project jar changed. */
    val projectJarsChanged: Boolean,
  )

  /**
   * The changes from the compilation of [previous] to this compilation.
   *
   * The result is null when this compilation must compile each source. This is so when the target
   * has no previous compilation, or when the configuration or the classpath structure changed.
   */
  fun changesSince(previous: CompilationRecord?): Changes? =
    if (previous == null ||
      previous.configuration != configuration ||
      previous.classpathStructure != classpathStructure
    ) {
      null
    } else {
      Changes(
        modifiedSources =
          sources.filter { (path, digest) -> previous.sources[path] != digest }.keys.toList(),
        removedSources = previous.sources.keys.filterNot(sources::containsKey),
        projectJarsChanged = previous.projectJars != projectJars,
      )
    }

  fun write(file: Path) {
    Files.write(
      file,
      listOf(
        HEADER,
        "$CONFIGURATION $configuration",
        "$CLASSPATH_STRUCTURE $classpathStructure",
        "$PROJECT_JARS $projectJars",
      ) + sources.map { (path, digest) -> "$SOURCE $digest $path" },
      StandardCharsets.UTF_8,
    )
  }

  companion object {
    private const val HEADER = "kotlin incremental compilation record 1"
    private const val CONFIGURATION = "configuration"
    private const val CLASSPATH_STRUCTURE = "classpath-structure"
    private const val PROJECT_JARS = "project-jars"
    private const val SOURCE = "source"

    /** The record in [file], or null when the file is absent or has another format. */
    fun read(file: Path): CompilationRecord? {
      val lines =
        try {
          Files.readAllLines(file, StandardCharsets.UTF_8)
        } catch (_: IOException) {
          return null
        }
      if (lines.firstOrNull() != HEADER) {
        return null
      }
      val values = hashMapOf<String, String>()
      val sources = linkedMapOf<String, String>()
      for (line in lines.drop(1)) {
        val value = line.substringAfter(' ', "")
        when (val name = line.substringBefore(' ')) {
          SOURCE -> sources[value.substringAfter(' ', "")] = value.substringBefore(' ')
          else -> values[name] = value
        }
      }
      return CompilationRecord(
        configuration = values[CONFIGURATION] ?: return null,
        classpathStructure = values[CLASSPATH_STRUCTURE] ?: return null,
        projectJars = values[PROJECT_JARS] ?: return null,
        sources = sources,
      )
    }
  }
}

/**
 * The digest of the classpath structure: the path of each entry in classpath order, and the
 * content digest of each external jar.
 *
 * The digest changes when an entry comes, goes or moves, and when the content of an external jar
 * changes. A change of the content of a project jar does not change the digest. The compiler finds
 * that change with the snapshot of the jar.
 */
fun classpathStructureDigest(
  classpath: List<ClasspathEntry>,
  isProjectJar: (ClasspathEntry) -> Boolean,
): String = sha256(classpath.flatMap { listOf(it.path, if (isProjectJar(it)) "" else it.digest) })

/**
 * The SHA-256 of the fields. Each field ends with a zero byte, so that two different field lists
 * do not give the same bytes.
 */
internal fun sha256(fields: Iterable<String>): String {
  val digest = MessageDigest.getInstance("SHA-256")
  for (field in fields) {
    digest.update(field.toByteArray(StandardCharsets.UTF_8))
    digest.update(0.toByte())
  }
  return digest.digest().joinToString("") { "%02x".format(it) }
}
