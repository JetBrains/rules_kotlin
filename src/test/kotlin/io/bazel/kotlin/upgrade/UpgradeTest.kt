package io.bazel.kotlin.upgrade

import com.google.common.truth.Truth.assertThat
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.attribute.PosixFilePermissions

/**
 * Runs the upgrade on a copy of the files of this checkout, with release metadata derived from
 * its own pins plus fake releases, so the anchors are checked against the real files.
 */
class UpgradeTest {
  private val checkout = TestCheckout()
  private val source = FakeSource.of(checkout)
  private val upgrade = Upgrade(checkout.root, source)
  private val current = Rewrites.currentRelease(checkout.read(Upgrade.VERSIONS))
  private val pinned = Rewrites.nativePrebuilt(checkout.read(Upgrade.NATIVE)).keys
  private val nativeDefault = Rewrites.nativeVersion(checkout.read(Upgrade.NATIVE))

  /** The release train keeps the current release for Kotlin/Native if it has a Build Tools API. */
  private val currentNative = listOf(current).filter(KotlinRelease::hasNativeBtapi)

  @Test
  fun `given this checkout when upgraded to its own releases then nothing changes`() {
    // The doc is a fixture without the sections of the older releases of this checkout. Dev
    // builds are Kotlin/Native releases only.
    val jvmKept = (pinned - current).filterNot(KotlinRelease::isDev)
    assertThat(upgrade.plan(current, jvmKept).keys - Upgrade.KMP_DOC).isEmpty()
    assertThat(
      upgrade.planNative(nativeDefault, (pinned - nativeDefault).toList()).keys - Upgrade.KMP_DOC,
    ).isEmpty()
  }

  @Test
  fun `given a dev build when Kotlin Native alone is upgraded then only its files change`() {
    val release = source.fakeNativeRelease(DEV, base = nativeDefault)

    assertThat(UpgradeKotlin.run(UpgradeKotlin.Options(nativeVersion = DEV), upgrade) {})
      .isEmpty()

    val native = checkout.read(Upgrade.NATIVE)
    assertThat(Rewrites.nativeVersion(native)).isEqualTo(DEV)
    // Nothing is kept by default: neither the previous default nor the JVM compiler's release.
    assertThat(Rewrites.nativePrebuilt(native)).containsExactly(DEV, release.prebuiltSha256)
    assertThat(Rewrites.nativeLlvm(native).keys).containsExactly(DEV)
    assertThat(Rewrites.nativeBtapi(native)).containsExactly(DEV, release.btapiSha256)
    val testdata = checkout.read(Upgrade.KONAN_TESTDATA)
    assertThat(testdata).contains("    \"$DEV\": {\n")
    assertThat(testdata).doesNotContain("    \"$nativeDefault\": {\n")
    assertThat(checkout.read(Upgrade.KMP_DOC)).doesNotContain("### Staying on Kotlin")
    assertThat(checkout.unchanged())
      .containsExactlyElementsIn(
        TestCheckout.FILES - setOf(Upgrade.NATIVE, Upgrade.KONAN_TESTDATA),
      )

    assertThat(upgrade.planNative(DEV)).isEmpty()
  }

  @Test
  fun `given kept releases when Kotlin Native alone is upgraded then they stay, newest first`() {
    source.fakeNativeRelease(DEV, base = nativeDefault)
    source.fakeNativeRelease(OLDER_DEV, base = nativeDefault)
    val kept = listOf(nativeDefault, OLDER_DEV)

    upgrade.write(upgrade.planNative(DEV, kept))

    var native = checkout.read(Upgrade.NATIVE)
    assertThat(Rewrites.nativePrebuilt(native).keys).containsExactly(nativeDefault, OLDER_DEV, DEV)
    assertThat(Rewrites.nativeLlvm(native).keys).containsExactly(nativeDefault, OLDER_DEV, DEV)
    assertThat(Rewrites.nativeBtapi(native).keys).containsExactly(nativeDefault, OLDER_DEV, DEV)
    var doc = checkout.read(Upgrade.KMP_DOC)
    val newer = doc.indexOf("### Staying on Kotlin/Native $OLDER_DEV\n")
    assertThat(newer).isAtLeast(0)
    assertThat(newer).isLessThan(doc.indexOf("### Staying on Kotlin/Native $nativeDefault\n"))
    assertThat(doc).contains("rules_kotlin defaults to Kotlin/Native $DEV.")
    assertThat(doc).contains("kotlin_native.version(version = \"$nativeDefault\")\n")
    assertThat(doc).contains("Build Tools API of $OLDER_DEV, so the tag needs no checksums.\n")
    assertThat(doc).doesNotContain("konanc")
    assertThat(doc).doesNotContain("### Staying on Kotlin $nativeDefault\n")
    assertThat(upgrade.planNative(DEV, kept)).isEmpty()

    // Without --keep, the kept releases leave the tables and the docs again.
    upgrade.write(upgrade.planNative(DEV))

    native = checkout.read(Upgrade.NATIVE)
    assertThat(Rewrites.nativePrebuilt(native).keys).containsExactly(DEV)
    assertThat(Rewrites.nativeBtapi(native).keys).containsExactly(DEV)
    doc = checkout.read(Upgrade.KMP_DOC)
    assertThat(doc).doesNotContain("### Staying on Kotlin/Native")
  }

  @Test
  fun `given a release without a native Build Tools API when it is pinned then nothing is read`() {
    val before = checkout.snapshot()
    val supported = "Kotlin/Native ${KotlinRelease.FIRST_NATIVE_BTAPI} or newer only"

    for (version in listOf("2.4.21", "2.5.10", "2.5.20-dev-4985")) {
      val missing = "Kotlin/Native $version has no Build Tools API"
      val asDefault =
        assertThrows(UpgradeException::class.java) {
          UpgradeKotlin.run(UpgradeKotlin.Options(nativeVersion = version), upgrade) {}
        }
      assertThat(asDefault).hasMessageThat().contains(missing)
      assertThat(asDefault).hasMessageThat().contains(supported)
      val asKept =
        assertThrows(UpgradeException::class.java) {
          UpgradeKotlin.run(
            UpgradeKotlin.Options(nativeVersion = nativeDefault, keep = listOf(version)),
            upgrade,
          ) {}
        }
      assertThat(asKept).hasMessageThat().contains(missing)
      assertThat(asKept).hasMessageThat().contains(supported)
    }

    assertThat(source.requests).isEmpty()
    assertThat(checkout.snapshot()).isEqualTo(before)
  }

  @Test
  fun `given a newer Kotlin Native when the release train is upgraded then Kotlin Native stays`() {
    source.fakeNativeRelease(DEV, base = nativeDefault)
    upgrade.write(upgrade.planNative(DEV, listOf(nativeDefault)))
    val native = checkout.read(Upgrade.NATIVE)
    val testdata = checkout.read(Upgrade.KONAN_TESTDATA)
    source.fakeRelease("9.1.10", base = nativeDefault)
    val log = mutableListOf<String>()

    val changes = Upgrade(checkout.root, source, log = { log += it }).plan("9.1.10")

    assertThat(changes.keys).containsNoneOf(Upgrade.NATIVE, Upgrade.KONAN_TESTDATA)
    assertThat(changes.keys).containsAtLeast(Upgrade.VERSIONS, Upgrade.KMP_DOC)
    assertThat(log).containsExactly(
      "Kotlin/Native stays on $DEV, which is newer than 9.1.10: " +
        "scripts/upgrade_kotlin.sh upgrade-native moves it",
    )
    upgrade.write(changes)
    assertThat(checkout.read(Upgrade.NATIVE)).isEqualTo(native)
    assertThat(checkout.read(Upgrade.KONAN_TESTDATA)).isEqualTo(testdata)
    val doc = checkout.read(Upgrade.KMP_DOC)
    assertThat(doc).contains("### Staying on Kotlin/Native $nativeDefault\n")
    assertThat(doc).contains("### Staying on Kotlin $current\n")
    // The section of a kept release selects Kotlin/Native only if the tables pin that release.
    val pinsCurrent = current in Rewrites.nativePrebuilt(native).keys
    assertThat("kotlin_native_release.version(" in doc).isEqualTo(pinsCurrent)
    assertThat("Kotlin/Native stays on $DEV, the default: " in doc).isEqualTo(!pinsCurrent)
  }

  @Test
  fun `given a kept release without a native Build Tools API when upgraded then it is JVM only`() {
    source.fakeJvmRelease(OLD)
    source.fakeRelease("9.1.0", base = nativeDefault)
    val log = mutableListOf<String>()

    upgrade.write(Upgrade(checkout.root, source, log = { log += it }).plan("9.1.0", listOf(OLD)))

    // Its Kotlin/Native metadata is not read: the fake source has none.
    assertThat(log).containsExactly(
      "Kotlin/Native $OLD has no Build Tools API: Kotlin $OLD is kept for the JVM compiler, " +
        "with Kotlin/Native 9.1.0",
    )
    val native = checkout.read(Upgrade.NATIVE)
    assertThat(Rewrites.nativePrebuilt(native).keys).containsExactly("9.1.0")
    assertThat(Rewrites.nativeLlvm(native).keys).containsExactly("9.1.0")
    assertThat(Rewrites.nativeBtapi(native).keys).containsExactly("9.1.0")
    assertThat(checkout.read(Upgrade.KONAN_TESTDATA)).doesNotContain("    \"$OLD\": {\n")
    val overrides = upgrade.overrides(OLD)
    assertThat(overrides)
      .startsWith("# Kotlin $OLD: the JVM compiler and the Build Tools API implementation.\n")
    assertThat(overrides).contains("kotlin_release.kotlinc_version(\n")
    assertThat(overrides).doesNotContain("kotlin_native")
    assertThat(overrides.lines().count { "use_extension(" in it }).isEqualTo(1)
    val doc = checkout.read(Upgrade.KMP_DOC)
    assertThat(doc).contains("### Staying on Kotlin $OLD\n")
    assertThat(doc).contains(
      "$OLD selects it for the JVM compiler and the Build Tools API implementation in its\n" +
        "`MODULE.bazel`. Kotlin/Native stays on 9.1.0, the default: Kotlin/Native\n" +
        "$OLD has no Build Tools API, which rules_kotlin compiles klibs with.\n",
    )
    assertThat(doc).contains("```starlark\n$overrides```\n")
    assertThat(doc).doesNotContain("kotlin_native_release")
    assertThat(upgrade.plan("9.1.0", listOf(OLD))).isEmpty()
  }

  @Test
  fun `given a documented release when Kotlin Native alone drops it then its section follows`() {
    source.fakeRelease("9.1.0", base = nativeDefault)
    source.fakeRelease("9.1.1", base = nativeDefault)
    source.fakeNativeRelease(DEV, base = nativeDefault)
    upgrade.write(upgrade.plan("9.1.0"))
    upgrade.write(upgrade.plan("9.1.1", listOf("9.1.0")))
    val selected = "rules_kotlin pins the Kotlin/Native distributions and\nthe LLVM of 9.1.0."
    assertThat(checkout.read(Upgrade.KMP_DOC)).contains(selected)

    upgrade.write(upgrade.planNative(DEV))

    var doc = checkout.read(Upgrade.KMP_DOC)
    assertThat(doc).contains("### Staying on Kotlin 9.1.0\n")
    assertThat(doc).contains("rules_kotlin defaults to Kotlin 9.1.1. A root module")
    assertThat(doc).contains(
      "Kotlin/Native stays on $DEV, the default: rules_kotlin\n" +
        "does not pin Kotlin/Native 9.1.0.\n",
    )
    assertThat(doc).contains("```starlark\n${upgrade.overrides("9.1.0")}```\n")
    assertThat(doc).doesNotContain("kotlin_native_release")
    assertThat(doc).doesNotContain("### Staying on Kotlin/Native")
    assertThat(upgrade.planNative(DEV)).isEmpty()

    upgrade.write(upgrade.planNative(DEV, listOf("9.1.0")))

    doc = checkout.read(Upgrade.KMP_DOC)
    assertThat(doc).contains(selected)
    assertThat(doc).contains("```starlark\n${upgrade.overrides("9.1.0")}```\n")
    assertThat(doc).contains("### Staying on Kotlin/Native 9.1.0\n")
  }

  @Test
  fun `given a Beta of the Kotlin Native release when the train is upgraded then it moves`() {
    source.fakeNativeRelease(DEV, base = nativeDefault)
    upgrade.write(upgrade.planNative(DEV, listOf(nativeDefault)))
    // A Beta is newer than the dev builds of its release.
    source.fakeRelease("9.1.20-Beta1", base = nativeDefault)

    upgrade.write(upgrade.plan("9.1.20-Beta1"))

    val native = checkout.read(Upgrade.NATIVE)
    assertThat(Rewrites.nativeVersion(native)).isEqualTo("9.1.20-Beta1")
    assertThat(Rewrites.nativePrebuilt(native).keys)
      .containsExactlyElementsIn(currentNative + "9.1.20-Beta1")
    assertThat(Rewrites.nativeBtapi(native).keys)
      .containsExactlyElementsIn(currentNative + "9.1.20-Beta1")
    // Kotlin/Native follows the release train again: the sections of the train cover the kept ones.
    val doc = checkout.read(Upgrade.KMP_DOC)
    assertThat(doc).doesNotContain("### Staying on Kotlin/Native")
    assertThat(doc).contains("### Staying on Kotlin $current\n")
    assertThat(upgrade.plan("9.1.20-Beta1", listOf(current))).isEmpty()
  }

  @Test
  fun `given a minor release when upgraded then every pin moves and the current one is kept`() {
    val release = source.fakeRelease("9.1.0", base = nativeDefault)
    val oldToolchains = checkout.read(Upgrade.TOOLCHAINS)

    val changes = upgrade.plan("9.1.0")
    assertThat(changes.keys).containsAtLeast(
      Upgrade.VERSIONS,
      Upgrade.NATIVE,
      Upgrade.KONAN_TESTDATA,
      Upgrade.TOOLCHAINS,
      Upgrade.KOTLINC_OPTIONS_TEST,
      TestCheckout.COMPOSE_MODULE,
      TestCheckout.DAGGER_MODULE,
      Upgrade.KMP_DOC,
    )
    upgrade.write(changes)

    val versions = checkout.read(Upgrade.VERSIONS)
    assertThat(Rewrites.currentRelease(versions)).isEqualTo("9.1.0")
    assertThat(Rewrites.currentPins(versions))
      .isEqualTo(release.copy(nativePrebuiltSha256 = emptyMap()))
    val native = checkout.read(Upgrade.NATIVE)
    assertThat(Rewrites.nativeVersion(native)).isEqualTo("9.1.0")
    // The previous Kotlin/Native default is not kept, the current release only with its API.
    assertThat(Rewrites.nativePrebuilt(native).keys)
      .containsExactlyElementsIn(currentNative + "9.1.0")
    assertThat(Rewrites.nativePrebuilt(native)["9.1.0"]).isEqualTo(release.nativePrebuiltSha256)
    assertThat(Rewrites.nativeLlvm(native).keys)
      .containsExactlyElementsIn(currentNative + "9.1.0")
    assertThat(Rewrites.nativeBtapi(native).keys)
      .containsExactlyElementsIn(currentNative + "9.1.0")
    assertThat(Rewrites.nativeBtapi(native)["9.1.0"])
      .isEqualTo(source.nativeReleases.getValue("9.1.0").btapiSha256)
    assertThat(checkout.read(Upgrade.KONAN_TESTDATA)).contains("    \"9.1.0\": {\n")

    val toolchains = checkout.read(Upgrade.TOOLCHAINS)
    // api_version and language_version of _kt_toolchain.
    assertThat(toolchains.lines().count { it.trim() == "default = \"9.1\"," }).isEqualTo(2)
    assertThat(toolchains.lines().count { it.trim() == "\"9.1\"," }).isEqualTo(2)
    assertThat(toolchains.lines())
      .containsAtLeastElementsIn(oldToolchains.lines().filterNot { "default = " in it })
    assertThat(checkout.read(Upgrade.KOTLINC_OPTIONS_TEST).split("expected = \"9.1\"")).hasSize(3)
    assertThat(checkout.read(TestCheckout.COMPOSE_MODULE))
      .contains("\"org.jetbrains.kotlin:kotlin-compose-compiler-plugin-embeddable:9.1.0\"")
    val dagger = checkout.read(TestCheckout.DAGGER_MODULE)
    assertThat(Rewrites.kotlinArtifacts(dagger))
      .containsExactly("kotlin-metadata-jvm" to "9.1.0", "kotlin-reflect" to "9.1.0")
    assertThat(dagger).contains("\"org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2\"")
    val doc = checkout.read(Upgrade.KMP_DOC)
    assertThat(doc).contains("### Staying on Kotlin $current\n")
    assertThat(doc).contains("```starlark\n${upgrade.overrides(current)}```\n")
    assertThat(checkout.unchanged()).containsExactly(Upgrade.TARGETS)
    assertThat(changes.keys.filter { "capabilities_" in it }).isEmpty()

    assertThat(upgrade.plan("9.1.0", listOf(current))).isEmpty()
  }

  @Test
  fun `given a patch release when upgraded then the kept set is pruned but no enum changes`() {
    source.fakeRelease("9.1.0", base = nativeDefault)
    source.fakeRelease("9.1.1", base = nativeDefault)
    upgrade.write(upgrade.plan("9.1.0"))
    val toolchains = checkout.read(Upgrade.TOOLCHAINS)

    val changes = upgrade.plan("9.1.1", listOf("9.1.0"))
    assertThat(changes.keys).containsNoneOf(Upgrade.TOOLCHAINS, Upgrade.KOTLINC_OPTIONS_TEST)
    upgrade.write(changes)

    val native = checkout.read(Upgrade.NATIVE)
    assertThat(Rewrites.nativePrebuilt(native).keys).containsExactly("9.1.0", "9.1.1")
    assertThat(Rewrites.nativeLlvm(native).keys).containsExactly("9.1.0", "9.1.1")
    val testdata = checkout.read(Upgrade.KONAN_TESTDATA)
    assertThat(testdata).doesNotContain("    \"$nativeDefault\": {\n")
    assertThat(testdata).doesNotContain("    \"$current\": {\n")
    assertThat(checkout.read(Upgrade.TOOLCHAINS)).isEqualTo(toolchains)
    val doc = checkout.read(Upgrade.KMP_DOC)
    assertThat(doc).contains("### Staying on Kotlin 9.1.0\n")
    assertThat(doc).doesNotContain("### Staying on Kotlin $current\n")
    // The tables pin the kept release, which has a Build Tools API: its section selects it.
    assertThat(doc)
      .contains("rules_kotlin pins the Kotlin/Native distributions and\nthe LLVM of 9.1.0.")
    val overrides = upgrade.overrides("9.1.0")
    assertThat(doc).contains("```starlark\n$overrides```\n")
    assertThat(overrides).startsWith(
      "# Kotlin 9.1.0: the JVM compiler, the Build Tools API implementation and Kotlin/Native.\n",
    )
    for ((host, sha256) in Rewrites.nativePrebuilt(native).getValue("9.1.0")) {
      assertThat(overrides).contains("        \"$host\": \"$sha256\",\n")
    }
    assertThat(overrides).contains("kotlin_native_release.version(\n")
    assertThat(overrides.lines().count { "use_extension(" in it }).isEqualTo(2)
    assertThat(checkout.unchanged()).containsExactly(Upgrade.TARGETS)
  }

  @Test
  fun `given pins already upgraded when an example lags behind then it still moves`() {
    source.fakeRelease("9.1.0", base = nativeDefault)
    upgrade.write(upgrade.plan("9.1.0"))
    val behind = checkout.read(TestCheckout.DAGGER_MODULE)
    Files.writeString(
      checkout.root.resolve(TestCheckout.DAGGER_MODULE),
      Rewrites.rewriteKotlinArtifacts(behind, current),
    )

    val changes = upgrade.plan("9.1.0", listOf(current))
    assertThat(changes.keys).containsExactly(TestCheckout.DAGGER_MODULE)
    assertThat(changes.getValue(TestCheckout.DAGGER_MODULE)).isEqualTo(behind)
  }

  @Test
  fun `given Kotlin artifacts in examples when upgraded then their lock files are listed`() {
    source.fakeRelease("9.1.0", base = nativeDefault)
    val expected =
      listOf(
        "examples/dagger maven_rules_kotlin_example",
        "examples/jetpack_compose maven_rules_kotlin_example",
      )

    assertThat(UpgradeKotlin.run(UpgradeKotlin.Options(version = "9.1.0"), upgrade) {}.lines())
      .containsExactlyElementsIn(expected + "")
      .inOrder()
    // Also when the pins are up to date, so that a rerun repins lock files a failed run left.
    assertThat(UpgradeKotlin.run(UpgradeKotlin.Options(version = "9.1.0"), upgrade) {}.lines())
      .containsExactlyElementsIn(expected + "")
      .inOrder()
    assertThat(
      UpgradeKotlin.run(UpgradeKotlin.Options(version = "9.1.0", dryRun = true), upgrade) {},
    ).isEmpty()
  }

  @Test
  fun `given maven installs when read then only locked ones with Kotlin artifacts are repinned`() {
    val module =
      """
      |maven.install(
      |    artifacts = ["org.jetbrains.kotlin:kotlin-stdlib:2.4.21"],
      |    lock_file = "//:maven_install.json",
      |)
      |maven.install(
      |    name = "other",
      |    artifacts = ["org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2"],
      |    lock_file = "//:other_install.json",
      |)
      |maven.install(
      |    name = "unlocked",
      |    artifacts = ["org.jetbrains.kotlin:kotlin-reflect:2.4.21"],
      |)
      |
      """.trimMargin()

    assertThat(Rewrites.lockedKotlinRepositories(module)).containsExactly("maven")
    assertThat(Rewrites.rewriteKotlinArtifacts(module, "9.1.0"))
      .isEqualTo(module.replace(":2.4.21\"", ":9.1.0\""))
  }

  @Test
  fun `given no example with Kotlin artifacts when upgraded then nothing is written`() {
    source.fakeRelease("9.1.0", base = nativeDefault)
    for (module in listOf(TestCheckout.COMPOSE_MODULE, TestCheckout.DAGGER_MODULE)) {
      Files.delete(checkout.root.resolve(module))
    }

    assertThat(assertThrows(UpgradeException::class.java) { upgrade.plan("9.1.0") })
      .hasMessageThat()
      .isEqualTo("examples: no MODULE.bazel pins an org.jetbrains.kotlin artifact")
  }

  @Test
  fun `given another LLVM when upgraded then its archives are pinned and old ones pruned`() {
    val pinnedLlvm = Rewrites.nativeLlvm(checkout.read(Upgrade.NATIVE))
    val oldLlvm = pinnedLlvm.getValue(nativeDefault).values
    source.fakeNativeRelease("9.2.0", base = nativeDefault, newLlvm = true)
    source.fakeNativeRelease("9.2.1", base = nativeDefault, newLlvm = true)

    upgrade.write(upgrade.planNative("9.2.0", listOf(nativeDefault)))
    var archives = Rewrites.nativeArchives(checkout.read(Upgrade.NATIVE))
    val newLlvm = Rewrites.nativeLlvm(checkout.read(Upgrade.NATIVE)).getValue("9.2.0").values
    assertThat(newLlvm.intersect(oldLlvm.toSet())).isEmpty()
    assertThat(archives.keys).containsAtLeastElementsIn(oldLlvm + newLlvm)
    for (name in newLlvm) {
      assertThat(archives.getValue(name).path).isEqualTo(Rewrites.llvmPath(name))
      assertThat(archives.getValue(name).path).startsWith("resources/llvm/99-")
    }

    upgrade.write(upgrade.planNative("9.2.1", listOf("9.2.0")))
    archives = Rewrites.nativeArchives(checkout.read(Upgrade.NATIVE))
    assertThat(archives.keys).containsAtLeastElementsIn(newLlvm)
    assertThat(archives.keys).containsNoneIn(oldLlvm)
  }

  @Test
  fun `given KOTLIN_NATIVE_DEPS drift when upgraded then nothing is written`() {
    val drift = "dependencies.macos_arm64 = lldb-4-macos lldb-99-macos\n"
    source.fakeRelease("9.3.0", base = nativeDefault) { host, text ->
      if (host == "macos-aarch64") text + drift else text
    }
    val before = checkout.snapshot()

    val error =
      assertThrows(UpgradeException::class.java) {
        UpgradeKotlin.run(UpgradeKotlin.Options(version = "9.3.0"), upgrade) {}
      }
    assertThat(error).hasMessageThat().contains("konan.properties requires lldb-99-macos")
    assertThat(error).hasMessageThat().contains("update KOTLIN_NATIVE_DEPS")
    assertThat(checkout.snapshot()).isEqualTo(before)
  }

  @Test
  fun `given a missing artifact when upgraded then nothing is written`() {
    val before = checkout.snapshot()
    assertThat(
      assertThrows(UpgradeException::class.java) {
        UpgradeKotlin.run(UpgradeKotlin.Options(version = "9.4.0"), upgrade) {}
      },
    ).hasMessageThat().contains("release v9.4.0 has no asset")

    source.fakeRelease("9.4.0", base = nativeDefault, newLlvm = true)
    source.dependencies.keys.removeIf { "/99-" in it }
    assertThat(
      assertThrows(UpgradeException::class.java) {
        UpgradeKotlin.run(UpgradeKotlin.Options(version = "9.4.0"), upgrade) {}
      },
    ).hasMessageThat().contains("HTTP 404")
    assertThat(checkout.snapshot()).isEqualTo(before)
  }

  @Test
  fun `given a kept release published with another checksum when upgraded then it fails`() {
    source.fakeRelease("9.5.0", base = nativeDefault)
    source.fakeRelease("9.5.1", base = nativeDefault)
    upgrade.write(upgrade.plan("9.5.0"))
    val release = source.nativeReleases.getValue("9.5.0")
    val host = release.prebuiltSha256.keys.first()
    source.nativeReleases["9.5.0"] =
      release.copy(prebuiltSha256 = release.prebuiltSha256 + (host to "0".repeat(64)))

    assertThat(
      assertThrows(UpgradeException::class.java) { upgrade.plan("9.5.1", listOf("9.5.0")) },
    ).hasMessageThat().contains("KOTLIN_NATIVE_PREBUILT pins")
    assertThat(
      assertThrows(UpgradeException::class.java) { upgrade.planNative("9.5.1", listOf("9.5.0")) },
    ).hasMessageThat().contains("KOTLIN_NATIVE_PREBUILT pins")
  }

  @Test
  fun `given a pinned Build Tools API published differently when upgraded then it fails`() {
    source.fakeNativeRelease(DEV, base = nativeDefault)
    val release = source.nativeReleases.getValue(nativeDefault)
    source.nativeReleases[nativeDefault] =
      release.copy(btapiSha256 = release.btapiSha256.mapValues { "0".repeat(64) })

    assertThat(
      assertThrows(UpgradeException::class.java) {
        upgrade.planNative(DEV, listOf(nativeDefault))
      },
    ).hasMessageThat().contains("KOTLIN_NATIVE_BTAPI pins")
  }

  @Test
  fun `given a dry run when upgraded then the changes are listed and nothing is written`() {
    source.fakeRelease("9.6.0", base = nativeDefault)
    val before = checkout.snapshot()
    val log = mutableListOf<String>()

    UpgradeKotlin.run(
      UpgradeKotlin.Options(version = "9.6.0", dryRun = true),
      upgrade,
    ) { log += it }

    assertThat(log).contains("would change ${Upgrade.VERSIONS}")
    assertThat(checkout.snapshot()).isEqualTo(before)
  }

  @Test
  fun `given a pinned release when emitting overrides then every pinned checksum is in it`() {
    val pins = Rewrites.currentPins(checkout.read(Upgrade.VERSIONS))
    // Kotlin/Native follows only if its tables pin the release.
    val native = Rewrites.nativePrebuilt(checkout.read(Upgrade.NATIVE))[current]

    val snippet = UpgradeKotlin.run(UpgradeKotlin.Options(emitOverrides = current), upgrade) {}

    assertThat(snippet).contains(
      "kotlin_release.kotlinc_version(\n    sha256 = \"${pins.compilerSha256}\",\n" +
        "    version = \"$current\",\n)\n",
    )
    assertThat(snippet).contains("kotlin_release.btapi_impl_version(\n    name = \"btapi_impl\",\n")
    for ((field, sha256) in pins.btapiImplSha256) {
      assertThat(snippet).contains("    ${field}_sha256 = \"$sha256\",\n")
    }
    for ((host, sha256) in native.orEmpty()) {
      assertThat(snippet).contains("        \"$host\": \"$sha256\",\n")
    }
    assertThat("kotlin_native_release.version(\n" in snippet).isEqualTo(native != null)
    assertThat(snippet.lines().count { "use_extension(" in it })
      .isEqualTo(if (native != null) 2 else 1)
    // The toolchains follow the configured compiler: the overrides register none.
    assertThat(snippet).doesNotContain("register_toolchains")
  }

  @Test
  fun `given a kept release when upgraded then its doc section names its language level`() {
    source.fakeRelease("9.1.0", base = nativeDefault)
    upgrade.write(upgrade.plan("9.1.0"))

    val doc = checkout.read(Upgrade.KMP_DOC)
    val level = Rewrites.languageLevel(current)
    assertThat(doc).contains("```starlark\n${upgrade.overrides(current)}```\n")
    assertThat(doc)
      .contains("compiles at version $level, the one of Kotlin $current, instead of 9.1,")
    assertThat(doc).doesNotContain("register_toolchains")
    assertThat(upgrade.plan("9.1.0", listOf(current))).isEmpty()
  }

  @Test
  fun `given a release published with other checksums when emitting overrides then it fails`() {
    val release = source.releases.getValue(current)
    source.releases[current] = release.copy(compilerSha256 = "0".repeat(64))

    assertThat(assertThrows(UpgradeException::class.java) { upgrade.overrides(current) })
      .hasMessageThat()
      .contains("versions.bzl pins other checksums")
  }

  @Test
  fun `given command lines when parsed then only the contract flags are accepted`() {
    assertThat(
      UpgradeKotlin.Options.parse(
        listOf("--version", "9.1.0", "--keep", "2.4.21", "--keep", "2.4.20"),
      ),
    ).isEqualTo(UpgradeKotlin.Options(version = "9.1.0", keep = listOf("2.4.21", "2.4.20")))
    assertThat(
      UpgradeKotlin.Options.parse(listOf("--dry-run", "--version", "9.1.0")).dryRun,
    ).isTrue()
    assertThat(UpgradeKotlin.Options.parse(listOf("--emit-overrides", "2.4.21")).emitOverrides)
      .isEqualTo("2.4.21")
    assertThat(
      UpgradeKotlin.Options.parse(
        listOf("--native-version", DEV, "--keep", "2.4.21", "--dry-run"),
      ),
    ).isEqualTo(
      UpgradeKotlin.Options(nativeVersion = DEV, keep = listOf("2.4.21"), dryRun = true),
    )
    for (
    args in listOf(
      emptyList(),
      listOf("--version"),
      listOf("--version", "--dry-run"),
      listOf("--version", "9.1.0", "--emit-overrides", "2.4.21"),
      listOf("--emit-overrides", "2.4.21", "--keep", "2.4.20"),
      listOf("--emit-toolchain", "2.4.21"),
      listOf("--version", "9.1.0", "--ksp-version", "2.3.14"),
      listOf("--native-version"),
      listOf("--native-version", DEV, "--version", "9.1.0"),
      listOf("--native-version", DEV, "--emit-overrides", "2.4.21"),
    )
    ) {
      assertThrows(
        args.toString(),
        UpgradeException::class.java,
      ) { UpgradeKotlin.Options.parse(args) }
    }
    assertThrows(UpgradeException::class.java) { upgrade.plan("latest") }
    assertThrows(UpgradeException::class.java) { upgrade.planNative("2.5.20-dev-") }
  }

  @Test
  fun `given a dry run when Kotlin Native alone is upgraded then nothing is written`() {
    source.fakeNativeRelease(DEV, base = nativeDefault)
    val before = checkout.snapshot()
    val log = mutableListOf<String>()

    UpgradeKotlin.run(
      UpgradeKotlin.Options(nativeVersion = DEV, keep = listOf(nativeDefault), dryRun = true),
      upgrade,
    ) { log += it }

    assertThat(log)
      .containsExactly(
        "would change ${Upgrade.KMP_DOC}",
        "would change ${Upgrade.NATIVE}",
        "would change ${Upgrade.KONAN_TESTDATA}",
      ).inOrder()
    assertThat(checkout.snapshot()).isEqualTo(before)
  }

  @Test
  fun `given a write when it succeeds then no staged file is left and permissions are kept`() {
    source.fakeRelease("9.7.0", base = nativeDefault)
    val changes = upgrade.plan("9.7.0")
    val toolchains = checkout.root.resolve(Upgrade.TOOLCHAINS)
    Files.setPosixFilePermissions(toolchains, PosixFilePermissions.fromString("rwxr-x---"))

    upgrade.write(changes)

    changes.forEach { (path, content) -> assertThat(checkout.read(path)).isEqualTo(content) }
    assertThat(PosixFilePermissions.toString(Files.getPosixFilePermissions(toolchains)))
      .isEqualTo("rwxr-x---")
    assertThat(checkout.temporaries()).isEmpty()
  }

  @Test
  fun `given a replacement failing midway when written then the replaced files are restored`() {
    source.fakeRelease("9.7.0", base = nativeDefault)
    val changes = upgrade.plan("9.7.0")
    val before = checkout.snapshot()
    var calls = 0
    val failing =
      Upgrade(checkout.root, source) { staged, file ->
        if (++calls == 3) throw IOException("disk full")
        Upgrade.FileReplacer.ATOMIC.replace(staged, file)
      }

    val error = assertThrows(UpgradeException::class.java) { failing.write(changes) }
    assertThat(error).hasMessageThat().isEqualTo(
      "cannot replace ${changes.keys.sorted()[2]}: IOException: disk full; " +
        "the files already replaced were restored",
    )
    assertThat(error.partial).isFalse()
    // Two replacements, the failed one, and the two restorations.
    assertThat(calls).isEqualTo(5)
    assertThat(checkout.snapshot()).isEqualTo(before)
    assertThat(checkout.temporaries()).isEmpty()
  }

  @Test
  fun `given a restoration failing too when written then the error names the backups`() {
    source.fakeRelease("9.7.0", base = nativeDefault)
    val changes = upgrade.plan("9.7.0")
    val before = checkout.snapshot()
    var calls = 0
    val failing =
      Upgrade(checkout.root, source) { staged, file ->
        if (++calls >= 3) throw IOException("disk full")
        Upgrade.FileReplacer.ATOMIC.replace(staged, file)
      }

    val error = assertThrows(UpgradeException::class.java) { failing.write(changes) }
    val replaced = changes.keys.sorted().take(2)
    assertThat(error.partial).isTrue()
    assertThat(error).hasMessageThat().contains("; could not restore ${replaced[0]} (original at ")
    assertThat(error).hasMessageThat().contains(", ${replaced[1]} (original at ")
    replaced.forEach { assertThat(checkout.read(it)).isEqualTo(changes[it]) }
    // Only the backups of the two files are left, next to them.
    val backups = checkout.temporaries()
    assertThat(
      backups.map {
        Files.readString(it)
      },
    ).containsExactlyElementsIn(replaced.map(before::get))
    backups.forEach { assertThat(error).hasMessageThat().contains("$it") }
    assertThat(checkout.unchanged()).containsAtLeastElementsIn(changes.keys - replaced.toSet())
  }

  @Test
  fun `given a file that cannot be staged when written then nothing is written`() {
    source.fakeRelease("9.7.0", base = nativeDefault)
    val changes = upgrade.plan("9.7.0")
    val before = checkout.snapshot()
    // The last file staged: the others are staged before it, and must be cleaned up.
    val directory = checkout.root.resolve(changes.keys.max()).parent
    assertThat(changes.keys.count { checkout.root.resolve(it).parent == directory }).isEqualTo(1)
    Files.setPosixFilePermissions(directory, PosixFilePermissions.fromString("r-xr-xr-x"))
    try {
      assertThat(assertThrows(UpgradeException::class.java) { upgrade.write(changes) })
        .hasMessageThat()
        .startsWith("cannot stage the changes next to their files: AccessDeniedException")
    } finally {
      Files.setPosixFilePermissions(directory, PosixFilePermissions.fromString("rwxr-xr-x"))
    }
    assertThat(checkout.snapshot()).isEqualTo(before)
    assertThat(checkout.temporaries()).isEmpty()
  }

  private companion object {
    /** A fake Kotlin/Native dev build, newer than the pins of the checkout. */
    const val DEV = "9.1.20-dev-100"

    /** A fake Kotlin/Native dev build between the pins of the checkout and [DEV]. */
    const val OLDER_DEV = "9.1.20-dev-50"

    /** A fake release without a Kotlin/Native Build Tools API. */
    const val OLD = "2.4.0"
  }
}

/** A temporary copy of the files of this checkout the tool reads and writes. */
class TestCheckout {
  val root: Path = Files.createTempDirectory("upgrade_kotlin")
  private val original: Map<String, String>

  init {
    for (path in FILES) {
      val file = root.resolve(path)
      Files.createDirectories(file.parent)
      Files.writeString(file, Files.readString(runfile(COPIES[path] ?: path)))
    }
    // The fixtures follow the release of the checkout, as the examples do.
    val current = Rewrites.currentRelease(read(Upgrade.VERSIONS))
    for (module in listOf(COMPOSE_MODULE, DAGGER_MODULE)) {
      Files.writeString(
        root.resolve(module),
        Rewrites.rewriteKotlinArtifacts(read(module), current),
      )
    }
    original = snapshot()
  }

  fun read(path: String): String = Files.readString(root.resolve(path))

  fun snapshot(): Map<String, String> = FILES.associateWith(::read)

  fun unchanged(): List<String> = FILES.filter { read(it) == original[it] }

  fun temporaries(): List<Path> =
    Files.walk(root).use { files ->
      files.filter { "${it.fileName}".endsWith(".tmp") }.sorted().toList()
    }

  companion object {
    const val COMPOSE_MODULE = "examples/jetpack_compose/MODULE.bazel"
    const val DAGGER_MODULE = "examples/dagger/MODULE.bazel"

    /**
     * The files a fixture stands in for: the examples are packages of their own, and docs/kmp.md
     * is also the name of a stardoc output.
     */
    private val COPIES =
      mapOf(
        COMPOSE_MODULE to "$TESTDATA/jetpack_compose_MODULE.bazel.txt",
        DAGGER_MODULE to "$TESTDATA/dagger_MODULE.bazel.txt",
        Upgrade.KMP_DOC to "$TESTDATA/kmp.md",
      )

    private const val TESTDATA = "src/test/kotlin/io/bazel/kotlin/upgrade/testdata"

    val FILES =
      listOf(
        Upgrade.VERSIONS,
        Upgrade.NATIVE,
        Upgrade.TARGETS,
        Upgrade.KONAN_TESTDATA,
        Upgrade.TOOLCHAINS,
        Upgrade.KOTLINC_OPTIONS_TEST,
        COMPOSE_MODULE,
        DAGGER_MODULE,
        Upgrade.KMP_DOC,
      )

    private fun runfile(path: String): Path =
      Paths.get(System.getenv("TEST_SRCDIR"), System.getenv("TEST_WORKSPACE"), path)
  }
}

/** Release metadata in memory: the releases a checkout pins, and fake ones. */
class FakeSource : ReleaseSource {
  val releases = mutableMapOf<String, KotlinRelease>()
  val nativeReleases = mutableMapOf<String, NativeRelease>()
  val konan = mutableMapOf<String, Map<String, String>>()
  val dependencies = mutableMapOf<String, String>()

  /** The releases whose metadata was read, in order. */
  val requests = mutableListOf<String>()

  override fun release(
    version: String,
    hosts: Collection<String>,
  ): KotlinRelease {
    requests += version
    return releases[version]
      ?: throw UpgradeException(
        "release v$version has no asset ${KotlinRelease.compilerAsset(version)}",
      )
  }

  override fun nativeRelease(
    version: String,
    hosts: Collection<String>,
  ): NativeRelease {
    requests += version
    return nativeReleases[version]
      ?: throw UpgradeException(
        "release v$version has no asset ${KotlinRelease.nativeAsset(version, hosts.first())}",
      )
  }

  override fun konanProperties(
    version: String,
    host: String,
    sha256: String,
  ): String {
    check(nativeReleases.getValue(version).prebuiltSha256[host] == sha256)
    return konan.getValue(version).getValue(host)
  }

  override fun dependencySha256(path: String): String =
    dependencies[path] ?: throw UpgradeException("GET $path.sha256: HTTP 404")

  /**
   * Adds a release with fake checksums whose distributions are the ones of the Kotlin/Native
   * release [base], with other user LLVMs if [newLlvm], edited by [edit] (exec host, text); its
   * Kotlin/Native release comes with it.
   */
  fun fakeRelease(
    version: String,
    base: String,
    newLlvm: Boolean = false,
    edit: (String, String) -> String = { _, text -> text },
  ): KotlinRelease =
    fakeJvmRelease(version, fakeNativeRelease(version, base, newLlvm, edit).prebuiltSha256)

  /**
   * Adds a release with fake checksums and no Kotlin/Native metadata, as one without a
   * Kotlin/Native Build Tools API is read: only the checksums of its distributions.
   */
  fun fakeJvmRelease(
    version: String,
    nativePrebuiltSha256: Map<String, String> =
      KONAN_HOSTS.keys.associateWith { fake("$version/$it") },
  ): KotlinRelease {
    val release =
      KotlinRelease(
        version = version,
        compilerSha256 = fake("$version/compiler"),
        buildToolsApiSha256 = fake("$version/build_tools_api"),
        btapiImplSha256 =
          KotlinRelease.BTAPI_IMPL_ARTIFACTS.keys.associateWith { fake("$version/$it") },
        nativePrebuiltSha256 = nativePrebuiltSha256,
      )
    releases[version] = release
    return release
  }

  /**
   * Adds a Kotlin/Native release, such as a dev build, with fake checksums whose distributions are
   * the ones of the Kotlin/Native release [base], as [fakeRelease] does.
   */
  fun fakeNativeRelease(
    version: String,
    base: String,
    newLlvm: Boolean = false,
    edit: (String, String) -> String = { _, text -> text },
  ): NativeRelease {
    val baseKonan = konan.getValue(base)
    val renames =
      if (!newLlvm) {
        emptyMap()
      } else {
        baseKonan.entries
          .associate { (host, text) ->
            val llvm = KonanProperties.parse(text).userLlvm(KONAN_HOSTS.getValue(host))
            llvm to llvm.replaceFirst(Regex("^llvm-\\d+-"), "llvm-99-")
          }
      }
    for (renamed in renames.values) {
      dependencies[Rewrites.llvmPath(renamed)] = fake("$renamed.tar.gz")
    }
    konan[version] =
      baseKonan.mapValues { (host, text) ->
        edit(host, renames.entries.fold(text) { acc, (from, to) -> acc.replace(from, to) })
      }
    val release =
      NativeRelease(
        version = version,
        prebuiltSha256 = baseKonan.keys.associateWith { fake("$version/$it") },
        btapiSha256 = KotlinRelease.NATIVE_BTAPI_ARTIFACTS.associateWith { fake("$version/$it") },
      )
    nativeReleases[version] = release
    return release
  }

  companion object {
    private val KONAN_HOSTS = mapOf("linux-x86_64" to "linux_x64", "macos-aarch64" to "macos_arm64")

    private fun fake(name: String) = Checksums.sha256(name.toByteArray())

    /**
     * The metadata of the releases [checkout] pins, as the checkout records it: the JVM releases
     * of the current release, the documented ones and the pinned Kotlin/Native releases that are
     * no dev builds, and the Kotlin/Native releases of the native tables, which move apart.
     */
    fun of(checkout: TestCheckout): FakeSource {
      val source = FakeSource()
      val versions = checkout.read(Upgrade.VERSIONS)
      val native = checkout.read(Upgrade.NATIVE)
      val current = Rewrites.currentRelease(versions)
      val documented = documentedReleases(checkout.read(Upgrade.KMP_DOC))
      val prebuilt = Rewrites.nativePrebuilt(native)
      val btapi = Rewrites.nativeBtapi(native)
      val jvmReleases =
        (listOf(current) + documented.keys + prebuilt.keys.filterNot(KotlinRelease::isDev))
          .distinct()
      for (release in jvmReleases) {
        val jvm =
          when (release) {
            current -> {
              Rewrites.currentPins(versions)
            }

            else -> {
              documented[release]
                ?: KotlinRelease(
                  version = release,
                  compilerSha256 = fake("$release/compiler"),
                  buildToolsApiSha256 = fake("$release/build_tools_api"),
                  btapiImplSha256 =
                    KotlinRelease.BTAPI_IMPL_ARTIFACTS.keys.associateWith { fake("$release/$it") },
                  nativePrebuiltSha256 = emptyMap(),
                )
            }
          }
        source.releases[release] = jvm.copy(nativePrebuiltSha256 = prebuilt[release].orEmpty())
      }
      for ((release, sha256) in prebuilt) {
        source.nativeReleases[release] = NativeRelease(release, sha256, btapi.getValue(release))
      }
      source.konan += konanTestdata(checkout.read(Upgrade.KONAN_TESTDATA))
      // The release train keeps the current release for Kotlin/Native once it has a Build Tools
      // API, also when the tables of this checkout pin a newer one alone.
      if (KotlinRelease.hasNativeBtapi(current) && current !in prebuilt) {
        val kept = source.fakeNativeRelease(current, base = Rewrites.nativeVersion(native))
        source.releases[current] =
          source.releases.getValue(current).copy(nativePrebuiltSha256 = kept.prebuiltSha256)
      }
      for (archive in Rewrites.nativeArchives(native).values) {
        source.dependencies[archive.path] = archive.sha256
      }
      return source
    }

    /** The JVM checksums of the older releases docs/kmp.md documents. */
    private fun documentedReleases(doc: String): Map<String, KotlinRelease> {
      val region = doc.substringAfter(Rewrites.DOC_BEGIN).substringBefore(Rewrites.DOC_END)
      return region.split("### Staying on Kotlin ").drop(1).associate { section ->
        val release = section.substringBefore('\n')
        val fields =
          Regex("^ {4}(\\w*?)_?sha256 = \"([0-9a-f]{64})\",$", RegexOption.MULTILINE)
            .findAll(section.substringBefore("kotlin_native_release"))
            .map { it.groupValues[1] to it.groupValues[2] }
            .toList()
        val compiler = fields.first { it.first == "" }.second
        release to
          KotlinRelease(
            version = release,
            compilerSha256 = compiler,
            buildToolsApiSha256 = fake("$release/build_tools_api"),
            btapiImplSha256 = fields.filter { it.first != "" }.toMap(),
            nativePrebuiltSha256 = emptyMap(),
          )
      }
    }

    /** KONAN_PROPERTIES of native_konan_properties.bzl: each release to each host's text. */
    private fun konanTestdata(testdata: String): Map<String, Map<String, String>> {
      val result = linkedMapOf<String, MutableMap<String, String>>()
      var release = ""
      var host: String? = null
      val text = StringBuilder()
      for (line in testdata.lines()) {
        val releaseMatch = Regex("^ {4}\"([^\"]+)\": \\{$").matchEntire(line)
        val hostMatch = Regex("^ {8}\"([^\"]+)\": \"\"\"\\\\$").matchEntire(line)
        when {
          host != null && line.startsWith("\"\"\"") -> {
            result.getOrPut(release, ::linkedMapOf)[host] = text.toString().replace("\\\\", "\\")
            host = null
          }

          host != null -> {
            text.append(line).append('\n')
          }

          releaseMatch != null -> {
            release = releaseMatch.groupValues[1]
          }

          hostMatch != null -> {
            host = hostMatch.groupValues[1]
            text.clear()
          }
        }
      }
      return result
    }
  }
}
