# Branch map: Kotlin/Native and Kotlin Multiplatform in rules_kotlin

Snapshot: `31f41e36` (2026-12-11). It covers 73 commits, from `09145518` to `31f41e36`, on top of upstream master `239007ef`
("Add Kover code coverage support (#1831)"). Together they touch 334 files: 284 added and 50 upstream files modified/deleted/renamed.
`scripts/scope.sh` marks with `*` every commit of the range that this map does not list yet. Facts
below are as of the snapshot, and commit messages can be stale. Check a detail against the code before relying on it.

## Purpose

The `kmp` branch of `JetBrains/rules_kotlin` (remote `origin`) branches from master at `239007ef`. At the snapshot that
commit was also the tip of `bazel-contrib/rules_kotlin` master (remote `upstream`). The work goes in this order:

1. **Kotlin/Native first.** Toolchains per exec host and konan target, klib compilation, linking of binaries, tests and
   static Apple frameworks, all in hermetic, path-mapped and reproducible actions.
2. **Kotlin Multiplatform on top.** One module compiled for the JVM, Android and konan targets as K2 fragments, plus
   Maven KMP dependencies, KSP, compile avoidance and the Android and iOS app integration.
3. **Support the two need.** Kotlin release upgrades (Kotlin/Native is pinned apart from the JVM compiler, to a release
   with a Build Tools API), language levels that Kotlin 2.5 accepts, docs, CI and examples.

Nothing of the branch is released: no tag contains `09145518`. `CHANGELOG.md` holds two entries for the whole branch
(`81e7457e`). One covers the Kotlin/Native and KMP support and cites #1682; the other covers the language levels and the
upgrade script.

## Commit ledger (oldest first)

1. `09145518` Kotlin/Native support (prototype): kt_native_library + kt_native_binary
   - Christian Jackson-Gruber's prototype: shell konanc launchers, `KtNativeInfo` and a client-detected konan repository.
   - Its files mostly still exist (`library.bzl`, `binary.bzl`, `providers.bzl`, `toolchains.bzl`, `native.bzl`,
     `native_compiler.bzl`, `examples/native`), but their content was rewritten below. The two launcher scripts are deleted.
2. `31ec8026` Align Kotlin/Native prototype with current repository state
   - sha256 pins and release packaging (`kotlin/internal/native` pkg, `MODULE.release.bazel`).
   - `KOTLIN_NATIVE_VERSION` derived from the JVM release was later superseded by `c3bf80aa`.
3. `e9d49f25` Harden the Kotlin/Native toolchain for Linux and macOS exec hosts
   - `targets.bzl` (`KONAN_TARGETS`, `EXEC_HOSTS`) and the public `//kotlin/native/platforms` package (`<target>` and `is_<target>`).
   - The `kotlin_native.version`/`.targets` tags and per-host repositories exposing DirectoryInfo trees.
   - A fetch-time cross-check against konan.properties, and 7 generated toolchains `<host>_<target>` with `manual` impls.
   - `airplaneMode=true`, CI wiring and the exec bit in the upstream `BazelIntegrationTestBase.kt`.
4. `b5406adc` Replace the Kotlin/Native launchers with an in-process KonanLauncher
   - `KonanLauncher.kt`: a params file, scratch dirs it recreates and deletes, and exit codes 0/1/2.
   - The shared `klib.bzl` action with path mapping (`__EXECROOT__`) and `KtKlibInfo`, replacing `KtNativeInfo`.
   - `module_name` derived from the label, and `KtCompilerPluginInfo.embeddable_classpath` (upstream `providers.bzl`,
     `compiler_plugins.bzl`, `kapt.bzl`).
5. `8acd01fb` Link Kotlin/Native binaries, tests and frameworks in two steps
   - The srcs compile to a private klib, which the link takes with `-Xinclude`.
   - Adds `kt_native_test` (associates as friends, `-generate-test-runner`) and `kt_native_framework` (static, `bundle_id`).
   - Also `link.bzl`, `repro_check.sh`, and qemu for `linux_arm64` on a Linux host.
6. `3e4cadb3` Compile Kotlin Multiplatform source sets for native, JVM and Android
   - K2 fragment flags (`fragments.bzl`), `absoluteFragmentSources` in the upstream `BtapiTaskExecutor.kt`, and `examples/kmp`.
   - Its source-set API (`kt_source_set`, `source_sets`, `common_*`, `<name>_common`, `<name>_<group>`) is gone,
     removed by `3dcd5e18` and `5c535ad3`.
7. `e0f1b4c7` Resolve Kotlin Multiplatform Maven dependencies and import klibs
   - `//kotlin/settings:kotlin_platform_type` with `kt_native_transition`, and the `native`/`native_<t>` config_settings.
   - `kt_klib_import`, and the `kmp_maven` extension: a manifest pinned by bazel-kmp-resolver through `@<hub>//pin`.
     The manifest and the pin target are gone since `ff081aa8`.
   - `docs/kmp_dependencies.md`.
   - Its message calls bazel-kmp-resolver 0.4.0 unpublished, but the commit pins it (`KMP_RESOLVER_SHA256` in
     `kmp_maven_impl.bzl`), and `docs/kmp_dependencies.md` says pinning needs nothing set.
8. `40ac648e` Expose the files of a Kotlin/Native framework as the framework_files output group
   - Added for rules_apple's `apple_static_framework_import`.
9. `ad0b64de` Add a Kotlin Multiplatform app example with an Android and an iOS app
   - `examples/kmp_app`: needs Bazel 8 and runs on macOS CI.
10. `523a1fe8` Document the Kotlin/Native and Kotlin Multiplatform rules
    - Stardoc of `native.bzl`/`kmp.bzl` in `docs/kotlin.md`, and `docs/kmp.md`.
    - The rules_android bzl_library visibility patch (`third_party/`, applied through a root-module override for the docs only).
11. `69659154` Report the instrumented files of kt_android_library once, with its source sets
    - A coverage fix in the upstream `kt_android_library_impl.bzl` (conflicting baseline coverage on Bazel 8).
12. `706fca24` Port a Compose Multiplatform app to the KMP rules
    - kmp_maven: `redirect` variants, `extra_dependencies`, and hub variant names `<lib>.<platform>`.
    - `transitive_exports` on `kt_native_framework`, `exports` of any JavaInfo in the upstream `kt_jvm_import`, and
      `KOTLIN_NATIVE_LLVM` per release (one row, of the default release, since `a16db5c5`).
    - Its source sets in `runtime_deps` and the `kt_source_set` JavaInfo are gone.
13. `9b3bb81c` Run KSP as a separate action for the KMP source sets, extend kmp_maven
    - `kt_jvm_ksp_sources`/`kt_native_ksp_sources` (`ksp.bzl`, `ksp_run.sh`, with the declared `generated` outputs validated).
    - kmp_maven `ignore_published_checksums` and `excluded_artifacts`.
14. `3dcd5e18` Replace kt_source_set with fragments derived from per-platform srcs
    - `derive.bzl`, the internal `kt_kmp_fragment`/`KtFragmentInfo`, and `kmp_fragments` on the libraries only.
    - Deleted `examples/kmp/explicit`. Its macro shape was replaced by `5c535ad3`.
15. `6c3ed718` Compile KMP dependents against ABI jars and Kotlin/Native header klibs
    - `experimental_native_header_klibs`, `KtKlibInfo.compile_klib`/`transitive_compile_klibs`, and the tag `kt_native_header_klib_incompatible`.
    - The `CompileAvoidance.md` section and `compile_avoidance_test`.
    - It turned ABI jars on by default for fragment libraries; `69f76b99` gated them behind `experimental_use_abi_jars`.
16. `99b1d312` Automate Kotlin release upgrades
    - `scripts/upgrade_kotlin.sh`, `src/main/kotlin/io/bazel/kotlin/upgrade` and `docs/upgrading_kotlin.md`.
    - Its tool kept the release of the JVM compiler pinned for Kotlin/Native; `a16db5c5` ended that.
    - `language_level.bzl`: language and API versions default to the compiler release (`toolchains.bzl`, CLI `BUILD.bazel`),
      reading `KOTLINC_VERSION` in `version.bzl` of the compiler repo (`compiler.bzl`).
    - Generated regions in the docs.
17. `b79daca7` Move the examples to language and API version 2.3
    - Upstream `examples/android/bzl`, `examples/dagger`, `examples/deps/bzl`: Kotlin 2.5 drops 2.0 and 2.1.
    - dagger moves to kotlin-metadata-jvm 2.4.21.
18. `69f76b99` Gate KMP JVM and Android ABI jars behind experimental_use_abi_jars
    - Compile avoidance is opt-in on every platform, as for standalone libraries.
19. `42970f63` Add <name>.fragments target printing derived KMP fragment graph
    - `kt_kmp_fragments_graph` and `format_fragments`.
20. `1e3c123d` `kt_multiplatform_library` now takes the lists it prepends to every platform as `srcs`, `deps`, ...
    - Adds the `srcs`, `deps`, `exports` and `plugins` of the macro, which every platform gets
      (`multiplatform_common_test.bzl`). `5c535ad3` makes them the `common` lists of the hierarchy.
    - The commit it fixed up is already folded into it, so no `common_*` macro parameter exists in the history. Still, its
      subject and body describe a rename from them, and its "Left out" about folding is stale.
21. `5c535ad3` Declare kt_multiplatform_library along the default KMP hierarchy
    - `platforms`, `<attr>_<qualifier>` lists, `hierarchy.bzl` (`DEFAULT_HIERARCHY`) and `declaration.bzl` (`parse_declaration`).
    - Fragments are named by owner (`common`, `jvm-native`, `apple`, ...), and `KtFragmentInfo.rank`. `262e0f73` replaced
      the fragments of shared labels with aliases.
22. `c3bf80aa` Compile Kotlin/Native klibs through the Build Tools API
    - `experimental_native_build_tools_api` (on by default) and `BtapiKlibCompiler.kt`.
    - `KOTLIN_NATIVE_VERSION` is a literal, `2.5.20-dev-5696` in this commit (the JVM compiler stays 2.4.21), with
      `KOTLIN_NATIVE_BTAPI`, `btapi_sha256` and `upgrade_kotlin.sh upgrade-native`.
    - It also pinned Kotlin/Native 2.4.21 and compiled a release without a Build Tools API runtime with konanc; both are
      gone since `a16db5c5`, which moved the pin.
23. `074283b0` Build and run a Kotlin/Native program with each of its build settings in an integration test
    - `//src/test/integration:native_compilation_modes_test`.
24. `39f8e07c` Build the tools of a Kotlin/Native target for the JVM and fail analysis on inputs konanc and KSP cannot take
    - `kotlin_platform_type` gets `scope = "target"`, and `kt_jvm_tool_transition` goes on the upstream `kt_compiler_plugin`,
      `kt_plugin_cfg` and `kt_ksp_plugin`.
    - Analysis errors for KSP option separators, a source-less binary or framework, and framework names starting with a digit.
25. `212eac0a` Adjust the Kotlin/Native and KMP API after exercising it in scenarios
    - `data` on the native binary and test, and `kt_native_test` links for any staged target.
    - The alias selects on `//kotlin/native/platforms:native`.
    - Removed `KtKlibInfo.cc_info`/`platform`/`module_name` and `kt_klib_import.module_name`, plus the diagnostics for
      never-released macro shapes. Has the "Kept" list (below).
26. `c6263b2b` Trim the comments of the Kotlin/Native and Multiplatform rules that restate code or docs
    - Comments now only give reasons. Docs, Args and Returns stay.
27. `81e7457e` Bring the Kotlin/Native and Kotlin Multiplatform docs in line with the rules and examples
    - Docs match the code, and the CHANGELOG is collapsed to two net entries.
28. `262e0f73` Declare the fragments of a multiplatform library per group and alias, refined by their platforms
    - `qualifiers.bzl`: `resolve_qualifiers` (the targeted nodes and the aliases, `above`, `of_platform`) and `direct`.
    - The order of the Kotlin Toolchain (Amper's `FragmentSeed.compareTo`): the hierarchy first, then a strict subset of
      platforms. An alias of the platforms of a node or of another alias fails.
    - `hierarchy.bzl` exports `name_error`.
    - `parse_declaration(aliases = ...)`, `<attr>_<alias>` lists, and `platform_list` over `qualifiers.of_platform`, which
      keeps a label once when an alias and a group that overlap both list it.
    - `kt_multiplatform_library(aliases = {...})`. `derive_fragments(qualifier_srcs, qualifiers)` makes one fragment per
      group or alias with sources, and `refines` come from `qualifiers.above`.
    - A source in two lists, neither above the other, fails with the list or the alias to move it to.
    - `derive.bzl` moved to the `:multiplatform` `bzl_library`, and `fragment.bzl` has its own default name.
    - `examples/kmp` declares `non_android` as an alias. It is the first step of porting Kotlin Toolchain features.
29. `44996cf1` exclude .junie dir from git
    - `.gitignore` ignores `.junie`, where the plans are: they stay local.
30. `42b1225c` add skill for contributing to `kmp` branch
    - Tracks this skill on the branch, under `.agents/skills/kmp-branch-scope`: `SKILL.md`, this map, `delivery.md` and
      `scripts/scope.sh`.
31. `a926cb0e` Add kt_multiplatform_test, which declares the tests of a multiplatform library along its hierarchy
    - `kotlin/internal/kmp/test.bzl`: `kt_multiplatform_test(library, platforms, aliases, srcs, deps, plugins, jvm, android,
      native)`, declared as the library is. It declares `<name>_jvm` (`kt_jvm_test`), `<name>_android`
      (`kt_android_local_test`), `<name>_native` (`kt_native_test`), the private, testonly `<name>_fragment_<f>`,
      `<name>.fragments` and a `test_suite` `<name>`.
    - The test of a platform compiles test fragments only, named after their qualifiers, with `associates` set to
      `<library>_<platform>`, the target next to the alias. `derive_fragments` is used as it was.
    - `kmp_fragments` on `kt_jvm_test`, `kt_android_local_test` (`attrs.test_kmp_fragments_attr`; the leaf is `android`) and
      `kt_native_test`. `link_native(fragments = ...)` compiles the private klib when the srcs or the fragments have
      sources, and `kt_native_test` fails only when neither has one.
    - `MultiplatformTestSuite` (`//src/main/kotlin:kmp_test_suite`): the default `test_class` of the JVM and Android tests,
      a JUnit 4 suite of the test classes of the jar that `-Drules_kotlin.kmp.test_jar` names. It compiles against the
      `TestRunner_deploy.jar` of Bazel, and fails without the property, the jar or a test class. A `test_class`, or another
      `main_class`, turns it off.
    - `parse_declaration(attrs = ..., kind = ...)`, `TEST_QUALIFIED_ATTRS` and `sourceless_error`. `exports` fails for a test,
      and so do `associates` in a dict and a listed platform without sources (`tests_error`).
    - `multiplatform.bzl` exports `label_formatter`, `declare_fragments`, `leaf_fragments`, `konan_target_selects` and
      `konan_targets_compatible_with`. The library macro declares what it declared.
    - First touch of `kt_jvm_test.bzl` and `kt_android_local_test.bzl`. The rules_android patch also makes the `bzl_library`
      of `android_local_test` public, for the docs.
    - `examples/kmp` has `//tests:shared_test`, and `greetingFrom` of `//shared` is `internal`. It is the second step of
      porting Kotlin Toolchain features.
    - Since `31f41e36` the test of a platform compiles nothing: the test fragments, the associate and
      `<name>.fragments` are those of `<name>_lib`, and no test rule has `kmp_fragments`.
32. `4837d476` Record kt_multiplatform_test and the two commits before it in the branch map of the scope skill
    - This map up to `a926cb0e`. An update of the map is a commit of its own since `42b1225c` tracks the skill.
33. `e616b3ba` Run Android local tests and iOS simulator tests from kt_multiplatform_test
    - `//kotlin/settings:android`, a public `config_setting_group`: `kotlin_platform_type = jvm` with an Android platform
      or with `android_host_hybrid_mode` of rules_android, which `android_local_test` sets. The alias of the library and
      the `kmp_maven` aliases select on it, so a `kt_android_local_test` gets the Android variants on the host.
      `kt_jvm_tool_transition` resets the hybrid mode too.
    - `compile.bzl` does not call `coverage_common.instrumented_files_info` for a `kt_android_local_test`: on Bazel 8 it
      conflicted with the baseline coverage action of rules_android.
    - `kt_native_xctest_library` (`xctest.bzl`, `XCTestLauncher.kt`, `XCTestShim.m`): the tests link into a static
      library, `_kt_native/<name>/lib<id>.a`, which a `CcInfo` provides with an XCTest case compiled by `cc_common`.
      rules_apple's `ios_unit_test` bundles it and runs the Kotlin tests in the process of the test. The symbols are
      named after the package and the name of the target, so one bundle takes several libraries.
    - `kt_multiplatform_test(ios = ..., ios_test_rule = ...)`: the iOS targets leave `<name>_native` for `<name>_ios_lib`
      and `<name>_ios`, the test of the rule the caller passes. rules_kotlin does not depend on rules_apple; `rules_cc`
      is a `bazel_dep`.
    - `examples/kmp` runs an Android test, and `examples/kmp_app` tests `//shared` with the macro on the JVM, Android and
      the iOS simulator. `NativeXctestTest.kt` and `AndroidLocalTestCoverageTest.kt` in `src/test/integration`.
    - Since `31f41e36` `compile.bzl` calls `instrumented_files_info` for a `kt_android_local_test` again, and
      `<name>_ios_lib` takes the tests of `<name>_lib_native` in `test_libraries`.
34. `499989e0` Link the archive of kt_native_xctest_library lazily and take deps in ios of kt_multiplatform_test
    - Revises `e616b3ba`. Only the XCTest case of a `kt_native_xctest_library` is `alwayslink`: the archive holds the
      static libraries that the klibs embed, with repeated members (Skia in a Compose Multiplatform module), and all
      Kotlin code is one object file with the launcher that the XCTest case calls.
    - `ios = dict(deps = [...])` of `kt_multiplatform_test`: the other libraries of the test bundle, after
      `<name>_ios_lib`, a list or a `select()`. Any other type fails when the macro is called.
    - The reason was the migration of kotlinconf-app, which needed a rule that rewrote the `CcInfo` and a wrapper of
      `ios_unit_test` for FirebaseMessaging.
    - Since `31f41e36` the library also runs the tests of its `test_libraries`, still without `alwayslink`.
35. `6ea72ff0` Record the iOS and Android tests of kt_multiplatform_test and the lazy XCTest link in the branch map
    - This map up to `499989e0`, covering `4837d476`, `e616b3ba` and `499989e0`.
36. `b9da1fb9` Exercise kt_multiplatform_test fragments, Robolectric and iOS bundles in the KMP examples
    - Revises `a926cb0e`, `e616b3ba` and `499989e0`. `examples/kmp` expands `//tests:shared_test` with `non_android`, `native`,
      `apple` and `linux` test fragments, `kotlinx-coroutines-test`, Robolectric (`rules_robolectric` with the jars of
      `rules_android_maven`), fixtures (`resources` and `data`), and `//tests:filtered_test` (`jvm.test_class`, native
      `--ktest_filter`).
    - `examples/kmp_app` adds `jvmTest`, `androidUnitTest` and `iosTest` sources, `resources` and `env` to
      `//shared:shared_test`. Its note in `examples/kmp_app/README.md` that `kt_android_local_test` drops `env` was made
      stale by `5271895a`.
37. `72720477` Compile a single-platform kt_multiplatform_library or kt_multiplatform_test with one source list without fragments
    - Revises `5c535ad3`, `262e0f73` and `a926cb0e`. In `derive_fragments` (`derive.bzl`), when `platforms` has one platform,
      the leaf has no sources and one group alone has sources, `fragments` is empty and `leaf_srcs` gets that group's
      sources.
    - The target compiles without `kmp_fragments`, `-Xmulti-platform` or fragment flags, so on the JVM and Android it
      can use `.srcjar` sources, kapt and `kt_ksp_plugin`, while `expect`/`actual` need a second list with sources or a
      second platform. For `kt_multiplatform_test`, the test's own `platforms` decide.
38. `5271895a` Pass env and env_inherit to the process of kt_native_test and kt_android_local_test
    - `kt_native_test` gains `env` (`$(location)` over `data` and Make variables) and `env_inherit`, returning
      `RunEnvironmentInfo`.
    - `_process_stub` in the upstream `kt_android_local_test_impl.bzl` (first net touch against the base since `3dcd5e18`
      reverted earlier edits) returns `testing.TestEnvironment`, so a top-level `env` of `kt_multiplatform_test` reaches
      the JVM, Android and native tests.
39. `11d884cb` Run the tests of a shard and of --test_filter in kt_native_test
    - `kotlin/internal/native/TestLauncher.kt`, compiled as the last source of `kt_native_test` and set with
      `-e io.bazel.kotlin.native.test.main` next to `-generate-test-runner`.
    - Creates `TEST_SHARD_STATUS_FILE`, filters `GeneratedSuites.suites` by `TESTBRIDGE_TEST_ONLY` (`--test_filter`, a
      regex searched in `<suite name>#<test name>`, failing when invalid or unmatched), and deals the remaining tests to
      `TEST_SHARD_INDEX` of `TEST_TOTAL_SHARDS` before `testLauncherEntryPoint(args)`. A custom `-e` in `link_opts`
      overrides the launcher and gets neither sharding nor `--test_filter`.
40. `51844834` Run the iOS test of kt_multiplatform_test in one shard, and document env, shards and --test_filter
    - `_NOT_IOS_TEST_ATTRS = ["shard_count"]` in `kotlin/internal/kmp/test.bzl`: a top-level `shard_count` splits `_jvm`,
      `_android` and `_native` and is omitted from `<name>_ios` (whose `rules_apple` runner does not shard), while
      `ios = dict(shard_count = ...)` still reaches `<name>_ios`.
    - Documents `env`, `env_inherit`, `shard_count` and `--test_filter` (including why a `<class>#<method>` filter fails
      `<name>_ios` on a `test_suite`) in `test.bzl`, `kotlin/internal/native/test.bzl`, `docs/kmp.md` and `docs/kotlin.md`.
41. `c19dc221` Record single-platform fragment elision, test env, shards and --test_filter in the branch map
    - This map up to `51844834`, covering `6ea72ff0`, `b9da1fb9`, `72720477`, `5271895a`, `11d884cb` and `51844834`.
42. `4a3a89e6` Take opts and resources per group, platform and alias in kt_multiplatform_library and kt_multiplatform_test
    - Revises `5c535ad3`, `262e0f73` and `a926cb0e`, and the example fixtures of `b9da1fb9`. Both macros take `opts` and
      `resources`, and `opts_<qualifier>` / `resources_<qualifier>` for a group, a platform or an alias; a platform
      receives the lists of the qualifiers covering it, from `common` down.
    - `declaration.bzl`: `QUALIFIED_ATTRS` and `TEST_QUALIFIED_ATTRS` gain `opts` and `resources`. `_STRING_ATTRS`
      (`opts`): strings, neither normalized nor checked for repeats, and `platform_list` removes none. `_ATTR_NODES`
      (`resources` for `jvm` and `android`): a list of a qualifier that covers neither fails, before the check of a
      group without listed platforms; the message of a test names `data` of `native` and `resources` of `ios`.
      `_DERIVED_ATTRS` rejects `kmp_fragments` and `kmp_opts` by hand, as a keyword and in a dict.
    - `kmp_opts`, a string list on `kt_jvm_library`, `kt_android_library`, `kt_jvm_test` and `kt_android_local_test`
      (`attrs.test_kmp_attrs`, renamed from `test_kmp_fragments_attr`): `compile.bzl` passes it under
      `--kotlin_passthrough_flags`, after the options of the toolchain or of `kotlinc_opts` and before the fragment
      flags, and fails analysis for an entry that starts with `--`.
    - `multiplatform.bzl` and `test.bzl` fold the lists per platform (`_JVM_LISTS`, `_NATIVE_LISTS`): `kmp_opts` and
      `resources` on the JVM and Android targets, `opts` on the native ones, `<name>_ios_lib` of a test included, whose
      shared attributes of `native` are `link_opts` and `module_name` alone. `android_resources_error` fails the
      library macro for resources of an Android library that compiles no source.
    - `examples/kmp` opts in to an `ERROR`-level `@RequiresOptIn` annotation through `opts` and has one `resources`
      list in `//tests:shared_test`; `examples/kmp_app` passes `resources_jvm`. It is the third step of porting Kotlin
      Toolchain features.
43. `773efe01` Record opts and resources per qualifier of the multiplatform macros in the branch map
    - This map up to `4a3a89e6`, covering `c19dc221` and `4a3a89e6`.
44. `73246a89` Compile Kotlin/Native libraries into static caches that the links read, behind experimental_native_static_caches
    - Builds on `6c3ed718` (the cache action of a dependent reads compile klibs) and extends the modes test of
      `074283b0`. `//kotlin/settings:experimental_native_static_caches` (off): each `kt_native_library` and
      `kt_klib_import` below a linking rule compiles its klib into `<name>.kncache` (`KotlinNativeStaticCache`), and the
      links of `kt_native_binary`, `kt_native_test`, `kt_native_framework` and `kt_native_xctest_library` read the
      caches, with the system cache of the distribution.
    - `native_compiler.bzl`: `system_cache_<target>`, a filegroup over `klib/cache/<target>-gSTATIC-system` with
      `allow_empty`, outside `:home`. `toolchains.bzl`: the `system_cache` attribute and `static_caches`
      (`struct(dir, files)`, or `None` with the setting off, without files or with unstaged link dependencies).
      `targets.bzl`: `konan_system_cache` and `konan_cache_host`.
    - `cache.bzl`: `kt_native_cache_aspect` along `deps` and `exports`, with the toolchain optional, and
      `collect_caches`. `KtNativeCacheInfo` (`cached`, `caches`, `abi_caches`) in `providers.bzl`. The aspect is on
      `deps` of `LINK_ATTRS`, `exports` of the framework and `associates` of the test and the XCTest library. A library
      has a cache only if its deps and exports all have one; the tag `kt_native_static_cache_incompatible` turns it off.
    - `klib.bzl`: `kt_native_cache` (`-produce static_cache`, `-g`, `-Xadd-cache`, `-Xcache-directory` of the output,
      the system cache and the ABI trees of the deps, `-l` of their compile klibs, and
      `-Xpartial-linkage-loglevel=error` for a `kt_native_library` only), and `caches` of `kt_native_link`.
      `link_native` passes none with `-opt` in `link_opts`, since `50d37764` none for a link that tolerates
      duplicate declarations, and since `1e3ebc85` none for a link whose `link_opts` accept two klibs of one
      `unique_name`. Since `f5cb634a` a link with `-opt` gets the caches of optimized code where the toolchain has
      them.
    - `KonanLauncher` takes `--cache-output`, `--cache-abi-output` and `--cache-host`; `StaticCache.kt` gives the
      archive members the mode 644, rewrites `host=` of `metadata.properties` and writes the ABI tree
      (`<name>.kncache_abi`: `ir/`, `bin/bitcode_deps`, and empty files for the rest of `bin/`).
    - `cache_test.bzl`, `StaticCacheTest.kt`, two modes more in `NativeCompilationModesTest.kt` (the arguments of the
      cache actions through `aquery --include_aspects`) and a Kotlin/Native binary in `CompileAvoidanceTest.kt`.
      `examples/native/repro_check.sh` builds a second time with the setting on. "Static caches" in `docs/kmp.md`.
45. `f7298f0a` Record the static caches of the Kotlin/Native libraries in the branch map
    - This map up to `73246a89`, covering `773efe01` and `73246a89`.
46. `a3065249` Dead-strip the test bundle of kt_native_xctest_library when its link reads static caches
    - Revises `73246a89` and `499989e0`. With the setting on, the test bundle of an `ios_unit_test` whose Kotlin code
      uses a platform library failed to link: the rule links with `-produce static`, so konanc runs no linker, and the
      cache of a platform library is one object file whose unused declarations refer to system libraries the bundle
      does not link. `//shared:shared_test_ios` of `examples/kmp_app` had 196 undefined symbols, from the caches of
      `platform.posix` (`_res_9_*`) and `platform.darwin` (`_BZ2_*`, `_dns_*`, `_at_*`, `_compression_*`).
    - `link.bzl`: `link_reads_caches(ctx)`, true when the toolchain has `static_caches` and `link_opts` has no `-opt`
      (and, since `50d37764`, the link fails on duplicate declarations, and since `1e3ebc85` accepts no two klibs
      of one `unique_name` in `link_opts`); `link_native` calls it. `xctest.bzl`: the
      library adds `_CACHED_LINK_FLAGS`, `-Wl,-dead_strip`, to the `user_link_flags` of its `CcInfo` under the same
      condition. With the setting off, the flags are as before.
    - `cache_test.bzl`: the flag with the caches of the deps and with the system cache alone, none with `-opt` and none
      with the setting off. `NativeXctestTest.kt`: the iOS source calls `platform.posix` and `platform.darwin`, and the
      suite runs once more with the setting on. "Test bundles" under "Static caches" in `docs/kmp.md`, and the
      docstring of the rule.
47. `a1295caa` Record the dead-stripped test bundle of a cached kt_native_xctest_library in the branch map
    - This map up to `a3065249`, covering `f7298f0a` and `a3065249`.
48. `ff081aa8` Resolve kmp_maven installs once into MODULE.bazel.lock as facts, without a manifest or a pin target
    - Revises `e0f1b4c7`, `706fca24` and `9b3bb81c`. `kmp_maven.install` has no `manifest`, the hub no `//pin`, and
      there is no `kmp_manifest.json`, schema version or `bazel_kmp_resolver` repository. The extension resolves an
      install inside its evaluation when `MODULE.bazel.lock` has no facts for its inputs, and returns the libraries as
      facts (`extension_metadata(reproducible = True, facts = ...)`); `bazel mod deps --lockfile_mode=update` brings
      a stale lockfile up to date. Needs Bazel 8.5, and fails with that message on an older one.
    - Facts: `<install>` is `{"resolver", "inputs", "libraries": [<id>...], "digest"}`, and `"<install> <library id>"`
      the variants of a library. One fact per library, as Bazel rejects a fact nested more than 7 levels deep. The
      inputs are `artifacts`, `repositories`, `platforms`, `substitutions` and `ignore_published_checksums`;
      `extra_dependencies`, `excluded_artifacts` and `fetch_sources` are applied to the hub and resolve nothing.
    - `kmp_maven_impl.bzl`: `install_facts`, `reusable_libraries`, `manifest_libraries` (drops `None`),
      `resolver_arguments`, `resolver_cache_dir`, `repository_credentials`, `resolver_failure`. The manifest, pin
      script and unpinned-hub code is deleted. `kmp_maven.bzl` downloads the resolver with `module_ctx.download` on a
      miss, runs it with a timeout of an hour, and reads the netrc with `read_netrc`/`read_user_netrc`/`use_netrc`.
    - bazel-kmp-resolver 0.5.0 (`1db8bb6` of that repository): its manifest is `{"libraries": ...}` alone, and
      `check-bazel-manifest` is gone. Its macOS arm64 asset was built locally and uploaded to the release.
    - `examples/kmp` and `examples/kmp_app` commit `MODULE.bazel.lock` (`.gitignore` negates the two paths) and get
      `exclude/8.x`. `docs/kmp_dependencies.md` has "Resolving into the lockfile" with the stale lockfile, the content
      of the lockfile, the resolver binary and private repositories. `docs/kotlin.md` is unchanged.
49. `46bbfd32` Record the lockfile facts of kmp_maven in the branch map
    - This map up to `ff081aa8`, covering `a1295caa` and `ff081aa8`.
50. `96ce1600` Emit reproducible dSYMs for Apple Kotlin/Native programs linked with -g
    - Revises `8acd01fb` and `b5406adc`. A `kt_native_binary` or `kt_native_test` for an Apple konan target with `-g`
      in `link_opts` declares `<name>.kexe.dSYM`, a directory next to the `.kexe`, as a default output and a runfile.
      Every other link registers the action it registered before, with `-Xadd-light-debug=disable`.
    - `link.bzl`: `declare_dsym(ctx, binary)` (`tc.is_apple and "-g" in ctx.attr.link_opts`), and `dsym` of
      `link_native` and `executable_runfiles`. `binary.bzl` and `test.bzl` add it to `DefaultInfo.files`.
    - `klib.bzl`: `dsym` of `kt_native_link` and `_konanc_args`, and `env` of `_run_konanc`. A link with a dSYM passes
      `--temp-dir <output>.konan_tmp` and `--dsym-output` to the launcher,
      `-Xdebug-prefix-map=__EXECROOT__=/__execroot__` in place of `=.`,
      `-Xtemporary-files-dir=__EXECROOT__/<output>.konan_tmp` and
      `-linker-option -oso_prefix -linker-option __EXECROOT__/`, sets `ZERO_AR_DATE=1`, and omits
      `-Xadd-light-debug=disable`.
    - `KonanLauncher` takes `--temp-dir`, a third scratch directory, and `--dsym-output` (with `--tool konanc` only,
      and not with `--klib-output` or `--cache-output`): it deletes the directory before konanc runs, fails with
      "konanc wrote no debug symbols to <dir>" when `Contents/Resources/DWARF` has no file, and deletes
      `Contents/Resources/Relocations`, which holds the absolute path of the binary.
    - `KonanLauncherTest.kt` with `-Xfake-dsym` and `-Xfake-check-temp-dir` of the fake compiler; `dsym_link_test`
      (a binary and a test for `ios_simulator_arm64`) and `no_dsym_link_test` (`linux_arm64`) in `binary_test.bzl`;
      `debug_trace` and `debug_trace_test` in `NativeCompilationModesTest.kt`, whose source has a nonce per run.
    - `hello_debug` in `examples/native`; `repro_check.sh` compares the `*.dSYM` directories. "Debug information" in
      `docs/kmp.md`, the docstrings of `link_opts` and of the two rules, and the Kotlin/Native entry of the CHANGELOG.
51. `f7ba75d1` Record the dSYM of an Apple program linked with -g in the branch map
    - Records the dSYM change before its message was updated with the Bazel 9.3.2 passing result.
52. `354aaa92` Keep the Bazel 9 repo contents cache of nested example tests out of the $TMPDIR fallback
    - When `RULES_KOTLIN_REPOSITORY_CACHE` is unset, `BazelIntegrationTestRunner.kt` keeps the download cache under
      `$TMPDIR` but disables the repo contents cache for Bazel 9 and newer.
    - A caller-provided cache remains unchanged; the fallback change supports the macOS native and KMP example tests.
53. `e9f1bf1e` Record the nested Bazel cache fix and dSYM result in the branch map
    - Updates the snapshot and records the runner fix and its validation context after `354aaa92`.
54. `77f6d27e` Fail Kotlin/Native links on duplicate top-level declarations
    - Revises `8acd01fb` (link action), `b5406adc` (`KonanLauncher`) and `73246a89` (static caches).
    - Adds `experimental_native_duplicate_declarations` (`error` by default, `warning` to restore
      the prior warning behavior) through the Native toolchain. Only links promote
      `IR_LINKER_WARNING`; an explicit level in `link_opts` takes precedence, and cache actions
      remain unchanged.
    - `KonanLauncher` appends a Bazel-specific hint after konanc reports duplicate top-level
      signatures. Analysis, launcher and real-compiler tests cover the guard and a user-defined
      `label_flag` transition; `examples/native/variants` demonstrates the per-binary swap.
    - Docs name the one-version rule, Maven install-level fixes and intentional variants. No link
      sorting, per-binary exclude attribute or rules_kotlin transition rule is added.
    - A link at another level than `error` still read static caches, and the hint and the docs said that caches can
      change which implementation runs; `50d37764` ended both.
    - The hint, "Conflicting libraries" and the Gradle table sent a user to `substitutions` to select or force a
      version, which the resolver rejects; `c8e8cb6e` corrected them.
55. `d30e5036` Record the duplicate declaration link guard in the branch map
    - This map up to `77f6d27e`, covering `e9f1bf1e` and `77f6d27e`.
56. `a16db5c5` Require the Kotlin/Native Build Tools API and pin Kotlin/Native 2.5.20-dev-7220 alone
    - Revises `c3bf80aa`, `99b1d312`, the per-release `KOTLIN_NATIVE_LLVM` rows of `706fca24`, and the version notes of
      `77f6d27e` and `6c3ed718`. Kotlin/Native supports only releases with a Build Tools API, `2.5.20-dev-4986` or
      newer. `KOTLIN_NATIVE_VERSION` moves from `2.5.20-dev-5696` to `2.5.20-dev-7220`, the only release in
      `KOTLIN_NATIVE_PREBUILT`, `KOTLIN_NATIVE_LLVM`, `KOTLIN_NATIVE_BTAPI` and `native_konan_properties.bzl`. The JVM
      compiler stays on 2.4.21.
    - `native_compiler.bzl`: `kotlin_native_btapi_problems(version, sha256)` reports the runtime artifacts a tag lacks
      for a release `KOTLIN_NATIVE_BTAPI` does not pin, naming `btapi_sha256` and the oldest supported release, and
      `kotlin_native_btapi` fails for the same reason, so `kotlin_native.version(version = "2.4.21")` fails in the
      extension. There is no version comparison in Starlark. Gone: the empty
      `com_github_jetbrains_kotlin_native_btapi` repository and its BUILD file variant, the `None` of
      `kotlin_native_btapi` and `kotlin_native_btapi_runtime`, and the guard for a default without an API in
      `native.bzl`. `kotlin_native_btapi_repository` requires `sha256` and `urls`.
    - `toolchains.bzl`: `btapi_runtime` takes `.jar` files only, without its "empty for a release without them" case.
      `experimental_native_build_tools_api=false` still gives an empty `btapi_classpath` and the konanc klib
      compilation of `KonanLauncher`; only the wording changed there and in the comments of the settings.
    - Upgrade tool: `upgrade-native <new>` pins `<new>` and each `--keep`, and nothing else.
      `KotlinRelease.FIRST_NATIVE_BTAPI` and `checkNativeBtapi` reject an older `<new>` or `--keep` before anything is
      read, and `NativeRelease.btapiSha256` is not nullable. `upgrade <new> --keep <old>` keeps an older release
      without the API for the JVM compiler only and logs it. The overrides of a release (`--emit-overrides`,
      `check-compat`, the generated "Staying on Kotlin ..." sections) carry `kotlin_native.version` only for a release
      the Kotlin/Native tables pin. `upgrade-native` rewrites those sections when it drops a release, and the rewrite
      of buildifier's `KOTLIN_NATIVE_BTAPI = {}` is gone.
    - The download of a release from GitHub stays (`_URL_TEMPLATE`, `nativeFromAssets`) for a later pin that is no dev
      build; its tests use releases that do not exist (9.x). The link dependencies, the LLVM and the Xcode minimum
      (15.4) are those of the pin before, and `BtapiKlibCompiler` is unchanged.
    - `docs/kmp.md` (its "Staying on Kotlin/Native 2.4.21" section is gone), `docs/upgrading_kotlin.md`, the
      Kotlin/Native entry of `CHANGELOG.md`, and the three version statements of `CompileAvoidance.md`. `docs/kotlin.md`
      and the two example lockfiles did not change.
    - The commit is unsigned and has no co-author trailer: the signer of the user was not available, and a
      `commit-msg` hook of the user strips the trailer.
57. `40274e2f` Record the required Kotlin/Native Build Tools API and the 2.5.20-dev-7220 pin in the branch map
    - This map up to `a16db5c5`, covering `d30e5036` and `a16db5c5`.
58. `50d37764` Link Kotlin/Native without static caches when the link tolerates duplicate declarations
    - Revises `77f6d27e`, and the cache conditions of `73246a89` and `a3065249`. With static caches on, a link that
      tolerated a duplicate (the setting `warning`, or a level other than `error` in `link_opts`) still read the
      caches. The cache of a library compiled against one klib of a duplicate class kept that layout, the link took
      the class of the klib first in `-l` order, and the binary read a field out of its object: `x=4342890496` for 42
      in the fixture of the integration test. Such a link now reads no cache, the system cache included, and compiles
      every klib, like a link with `-opt`: its binary is the one of a build without caches.
    - `klib.bzl`: `duplicate_declarations_level(tc, opts)`, the level of the `-Xwarning-level=IR_LINKER_WARNING:`
      option among `opts`, else `tc.duplicate_declarations`. `kt_native_link` decides with it whether to add `:error`,
      and its arguments are as before. `link.bzl`: `link_reads_caches` also requires that level to be `error`, read
      from `link_opts`, so `link_native` and the `-Wl,-dead_strip` of `xctest.bzl` follow it. `toolchains.bzl`,
      `cache.bzl` and the cache actions are unchanged, and so is every action with the caches off.
    - `cache_test.bzl`: with caches on, no cache argument or input under the setting `warning` and with the level
      `warning` in `link_opts`, the caches with the level `error` in `link_opts` under the setting `warning`, and no
      `-Wl,-dead_strip` for an XCTest library under the setting `warning`. `NativeDuplicateDeclarationsTest.kt`: two
      libraries declare `layout.Base` with different fields, `derived` is compiled against one and the binaries list
      the other first; `x=42` with and without caches for the setting and for the `link_opts` level, no
      `-Xcache-directory` in those links, a failure with `-nowarn` and caches, and the strict link of the
      `label_flag` swap reads the caches.
    - `DUPLICATE_DECLARATIONS_HINT` of `KonanLauncher` no longer names static caches as a cause and says that a
      tolerant link reads none. "Static caches" and "Duplicate declarations" of `docs/kmp.md`, the docs of `link_opts`
      and of `kt_native_xctest_library`, the comments of the two settings, `CompileAvoidance.md`, the regenerated
      `docs/kotlin.md` and the duplicate-declarations line of `CHANGELOG.md`.
    - The commit is unsigned and has no co-author trailer: the signer of the user did not answer and then failed, the
      user chose an unsigned commit, and the `commit-msg` hook of the user strips the trailer.

59. `311987ab` Record the links without static caches for tolerated duplicate declarations in the branch map
    - This map up to `50d37764`.
60. `1e3ebc85` Read no static cache in a Kotlin/Native link that accepts two klibs of one unique_name
    - Revises the cache condition of `50d37764`. With static caches on, a link whose `link_opts` set
      `-Xklib-duplicated-unique-name-strategy=` to a value other than `deny` read the caches of its klibs. konanc
      keeps one klib of a name (the first in `-l` order with `allow-first-with-warning`) or all of them
      (`allow-all-with-warning`), and finds a cache by the `unique_name`, so a cache of a library compiled against a
      dropped klib could be linked, and the binary would take another version's code. Such a link now reads no cache,
      the system cache included, and compiles every klib.
    - `link.bzl`: `link_reads_caches` is also false for it; `klib.bzl`: `accepts_duplicate_unique_names(opts)`, where
      any occurrence of a value other than `deny` counts. The `-Wl,-dead_strip` of `xctest.bzl` follows. No aspect
      change: a library above both klibs, with the option in its `opts`, has a cache action that never runs, since the
      link above it reads no cache. `cache_test.bzl` and `NativeDuplicateDeclarationsTest.kt` (package `names`, two
      libraries with `module_name = "foo"`): `//names:app` and `//names:strict_link` fail with caches on and off,
      `allow_first`, `allow_first_lib2_first` and `via_library` print the same with and without caches.
    - `docs/kmp.md`, the docstrings of `link_opts` and `kt_native_xctest_library`, `docs/kotlin.md` (regenerated), the
      comments of the two settings, and the duplicate-declarations line of `CHANGELOG.md`.
    - The commit is unsigned and has no co-author trailer: the `commit-msg` hook of the user strips the trailer.
61. `cd3eb956` Record the static cache condition for duplicate unique_name links in the branch map
    - This map up to `1e3ebc85`.
62. `c8e8cb6e` Append a hint with remedies that work to konanc's report of two klibs of one unique_name
    - Revises the hint and the docs of `77f6d27e`, the `substitutions` texts of `e0f1b4c7`, and ends the raw konanc
      error that `1e3ebc85` left out. When an action reports `The same 'unique_name=<name>' found in more than one
      library`, at any severity, `KonanLauncher` prints `DUPLICATE_UNIQUE_NAMES_HINT` once after the tool output,
      before the hint for duplicate declarations when a link reports both. The exit code is unchanged.
    - The hint names: one klib of a name per link; one `kmp_maven.install` per link, also for the same version; the
      higher version among the `artifacts`; `substitutions` replaces a library by another library; distinct
      `module_name` values or a `label_flag`; the konanc option chooses no version and turns the static caches of the
      link off. `DUPLICATE_DECLARATIONS_HINT` keeps `excluded_artifacts` and `substitutions` for two libraries that
      declare the same, and has no "version".
    - `withRelativeErr` gives the tool the stream it reads: the klib compilation of the Build Tools API reports through
      the logger of `BtapiKlibCompiler`, not `System.err`, and now writes to that stream. `BtapiKlibCompiler.kt` is
      unchanged.
    - `KonanLauncherTest` (both ways of a report, once, exit code, both hints on one link, the remedies) and
      `NativeDuplicateDeclarationsTest.kt` (package `names`: one report and one hint in the failing compilation of
      `//names:app` and in the failing link of `//names:strict_link`, which also has the declarations hint once).
    - `docs/kmp_dependencies.md` (`substitutions` row, "Conflicting libraries" in three cases, the `kotlin-stdlib`
      limitation), `docs/kmp.md` ("Module names", "Duplicate declarations", the `resolutionStrategy.force` row, the
      limitations), the doc of `substitutions` in `kmp_maven.bzl`, and the duplicate-declarations line of
      `CHANGELOG.md`. `docs/kotlin.md` does not document the extension.
    - The commit is unsigned and has no co-author trailer, like `1e3ebc85`.
63. `96d94211` Record the hint for two klibs of one unique_name and the Maven version texts in the branch map
    - This map up to `c8e8cb6e`.
64. `f5cb634a` Let a Kotlin/Native link with -opt read static caches of optimized code, behind a build setting
    - Revises `73246a89`, where a link with `-opt` read no cache, and the condition of `link_reads_caches` that
      `50d37764` and `1e3ebc85` extended. `//kotlin/settings:experimental_native_optimized_static_caches` (off, with
      its twin in `BUILD.release.bazel`), effective with `experimental_native_static_caches` only: a link with `-opt`
      in `link_opts` reads static caches of optimized code, and does not optimize across the libraries it takes from
      them.
    - `native_compiler.bzl`: `optimized_system_cache_<target>`, a filegroup over
      `klib/cache/<target>-optSTATIC-system` with `allow_empty`. `targets.bzl`: `konan_system_cache(target, optimized)`.
      `toolchains.bzl`: the mandatory `optimized_system_cache` attribute, and `static_caches.optimized` (`dir`,
      `files`), None unless both settings are on and the files exist.
    - `cache.bzl`: the aspect registers a second `KotlinNativeStaticCache` action per library with a cache, for
      `<name>.kncache_opt` and `<name>.kncache_opt_abi`, on the caches of optimized code of its deps.
      `KtNativeCacheInfo` gains `optimized_caches`, `optimized_abi_caches` and `optimized_cached`;
      `collect_caches(deps, optimized)`. The trees are inputs of the links with `-opt` alone.
    - `klib.bzl`: `optimizes(opts)`; `kt_native_cache(optimized = True)` passes `-opt` and
      `-Xbinary=enableReleaseBinaryCache=true` instead of `-g`, with the system cache of optimized code;
      `kt_native_link` passes that system cache and the binary option for a link with `-opt` and caches. `link.bzl`:
      `link_reads_caches` accepts `-opt` when `static_caches.optimized` exists; a link that tolerates duplicate
      declarations or accepts two klibs of one `unique_name` still reads none. `xctest.bzl` follows through
      `link_reads_caches` (docstring only).
    - `cache_test.bzl`, `toolchain_test.bzl`, `native_repositories_test.bzl`, the fake toolchains of `common.bzl` with
      `*-optSTATIC-system` testdata, and `NativeCompilationModesTest.kt` (a mode with both settings, `//:hello_opt`).
    - `examples/native`: `hello_release` and `hello_release_e2e_test`; `repro_check.sh` builds a third time, with both
      settings, and compares `.kncache_opt` and `.kncache_opt_abi`. "Optimized static caches" in `docs/kmp.md`, the
      docs of `link_opts` and `kt_native_xctest_library`, `docs/kotlin.md`, the CHANGELOG line.
    - The commit is unsigned and has no co-author trailer, like `c8e8cb6e`.
65. `023a8cc5` Record the static caches of optimized code for links with -opt in the branch map
    - This map up to `f5cb634a`.
66. `382034d7` Run Kotlin/Native klib compilations and static cache actions in persistent workers, behind a build setting
    - Revises `b5406adc` and `c3bf80aa`, where every action started a JVM and loaded the compiler, and the cache
      actions of `73246a89`. `//kotlin/settings:experimental_native_persistent_workers` (off, with its twin in
      `BUILD.release.bazel`); the toolchain has it as `persistent_workers`.
    - `klib.bzl`: `konanc_execution_requirements(tc, worker)` adds `supports-workers` and
      `requires-worker-protocol: proto` for `KotlinNativeKlibCompile` and `KotlinNativeStaticCache` (both kinds of
      caches) when the setting is on; `_run_konanc(worker = True)` for those two. `KotlinNativeLink` and
      `KotlinNativeFrameworkFiles` are as they were; all keep `supports-path-mapping`.
    - `KonanLauncher`: `main` with `--persistent_worker` calls `serve`, a singleplex proto worker over
      `WorkRequestHandler` of `@bazel_worker_java` (new deps of `konan_launcher_lib`). `respond` runs `run` per
      request, synchronized, with `System.out` captured into the response and restored; between requests
      `System.out` is the standard error. A request with a request id gets an error.
    - The compiler stays loaded by `compilerKey`, the compiler jars with their digests from the request:
      `loadedEntryPoint` for konanc (cache actions, compilations without the Build Tools API), `loaded` of
      `BtapiKlibCompiler` for the Build Tools API. `forgetCompilers` after an exit code that is neither success nor
      a compilation error. `KlibCompilation.compilerKey`.
    - `KonanLauncherTest.kt` (six worker tests; `fake/MainKt.java` counts its runs), `worker_test.bzl` (new, unit tests
      of the execution requirements: a Starlark `Action` has no execution info to assert on), `toolchain_test.bzl`,
      `with_persistent_workers` of `common.bzl`, and `NativeCompilationModesTest.kt` (a mode with both caches and
      the setting, `--strategy=<mnemonic>=worker`, `--worker_sandboxing`, path mapping, and a byte comparison with a
      build without the setting; every mode checks the execution requirements through `aquery`).
    - `examples/native/repro_check.sh` builds a fourth time, with the setting. "Persistent workers" in
      `docs/kmp.md`, the settings table, the CHANGELOG line. `docs/kotlin.md` is unchanged: no rule doc changed.
    - The commit is unsigned and has no co-author trailer, like `f5cb634a`.
67. `3cbcebd5` Record the persistent workers for Kotlin/Native klib compilations and cache actions in the branch map
    - This map up to `382034d7`, covering `023a8cc5` and `382034d7`.
68. `514f836a` Fail Kotlin/Native links on partial linkage issues by default
    - Revises `73246a89` and `77f6d27e`: every Kotlin/Native link gets
      `-Xpartial-linkage-loglevel=error` unless its `link_opts` set a level or target a partial-linkage diagnostic.
      The setting can lower all links to `warning`; target options can lower one link.
    - `KonanLauncher` appends a remedy hint after a partial linkage report. Cache actions keep their existing error
      level for `kt_native_library` and konanc's default for `kt_klib_import`; cache reads are unchanged.
    - Adds analysis and launcher tests, plus `NativePartialLinkageTest` for a prebuilt klib with an unresolved use.
      Updates `docs/kmp.md`, `docs/kmp_dependencies.md` and the Kotlin/Native CHANGELOG entry.
    - `examples/native/repro_check.sh` passed on the tree of `81ddf342` in all four modes. The source/docs and
      KMP example test evidence for the combined tree is recorded under `81ddf342` below.
    - Linux x86_64 validation was left to `715153b3`.
69. `81ddf342` Fail at analysis when cached links set cache-flavor options
    - `cache_flavor_options` follows the pinned compiler's `setupCommonOptionsForCaches` list. A link with static
      caches on and a `link_opts` cache-flavor option fails at analysis; the diagnostic names the option and remedies.
    - The existing tag `kt_native_static_cache_incompatible` on a linking rule opts that link out of cache reads.
      `-opt` and `-g` keep their handling, and disabling caches leaves the link unchanged.
    - `cache_test.bzl` checks the option forms, negative forms, analysis failure, tag opt-out and caches-off case.
      Updates the static-cache docs, setting comments and Kotlin/Native CHANGELOG entry.
    - `bazel test //src/... //docs/...` passed (637/637; all results cached); `native_cache_tests` passed (50/50);
      buildifier passed. `repro_check.sh` passed all four modes with byte-identical outputs across checkout paths:
      default (90 files/55 outputs), static caches (225/73), optimized static caches (255/77), workers (255/77).
    - The experiment with a worktree override showed `//app:native_bar_foo2` failing with the partial-linkage hint,
      and `//app:native_bar` passing, both without caches and with static caches.
    - `//examples:native` passed (3/3). The KMP example failed because Coursier timed out fetching
      `rules_android_maven`; the KMP-app test stalled after Maven Google returned 404s during dependency downloads.
      These were not completed due to external dependency fetching.
    - Left out: cache-flavor options outside the compiler's list are not checked.
70. `809a8b3f` Name unmet Kotlin/Native dependencies after partial linkage
    - Revises `514f836a`: after a partial-linkage report, `KonanLauncher` reads `default/manifest` of the action's
      `-l`/`-Xinclude` klibs and names each unmet `depends`, with zipped and unpacked klib support.
    - The hint is produced only after a linkage report and is diagnostic only. It exempts stdlib and platform klibs;
      manifests that cannot be read add no failure. State stays local to the action/worker request.
    - `KonanLauncherTest` covers error and warning output, zipped/unpacked manifests, distribution exemptions, no
      manifest read without a linkage report, and request isolation. `NativePartialLinkageTest` asserts a missing
      dependency is named. `docs/kmp.md` explains why this is not a hard dependency check.
    - `bazel test //src/... //docs/...` passed 636/637; the sole failure was AndroidLocalTestCoverageTest retrying on
      Maven Central HTTP 429. `//examples:native //examples:kmp //examples:kmp_app` passed (5/5); the experiment
      verified the partial-linkage hint with and without caches. Targeted ktlint and Buildifier checks passed.
    - Left out: Linux x86_64 validation was left to `715153b3`. Repository-wide buildifier reports existing warnings in
      unrelated files; all changed Starlark/BUILD files passed a targeted check.
71. `715153b3` Validate Kotlin/Native cache and worker modes on Linux
    - Adds `examples/native/e2e_linux_docker_matrix.sh`, which runs all compatible tests in a `linux/amd64` container
      with default behavior, static caches, optimized static caches, and persistent workers.
    - The Linux x86_64 distribution has `linux_x64-gSTATIC-system` and `linux_x64-optSTATIC-system`; the Linux arm64
      target has neither. The Linux x64 cached links and binaries pass, and the Linux arm64 cross-target ELF test passes.
    - All four matrix modes passed 20 tests each; nine Apple-only tests were skipped. The worker mode used explicit
      worker-only strategies, worker sandboxing, and path mapping, and started 34 workers. `//examples:native`,
      `//examples:kmp` and `//examples:kmp_app` passed (5/5).
    - `bazel test //src/... //docs/...` passed 636/637, including the native partial-linkage test. The only failure,
      `android_local_test_coverage_test`, retried and failed before its assertions because Maven Central returned 429
      for Robolectric jars. `bash -n` and `git diff --check` passed.
    - `docs/kmp.md` records the Linux cache availability, test results, emulation caveat and the pinned compiler's
      single `IR_LINKER_WARNING` reporter and message.
    - Left out: a native Linux x86_64 host was unavailable; the matrix ran under amd64 emulation on an arm64 Docker
      engine. The Android coverage test remains blocked by Maven HTTP 429.
    - `514f836a`, `81ddf342`, `809a8b3f` and `715153b3` are signed and have no co-author trailer.
72. `9b7736c8` Record the partial linkage and cache-flavor link checks and the Linux x86_64 runs in the branch map
    - This map up to `715153b3`, covering `514f836a`, `81ddf342`, `809a8b3f` and `715153b3`. It is signed.
73. `31f41e36` Compile the tests of kt_multiplatform_test in a testonly kt_multiplatform_library that a test per platform runs
    - Revises `a926cb0e`, `e616b3ba`, `499989e0` and the `kt_native_test` of `8acd01fb`. `kt_multiplatform_test` calls
      the public `kt_multiplatform_library` for `<name>_lib`, testonly, after it parsed the declaration itself, and
      declares one test per platform without sources: `<name>_jvm` and `<name>_android` have `<name>_lib_jvm` and
      `<name>_lib_android` as the first of their `runtime_deps`, `<name>_native` and `<name>_ios_lib` have
      `<name>_lib_native` in `test_libraries`. The associate of each platform test library is `<library>_<platform>`.
    - `kt_native_test` and `kt_native_xctest_library` take `test_libraries` (`TEST_LIBRARY_ATTRS` of `link.bzl`):
      `link_native(test_libraries = ...)` includes each klib with `-Xinclude` after the private klib
      (`kt_native_link(include_klibs = ...)`), links the klibs below them (`KtKlibInfo.dep_klibs`), and reads the
      caches below them only (`KtNativeCacheInfo.dep_caches` and `optimized_dep_caches`, `collect_dep_caches`). A
      test library that the link also links fails the analysis. `link_native` takes the launcher as `extra_srcs`,
      not `fragments`; a test without srcs and without test libraries fails.
    - `kt_native_library` takes `associates`: friends of its compilation and deps of its klib, which
      `kt_native_cache_aspect` follows (`_DEP_ATTRS`). `kt_klib_import` fills `dep_klibs` too.
    - `kt_android_library` takes its `kmp_fragments` for sources, which revises the fragment support of `3e4cadb3`:
      `_process_exceptions` of `kt_android_library_impl.bzl` replaces the `ExceptionsProcessor` of rules_android for a
      library with fragments, `deps` and no file in `srcs` or `idl_srcs`, and hands every other library to it. That
      processor counts `srcs`, `idl_srcs` and `common_srcs` only, and failed the analysis of `<name>_lib_android` of a
      test without `srcs_android`, and of the Android library of a `kt_multiplatform_library` with common sources only
      and no `manifest`, with "Setting `deps` without `srcs` or `resource_files` is not supported". `kt_jvm_library`
      had the matching exemption since `3e4cadb3`.
    - `test.bzl` of the macro: `_LIBRARY_COMPILE_ATTRS` (`kotlinc_opts`, `javac_opts`, `module_name`,
      `resource_strip_prefix`) go from `jvm`, `android` and `native` to the test library, `_RUNNER_ATTRS` (the
      attributes of a Bazel test, `data` and `target_compatible_with`) go to the tests alone, and the other keyword
      arguments to every target. `suite_attrs(package, jar_name, attrs)` names the jar of the test library,
      `<name>_lib_jvm.jar` or `lib<name>_lib_android.jar`. `multiplatform.bzl` and `declaration.bzl` did not change.
    - Gone: `kmp_fragments` and `kmp_opts` of the four test rules, `attrs.test_kmp_attrs`, the `android` leaf of a
      `kt_android_local_test` and its missing `instrumented_files_info` in `compile.bzl`. `kt_jvm_test.bzl` and
      `kt_android_local_test.bzl` have no delta to upstream any more. `<name>.fragments` and `<name>_fragment_<f>` of
      a test are `<name>_lib.fragments` and `<name>_lib_fragment_<f>`, without an alias.
    - Tests: `library_test.bzl`, `binary_test.bzl`, `cache_test.bzl`, `xctest_test.bzl` (the fragment cases of the
      test rules are gone), `jvm/kmp_fragments_test.bzl` (test libraries with a `kt_jvm_test` each),
      `test_macro_test.bzl` (the libraries, the tests without sources, `tm_custom_test_*`, a test written without
      the macro, and `tm_jvm_android_test`, whose Android test library has a common fragment and `deps` only, over a
      library without a manifest), `NativeCompilationModesTest.kt` (the names of the tests of the srcs and of a test
      library in the log of every mode, and no cache of the test library among those of the link),
      `AndroidLocalTestCoverageTest.kt` (the test sources are instrumented too; its test lists `jvm` and `android`,
      so the Android test library has a fragment and `deps` only). `NativeXctestTest.kt` kept its assertions.
    - `docs/kmp.md` ("Test libraries" under the native options, the targets and the split of the attributes of the
      macro, "Writing a custom test runner"), the regenerated `docs/kotlin.md`, `shared_test_native_custom_runner` in
      `examples/kmp`, `shared_test_jvm_custom_runner` in `examples/kmp_app`, and a line of the Kotlin/Native entry of
      `CHANGELOG.md`.
    - On macOS arm64 with Bazel 9.3.2: `bazel test //src/... //docs/...` passed 653 of 653, and `//examples:native`
      (also with Bazel 7 and 8), `//examples:kmp` and `//examples:kmp_app` 5 of 5; `repro_check.sh` passed in its four
      modes, and `e2e_linux_docker_matrix.sh` passed 20 tests in each of its four modes.
    - The Kotlin tests that ran, per platform. `examples/kmp` on macOS: `shared_test_jvm` 12, `filtered_test_jvm` 1,
      `shared_test_android` 11, and `shared_test_native` 12, `shared_test_native_custom_runner` 12 and
      `filtered_test_native` 1 by default, with static caches and with caches of optimized code. `examples/kmp_app`:
      `shared_test_jvm` 4, `shared_test_jvm_custom_runner` 2, `shared_test_android` 4, and `shared_test_ios` 4 in the
      iOS simulator. In a `linux/amd64` container, `//tests:shared_test`, `//tests:filtered_test` and
      `//tests:shared_test_native_custom_runner` of `examples/kmp` passed by default and with static caches, with the
      counts of macOS for the JVM, Android and `linux_x64`.
    - The Android fix: a throwaway `kt_multiplatform_test` of `jvm` and `android` in `examples/kmp_app`, with one
      common source and `deps`, ran 1 test on each, and failed at analysis with the error of rules_android on the
      `kt_android_library_impl.bzl` of before. kotlinconf-app, whose Android test has common sources only, passed
      `//app/shared:tests` with `--override_module`: 10 tests on the JVM, 6 on Android and 6 in the iOS simulator.
    - Left out: the analysis tests and `examples/kmp` on Bazel 7 and 8, test libraries with caches of optimized code
      on Linux, x86_64 hardware, `linux_arm64`, an iOS device, Windows, a `bazel coverage` report of the JVM or
      Android test, and the run gutters of an IDE.
    - It was first committed in the shared checkout, not through a lease. The Android fix was made in a lease and
      folded into it with `git rebase --autosquash`, as the user asked, which rewrote this commit and the map commit
      after it although `origin/kmp` had both. It is signed and has no co-author trailer.

## Current public surface

- `//kotlin:native.bzl`: `kt_native_library`, `kt_native_binary`, `kt_native_test`, `kt_native_xctest_library`,
  `kt_native_framework`, `kt_klib_import`, `KtKlibInfo`.
- `kt_native_library` takes `associates`, `kt_native_library` targets whose `internal` declarations its srcs see and
  which are deps of its klib. `kt_native_test` and `kt_native_xctest_library` take `test_libraries`,
  `kt_native_library` targets whose tests they run next to those of their `srcs`, or instead of them: one without
  `srcs` and without `test_libraries` fails. The tests of a library in `deps` or `associates` do not run, and a test
  library that is also below the deps, the associates or another test library fails the analysis.
- `//kotlin:kmp.bzl` (excluded from the release `kotlin` filegroup, as it loads the Android rules): `kt_multiplatform_library`,
  `kt_multiplatform_test`, `kt_jvm_ksp_sources`, `kt_native_ksp_sources`.
- Module extensions:
  - `@rules_kotlin//src/main/starlark/core/repositories:native.bzl` `kotlin_native`, with the root-only tags
    `version(version, sha256, btapi_sha256)` and `targets(targets)`. A release needs the checksums of the three Build
    Tools API runtime artifacts (`kotlin-build-tools-cri-impl`, `kotlin-build-tools-impl`, `kotlin-daemon-client`),
    from its row of `KOTLIN_NATIVE_BTAPI` or from `btapi_sha256`: without them the extension fails, naming the
    release, `btapi_sha256` and that Kotlin/Native older than `2.5.20-dev-4986` is not supported. `sha256` is
    optional as before: a release outside `KOTLIN_NATIVE_PREBUILT` downloads its distribution unverified without it.
  - `...:kmp_maven.bzl` `kmp_maven`, with `install(...)` and `resolver(version, sha256)`. An install is resolved
    once into the facts of `MODULE.bazel.lock` (Bazel 8.5 or newer), and updated with
    `bazel mod deps --lockfile_mode=update`. The environment variable `KMP_MAVEN_CREDENTIAL_HELPER` names a
    credential helper for a resolution, next to the netrc file.
- `kt_native_test` takes `env` and `env_inherit`, and supports `shard_count` and `bazel test --test_filter` (a regex
  searched in `<suite>#<test>`) through `TestLauncher.kt`, unless `link_opts` sets `-e`.
- `kt_native_binary` and `kt_native_test` for an Apple konan target with `-g` in `link_opts` also give
  `<name>.kexe.dSYM`, a directory, as a default output and a runfile.
- `kt_multiplatform_library` declares `<name>` (an alias), and `<name>_jvm`, `<name>_android` and `<name>_native` (each
  when `platforms` lists the platform). It also declares the private `<name>_fragment_<f>`, `<name>_srcs` and
  `<name>.fragments`. Its `aliases` name sets of listed platforms outside the hierarchy, which take `srcs`, `deps`,
  `exports`, `plugins`, `opts` and `resources` like a group. The `opts` are compiler options, folded as written, for
  kotlinc and konanc; the `resources` are those of `<name>_jvm` and `<name>_android`, and an error for a qualifier that
  covers neither. A library, or the test library of a test, of a single platform whose sources are all in one list
  declares no `<name>_fragment_<f>` and compiles them as the platform's `srcs` without `kmp_fragments` (allowing
  `.srcjar` sources, kapt and `kt_ksp_plugin` on the JVM and Android; `expect`/`actual` need sources in a second list or
  a second platform).
- `kt_multiplatform_test` takes the `library` and declares `<name>` (a `test_suite`), `<name>_lib` (a testonly
  `kt_multiplatform_library` of its lists, with `<name>_lib_jvm`, `<name>_lib_android`, `<name>_lib_native`,
  `<name>_lib_srcs`, the private `<name>_lib_fragment_<f>` and `<name>_lib.fragments`), and `<name>_jvm`,
  `<name>_android` and `<name>_native` (each when its own `platforms` lists the platform). The tests have no sources:
  the JVM and Android ones have the test library of their platform as the first of their `runtime_deps`, the native
  one has it in `test_libraries`. The `associates` of the platform test libraries are `<library>_jvm`,
  `<library>_android` and `<library>_native`. It takes `srcs`, `deps`, `plugins`, `opts` and `resources` per
  qualifier, all for the test library, and no `exports`; the files of its native test are `data` in `native`, and
  those of its iOS test `resources` in `ios`. Of `jvm`, `android` and `native`, `kotlinc_opts`, `javac_opts`,
  `module_name` and `resource_strip_prefix` go to the test library and the other attributes to the test. Of the
  keyword arguments, `size`, `timeout`, `flaky`, `local`, `args`, `data`, `env`, `env_inherit`, `shard_count` and
  `target_compatible_with` go to the tests alone, and the others, e.g. `tags` or `features`, to every target. Its JVM
  and Android tests run `//src/main/kotlin:kmp_test_suite` over the jar of their test library unless they name a
  `test_class`. A test with other runners is the same library with other tests, written without the macro
  ("Writing a custom test runner" in `docs/kmp.md`). `<name>_native` is for the konan targets other
  than those of iOS. For the iOS targets it declares `<name>_ios_lib` (a `kt_native_xctest_library` whose
  `test_libraries` are `<name>_lib_native`) and `<name>_ios`,
  the test of `ios_test_rule` (rules_apple's `ios_unit_test`, which the caller loads) with the attributes of `ios`:
  `minimum_os_version` is required, and its `deps` are the other libraries of the test bundle. `env` and `env_inherit`
  reach every test; a top-level `shard_count` splits `_jvm`, `_android` and `_native` while `<name>_ios` runs in one
  shard unless `ios` sets `shard_count`; `--test_filter` searches `<class>#<method>` on `_jvm`, `_android` and `_native`,
  whereas `<name>_ios` filters XCTest methods (`KotlinNativeTests_<package>_<name>_ios_lib/testKotlin`).
- `kmp_fragments`: an attribute that the macros set, of `kt_jvm_library`, `kt_android_library` and `kt_native_library`.
  No test rule has it.
- `kmp_opts`: an attribute that the macros set from `opts`, of `kt_jvm_library` and `kt_android_library`: kotlinc
  options after those of the toolchain or of `kotlinc_opts`, none starting with `--`.
- Platforms: `//kotlin/native/platforms:<konan target>`, plus the config_settings `is_<t>`, `native` and `native_<t>`.
- `//kotlin/settings:android`: the config_setting of an Android variant, on an Android platform or below an Android
  local test on the host.
- Build settings in `//kotlin/settings`:
  - `kotlin_platform_type` (`jvm`|`native`, scope `target`)
  - `experimental_native_header_klibs` (off)
  - `experimental_native_build_tools_api` (on): klib compilations run the Build Tools API of the release in-process;
    off, they run the konanc command line. It selects between two ways to compile the same release: every release
    has the runtime, also with the setting off.
  - `experimental_native_static_caches` (off): the libraries below a Kotlin/Native link compile into static caches,
    which the link reads, for a konan target whose distribution has a system cache and a link without `-opt` that
    fails on duplicate declarations and accepts no two klibs of one `unique_name` in `link_opts`. A
    cache-flavor option in a link's `link_opts` fails at analysis unless the linking rule has the cache-incompatible
    tag. A `kt_native_xctest_library` whose link reads caches adds `-Wl,-dead_strip` to
    the link of its test bundle.
  - `experimental_native_optimized_static_caches` (off): with `experimental_native_static_caches`, the libraries
    with a static cache also compile into one of optimized code, below a link with `-opt` only, and such a link
    reads those, for a konan target whose distribution has a system cache of optimized code. The link does not
    optimize across the libraries it takes from caches. Alone it does nothing.
  - `experimental_native_persistent_workers` (off): the klib compilations and the static cache actions run in
    singleplex persistent workers, `KonanLauncher` processes that keep the compiler loaded between actions; links
    stay processes. A worker is sandboxed only with `--worker_sandboxing`. The outputs are those of a build without
    the setting.
  - `experimental_native_duplicate_declarations` (`error` by default, or `warning`): Kotlin/Native links promote
    duplicate declaration reports to errors unless a target sets its own `IR_LINKER_WARNING` level in `link_opts`.
    A link whose level is not `error`, or whose `link_opts` accept two klibs of one `unique_name`, reads no static
    cache and compiles every klib.
  - `experimental_native_partial_linkage` (`error` by default, or `warning`): Kotlin/Native links fail on unresolved
    uses unless their `link_opts` set a partial linkage level, warning level or suppression.
- Tags: `kt_native_header_klib_incompatible`, `kt_native_static_cache_incompatible` (turns cache reads off for a link,
  or a library cache off for a library and its dependents), and the existing `kt_abi_plugin_incompatible`.
- Exec hosts are `linux-x86_64` and `macos-aarch64`. Konan targets: `linux_x64` and `linux_arm64` on both hosts;
  `macos_arm64`, `ios_arm64` and `ios_simulator_arm64` on macOS only. `ios_x64` is in the hierarchy but rejected in `platforms`.
- Versions:
  - JVM Kotlin `2.4.21` (`versions.bzl`, upstream).
  - Kotlin/Native `2.5.20-dev-7220` (`native_compiler.bzl`), the only release the Kotlin/Native tables pin. The
    oldest supported one is `2.5.20-dev-4986`, the first with a Build Tools API; `2.4.21` fails in
    `kotlin_native.version`.
  - bazel-kmp-resolver `0.5.0`, pinned with per-host checksums in `kmp_maven_impl.bzl`. Its download URL is
    `avan1235/bazel-kmp-resolver`, while `docs/kmp_dependencies.md` links the repository as `JetBrains/`.
- Docs:
  - `docs/kmp.md`: the user guide, including a "From Gradle to Bazel" table, Limitations and "Build settings and tags".
  - `docs/kmp_dependencies.md` and `docs/upgrading_kotlin.md`.
  - `docs/kotlin.md`, generated by `bazel run //docs:write_docs` and checked by `//docs:write_docs_test`.
  - The `<!-- BEGIN generated by scripts/upgrade_kotlin.sh ... -->` regions belong to the upgrade tool.

## Where the branch-owned code lives

| Area | Files |
|---|---|
| Native rules | `kotlin/internal/native/`: `library.bzl`, `binary.bzl`, `test.bzl` (with `TestLauncher.kt`), `xctest.bzl` (with `XCTestLauncher.kt` and `XCTestShim.m`), `framework.bzl`, `import.bzl`, `link.bzl`, `klib.bzl` (compile, cache and link actions), `cache.bzl` (the aspect of the static caches), `providers.bzl`, `toolchains.bzl`, `targets.bzl`, `transition.bzl` |
| KMP | `kotlin/internal/kmp/`: `multiplatform.bzl` (library macro), `test.bzl` (test macro), `declaration.bzl`, `hierarchy.bzl`, `qualifiers.bzl`, `derive.bzl`, `fragment.bzl`, `fragments.bzl`, `ksp.bzl`, `ksp_run.sh` |
| Public entry points | `kotlin/native.bzl`, `kotlin/kmp.bzl`, `kotlin/native/platforms/` |
| Repositories | `src/main/starlark/core/repositories/`: `native.bzl` (extension), `native_compiler.bzl` (pins, bundle, cross-check), `kmp_maven.bzl`, `kmp_maven_impl.bzl`, `language_level.bzl` |
| Launcher | `src/main/kotlin/io/bazel/kotlin/native/`: `KonanLauncher.kt`, `BtapiKlibCompiler.kt`, `StaticCache.kt` |
| Test suite | `src/main/kotlin/io/bazel/kotlin/kmp/`: `MultiplatformTestSuite.kt` |
| Upgrade tool | `src/main/kotlin/io/bazel/kotlin/upgrade/`, `scripts/upgrade_kotlin.sh` |
| Tests | `src/test/starlark/internal/{native,kmp}/`, `src/test/starlark/internal/jvm/{kmp_fragments_test,toolchain_language_level_test}.bzl`, `src/test/starlark/{native_repositories_test,native_konan_properties,kmp_maven_test,kmp_maven_manifest}.bzl`, `src/test/starlark/rules/import_exports_tests.bzl`, `src/test/kotlin/io/bazel/kotlin/{native,upgrade,kmp}/`, `src/test/kotlin/io/bazel/kotlin/builder/tasks/AbsoluteFragmentSourcesTest.kt`, `src/test/integration/{CompileAvoidanceTest,NativeCompilationModesTest,NativeXctestTest,NativeDuplicateDeclarationsTest,NativePartialLinkageTest,AndroidLocalTestCoverageTest}.kt` |
| Examples | `examples/native` (including `variants`), `examples/kmp`, `examples/kmp_app` |
| Other | `docs/kmp.md`, `docs/kmp_dependencies.md`, `docs/upgrading_kotlin.md`, `third_party/rules_android_bzl_library_visibility.patch`, `.agents/skills/kmp-branch-scope/` (this skill) |

## Upstream files the branch modifies, and why

Keep every hunk in these files traceable to one of these reasons. `scope.sh files` lists the commits of each file.

- **JVM and Android rules**: `kotlin/internal/jvm/`
  - `attrs.bzl`: `kmp_fragments` and `kmp_opts` of the libraries.
  - `compile.bzl`: `kmp_opts` and then the fragment flags through `--kotlin_passthrough_flags`, a `kmp_opts` entry that
    starts with `--` rejected, and srcjar/kapt/KSP rejected with fragments. The
    leaf of a `kt_android_library` is `android`. `kmp_fragments` is one of the dependency attributes of
    `instrumented_files_info`.
  - `kt_jvm_library.bzl`: a library of fragments only still makes a jar.
  - `kt_jvm_test.bzl`, `kt_android_local_test.bzl`: no delta to upstream since `31f41e36`, which removed the
    `kmp_fragments` and `kmp_opts` that `a926cb0e` and `4a3a89e6` gave them. `scope.sh owner` still lists the commits.
  - `kt_android_local_test_impl.bzl`: `_process_stub` returns `testing.TestEnvironment` with `_expand_env` and
    `env_inherit` (`5271895a`).
  - `kt_android_library_impl.bzl`: fragments, with an `ExceptionsProcessor` that takes `kmp_fragments` for sources,
    and the coverage fix.
  - `kt_jvm_import.bzl`: `exports` of any JavaInfo.
  - `compiler_plugins.bzl`: `embeddable_classpath`, `kt_jvm_tool_transition`.
  - `kotlin/compiler/kapt.bzl`: an empty `embeddable_classpath`.
  - `BUILD`: bzl_library deps.
- **Providers and worker**:
  - `src/main/starlark/core/plugin/providers.bzl`: `KtCompilerPluginInfo.embeddable_classpath`.
  - `src/main/kotlin/io/bazel/kotlin/builder/tasks/jvm/btapi/BtapiTaskExecutor.kt`: `absoluteFragmentSources`.
- **Language levels and upgrades**:
  - `kotlin/internal/toolchains.bzl` and `src/main/starlark/core/compile/cli/BUILD.bazel`: language and API versions follow
    the compiler release.
  - `src/main/starlark/core/repositories/compiler.bzl`: `version.bzl` with `KOTLINC_VERSION`.
  - `KotlinAbstractTestBuilder.java`, `KotlinJvmTestBuilder.java`: 2.0 becomes 2.2.
  - Root `BUILD`: the ktlint fix target of the upgrade tool.
  - `examples/{android/bzl,dagger,deps/bzl}`: language level 2.3.
- **Settings**: `kotlin/settings/BUILD.bazel` and `BUILD.release.bazel` declare the eight settings and `:android`.
- **Packaging**:
  - `kotlin/BUILD`, `kotlin/BUILD.release.bazel` (keeps `kmp.bzl` out of the release filegroup).
  - `kotlin/internal/BUILD` and `BUILD.release.bazel`.
  - `src/main/kotlin/BUILD` and `BUILD.release.bazel`: the launcher (a `java_binary` in the release), and the jar of
    `MultiplatformTestSuite` (`kmp_test_suite`, a `java_import` in the release).
  - `src/main/starlark/core/repositories/BUILD`.
  - `MODULE.bazel` and `MODULE.release.bazel`: the `kotlin_native` extension and its repositories, the 7 native
    toolchains, apple_support and rules_cc (`cc_common` for the XCTest case). The release also adds rules_shell, which
    the root module already had.
  - `MODULE.bazel` alone also uses `kotlin_native_build_tools_api`, the API jar the launcher bundles. It also has the
    rules_android `single_version_override` with its patch, for the docs: the `bzl_library` targets of `android_library`
    and `android_local_test` are public.
- **CI and tests**:
  - `.bazelci/tests.yml`: no native on Windows, plus a macOS native task.
  - `.bazelrc`: `--deleted_packages` of the example packages.
  - `src/main/kotlin/io/bazel/kotlin/test/BazelIntegrationTestBase.kt`: keeps the exec bit.
  - `src/main/kotlin/io/bazel/kotlin/test/BazelIntegrationTestRunner.kt`: supports `.bazelci/tests.yml`'s
    `macos_integration_tests`, which runs `//examples:native`, `//examples:kmp` and `//examples:kmp_app` without
    `RULES_KOTLIN_REPOSITORY_CACHE`. Keep the `$TMPDIR` download-cache fallback and disable Bazel 9+'s repo contents
    cache there, so system cleanup cannot leave a hollow repository that Bazel trusts.
  - `src/test/integration/BUILD.bazel`, `src/test/starlark/**/BUILD.bazel`, `src/test/kotlin/.../tasks/BUILD.bazel`,
    `src/test/starlark/rules/plugin_dialect_tests.bzl`.
- **Docs**:
  - `README.md`, `examples/README.md`, `CHANGELOG.md`: summaries that link to `docs/kmp.md`.
  - `CompileAvoidance.md`: the KMP section.
  - `docs/BUILD.bazel`: stardoc.
  - `docs/kotlin.md`: generated.
- **Local files**: `.gitignore` ignores `.junie`, and keeps `examples/kmp/MODULE.bazel.lock` and
  `examples/kmp_app/MODULE.bazel.lock` out of its `MODULE.bazel.lock` pattern: they hold the facts of `kmp_maven`
  (`ff081aa8`). Every other lockfile stays local.

## Superseded designs: do not reintroduce

- The shell konanc launchers, `bin/konanc`/`run_konan`, and client OS/CPU detection. Use `KonanLauncher` and per-exec-host
  repositories instead.
- `KtNativeInfo`, plus the `KtKlibInfo` fields `cc_info`, `platform` and `module_name`, and `kt_klib_import.module_name`.
- `kt_source_set`, `KtSourceSetInfo`, `source_sets`, `depends_on`, `common_srcs`/`common_deps` and other `common_*` macro
  arguments, `<name>_common`, `<name>_<group>`, source sets in `runtime_deps`, and the `kt_source_set` JavaInfo.
- Per-platform lists inside `jvm`/`android` dicts and native group dicts (`targets = [...]`). Use `platforms` and
  `<attr>_<qualifier>` instead.
- Hub variant names `<lib>_<platform>`. They are now `<lib>.<platform>`.
- ABI jars on by default for fragment libraries. They are gated by `experimental_use_abi_jars` like every library.
- The analysis failure of a `kt_native_test` for a target other than the exec host's. Also the alias of
  `kt_multiplatform_library` selecting its native library on `native_<t>` of each listed target. It now selects on
  `//kotlin/native/platforms:native`.
- `KOTLIN_NATIVE_VERSION` derived from the JVM compiler release.
- Kotlin/Native 2.4.21, or any release older than `2.5.20-dev-4986`: its rows in `KOTLIN_NATIVE_PREBUILT` and
  `KOTLIN_NATIVE_LLVM`, its `konan.properties` excerpts in the tests, and the "Staying on Kotlin/Native 2.4.21" section
  of `docs/kmp.md` (`a16db5c5`).
- The konanc fallback of a release without a Build Tools API runtime, "whatever the setting says": the empty
  `com_github_jetbrains_kotlin_native_btapi` repository, `None` from `kotlin_native_btapi` and
  `kotlin_native_btapi_runtime`, an empty `btapi_runtime` of the toolchain for such a release, and a nullable
  `NativeRelease.btapiSha256`. A release without the checksums fails in the extension (`a16db5c5`).
- `upgrade-native` keeping the release of the JVM compiler when no `--keep` is given, and overrides or "Staying on
  Kotlin ..." sections that select Kotlin/Native of a release the Kotlin/Native tables do not pin (`a16db5c5`).
- Fragments formed by listing one source label in several lists, named after those lists (`jvm-native`), with
  `fragment_name` and the `owners` of a derived fragment. Declare an alias instead (`262e0f73`).
- The fallback for Bazel without `native.package_relative_label`, and diagnostics or migration tables for macro shapes that
  were never released.
- The iOS targets of a `kt_multiplatform_test` in `<name>_native`, a `kt_native_test` that nothing runs. They are
  `<name>_ios_lib` and `<name>_ios` (`e616b3ba`).
- `alwayslink` on the Kotlin/Native archive of `kt_native_xctest_library`, and `deps` in `ios` of `kt_multiplatform_test`
  as an error, which left the libraries of the test bundle to a wrapper of `ios_test_rule` (`499989e0`).
- Compiling a single-platform `kt_multiplatform_library` or `kt_multiplatform_test` whose sources are all in one group
  list as a `kt_kmp_fragment`, with the restrictions of `kmp_fragments` (`72720477`).
- Linking `kt_native_test` with konanc's default entry point alone (which writes no `TEST_SHARD_STATUS_FILE` and ignores
  `TESTBRIDGE_TEST_ONLY`), and forwarding a top-level `shard_count` of `kt_multiplatform_test` to `<name>_ios`
  (`11d884cb`, `51844834`).
- `opts` and `resources` in the `jvm`, `android` and `native` dicts of `kt_multiplatform_library` and
  `kt_multiplatform_test`, and a `select()` on `is_<konan target>` for the options of one konan target. Pass `opts`,
  `resources` and their `_<qualifier>` lists instead (`4a3a89e6`).
- A `kt_multiplatform_test` whose tests compile the test fragments themselves: `kmp_fragments` and `kmp_opts` on
  `kt_jvm_test`, `kt_android_local_test`, `kt_native_test` and `kt_native_xctest_library`, `attrs.test_kmp_attrs`,
  `link_native(fragments = ...)`, a second copy of the pipeline of `kt_multiplatform_library` in `test.bzl`, and
  `<name>.fragments` and `<name>_fragment_<f>` of a test. The test sources are `<name>_lib` (`31f41e36`).
- Running the tests of a klib that a native link gets with `-l`, e.g. a test library in `deps`, or of a klib whose
  static cache the link reads: the runner has none of its tests and exits with 0. Also a
  `kt_native_static_cache_incompatible` tag on test libraries as the guard against that (`31f41e36`).
- The pinned manifest of `kmp_maven`: the `manifest` attribute of `kmp_maven.install`, `kmp_manifest.json`,
  `bazel run @<hub>//pin`, the hub that fails until it is pinned, the `bazel_kmp_resolver` repository, and the schema
  version, `inputsHash` and `asked*` header of the manifest with `check-bazel-manifest`. The libraries are facts of
  `MODULE.bazel.lock` (`ff081aa8`).

## Decisions kept on purpose

- No entry-point attribute: use `link_opts = ["-e", "pkg.main"]`. `opts`/`link_opts` are konanc options, so a linker
  argument goes through `-linker-option`.
- `transitive_exports = True` stays the default for frameworks (Bazel `exports` are transitive).
- No analysis check for duplicate klib `unique_name` values: konanc reports both files, and since `c8e8cb6e` the
  launcher follows the report with a hint (see the group of `c8e8cb6e` below for the evidence).
- KSP actions keep the default shell env, the declared `generated` outputs and `-Xmx2g`. Only the KSP release the rules
  pin is supported.
- `select()` is rejected in the lists of the macro. Konan target names are snake_case (`ios_arm64`).
- Aliases list platforms only, never groups, and an alias of the platforms of a group, a platform or another alias is an
  error where the Kotlin Toolchain warns. A dep may be in two lists that are not above each other; a source may not
  (`262e0f73`).
- `examples/native` is a user-facing sample: matrix and flag tests go to `src/test/integration`, not into the example.
- Partial linkage (`514f836a`): the build setting selects the default for links, while `link_opts` can lower a single
  link or configure konanc's two partial-linkage diagnostics. The level is link-only: it does not change cache actions
  or whether a link reads caches. Warning behavior preserves konanc's unresolved references, which can still throw
  `IrLinkageError` at runtime.
- `kt_multiplatform_test` (`a926cb0e`):
  - It stands alone, with its own `platforms` and `aliases`: a macro cannot read the declaration of the library.
  - The associate of each platform test library is the library of its platform, not the alias, which gives a
    `kt_android_local_test` the JVM library.
  - Test fragments have the names of their qualifiers, without a suffix.
  - `kmp_fragments` is an attribute of libraries only: no test or binary rule has it.
  - The suite ships with the rules and compiles against the test runner jar of Bazel, so the release has no JUnit
    dependency. It reads the jar of the test library. A test that finds no test class fails.
  - The `test_suite` stays: Bazel skips an incompatible test that it reaches through a suite.
- iOS tests (`e616b3ba`, `499989e0`):
  - The Kotlin tests run in the process of an XCTest case, in the bundle of `ios_unit_test`: not `simctl spawn`, and not
    `konanc -produce test_bundle`, whose launcher no Kotlin/Native distribution ships.
  - `ios_test_rule` is passed by the caller: rules_kotlin has no `bazel_dep` on rules_apple.
  - `kt_native_xctest_library` has no `alwayslink` attribute: it runs the tests of its own sources and of its
    `test_libraries` (`31f41e36`), which all compile into the one object file that the XCTest case refers to.
  - A native library that a klib refers to is a dep of the test (`ios_unit_test(deps = ...)`, `ios = dict(deps = ...)`):
    no `cc_deps` on the library, and no `CcInfo` through the klibs.
- Single-platform fragment elision (`72720477`):
  - `derive_fragments` drops fragments only for a single listed platform whose sources are all in one list, as the
    Kotlin Toolchain does, not for two or more platforms that one fragment reaches, and there is no attribute to turn
    the rule off.
- Test environment, sharding and `--test_filter` (`5271895a`, `11d884cb`, `51844834`):
  - `env` and `env_inherit` are on `kt_native_test` only, not `kt_native_binary`, and `kotlin/internal/native/test.bzl`
    expands `env` itself so native rules do not load JVM rule files.
  - `TestLauncher.kt` filters `GeneratedSuites.suites` in-process (regex searched in `<suite name>#<test name>`, failing
    when unmatched or invalid) rather than generating `--ktest_regex_filter` (which splits options on `=` and
    full-matches), and deals filtered tests round-robin across shards; a custom `-e` in `link_opts` still overrides it.
  - `kt_multiplatform_test` omits a top-level `shard_count` on `<name>_ios` rather than failing the macro, while
    `ios = dict(shard_count = ...)` still reaches `<name>_ios`, and documents rather than rewrites `--test_filter` on a
    `test_suite` with `<name>_ios`.
- Options and resources per qualifier (`4a3a89e6`):
  - The JVM and Android options are `kmp_opts`, not `kotlinc_opts`: that attribute is the label of a typed
    `kt_kotlinc_options` that replaces the options of the toolchain. `kmp_opts` is next to `kmp_fragments`, an
    attribute of libraries only.
  - Options are folded as written: no normalization, no error for a repeated option and no de-duplication, since a
    flag and its value may be two options and a more specific option has to come last.
  - Resources reach the JVM and Android targets only, and a list of a qualifier that covers neither is an error rather
    than dropped. The lists are concatenated: one `resource_strip_prefix` per library or test, in its dict.
  - Resources of an Android library without sources are an error of the macro, not a change of the upstream
    `kt_android_library`, which builds a jar for sources or fragments only.
  - `ios = dict(resources = ...)` and `native = dict(data = ...)` of a test stay attributes of their rules.
- Test libraries (`31f41e36`):
  - The test macro calls the public `kt_multiplatform_library`, so its tests are built from what a custom test uses.
    It still parses the declaration first: its errors keep the `kt_multiplatform_test` prefix and the wording of a
    test, and it knows which platforms have a test.
  - No `jvm_test_rule`-style parameters next to `ios_test_rule`, and no Bazel 8 symbolic macro: a custom runner is
    its own targets over the test library, and Bazel 7 has to keep working.
  - `test_libraries`, not `deps`: konanc generates the runner for the klibs a link includes, so the attribute says
    which klibs those are. A test library that the link would also get with `-l` is an analysis error, not a silent
    choice of one of the two.
  - A link reads the caches below a test library through provider fields (`dep_caches`, `optimized_dep_caches`), not
    through a tag on the test library: a tag needs every test library to carry it and a check for one that does not.
    The aspect still registers the cache action of a test library, like that of any library; no test link has it as
    an input, so it does not run for a test.
  - The split of the attributes is a fixed list, not a guess from the attributes of each rule: `kotlinc_opts`,
    `javac_opts`, `module_name` and `resource_strip_prefix` of a dict go to the test library. `data` goes to the tests
    alone, as the library rules do not take it. `target_compatible_with` of the macro goes to the tests alone too: it
    is for the platform of the build, and `<name>_lib_native` also builds for the iOS platform of a test bundle, where
    such a constraint would skip `<name>_ios` instead of running it.
  - `kt_native_test` and `kt_native_xctest_library` keep `srcs` and `associates`, for a test without a library.
  - No alias for `<name>.fragments` or `<name>_fragment_<f>` of a test: nothing of the branch is released.
  - `kt_android_library` answers in the place of the `ExceptionsProcessor` of rules_android only for a library with
    fragments, `deps` and no file in `srcs` or `idl_srcs`, the one shape that processor rejects wrongly, and
    delegates every other library: they keep its IDL and implicit-export checks. Not a `manifest` on the test
    library: a local test needs none, and it adds resource processing. Not a `common_srcs` attribute either: it is
    an undocumented hook of rules_android, and it would name the sources of the fragments twice.
- Static caches (`73246a89`):
  - An aspect registers the cache actions, not the library rules: a `kt_klib_import` has no toolchain, and the aspect
    resolves the Kotlin/Native one as optional.
  - A link passes one `-Xcache-directory` per cache tree, not `-Xcached-library=<klib>,<cache>`, which needs the
    `unique_name` of the klib of a `kt_klib_import`. A pair is not used for a link that accepts two klibs of one
    `unique_name` either (`1e3ebc85`): it refuses the cache of the dropped klib, but not the caches of the libraries
    compiled against it.
  - The cache action of a library reads its own full klib, the compile klibs of its deps and the ABI trees of their
    caches, never the code of another cache. `KtKlibInfo` was as it was until `31f41e36` added `dep_klibs`.
  - Caches are debug code (`-g`), the flavour of the system cache, so a link with `-opt` reads none of them: since
    `f5cb634a` it reads caches of optimized code, of their own setting (see the group of `f5cb634a` below). A konan
    target without a system cache, or without staged link dependencies, keeps its link without an error.
  - `-Xpartial-linkage-loglevel=error` for the cache of a `kt_native_library`, and the default for a `kt_klib_import`.
  - The private klib of a linking rule has no cache: the link compiles it.
  - No patched compiler in rules_kotlin for the speed of cache actions.
  - Cache-flavor options (`81ddf342`) are the values `setupCommonOptionsForCaches` compares in the pinned compiler:
    with caches on, an affected `link_opts` option fails at analysis, unless the link has
    `kt_native_static_cache_incompatible`. Options outside that compiler list are not checked, and even an option at
    its default value fails because analysis does not know konanc's defaults. `-opt` and `-g` are not in the list.
  - `715153b3` checked the Linux x86_64 distribution in emulated `linux/amd64`: it has the `linux_x64` debug system
    cache but not the `linux_arm64` cache. The x64 cached links and binaries and the arm64 ELF check passed.
  - `kt_native_xctest_library` adds `-Wl,-dead_strip` to the link of its test bundle only when its own link reads
    caches (`link_reads_caches`, `a3065249`). Not always: a build with the setting off keeps the arguments of its
    bundle link, and a bundle that links today is not stripped. Not the `linkerOpts` of the klibs: analysis does not
    know which platform libraries a link uses, and the same need exists without caches. Not a link without caches for
    `-produce static`, and not a partial link of the archive (`ld -r -dead_strip`), a new action for what the bundle
    link does. The flag strips the whole bundle, the Swift and Objective-C deps of the test included.
- KMP example tests (`b9da1fb9`):
  - Local unit test scenarios split across `examples/kmp` (fragments, KSP, `kotlinx-coroutines-test`, Robolectric via
    `@robolectric` and `rules_android_maven` jars) and `examples/kmp_app` (Gradle layout and `.xctest` simulator
    bundles), rather than adding `rules_apple` to `examples/kmp` or a third workspace.
- The lockfile facts of `kmp_maven` (`ff081aa8`):
  - Facts of `MODULE.bazel.lock`, not a manifest file of the workspace: no second lockfile, no pin command and no
    unpinned hub. The price is Bazel 8.5 for `kmp_maven`; the other rules keep building with Bazel 7 and newer.
  - A fact per library and one per install, not one fact (Bazel rejects more than 7 levels of nesting) and not a JSON
    string (unreadable in a review). The resolver version and the inputs are in the fact, not `facts_version`
    (Bazel 9.3) and not a hash of the inputs. The `digest` makes a lockfile merged from two resolutions stale.
  - The resolver has no schema version: rules_kotlin pins a release and is upgraded with it. `kmp_maven.resolver`
    stays, and its version is the one the facts record.
  - Credentials come from the netrc file and from `KMP_MAVEN_CREDENTIAL_HELPER`, never from attributes of the tag.
    The credentials file of a resolution is emptied after the run.
  - The examples leave the lockfile mode at its default: the integration runner overrides rules_kotlin with the
    release archive, whose module graph differs, and Bazel rejects their lockfiles with `--lockfile_mode=error`
    then. `--lockfile_mode=error` is documented for users, and the example lockfiles are checked by hand.
  - `examples/kmp` and `examples/kmp_app` have `exclude/8.x`: Bazel 8 does not read a lockfile of Bazel 9, and
    would resolve again from the network.
- Nested example test cache (`354aaa92`):
  - Keep the repository-cache fallback under `$TMPDIR`, because the macOS test sandbox cannot write to home.
  - Disable the repo contents cache only on that fallback and only for Bazel 9 and newer; a caller-provided
    `RULES_KOTLIN_REPOSITORY_CACHE` stays unchanged.
- Nested example repository cache (`354aaa92`): the download cache remains under `$TMPDIR`, where system cleanup can
  cause downloads to be repeated. The fix has not been proposed upstream, and a Linux host with a tmp cleaner was not
  observed.
- Debug symbols (`96ce1600`):
  - A dSYM only for an Apple program link with `-g` in `link_opts`, read at analysis like `-opt` in
    `link_reads_caches`. Not for every Apple link: a default link keeps its arguments and its bytes, and light debug
    info makes the binary bigger. Not behind `--apple_generate_dsym`.
  - `-Xadd-light-debug=disable` stays on every link without a dSYM. With the prefix map `=.` the dSYM of such a link
    would be empty, and it is not an output.
  - A default output and a runfile, not an output group: the dSYM is beside a binary that Bazel runs.
  - The four settings of a dSYM link (the stand-in prefix map, the fixed temporary directory, `-oso_prefix` and
    `ZERO_AR_DATE`) are on that link only. The compile and cache actions keep `=.` and their environment.
  - The launcher deletes `Relocations` rather than rewriting it.
  - No dSYM for `kt_native_framework` and `kt_native_xctest_library`, which keep the flag with `-g` too, and none
    for the Linux targets.
- Duplicate top-level declarations (`77f6d27e`):
  - The guard is link-only: konanc sees the full klib closure there, and every duplicate a cache action could report is
    also in the link above it. Cache actions keep their warning behavior.
  - No sorted `-l` order: it would make an arbitrary winner deterministic, not resolve the duplicate. No per-binary
    `exclude` or `substitutions` attribute: it would skew compilation and caches.
  - First-party duplicates follow the one-version rule; Maven conflicts are resolved in `kmp_maven.install`; intentional
    per-binary first-party variants use a user-defined `label_flag` transition, not a rules_kotlin wrapper rule.
    Since `c8e8cb6e` the texts say how: `excluded_artifacts` or `substitutions` for two libraries that declare the
    same, the higher version among the `artifacts` for two versions of one library, and one install per link.
- Static caches of a link that tolerates duplicates (`50d37764`):
  - Only a link that fails on duplicate declarations reads caches. The klibs of a cache action are among those of the
    link above it, so without a duplicate among the klibs of the link each declaration has one klib, and a cache and
    the link resolve it alike. That konanc reports every duplicate among the klibs passed with `-l` was read in the
    Kotlin sources (`KlibDAGBuilderImpl`), not measured beyond the tests.
  - Decided at analysis in `link_reads_caches`, not in the toolchain: `static_caches` of the toolchain does not
    depend on the level, as a target can set the level `error` in `link_opts` under the setting `warning`.
  - A tolerant link drops the caches. Not an analysis failure: the setting `warning` stays the way to keep a build
    with duplicates working, with caches on or off. Not a warning. Not a strict link in `KonanLauncher` that links
    again without caches when it fails: a link runs once. The price is that a tolerant link without a duplicate
    loses the caches too.
  - No caches per link, as Gradle builds them: which klib wins a duplicate is known only when konanc reads the
    klibs, an aspect cannot see the link above it, and such caches would not be shared between binaries.
  - Every level but `error` is tolerant, and only `-Xwarning-level=IR_LINKER_WARNING:<level>` of `link_opts` sets
    one: `-nowarn` leaves a link strict, and it fails on a duplicate.
  - Cache actions keep their level, as in `77f6d27e`.
- Static caches of a link that accepts two klibs of one `unique_name` (`1e3ebc85`):
  - Decided at analysis in `link_reads_caches`, next to the level of `50d37764`, not in the toolchain.
  - No `-Xcached-library=<klib>,<cache>` pairing: konanc refuses the cache of the dropped klib, but the caches of the
    libraries compiled against it (`lib2` against `foo` 2.0.0 while the link keeps `foo` 1.0.0) stay wrong. Once a
    tolerant link reads no cache, each cached link has one klib per `unique_name`, and the directory-name match is
    unambiguous.
  - No aspect opt-out in `kt_native_cache_aspect` for a library whose `opts` set the strategy: no link above it reads its
    cache when that link is tolerant, so its cache action never runs. `//names:via_library` with caches on proves it;
    the opt-out is the fallback if such a link ever reads the cache.
  - Any value other than `deny` counts: konanc does not say which of two occurrences it follows, and
    `allow-all-with-warning` links every klib of a name.
  - A default link and a `deny` link keep their caches.
- Two klibs of one `unique_name`, and two `kmp_maven` installs (`c8e8cb6e`):
  - konanc is the check, with a launcher hint after it, not an analysis check. Analysis does not know the
    `unique_name` of a `kt_klib_import`, and Maven coordinates approximate it only. The failure is guaranteed at
    execution: in the experiment (`../kn-library-versions-experiment`) `//app:native_two_hubs` (`foo` 1.0.0 and 2.0.0)
    and `//app:native_same_version_two_hubs` (the byte-identical `foo` 2.0.0 of two installs) fail in the compilation
    of the sources of the binary, with caches on and off, and each shows the hint once.
  - The JVM half is not checked: `//app:jvm_two_hubs` of the experiment (its record of `311987ab`, not run again)
    builds with both jars on the class path and fails with `NoSuchMethodError` at run time, depending on the order of
    the `deps`. A check belongs to the upstream JVM rules, whose defaults the branch keeps; the docs say so.
  - One `kmp_maven.install` per link, not klib repositories shared by the installs that resolve the same file: the
    imports stay per install, so a link would still get two caches of one name, and installs that agree on a version
    today break on the next bump of one of them.
  - The hint is tied to a line of the tool output, like the one for duplicate declarations, and follows a warning as
    well as an error. One stream carries what konanc prints and what the Build Tools API logger reports, so it is
    printed once per action.
  - No Starlark check of a substitution of a library by a version of itself: the resolver rejects it with a message
    that names the reason. No text says that `substitutions` selects or forces a version.
- Static caches of optimized code (`f5cb634a`):
  - A setting of their own, off by default, not caches for every link with `-opt` once static caches are on: a link
    with `-opt` that reads caches gives up the optimization of the program as a whole across the cached libraries.
    Kotlin/Native keeps them off by default for the same reason (`enableReleaseBinaryCache`). In `examples/native`,
    `hello_release.kexe` grows from 556160 to 839376 bytes and its link drops from 7.1 s to 1.9 s.
  - Two outputs per library, `<name>.kncache` and `<name>.kncache_opt`, not one cache whose kind follows a
    configuration: konanc does not tell the kinds apart in a cache directory (a link with `-opt` over debug caches
    fails in `ld`, `Undefined symbols: _Konan_debugOperationsList`), and a build has links of both kinds over the
    same libraries. The rules hand each link its kind; the action of the other kind does not run for it.
  - `-Xbinary=enableReleaseBinaryCache=true` goes to the cache actions of optimized code and to the links that read
    them, before `link_opts`. Without it konanc fails the cache action (`... is going to be cached, but its
    dependency isn't: .../klib/common/stdlib`), and the link compiles every klib with the warning `Cached libraries
    will not be used with global optimizations`.
  - The `optimized_system_cache` attribute of the toolchain is mandatory, like `system_cache`:
    `define_kt_native_toolchain` is called by the toolchains of the rules and the fakes of the tests alone.
  - With the setting off nothing changes: `aquery` of a workspace with a binary, a test, a framework and an XCTest
    library, each with and without `-opt`, gave identical Kotlin/Native actions (param files included) against
    `f5cb634a` and `96d94211`, with no setting and with `experimental_native_static_caches`.
  - `link_opts = ["-opt", "-g"]` is no case of its own, with a dSYM over caches without debug code: konanc fails on
    it (`Unsupported combination of flags: -opt and -g. Please pick one.`), with and without caches.
- Persistent workers (`382034d7`):
  - A setting that is off by default, for klib compilations and cache actions, not a worker for every konanc
    action: Bazel runs a worker in the execroot unless the build has `--worker_sandboxing`, and keeps a pool of
    launcher processes (12 of 297 to 600 MB, 4.6 GB, after a build of `examples/native`). Links stay processes: few,
    heavy, and with an environment of their own (`ZERO_AR_DATE` for a dSYM), which a worker gets once.
  - Singleplex, not multiplex: the launcher sets `System.err`, `System.out` and `konan.home`, one per process. The
    actions declare no multiplex support, the launcher refuses a request with a request id, and `respond` is
    synchronized.
  - A request is a run of `KonanLauncher.run`, so scratch directories, `System.err`, hints and `konan.home` are per
    request, as in a process. Do not move state of a run into the worker loop.
  - The compiler is reused only for the same jar paths and digests, and dropped after a failure that is no
    compilation error. A request without digests (a process run, a test) never keeps it.
  - `WorkRequestHandler` of `@bazel_worker_java` directly, not `//src/main/kotlin/io/bazel/worker` of the JVM
    builders: that one binds `System.in`/`System.out` itself, serves multiplex requests, and reduces the result to
    0 or 1, while the launcher has three exit codes and decides by them whether to keep the compiler.
  - The gate it passed, which a rework has to pass again: outputs byte-identical to a build without workers, and
    the sum of the compile and cache action times of a cold build of `examples/native` at least 20% lower. Measured
    (three cold builds each, macOS arm64, static caches on, sandboxed workers with path mapping): 214.0 s without,
    108.6 s with, 88.8 s with `--noworker_sandboxing` (medians of the sums); median action 5.08 s and 1.35 s; cache
    actions alone 52.0 s and 43.6 s; the build as a whole 163 s and 149 s. The 215 output files had the same SHA-256
    in all nine builds.
  - With the setting off nothing changes: `aquery` of `examples/native` with param files gave the same output for
    `382034d7` and `023a8cc5`, with no setting (54 actions) and with both cache settings (72). With the setting on,
    only the `ExecutionInfo` of the 33 compilations and 18 cache actions differs.
  - `715153b3` also passed the full Linux example matrix in emulated `linux/amd64` worker mode, using worker-only
    strategies, sandboxing and path mapping; 34 workers started. Native x86_64 hardware was not available.
- Kotlin/Native releases (`a16db5c5`):
  - `experimental_native_build_tools_api=false` and the konanc klib compilation it selects stay: a tested opt-out of
    the in-process compilation (`NativeCompilationModesTest`), not version compatibility. A release needs the runtime
    checksums with the setting off too.
  - The floor is `2.5.20-dev-4986`, the first release with a Kotlin/Native Build Tools API. The rule in Starlark is
    "every selected release has the checksums of the runtime", not a version comparison: the launcher
    (`BtapiKlibCompiler`) already reports an older implementation, and the upgrade tool compares versions
    (`KotlinRelease.FIRST_NATIVE_BTAPI`).
  - A release without the checksums is a failure, not an unverified download of its runtime: an older release would
    fail late, with nothing that names `btapi_sha256`.
  - `upgrade <new> --keep <old>` accepts an older JVM release without a Kotlin/Native Build Tools API and keeps it
    for the JVM compiler only, rather than rejecting it: rejecting would block the next JVM upgrade from 2.4.21.
  - The GitHub release download of a Kotlin/Native distribution stays, for a later pin that is no dev build.

## Open ends at the snapshot

- The messages of `1e3c123d` (a folded rename) and `e0f1b4c7` (the resolver) are stale. Reword them only when the user
  asks. `examples/kmp_app/README.md` also still says `kt_android_local_test` does not propagate rule `env` (and
  `AndroidPlatformTest.kt` checks `TEST_TMPDIR` instead), written in `b9da1fb9` before `5271895a`.
- The messages of three commits differ from the form of `delivery.md` (`scope.sh delivery`): `81ddf342` and `809a8b3f`
  are not wrapped at 100 columns, `809a8b3f` has neither `Tests:` nor `Evidence:`, and `715153b3` has no body, with
  its three sections on one line and a literal `\n` between them. The four commits from `514f836a` to `715153b3` are
  one task that landed as four commits. Reword or squash them only when the user asks.
- Kotlin/Native is pinned to the dev build `2.5.20-dev-7220`, for its Build Tools API: the newest 2.5.20 dev build of
  the Kotlin dev Maven repository on 2026-12-04. `scripts/upgrade_kotlin.sh upgrade-native <new>` moves it and pins
  `<new>` alone. `2.5.20-Beta1-1`, which the dev repository also lists, is no dev build and was not tried.
- Kotlin/Native `2.5.20-dev-7220` (`a16db5c5`):
  - It ran on a macOS arm64 host with Bazel 9.3.2, and through `//examples:native` with Bazel 7 and 8. A `linux/amd64`
    Docker container emulated on an arm64 engine ran the four-mode matrix with Bazel 9.3.2; a native Linux x86_64 host
    and `bazel test //src/... //docs/...` on Bazel 7 and 8 were not tried.
  - A release other than the pinned one, selected with `btapi_sha256` or kept with `--keep`, has unit tests only.
  - `scripts/upgrade_kotlin.sh check-compat 2.4.21` did not run beyond the overrides it starts from: it would test the
    JVM compiler of 2.4.21 with the pinned Kotlin/Native.
  - The ABI jar statements of `CompileAvoidance.md` beyond `compile_avoidance_test`, and its sealed hierarchy caveat,
    were not measured again: the JVM compiler did not change.
  - `examples/KMP_TESTING.md`, an untracked file of the user in the shared checkout, still names `2.5.20-dev-5696`.
  - `a16db5c5` is unsigned, like `074283b0`, `39f8e07c`, `212eac0a`, `c6263b2b` and `81e7457e`, and so is the commit
    that records it in this map: the signer of the user was not available. Signing them rewrites `kmp`, which is the
    user's call.
- Linux x86_64 validation used an emulated `linux/amd64` container on an arm64 Docker engine; no native Linux x86_64
  host was available. Windows has no Kotlin/Native exec host.
- No example compiles Kotlin/Native with a compiler plugin through the Build Tools API.
- On Bazel 7 and 8, the launcher and KSP tool jars of native targets build in a second exec configuration.
- `bazel run //:buildifier.check` already exited 1 at `074283b0`, with 22 warnings in 16 files, none in the files of the
  latest commits. Check the files you change instead.
- Header klib limits: sealed hierarchies, inline functions.
- `kt_multiplatform_test` (`a926cb0e`, `e616b3ba`):
  - It ran on a macOS arm64 host, and the JVM, Android and `linux_x64` tests of `examples/kmp` in an emulated
    `linux/amd64` container (`31f41e36`). The Windows launcher of a JVM test was not tried.
  - The macro did not run on Bazel 7: the root workspace does not load there, and `examples/kmp` excludes 7.x.
  - A native test runs for the konan target of the exec host only. The iOS targets run in the simulator of an arm64 Mac
    through `<name>_ios`; Linux and Intel macOS hosts, where it is skipped, were not run. No devices, no test host app,
    one XCTest case per library (so `<name>_ios` has neither sharding nor per-Kotlin-test `--test_filter` inside the
    bundle, and a `<class>#<method>` filter on the `test_suite` fails `<name>_ios`), and no `macos_unit_test`, tvOS or
    watchOS.
  - A test lists its own deps: it does not inherit those of the library. No KSP of test sources, no `env` on
    `kt_native_binary`, and no `kmp_fragments` on `kt_jvm_binary`, `kt_native_binary` or `kt_native_framework`.
  - The tests of one platform of `examples/kmp` are not converted.
- Test libraries (`31f41e36`):
  - The analysis tests and the examples of KMP ran with Bazel 9.3.2 only; Bazel 7 and 8 ran `//examples:native`, which
    has no test library, and Bazel 8 the analysis of `AndroidLocalTestCoverageTest`. No `kt_android_library` of
    fragments only was analysed with Bazel 7.
  - On Linux, test libraries ran in the JVM, Android and native tests of `examples/kmp`, by default and with static
    caches, in the emulated container: not on x86_64 hardware, not with caches of optimized code, and
    `bazel test //src/... //docs/...` did not run there.
  - No test ran for `linux_arm64`, on an iOS device or on Windows, and `//shared:shared_test_ios` of
    `examples/kmp_app` ran without static caches only: with them, the iOS test of the macro runs in
    `NativeXctestTest`.
  - For a `kt_android_library` with fragments, `deps` and no file in `srcs` or `idl_srcs`, rules_android does not
    report `idl_import_root` without IDL sources or `idlopts` without the AOSP compiler: its `ExceptionsProcessor`
    does not run for that shape.
  - A `kt_android_library` with `deps` and no source at all, neither `srcs` nor fragments, keeps the error of
    rules_android.
  - If rules_android changes what its `ExceptionsProcessor` counts as sources, the override can be too narrow. The
    failure is then its message at analysis, which `test_macro_android_fragments_library_test` shows.
  - That a link which reads the cache of a klib it includes, or gets a test klib with `-l`, runs no test and exits
    with 0 was seen with konanc `2.5.20-dev-7220` for `macos_arm64` and debug caches, outside Bazel. The rules
    produce no such link, so no test of the rules shows it: `NativeCompilationModesTest` checks the names of the
    tests in the log and that the cache of the test library is not among those of the link.
  - The cache action of a test library is registered and is no input of a test link.
  - No `bazel coverage` run read a report of the JVM or Android test of the macro: `AndroidLocalTestCoverageTest`
    checks the analysis and the instrumented files.
  - Whether an IDE shows run gutters for test sources that a library owns was not checked.
  - `declare_fragments` and `leaf_fragments` of `multiplatform.bzl` have no user outside that file any more, and
    `konan_target_selects` only its unit test.
  - `31f41e36` has no co-author trailer: a `commit-msg` hook of the user strips it. Its first version, committed in
    the shared checkout, was unsigned, as the signer of the user failed then.
- Single-platform fragment elision (`72720477`):
  - `.srcjar`, kapt and `kt_ksp_plugin` on a single-platform library or test with one source list are covered at
    analysis only (no processor runs through the macro), no klib of such a target was compiled in a test, and
    `@OptionalExpectation` without `actual` was not checked.
- `kt_native_xctest_library` (`499989e0`):
  - No test of the rules links an archive with repeated members: it needs a klib that embeds static libraries, and the
    rules have no cinterop. kotlinconf-app was the evidence; it still has its wrapper until it moves to `499989e0`.
  - A coverage build in the gcov format fails to link a test bundle with an `objc_library`, unless the library disables
    `gcc_coverage_map_format` or the build sets `--experimental_use_llvm_covmap` (`docs/kmp.md`).
- Left for later steps of the Kotlin Toolchain port (`.junie/plans/kotlin-toolchain-features-porting.md`): dropping a
  fragment that only one other refines (for two or more platforms; `72720477` handles a single platform with one source
  list), `.java` in a fragment of the JVM and Android, and deps per fragment.
- Options and resources per qualifier (`4a3a89e6`):
  - Typed `kt_kotlinc_options` are not merged along the hierarchy, and scalar settings such as `module_name` are not
    inherited. No `resource_strip_prefix` per qualifier.
  - No resources for Kotlin/Native: none as `data` of a native test, none for `kt_native_library` or
    `kt_native_framework`.
  - An option is not checked against the compiler that gets it: `-Xjvm-default` in `opts` reaches konanc.
  - The macro failing for Android resources without sources has a unit test of `android_resources_error` only, as it
    fails while the package loads.
  - It ran on a macOS arm64 host with Bazel 9.3.2 and, through `//examples:kmp` and `//examples:kmp_app`, Bazel 8; not
    on Linux, Windows or Bazel 7.
- Static caches (`73246a89`):
  - The macOS arm64 distribution has system caches for `macos_arm64`, `ios_arm64` and `ios_simulator_arm64`. In the
    emulated Linux x86_64 distribution, `linux_x64-gSTATIC-system` is present and `linux_arm64-gSTATIC-system` is not;
    cached links and their binaries passed, and the arm64 cross-target ELF test passed. Native Linux hardware was not
    available. The setting was tested with Bazel 9.3.2.
  - `-opt` links read no caches by default; `f5cb634a` adds them behind `experimental_native_optimized_static_caches`.
    A cache-flavor option in `link_opts` fails at analysis when the link reads caches, as of `81ddf342`. The tag
    `kt_native_static_cache_incompatible` opts one link out. The check follows the pinned compiler's option list:
    options outside it are not checked, and an option at its default value is still rejected because analysis does not
    know konanc's defaults. Recheck the list on a Kotlin/Native upgrade.
  - The outputs grow (`docs/kmp.md` has the sizes of `examples/native`).
  - With header klibs off, the caches above an edited library all compile again. With them on, they also do when the
    ABI tree of its cache changes: a body that starts to use a declaration of another file of a dependency.
  - The rewrite of the archive member modes has a unit test only: no executor showed another mode than 644.
    `ZERO_AR_DATE` is not set for the cache actions, as `repro_check.sh` found no difference.
  - `KonanLauncherTest.kt` has a ktlint finding on line 302 since `b5406adc`; no ktlint test covers the test sources.
  - The distribution contains `linux_x64-optSTATIC-system` but no optimized cache for `linux_arm64`; the optimized
    cached links and binaries passed in the emulated Linux x86_64 matrix. Native x86_64 hardware was not available.
- Test bundles with static caches (`a3065249`):
  - The `linkerOpts` of the klibs do not reach the link of a test bundle, with or without caches: a system library
    that a test does use, e.g. `libresolv`, stays a dep or a `linkopts` of the `ios_unit_test`.
  - The fix ran for `ios_simulator_arm64` only. `ios_arm64` needs a device, and no test links a macOS test bundle.
- `kmp_maven` facts (`ff081aa8`):
  - No resolution of a private repository ran: the netrc credentials file and the credential helper are covered by
    unit tests of the arguments only.
  - The extension ran with Bazel 9.3.2 on macOS arm64 and Linux arm64. Bazel 8.5 to 9.2, Windows and Linux x86_64
    were not tried.
  - `SKILL.md` still lists "Bazel 7, 8 and 9 keep working" without the exception of `kmp_maven`.
  - A Kotlin upgrade refreshes the two committed lockfiles (`scripts/upgrade_kotlin.sh`), which then have to be
    committed with it.
- Debug symbols (`96ce1600`):
  - With static caches on, the dSYM covers the code the link compiles, not the cached libraries: the cache actions
    keep the prefix map `=.`. Giving them the stand-in map changes the bytes of every Apple cache, and was not tried
    for the test bundle of a `kt_native_xctest_library` or an app that links a framework.
  - It ran on a macOS arm64 host with Bazel 9.3.2. `hello_debug` was built once for `ios_simulator_arm64`; `ios_arm64`,
    a Linux exec host and `bazel test //src/... //docs/...` on Bazel 7 and 8 were not run. No test links with `-g` and
    `-opt` together.
  - `debug_trace_test` passes when either the trace of an exception the test catches or the log of a failing
    `bazel run` has `DebugTrace.kt:<line>`: which of the two a run took is not recorded.
  - A rule that expects one file from `DefaultInfo.files` of a binary gets the dSYM directory too.
- Duplicate top-level declarations (`77f6d27e`):
  - The guard was verified with the pinned compiler only, `2.5.20-dev-5696` and then `2.5.20-dev-7220`
    (`native_duplicate_declarations_test`), not with another supported release.
  - The integration test and manual cache checks ran on macOS arm64 only, not a Linux host.
  - In `2.5.20-dev-7220`, `IR_LINKER_WARNING` has one reporter and one message, duplicate declarations; it cannot fail an
    unrelated warning with this compiler. Recheck the category on a Kotlin/Native upgrade.
- Partial linkage (`514f836a`):
  - The default error was verified with the pinned compiler and a real macOS arm64 integration test. The Linux example
    matrix also passed in emulated `linux/amd64`, but native x86_64 hardware and other Kotlin/Native releases were not
    tried.
  - The launcher hint also names unmet `depends` from readable action klib manifests, but it does not enforce those
    names: a replacement library can provide the same signature. The hint is only added after a partial-linkage report.
- Static caches of a link that tolerates duplicates (`50d37764`):
  - A tolerant link reads no cache, also not those compiled against the klibs it resolves to. konanc checks the
    dependencies of the caches it builds itself (`CachedLibraries`, `CacheBuilder`, read, not run), not of those
    passed with `-Xcache-directory`. A check there would keep the matching caches; it is a change of the compiler
    and was not proposed upstream.
  - A build with the setting `warning` for every target gets no speed-up from the caches. Its overlapping Maven
    klibs are fixed in `kmp_maven.install`.
  - A duplicate with the standard library, or with a platform library of the distribution that the link does not
    refer to, is not reported by konanc, as before. This was read in the Kotlin sources, not tried.
  - `warning` is the only tolerant level that a test or a run used. `-nowarn` was tried with caches on.
  - It ran on a macOS arm64 host with Bazel 9.3.2 only: no Linux host, and no `bazel test //src/... //docs/...` on
    Bazel 7 and 8.
  - `../kn-static-cache-demo`, a workspace of the user outside the repository, showed the fault: its cases 6 and 8
    printed `b.x=4331208704` and `b.x=4307894272`, and print `b.x=42` against the tree of `50d37764`. Its README was
    not updated.
  - `50d37764` is unsigned, and so is the commit that records it in this map: the signer of the user did not answer
    and then failed, and the user chose unsigned commits.
- Static caches of a link that accepts two klibs of one `unique_name` (`1e3ebc85`):
  - A tolerant link keeps no cache, also a matching one, and the cache action of a library whose `opts` set the strategy
    stays registered (no aspect opt-out).
  - The klib that `allow-first-with-warning` keeps is the first in `-l` order: the commit relies on the order that the
    experiment showed, and konanc does not document it. `allow-all-with-warning` links both versions (finding 7).
  - Verified on macOS arm64 with the pinned compiler, against the lease; no Linux host.
  - The commit is unsigned and has no co-author trailer, like `50d37764`.
- Two klibs of one `unique_name`, and two `kmp_maven` installs (`c8e8cb6e`):
  - Nothing forces or lowers a version of a library, and `kmp_maven` is silent when the `artifacts` name two versions
    of one (rules_jvm_external warns): both belong to bazel-kmp-resolver. Probed against the tree of `c8e8cb6e`:
    `kotlinx-coroutines-core:1.10.2` resolves `kotlin-stdlib` to 2.1.0, to 2.4.21 with `kotlin-stdlib:2.4.21` among the
    `artifacts`, and still to 2.1.0 with `kotlin-stdlib:2.0.0` there; a substitution of `kotlin-stdlib` by its 2.4.21
    fails the resolution.
  - Two installs cannot meet in one Kotlin/Native link, also when they resolve the same version, and two versions on a
    JVM or Android class path stay unreported.
  - The hint matches the wording of konanc 2.5.20-dev-7220, `The same 'unique_name=...' found in more than one
    library`. With another wording the hint is lost and the error stays the raw one; `NativeDuplicateDeclarationsTest`
    fails then.
  - Verified on macOS arm64 with the pinned compiler, against the lease; no Linux host.
  - The commit is unsigned and has no co-author trailer, like `1e3ebc85`.
- Static caches of optimized code (`f5cb634a`):
  - The speed of the programs was not measured, only link time and size. The docs tell a user to leave the setting
    off for the binaries they ship.
  - It ran on a macOS arm64 host only, with Bazel 9.3.2 for the setting (`//examples:native` passes on Bazel 7, 8 and
    9 with it off). The distribution has `-optSTATIC-system` for `macos_arm64`, `ios_arm64` and
    `ios_simulator_arm64`, with the entries of their `-gSTATIC-system` (181, 183, 183); only `macos_arm64` links ran
    with the real compiler. The emulated Linux x86_64 distribution has `linux_x64-optSTATIC-system` but no optimized
    system cache for `linux_arm64`; optimized cached links passed in the matrix. Native Linux x86_64 hardware was not
    available.
  - In the experiment (`../kn-library-versions-experiment`), `//app:native_bar_opt` and `//app:native_bar_foo2_opt`
    (Maven klibs, `bar` compiled against `foo` 1.0.0) print the same with no setting, with static caches and with
    both settings; with both, the link takes 1.9 s instead of 7.0 s after two cache actions of 1.4 to 1.9 s, and the
    binary grows from 557072 to 840976 bytes.
  - The binary option is an experimental one of the pinned konanc 2.5.20-dev-7220. If a release drops it or changes
    the layout of the caches, `NativeCompilationModesTest` fails in its mode with both settings.
  - The cache action of optimized code passes neither `-g` nor `-Xadd-light-debug`, which a link without a dSYM
    disables. What debug information konanc leaves in such a cache was not inspected; `repro_check.sh` finds the
    caches and `hello_release.kexe` byte-identical across checkout paths.
  - `native_compilation_modes_test` takes about 13 minutes with the added mode (about 6 before).
  - The commit is unsigned and has no co-author trailer, like `c8e8cb6e`.
- Persistent workers (`382034d7`):
  - The native measurements ran on a macOS arm64 host only. The Linux x86_64 test matrix passed under amd64 emulation
    on an arm64 Docker engine with Bazel 9.3.2; it started 34 workers. No native Linux host, remote execution or
    dynamic execution was tested.
  - Without `--worker_sandboxing` a worker can read files that are no inputs of its action, as every Bazel worker.
    The unsandboxed builds of the measurement had the same outputs; nothing enforces it.
  - No test looks into the state the compiler keeps between two requests. The evidence is the byte comparison of
    `NativeCompilationModesTest` (sandboxed, both kinds of caches), of `repro_check.sh` and of the nine builds of
    the measurement, which cover five konan targets. A new konanc release needs these runs again.
  - The cache actions gain a sixth only: they spend their time generating code. Links are not in a worker.
  - Bazel's JSON profile lacked one or two of the 33 compilations in four of the six builds with workers; with the
    longest compilation of the build for each, the median sum with workers is 116.3 s instead of 108.6 s.
  - The memory of a pool is not bounded by the rules: `--worker_max_instances` and `--worker_quit_after_build` are
    the user's.
  - `native_compilation_modes_test` takes about 15 minutes with the added mode, and `repro_check.sh` about 8.
  - The commit is unsigned.
- The skill is tracked since `42b1225c`, but `SKILL.md` and `delivery.md` still call it local, `SKILL.md` says never to
  commit it, and `scope.sh delivery` only flags files under `.junie/`. A commit that updates this map cannot list itself
  in the ledger, so `scope.sh` marks it with `*`.

## How the branch validates a change

- `bazel test //src/... //docs/...` runs the analysis and unit tests, `KonanLauncherTest`, `MultiplatformTestSuiteTest`, the
  upgrade tests, `compile_avoidance_test`, `native_compilation_modes_test`, `native_duplicate_declarations_test`,
  `native_partial_linkage_test`, `native_xctest_test` and `android_local_test_coverage_test` (pass
  `--test_env=RULES_KOTLIN_REPOSITORY_CACHE=$(bazel info repository_cache)` when nested Bazel downloads hit Maven Central
  rate limits).
- `bazel run //docs:write_docs` runs after any rule or attr doc change.
- `bazel test //examples:native //examples:kmp //examples:kmp_app` runs the nested Bazel tests against the release
  archive. Use `--test_env=RULES_KOTLIN_REPOSITORY_CACHE=$(bazel info repository_cache)` for a persistent repository
  cache. Without it, a hollow Bazel 9 contents-cache entry can make the nested `info` fail loading
  `@@platforms//host:constraints.bzl`.
  Inside an example, `bazel test //...` runs with the network off and path mapping on.
- Manual checks: `examples/native/repro_check.sh` (byte-identical outputs across checkout paths, by default, with
  static caches on, with those of optimized code on as well, and with persistent workers; about 8 minutes),
  `examples/native/e2e_linux_docker.sh`, and `examples/native/e2e_linux_docker_matrix.sh` (the tests of the example
  in a `linux/amd64` container, in the same four modes).
- After a change of `kmp_maven` or of the installs of `examples/kmp` and `examples/kmp_app`: in each example,
  `bazel mod deps --lockfile_mode=update`, then `bazel --output_base=<scratch> mod deps --lockfile_mode=error` with
  an empty `XDG_CACHE_HOME`, which must pass without creating `rules_kotlin/bazel-kmp-resolver` there.
- buildifier `-mode=check -lint=warn` runs on the changed `.bzl`/`BUILD` files, and ktlint on the changed Kotlin.
- The results go under `Evidence:` of the one commit that delivers the change (`delivery.md`); `scope.sh delivery` shows
  the parts of its message.
