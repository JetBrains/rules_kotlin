"""Analysis tests for the static caches of the Kotlin/Native rules: which libraries have one, and which a link reads.

See common.bzl for the fake toolchains. kt_native_cache_aspect registers the cache actions, on the
libraries below a linking rule: an analysis test reads the provider of the aspect, but not the
actions of an aspect, whose arguments //src/test/integration:native_compilation_modes_test checks.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(
    "//kotlin:native.bzl",
    "kt_klib_import",
    "kt_native_binary",
    "kt_native_framework",
    "kt_native_library",
    "kt_native_test",
    "kt_native_xctest_library",
)

# buildifier: disable=bzl-visibility
load("//kotlin/internal/native:cache.bzl", "kt_native_cache_aspect")

# buildifier: disable=bzl-visibility
load("//kotlin/internal/native:providers.bzl", "KtNativeCacheInfo")
load(
    ":common.bzl",
    "PACKAGE",
    "SYSTEM_CACHE",
    "SYSTEM_CACHE_FILE",
    "fake_klib",
    "for_target",
    "libraries",
    "not_on_windows",
    "prefixed",
    "single_action",
    "tool_arguments",
    "with_duplicate_declarations",
    "with_fake_cc_toolchain",
    "with_static_caches",
)

_CACHE_DIRECTORY = "-Xcache-directory="

# The konanc option with the level at which a link reports duplicate top-level declarations.
_DUPLICATE_DECLARATIONS_LEVEL = "-Xwarning-level=IR_LINKER_WARNING:"

# The konanc option with what a link does with two klibs of one unique_name: only with deny does it fail.
_DUPLICATED_UNIQUE_NAME_STRATEGY = "-Xklib-duplicated-unique-name-strategy="

# The flag with which the linker of a test bundle drops the code nothing refers to.
_DEAD_STRIP = "-Wl,-dead_strip"

def _basenames(paths):
    return sorted([path.rpartition("/")[2] for path in paths])

def _cached_link_test_impl(ctx):
    env = analysistest.begin(ctx)

    link = single_action(env, "KotlinNativeLink")
    tool = tool_arguments(link.argv)
    inputs = [f.path for f in link.inputs.to_list()]

    # The system cache first, with the caches of the libraries of the distribution, then the cache
    # of each library that has one.
    directories = prefixed(tool, _CACHE_DIRECTORY)
    asserts.equals(env, SYSTEM_CACHE % ctx.attr.konan_target, directories[0])
    asserts.true(env, SYSTEM_CACHE_FILE % ctx.attr.konan_target in inputs, "the system cache should be an input")
    asserts.equals(env, ctx.attr.caches, _basenames(directories[1:]))
    for directory in directories[1:]:
        asserts.true(env, directory in inputs, "%s should be an input" % directory)

    # A link reads the code of the caches, not their ABI trees, and no cache of another target.
    asserts.equals(env, [], [path for path in inputs if path.endswith(".kncache_abi")])
    asserts.equals(
        env,
        [],
        [path for path in inputs if "/klib/cache/" in path and not path.startswith(directories[0] + "/")],
    )

    # konanc still gets every klib: it finds the cache of a klib by the name of the klib, and
    # compiles the klibs without one.
    asserts.equals(env, ctx.attr.klibs, _basenames(libraries(tool)))

    return analysistest.end(env)

def _uncached_link_test_impl(ctx):
    env = analysistest.begin(ctx)

    link = single_action(env, "KotlinNativeLink")
    tool = tool_arguments(link.argv)
    asserts.equals(env, [], prefixed(tool, _CACHE_DIRECTORY))
    asserts.equals(
        env,
        [],
        [f.path for f in link.inputs.to_list() if ".kncache" in f.path or "/klib/cache/" in f.path],
    )
    asserts.equals(env, ctx.attr.klibs, _basenames(libraries(tool)))

    return analysistest.end(env)

def _xctest_dead_strip_test_impl(ctx):
    env = analysistest.begin(ctx)

    # The library tells the linker of the test bundle to strip dead code when its own link reads
    # caches, of which the bundle would link code that nothing uses, and only then.
    tool = tool_arguments(single_action(env, "KotlinNativeLink").argv)
    asserts.equals(env, ctx.attr.reads_caches, prefixed(tool, _CACHE_DIRECTORY) != [], str(tool))
    linker_inputs = analysistest.target_under_test(env)[CcInfo].linking_context.linker_inputs.to_list()
    flags = [flag for linker_input in linker_inputs for flag in linker_input.user_link_flags]
    asserts.equals(env, [_DEAD_STRIP] if ctx.attr.reads_caches else [], [flag for flag in flags if flag == _DEAD_STRIP], str(flags))

    return analysistest.end(env)

def _unstaged_link_test_impl(ctx):
    env = analysistest.begin(ctx)

    asserts.expect_failure(env, "the Kotlin/Native link dependencies of macos_arm64 are not staged")

    return analysistest.end(env)

def _cache_info_test_impl(ctx):
    env = analysistest.begin(ctx)

    info = analysistest.target_under_test(env)[KtNativeCacheInfo]
    asserts.equals(env, ctx.attr.cached, info.cached)

    # The caches of the target and of the libraries below it, each with its ABI tree, which are
    # outputs of the package of their library.
    caches = info.caches.to_list()
    asserts.equals(env, ctx.attr.caches, _basenames([cache.path for cache in caches]))
    asserts.equals(
        env,
        [name + "_abi" for name in ctx.attr.caches],
        _basenames([abi.path for abi in info.abi_caches.to_list()]),
    )
    for cache in caches:
        asserts.true(env, cache.is_directory, cache.path)
        asserts.equals(env, PACKAGE + "/" + cache.basename, cache.short_path)

    return analysistest.end(env)

_LINUX_ARM64 = with_static_caches(for_target("linux_arm64"))
_IOS_SIMULATOR_ARM64 = with_static_caches(for_target("ios_simulator_arm64"))

# With caches on and the build setting experimental_native_duplicate_declarations at warning.
_LINUX_ARM64_WITH_DUPLICATE_WARNINGS = with_duplicate_declarations(_LINUX_ARM64, "warning")

# The linux_arm64 toolchain of a distribution without a system cache for the target.
_LINUX_ARM64_WITHOUT_SYSTEM_CACHE = dict(_LINUX_ARM64, **{
    "//command_line_option:extra_toolchains": [
        str(Label("//%s:fake_linux_arm64_without_system_cache_toolchain" % PACKAGE)),
    ],
})

# A platform no Kotlin/Native toolchain builds for.
_WITHOUT_TOOLCHAIN = with_static_caches({
    "//command_line_option:platforms": [str(Label("//%s:cache_platform_without_toolchain" % PACKAGE))],
})

_LINK_ATTRS = {
    "caches": attr.string_list(doc = "the basenames of the caches of the libraries the link reads, sorted"),
    "klibs": attr.string_list(doc = "the basenames of the klibs the link gets with -l, sorted"),
    "konan_target": attr.string(doc = "the konan target of the link"),
}

_DEAD_STRIP_ATTRS = {
    "reads_caches": attr.bool(doc = "whether the link of the library reads caches"),
}

_INFO_ATTRS = {
    "cached": attr.bool(doc = "whether the target has a cache"),
    "caches": attr.string_list(doc = "the basenames of the caches of the target and of the libraries below it, sorted"),
}

cached_link_linux_arm64_test = analysistest.make(
    _cached_link_test_impl,
    attrs = _LINK_ATTRS,
    config_settings = _LINUX_ARM64,
)
cached_link_ios_simulator_arm64_test = analysistest.make(
    _cached_link_test_impl,
    attrs = _LINK_ATTRS,
    config_settings = _IOS_SIMULATOR_ARM64,
)
cached_xctest_link_test = analysistest.make(
    _cached_link_test_impl,
    attrs = _LINK_ATTRS,
    config_settings = with_fake_cc_toolchain(_IOS_SIMULATOR_ARM64),
)
cached_xctest_dead_strip_test = analysistest.make(
    _xctest_dead_strip_test_impl,
    attrs = _DEAD_STRIP_ATTRS,
    config_settings = with_fake_cc_toolchain(_IOS_SIMULATOR_ARM64),
)

# With the build setting off, as by default.
uncached_link_test = analysistest.make(
    _uncached_link_test_impl,
    attrs = _LINK_ATTRS,
    config_settings = for_target("linux_arm64"),
)
uncached_xctest_dead_strip_test = analysistest.make(
    _xctest_dead_strip_test_impl,
    attrs = _DEAD_STRIP_ATTRS,
    config_settings = with_fake_cc_toolchain(for_target("ios_simulator_arm64")),
)

# With the build setting on, for a link that cannot use caches.
uncached_link_with_static_caches_test = analysistest.make(
    _uncached_link_test_impl,
    attrs = _LINK_ATTRS,
    config_settings = _LINUX_ARM64,
)
uncached_link_without_system_cache_test = analysistest.make(
    _uncached_link_test_impl,
    attrs = _LINK_ATTRS,
    config_settings = _LINUX_ARM64_WITHOUT_SYSTEM_CACHE,
)
unstaged_link_with_static_caches_test = analysistest.make(
    _unstaged_link_test_impl,
    config_settings = with_static_caches(for_target("macos_arm64")),
    expect_failure = True,
)

# With both build settings: static caches on, and duplicate declarations as warnings.
uncached_link_with_duplicate_warnings_test = analysistest.make(
    _uncached_link_test_impl,
    attrs = _LINK_ATTRS,
    config_settings = _LINUX_ARM64_WITH_DUPLICATE_WARNINGS,
)
cached_link_with_duplicate_warnings_test = analysistest.make(
    _cached_link_test_impl,
    attrs = _LINK_ATTRS,
    config_settings = _LINUX_ARM64_WITH_DUPLICATE_WARNINGS,
)
xctest_dead_strip_with_duplicate_warnings_test = analysistest.make(
    _xctest_dead_strip_test_impl,
    attrs = _DEAD_STRIP_ATTRS,
    config_settings = with_duplicate_declarations(with_fake_cc_toolchain(_IOS_SIMULATOR_ARM64), "warning"),
)

cache_info_test = analysistest.make(
    _cache_info_test_impl,
    attrs = _INFO_ATTRS,
    config_settings = _LINUX_ARM64,
    extra_target_under_test_aspects = [kt_native_cache_aspect],
)
cache_info_off_test = analysistest.make(
    _cache_info_test_impl,
    attrs = _INFO_ATTRS,
    config_settings = for_target("linux_arm64"),
    extra_target_under_test_aspects = [kt_native_cache_aspect],
)
cache_info_without_system_cache_test = analysistest.make(
    _cache_info_test_impl,
    attrs = _INFO_ATTRS,
    config_settings = _LINUX_ARM64_WITHOUT_SYSTEM_CACHE,
    extra_target_under_test_aspects = [kt_native_cache_aspect],
)
cache_info_unstaged_test = analysistest.make(
    _cache_info_test_impl,
    attrs = _INFO_ATTRS,
    config_settings = with_static_caches(for_target("macos_arm64")),
    extra_target_under_test_aspects = [kt_native_cache_aspect],
)
cache_info_without_toolchain_test = analysistest.make(
    _cache_info_test_impl,
    attrs = _INFO_ATTRS,
    config_settings = _WITHOUT_TOOLCHAIN,
    extra_target_under_test_aspects = [kt_native_cache_aspect],
)

def native_cache_test_suite(name):
    """Declares the targets under test and the analysis tests of the static caches.

    The fake toolchains (common.bzl: define_fake_toolchains) must be declared in the package.

    Args:
      name: the name of the generated test_suite target.
    """

    # mid -> base, and exporting, which re-exports base. A test builds them for its konan target.
    kt_native_library(
        name = "cache_base",
        srcs = ["testdata/greeter.kt"],
        tags = ["manual"],
    )
    kt_native_library(
        name = "cache_mid",
        srcs = ["testdata/greeter.kt"],
        tags = ["manual"],
        deps = [":cache_base"],
    )
    kt_native_library(
        name = "cache_exporting",
        srcs = ["testdata/greeter.kt"],
        tags = ["manual"],
        exports = [":cache_base"],
    )

    # above_tagged -> tagged -> base: the tag turns the cache of tagged off.
    kt_native_library(
        name = "cache_tagged",
        srcs = ["testdata/greeter.kt"],
        tags = [
            "kt_native_static_cache_incompatible",
            "manual",
        ],
        deps = [":cache_base"],
    )
    kt_native_library(
        name = "cache_above_tagged",
        srcs = ["testdata/greeter.kt"],
        tags = ["manual"],
        deps = [":cache_tagged"],
    )

    # imported -> its cinterop klib, and the klib imported for another konan target.
    kt_klib_import(
        name = "cache_imported_cinterop",
        klib = "testdata/imported-cinterop.klib",
        konan_target = "linux_arm64",
        tags = ["manual"],
    )
    kt_klib_import(
        name = "cache_imported",
        klib = "testdata/imported.klib",
        konan_target = "linux_arm64",
        tags = ["manual"],
        deps = [":cache_imported_cinterop"],
    )
    kt_klib_import(
        name = "cache_imported_linux_x64",
        klib = "testdata/imported.klib",
        konan_target = "linux_x64",
        tags = ["manual"],
    )

    # A klib of a rule the aspect does not know: it cannot tell what the klib depends on.
    fake_klib(
        name = "cache_of_another_rule",
        konan_target = "linux_arm64",
        tags = ["manual"],
    )
    native.platform(
        name = "cache_platform_without_toolchain",
        constraint_values = [
            "@platforms//os:windows",
            "@platforms//cpu:x86_64",
        ],
        tags = ["manual"],
    )

    # The four linking rules, each with the libraries in the attribute that takes its klibs.
    kt_native_binary(
        name = "cache_hello",
        srcs = ["testdata/main.kt"],
        tags = ["manual"],
        deps = [":cache_mid"],
    )
    kt_native_test(
        name = "cache_mid_test",
        srcs = ["testdata/greeter.kt"],
        associates = [":cache_mid"],
        tags = ["manual"],
    )
    kt_native_framework(
        name = "CacheKit",
        tags = ["manual"],
        exports = [":cache_exporting"],
        deps = [":cache_mid"],
    )
    kt_native_xctest_library(
        name = "cache_mid_xctests",
        srcs = ["testdata/greeter.kt"],
        associates = [":cache_mid"],
        tags = ["manual"],
    )

    # Test libraries whose links differ in the caches they can read.
    kt_native_xctest_library(
        name = "cache_xctests_without_deps",
        srcs = ["testdata/greeter.kt"],
        tags = ["manual"],
    )
    kt_native_xctest_library(
        name = "cache_mid_xctests_opt",
        srcs = ["testdata/greeter.kt"],
        associates = [":cache_mid"],
        link_opts = ["-opt"],
        tags = ["manual"],
    )
    kt_native_xctest_library(
        name = "cache_mid_xctests_allow_first_names",
        srcs = ["testdata/greeter.kt"],
        associates = [":cache_mid"],
        link_opts = [_DUPLICATED_UNIQUE_NAME_STRATEGY + "allow-first-with-warning"],
        tags = ["manual"],
    )

    # Binaries whose links differ in the caches they can read.
    kt_native_binary(
        name = "cache_hello_without_deps",
        srcs = ["testdata/main.kt"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "cache_hello_opt",
        srcs = ["testdata/main.kt"],
        link_opts = ["-opt"],
        tags = ["manual"],
        deps = [":cache_mid"],
    )
    kt_native_binary(
        name = "cache_hello_duplicate_warnings",
        srcs = ["testdata/main.kt"],
        link_opts = [_DUPLICATE_DECLARATIONS_LEVEL + "warning"],
        tags = ["manual"],
        deps = [":cache_mid"],
    )
    kt_native_binary(
        name = "cache_hello_duplicate_errors",
        srcs = ["testdata/main.kt"],
        link_opts = [_DUPLICATE_DECLARATIONS_LEVEL + "error"],
        tags = ["manual"],
        deps = [":cache_mid"],
    )
    for strategy in ["allow-all-with-warning", "allow-first-with-warning", "deny"]:
        kt_native_binary(
            name = "cache_hello_%s_names" % strategy.replace("-", "_"),
            srcs = ["testdata/main.kt"],
            link_opts = [_DUPLICATED_UNIQUE_NAME_STRATEGY + strategy],
            tags = ["manual"],
            deps = [":cache_mid"],
        )
    kt_native_binary(
        name = "cache_hello_allow_first_names_opts",
        srcs = ["testdata/main.kt"],
        opts = [_DUPLICATED_UNIQUE_NAME_STRATEGY + "allow-first-with-warning"],
        tags = ["manual"],
        deps = [":cache_mid"],
    )
    kt_native_binary(
        name = "cache_hello_above_tagged",
        srcs = ["testdata/main.kt"],
        tags = ["manual"],
        deps = [":cache_above_tagged"],
    )
    kt_native_binary(
        name = "cache_hello_imported",
        srcs = ["testdata/main.kt"],
        tags = ["manual"],
        deps = [":cache_imported"],
    )

    mid_caches = ["cache_base.kncache", "cache_mid.kncache"]
    mid_klibs = ["cache_base.klib", "cache_mid.klib"]

    # Every linking rule reads the caches of the libraries of its deps, associates and exports.
    cached_link_linux_arm64_test(
        name = "cache_binary_link_test",
        target_under_test = ":cache_hello",
        caches = mid_caches,
        klibs = mid_klibs,
        konan_target = "linux_arm64",
        target_compatible_with = not_on_windows(),
    )
    cached_link_linux_arm64_test(
        name = "cache_test_link_test",
        target_under_test = ":cache_mid_test",
        caches = mid_caches,
        klibs = mid_klibs,
        konan_target = "linux_arm64",
        target_compatible_with = not_on_windows(),
    )
    cached_link_ios_simulator_arm64_test(
        name = "cache_framework_link_test",
        target_under_test = ":CacheKit",
        caches = sorted(mid_caches + ["cache_exporting.kncache"]),
        klibs = sorted(mid_klibs + ["cache_exporting.klib"]),
        konan_target = "ios_simulator_arm64",
        target_compatible_with = not_on_windows(),
    )
    cached_xctest_link_test(
        name = "cache_xctest_link_test",
        target_under_test = ":cache_mid_xctests",
        caches = mid_caches,
        klibs = mid_klibs,
        konan_target = "ios_simulator_arm64",
        target_compatible_with = not_on_windows(),
    )

    # The test bundle of a library whose link reads caches strips dead code, also when the link
    # reads the system cache alone. With -opt, with duplicate declarations as warnings, with klibs
    # of one unique_name accepted, and without the build setting, it links as it does in a build
    # without caches.
    cached_xctest_dead_strip_test(
        name = "cache_xctest_dead_strip_test",
        target_under_test = ":cache_mid_xctests",
        reads_caches = True,
        target_compatible_with = not_on_windows(),
    )
    cached_xctest_dead_strip_test(
        name = "cache_xctest_without_deps_dead_strip_test",
        target_under_test = ":cache_xctests_without_deps",
        reads_caches = True,
        target_compatible_with = not_on_windows(),
    )
    cached_xctest_dead_strip_test(
        name = "cache_xctest_opt_dead_strip_test",
        target_under_test = ":cache_mid_xctests_opt",
        target_compatible_with = not_on_windows(),
    )
    xctest_dead_strip_with_duplicate_warnings_test(
        name = "cache_xctest_duplicate_warnings_dead_strip_test",
        target_under_test = ":cache_mid_xctests",
        target_compatible_with = not_on_windows(),
    )
    cached_xctest_dead_strip_test(
        name = "cache_xctest_allow_first_names_dead_strip_test",
        target_under_test = ":cache_mid_xctests_allow_first_names",
        target_compatible_with = not_on_windows(),
    )
    uncached_xctest_dead_strip_test(
        name = "cache_off_xctest_dead_strip_test",
        target_under_test = ":cache_mid_xctests",
        target_compatible_with = not_on_windows(),
    )

    # A link without libraries still takes the libraries of the distribution from the system cache.
    cached_link_linux_arm64_test(
        name = "cache_link_without_deps_test",
        target_under_test = ":cache_hello_without_deps",
        konan_target = "linux_arm64",
        target_compatible_with = not_on_windows(),
    )

    # The link compiles the tagged library and the one above it, and reads the cache below them.
    cached_link_linux_arm64_test(
        name = "cache_link_above_tagged_test",
        target_under_test = ":cache_hello_above_tagged",
        caches = ["cache_base.kncache"],
        klibs = ["cache_above_tagged.klib", "cache_base.klib", "cache_tagged.klib"],
        konan_target = "linux_arm64",
        target_compatible_with = not_on_windows(),
    )
    cached_link_linux_arm64_test(
        name = "cache_link_imported_test",
        target_under_test = ":cache_hello_imported",
        caches = ["cache_imported.kncache", "cache_imported_cinterop.kncache"],
        klibs = ["imported-cinterop.klib", "imported.klib"],
        konan_target = "linux_arm64",
        target_compatible_with = not_on_windows(),
    )

    # Without the build setting, with -opt, and for a konan target without a system cache, a link
    # is the one of a build without caches.
    uncached_link_test(
        name = "cache_off_link_test",
        target_under_test = ":cache_hello",
        klibs = mid_klibs,
        target_compatible_with = not_on_windows(),
    )
    uncached_link_with_static_caches_test(
        name = "cache_opt_link_test",
        target_under_test = ":cache_hello_opt",
        klibs = mid_klibs,
        target_compatible_with = not_on_windows(),
    )
    uncached_link_without_system_cache_test(
        name = "cache_without_system_cache_link_test",
        target_under_test = ":cache_hello",
        klibs = mid_klibs,
        target_compatible_with = not_on_windows(),
    )

    # A link that does not fail on duplicate top-level declarations reads no cache: a cache holds
    # the code of its klib against the declarations of the deps of that klib, and the link may pick
    # another klib for one of them. The level is that of the build setting, unless the link_opts
    # have one.
    uncached_link_with_duplicate_warnings_test(
        name = "cache_duplicate_warnings_link_test",
        target_under_test = ":cache_hello",
        klibs = mid_klibs,
        target_compatible_with = not_on_windows(),
    )
    uncached_link_with_static_caches_test(
        name = "cache_duplicate_warnings_link_opts_link_test",
        target_under_test = ":cache_hello_duplicate_warnings",
        klibs = mid_klibs,
        target_compatible_with = not_on_windows(),
    )
    cached_link_with_duplicate_warnings_test(
        name = "cache_duplicate_errors_link_opts_link_test",
        target_under_test = ":cache_hello_duplicate_errors",
        caches = mid_caches,
        klibs = mid_klibs,
        konan_target = "linux_arm64",
        target_compatible_with = not_on_windows(),
    )

    # A link whose link_opts accept two klibs of one unique_name reads no cache either: konanc
    # finds a cache by the unique_name of its klib, so the cache it reads can be that of a klib it
    # dropped. The strategy deny, the default, fails such a link, and the opts of the compilation
    # of the srcs do not reach the link: both read the caches.
    uncached_link_with_static_caches_test(
        name = "cache_allow_first_names_link_test",
        target_under_test = ":cache_hello_allow_first_with_warning_names",
        klibs = mid_klibs,
        target_compatible_with = not_on_windows(),
    )
    uncached_link_with_static_caches_test(
        name = "cache_allow_all_names_link_test",
        target_under_test = ":cache_hello_allow_all_with_warning_names",
        klibs = mid_klibs,
        target_compatible_with = not_on_windows(),
    )
    cached_link_linux_arm64_test(
        name = "cache_deny_names_link_test",
        target_under_test = ":cache_hello_deny_names",
        caches = mid_caches,
        klibs = mid_klibs,
        konan_target = "linux_arm64",
        target_compatible_with = not_on_windows(),
    )
    cached_link_linux_arm64_test(
        name = "cache_allow_first_names_opts_link_test",
        target_under_test = ":cache_hello_allow_first_names_opts",
        caches = mid_caches,
        klibs = mid_klibs,
        konan_target = "linux_arm64",
        target_compatible_with = not_on_windows(),
    )

    # A konan target whose link dependencies are not staged fails to link as without caches.
    unstaged_link_with_static_caches_test(
        name = "cache_unstaged_link_fails_test",
        target_under_test = ":cache_hello",
        target_compatible_with = not_on_windows(),
    )

    # A library has a cache, with those of its deps and of its exports.
    cache_info_test(
        name = "cache_info_test",
        target_under_test = ":cache_mid",
        cached = True,
        caches = mid_caches,
        target_compatible_with = not_on_windows(),
    )
    cache_info_test(
        name = "cache_info_exports_test",
        target_under_test = ":cache_exporting",
        cached = True,
        caches = ["cache_base.kncache", "cache_exporting.kncache"],
        target_compatible_with = not_on_windows(),
    )
    cache_info_test(
        name = "cache_info_imported_test",
        target_under_test = ":cache_imported",
        cached = True,
        caches = ["cache_imported.kncache", "cache_imported_cinterop.kncache"],
        target_compatible_with = not_on_windows(),
    )

    # A tagged library has none, and neither has a library above it: both pass on the caches below.
    cache_info_test(
        name = "cache_info_tagged_test",
        target_under_test = ":cache_tagged",
        caches = ["cache_base.kncache"],
        target_compatible_with = not_on_windows(),
    )
    cache_info_test(
        name = "cache_info_above_tagged_test",
        target_under_test = ":cache_above_tagged",
        caches = ["cache_base.kncache"],
        target_compatible_with = not_on_windows(),
    )

    # Nor has a klib of another konan target than the toolchain's, or of another rule.
    cache_info_test(
        name = "cache_info_of_another_target_test",
        target_under_test = ":cache_imported_linux_x64",
        target_compatible_with = not_on_windows(),
    )
    cache_info_test(
        name = "cache_info_of_another_rule_test",
        target_under_test = ":cache_of_another_rule",
        target_compatible_with = not_on_windows(),
    )

    # No library has one without the build setting, for a konan target without a system cache or
    # without staged link dependencies, or on a platform without a Kotlin/Native toolchain.
    cache_info_off_test(
        name = "cache_info_off_test",
        target_under_test = ":cache_mid",
        target_compatible_with = not_on_windows(),
    )
    cache_info_without_system_cache_test(
        name = "cache_info_without_system_cache_test",
        target_under_test = ":cache_mid",
        target_compatible_with = not_on_windows(),
    )
    cache_info_unstaged_test(
        name = "cache_info_unstaged_test",
        target_under_test = ":cache_mid",
        target_compatible_with = not_on_windows(),
    )
    cache_info_without_toolchain_test(
        name = "cache_info_without_toolchain_test",
        target_under_test = ":cache_imported",
    )

    native.test_suite(
        name = name,
        tests = [
            ":cache_allow_all_names_link_test",
            ":cache_allow_first_names_link_test",
            ":cache_allow_first_names_opts_link_test",
            ":cache_binary_link_test",
            ":cache_deny_names_link_test",
            ":cache_duplicate_errors_link_opts_link_test",
            ":cache_duplicate_warnings_link_opts_link_test",
            ":cache_duplicate_warnings_link_test",
            ":cache_framework_link_test",
            ":cache_info_above_tagged_test",
            ":cache_info_exports_test",
            ":cache_info_imported_test",
            ":cache_info_of_another_rule_test",
            ":cache_info_of_another_target_test",
            ":cache_info_off_test",
            ":cache_info_tagged_test",
            ":cache_info_test",
            ":cache_info_unstaged_test",
            ":cache_info_without_system_cache_test",
            ":cache_info_without_toolchain_test",
            ":cache_link_above_tagged_test",
            ":cache_link_imported_test",
            ":cache_link_without_deps_test",
            ":cache_off_link_test",
            ":cache_off_xctest_dead_strip_test",
            ":cache_opt_link_test",
            ":cache_test_link_test",
            ":cache_unstaged_link_fails_test",
            ":cache_without_system_cache_link_test",
            ":cache_xctest_allow_first_names_dead_strip_test",
            ":cache_xctest_dead_strip_test",
            ":cache_xctest_duplicate_warnings_dead_strip_test",
            ":cache_xctest_link_test",
            ":cache_xctest_opt_dead_strip_test",
            ":cache_xctest_without_deps_dead_strip_test",
        ],
    )
