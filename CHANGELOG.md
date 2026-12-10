# Announcements and Notable Changes

| Date&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; | News                    |
|:-----------------------------------------------------------------------------------------------------------------|-------------------------|
| Nov 24, 2026 | Experimental Kotlin/Native and Kotlin Multiplatform support (#1682), on Linux x86_64 and macOS arm64 hosts: the rules `kt_native_library`, `kt_native_binary`, `kt_native_test`, `kt_native_xctest_library`, whose tests rules_apple's `ios_unit_test` runs in the iOS simulator, `kt_native_framework` and `kt_klib_import` (`//kotlin:native.bzl`); `kt_multiplatform_library`, declared along the default hierarchy of Kotlin Multiplatform, and along its `aliases` for the platforms that no group of the hierarchy gathers, with the compiler options (`opts`) and the JVM and Android `resources` of a group, a platform or an alias next to its `srcs` and `deps`, `kt_multiplatform_test`, which declares its tests the same way and runs the common ones on every platform the host can run, with no platform flag: the JVM, Android as a local test, whose deps select their Android variants (`//kotlin/settings:android`), the konan target of the host and, with `ios_unit_test` as its `ios_test_rule`, the iOS simulator, and `kt_jvm_ksp_sources` and `kt_native_ksp_sources` (`//kotlin:kmp.bzl`); and the `kotlin_native` and `kmp_maven` module extensions; `kmp_maven` resolves the Maven libraries once, into `MODULE.bazel.lock`, with Bazel 8.5 or newer. Kotlin/Native is pinned apart from the JVM compiler, to the dev build `2.5.20-dev-7220`, whose klibs compile through the Kotlin Build Tools API (`//kotlin/settings:experimental_native_build_tools_api`); the rules need a Kotlin/Native release with that API, 2.5.20-dev-4986 or newer. Compilation avoidance: a `kt_jvm_library` or `kt_android_library` with `kmp_fragments` emits an ABI jar when the toolchain enables `experimental_use_abi_jars`, and `//kotlin/settings:experimental_native_header_klibs` makes `kt_native_library` write header klibs. `//kotlin/settings:experimental_native_static_caches` compiles the native code of each library once, into a static cache that the Kotlin/Native links read instead of compiling every klib again; with `//kotlin/settings:experimental_native_optimized_static_caches` as well, a link with `-opt` reads caches of optimized code, and gives up optimizing across the cached libraries. `//kotlin/settings:experimental_native_persistent_workers` runs the klib compilations and the cache actions in persistent workers, which keep the compiler loaded between actions. See [docs/kmp.md](docs/kmp.md), [docs/kmp_dependencies.md](docs/kmp_dependencies.md) and [CompileAvoidance.md](CompileAvoidance.md#kotlin-multiplatform) |
|  | Apple `kt_native_binary` and `kt_native_test` links with `link_opts = ["-g"]` emit a reproducible `.kexe.dSYM` as a default output and runfile. |
|  | Kotlin/Native links fail by default when klibs declare duplicate top-level signatures; set `experimental_native_duplicate_declarations=warning` to keep warning behavior; a link that tolerates duplicates, or accepts two klibs of one `unique_name` with `-Xklib-duplicated-unique-name-strategy` in its `link_opts`, reads no static cache. The launcher follows konanc's report of two klibs of one `unique_name` with a hint that names the remedies: one `kmp_maven.install` per link, with a higher version among its `artifacts`; `substitutions` replaces a library by another one and forces no version. |
|  | Kotlin/Native links also fail by default on partial linkage issues. Set `experimental_native_partial_linkage=warning` for warnings, or override the level in `link_opts`; the launcher appends a hint with dependency remedies. |
|  | With static caches enabled, Kotlin/Native links fail at analysis when `link_opts` set a cache-flavor option. Add `kt_native_static_cache_incompatible` to one linking rule to compile that link without caches. |
|  | `kt_multiplatform_test` compiles its sources in a testonly `kt_multiplatform_library`, `<name>_lib`, and runs each platform library with a runner that has no sources. `kt_native_test` and `kt_native_xctest_library` run the tests of the `kt_native_library` targets in their `test_libraries`, and `kt_native_library` takes `associates`, so a custom test is the same library with other runners: see [docs/kmp.md](docs/kmp.md#writing-a-custom-test-runner). |
| Nov 17, 2026 | A toolchain that sets no `api_version`/`language_version` follows the configured compiler release, so a `kotlinc_version` of an older release compiles at its own major and minor version; explicit values are kept. `scripts/upgrade_kotlin.sh` upgrades the Kotlin release, or Kotlin/Native alone, from the release metadata: see [docs/upgrading_kotlin.md](docs/upgrading_kotlin.md) |
| Oct 19, 2026 | The Build Tools API implementation record requires the checksum of `kotlin-tooling-core`: custom `btapi_impl_version` records must add `tooling_core_sha256` |
| Mar 6, 2026 | Drop support for Java 8 |
| May 26, 2022  | Released version [v1.6.0-RC-2](https://github.com/bazelbuild/rules_kotlin/releases/tag/v1.6.0-RC-2). |
| April 27, 2022  | Released version [1.6.0-RC1](https://github.com/bazelbuild/rules_kotlin/releases/tag/1.6.0-RC-1). |
| Feb 2, 2022  | Released version [1.5.0](https://github.com/bazelbuild/rules_kotlin/releases/tag/v1.5.0). |
| Oct 01, 2021 | Released version [1.5.0-beta-4](https://github.com/bazelbuild/rules_kotlin/releases/tag/v1.5.0-beta-4). |
| Jul 27, 2021 | Released version [1.5.0-beta-3](https://github.com/bazelbuild/rules_kotlin/releases/tag/v1.5.0-beta-3). |
| Jul 13, 2021 | Released version [1.5.0-beta-2](https://github.com/bazelbuild/rules_kotlin/releases/tag/v1.5.0-beta-2). |
| Dec 30, 2020 | Released version [1.5.0-alpha-2](https://github.com/bazelbuild/rules_kotlin/releases/tag/v1.5.0-alpha-2). |
| Dec 3, 2020  | Released version [1.5.0-alpha-1](https://github.com/bazelbuild/rules_kotlin/releases/tag/v1.5.0-alpha-1). |
| Nov 16, 2020 | Released version [1.4.0-rc4](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.4.0-rc4). |
| May 9, 2020  | Released version [1.4.0-rc3](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.4.0-rc3). |
| May 7, 2020  | Released version [1.4.0-rc2](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.4.0-rc2). |
| May 1, 2020  | Released version [1.4.0-rc1](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.4.0-rc1). |
| Apr 28, 2020 | Fix missing plugin inputs (#318) |
| Apr 7, 2020  | Fix non-reproducible archives (hermeticity, helps remote builds) (#304) |
| Apr 6, 2020  | Support for Kotlin compiler plugins via the kt_compiler_plugin (#308) |
| Apr 3, 2020  | Correctness and hermeticity fixes (#298) |
| Mar 2, 2020  | Performance and correctness fixes (#291) |
| Feb 28, 2020 | Performance fixes (#292) |
| Feb 24, 2020 | Performance fixes and code cleanup (#287, #288) |
| Feb 24, 2020 | Filter non-kotlin code out of generated sources (#263) |
| Feb 18, 2020 | Only propagate srcjar if it isn't the default empty jar added by intellij aspect (#276) |
| Feb 18, 2020 | Requires release binary for regular use, or special instructions for local development use (#279 |
| Feb 14, 2020 | Allow resources to be in a kotlin directory (#268) |
| Feb 9, 2020  | Released version [1.3.0](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.3.0). (No changes from `legacy-1.3.0-rc4`) | 
| Jan 15, 2020 | Add InteliiJ aspect info (Improved intellij support) (#242) |
| Jan 15, 2019 | Released version [1.3.0-rc4](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.3.0-rc4). | 
| Jan 15, 2019 | Bug fixes and tweaks (#255, #257). | 
| Dec 6, 2019  | Released version [1.3.0-rc3](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.3.0-rc3). | 
| Dec 6, 2019  | Add support for later java versions as target platforms (#236). | 
| Dec 5, 2019  | Released version [1.3.0-rc2](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.3.0-rc2). | 
| Dec 5, 2019  | Fix for problem with jdeps generation (#235). | 
| Oct 29, 2019 | Released version [1.3.0-rc1](https://github.com/bazelbuild/rules_kotlin/releases/tag/legacy-1.3.0-rc1). | 
| Oct 28, 2019 | Fix various regressions (#217, #221, #222).  | 
| Oct 28, 2019 | Improve file handling for maven-packaged JS jars in `kt_js_import()` (#223).  | 
| Oct 15, 2019 | Infer the test class from the test name in `kt_jvm_unit_test()` (#209).  | 
| Oct 5, 2019  | [cgruber/rules_kotlin](github.com/cgruber/rules_kotlin) upstreamed into this repository.  | 
| Oct 2, 2019  | Fixes to bazel 1.0.0 (as of rc4). Release (cgruber) `legacy_modded-1_0_0-01` | 
| Oct 2, 2019  | NOTE: (cgruber) `legacy_modded-1_0_0-01` will be the last release on this fork, prior to upstreaming to github.com/bazelbuild/rules_kotlin.  For any further releases after this one, please look at that repository. | 
| Oct 2, 2019  | Fixes to bazel 1.0.0 (as of rc4). Release (cgruber) `legacy_modded-1_0_0-01` | 
| Sep 27, 2019 | Fixes to support latest versions and bring upstream in, release (cgruber) `legacy_modded-0_29_0-01` | 
| Jun 20, 2019 | Fix to support 0.27.0 and release of (cgruber) `legacy_modded-0_26_1-02`<br>Serious reconsideration of the version naming scheme... | 
| Jun 12, 2019 | Kotlin 1.3 support, and release of (cgruber) `legacy_modded-0_26_1-01` | 
| Jun 11, 2019 | Fix to kotlin worker to allow modern dagger to be used in kapt. (worker was leaking its dagger dep) | 
| May 17, 2019 | More changes from upstream (mostly fixes for bazel version bump) and releases from the fork | 
| Apr 1, 2019  | [Roadmap](https://github.com/bazelbuild/rules_kotlin/blob/master/ROADMAP.md) for rules_kotlin published by the Google team.  The `cgruber` fork will continue until the legacy branch in the parent repo can be updated (or no one needs the fork) | 
| Feb 20, 2019 | [Future directions](https://github.com/bazelbuild/rules_kotlin/issues/174) of rules_kotlin. | 
| Oct 24, 2018 | Christian Gruber forks the main kotlin rules repository, adding in two fixes. | 
| Aug 14, 2018 | Js support. No documentation yet but see the nested example workspace `examples/node`. | 
| Aug 14, 2018 | Android support. No documentation but it's a simple integration. see `kotlin/internal/jvm/android.bzl`. | 
| Jun 29, 2018 | The commits from this date forward are compatible with bazel `>=0.14`. JDK9 host issues were fixed as well some other deprecations. I recommend skipping `0.15.0` if you   are on a Mac.  | 
| May 25, 2018 | Test "friend" support. A single friend dep can be provided to `kt_jvm_test` which allows the test to access internal members of the module under test. | 
| Feb 15, 2018 | Toolchains for the JVM rules. Currently this allow tweaking The JVM target (bytecode level), API and Language levels. Coroutines, enabled by default. | 
| Feb 9, 2018  | Annotation processing (kapt) support
| Feb 5, 2018  | JVM rule name change:</b> the prefix has changed from `kotlin_` to `kt_jvm_`.

For fixes and more detail, please view the [list of pull requests](https://github.com/bazelbuild/rules_kotlin/pulls?q=is%3Apr+is%3Aclosed).
