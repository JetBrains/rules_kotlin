"""Analysis tests for Kotlin/Native partial linkage options."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//kotlin:native.bzl", "kt_native_binary", "kt_native_framework", "kt_native_library", "kt_native_test", "kt_native_xctest_library")

# buildifier: disable=bzl-visibility
load("//kotlin/internal/native:klib.bzl", "kt_native_cache")

# buildifier: disable=bzl-visibility
load("//kotlin/internal/native:providers.bzl", "KtKlibInfo")

# buildifier: disable=bzl-visibility
load("//kotlin/internal/native:toolchains.bzl", "KT_NATIVE_TOOLCHAIN_TYPE")
load(
    ":common.bzl",
    "NO_LIGHT_DEBUG",
    "for_target",
    "not_on_windows",
    "single_action",
    "tool_arguments",
    "with_fake_cc_toolchain",
    "with_partial_linkage",
    "with_static_caches",
)

_PARTIAL_LINKAGE_LOG_LEVEL = "-Xpartial-linkage-loglevel="

def _link_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeLink").argv)
    levels = [arg for arg in tool if arg.startswith(_PARTIAL_LINKAGE_LOG_LEVEL)]

    asserts.equals(env, [_PARTIAL_LINKAGE_LOG_LEVEL + ctx.attr.expected_level], levels, str(tool))
    asserts.true(env, tool.index(NO_LIGHT_DEBUG) < tool.index(levels[0]), str(tool))

    return analysistest.end(env)

def _override_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeLink").argv)
    levels = [arg for arg in tool if arg.startswith(_PARTIAL_LINKAGE_LOG_LEVEL)]
    expected_levels = [_PARTIAL_LINKAGE_LOG_LEVEL + ctx.attr.expected_level] if ctx.attr.expected_level else []

    asserts.equals(env, expected_levels, levels, str(tool))
    asserts.equals(env, [ctx.attr.expected_option], [arg for arg in tool if arg == ctx.attr.expected_option], str(tool))

    return analysistest.end(env)

def _compile_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeKlibCompile").argv)

    asserts.equals(env, [], [arg for arg in tool if arg.startswith(_PARTIAL_LINKAGE_LOG_LEVEL)], str(tool))

    return analysistest.end(env)

def _cache_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeStaticCache").argv)

    asserts.equals(
        env,
        [_PARTIAL_LINKAGE_LOG_LEVEL + "error"],
        [arg for arg in tool if arg.startswith(_PARTIAL_LINKAGE_LOG_LEVEL)],
        str(tool),
    )

    return analysistest.end(env)

def _cache_action_target_impl(ctx):
    cache = ctx.actions.declare_directory(ctx.label.name + ".kncache")
    abi_cache = ctx.actions.declare_directory(ctx.label.name + ".kncache_abi")
    kt_native_cache(
        ctx,
        klib = ctx.attr.library[KtKlibInfo].klib,
        output = cache,
        abi_output = abi_cache,
        klib_deps = depset(),
        abi_caches = depset(),
        complete_linkage = True,
        optimized = False,
        progress_message = "Testing Kotlin/Native static cache options",
    )
    return [DefaultInfo(files = depset([cache, abi_cache]))]

_cache_action_target = rule(
    implementation = _cache_action_target_impl,
    attrs = {
        "library": attr.label(mandatory = True, providers = [KtKlibInfo]),
    },
    toolchains = [config_common.toolchain_type(KT_NATIVE_TOOLCHAIN_TYPE)],
)

_LINUX_ARM64 = for_target("linux_arm64")
_IOS_SIMULATOR_ARM64 = for_target("ios_simulator_arm64")
_XCTEST = with_fake_cc_toolchain(_IOS_SIMULATOR_ARM64)

_default_link_test = analysistest.make(
    _link_test_impl,
    attrs = {"expected_level": attr.string()},
    config_settings = _LINUX_ARM64,
)
_default_framework_test = analysistest.make(
    _link_test_impl,
    attrs = {"expected_level": attr.string()},
    config_settings = _IOS_SIMULATOR_ARM64,
)
_default_xctest_test = analysistest.make(
    _link_test_impl,
    attrs = {"expected_level": attr.string()},
    config_settings = _XCTEST,
)
_warning_test = analysistest.make(
    _link_test_impl,
    attrs = {"expected_level": attr.string()},
    config_settings = with_partial_linkage(_LINUX_ARM64, "warning"),
)
_override_test = analysistest.make(
    _override_test_impl,
    attrs = {
        "expected_level": attr.string(),
        "expected_option": attr.string(),
    },
    config_settings = _LINUX_ARM64,
)
_static_cache_test = analysistest.make(
    _cache_test_impl,
    config_settings = with_static_caches(_LINUX_ARM64),
)
_compile_test = analysistest.make(_compile_test_impl, config_settings = _LINUX_ARM64)

def partial_linkage_test_suite(name):
    """Declares analysis tests for partial linkage options of Native links.

    Args:
      name: the name of the test suite.
    """
    kt_native_library(
        name = "partial_linkage_library",
        srcs = ["testdata/DuplicateHello.kt"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "partial_linkage_binary",
        srcs = ["testdata/DuplicateMain.kt"],
        link_opts = ["-opt"],
        tags = ["manual"],
    )
    kt_native_test(
        name = "partial_linkage_native_test",
        srcs = ["testdata/DuplicateHello.kt"],
        link_opts = ["-opt"],
        tags = ["manual"],
    )
    kt_native_framework(
        name = "partial_linkage_framework",
        bundle_id = "org.example.PartialLinkage",
        link_opts = ["-opt"],
        srcs = ["testdata/DuplicateHello.kt"],
        tags = ["manual"],
    )
    kt_native_xctest_library(
        name = "partial_linkage_xctest",
        link_opts = ["-opt"],
        srcs = ["testdata/DuplicateHello.kt"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "partial_linkage_warning",
        srcs = ["testdata/DuplicateMain.kt"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "partial_linkage_level_override",
        srcs = ["testdata/DuplicateMain.kt"],
        link_opts = [_PARTIAL_LINKAGE_LOG_LEVEL + "warning"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "partial_linkage_minor_warning_level",
        srcs = ["testdata/DuplicateMain.kt"],
        link_opts = ["-Xwarning-level=MINOR_PARTIAL_LINKAGE_ISSUE:warning"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "partial_linkage_major_warning_level",
        srcs = ["testdata/DuplicateMain.kt"],
        link_opts = ["-Xwarning-level=MAJOR_PARTIAL_LINKAGE_ISSUE:warning"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "partial_linkage_minor_suppression",
        srcs = ["testdata/DuplicateMain.kt"],
        link_opts = ["-Xsuppress-warning=MINOR_PARTIAL_LINKAGE_ISSUE"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "partial_linkage_major_suppression",
        srcs = ["testdata/DuplicateMain.kt"],
        link_opts = ["-Xsuppress-warning=MAJOR_PARTIAL_LINKAGE_ISSUE"],
        tags = ["manual"],
    )

    _default_link_test(
        name = "partial_linkage_binary_test",
        target_under_test = ":partial_linkage_binary",
        expected_level = "error",
        target_compatible_with = not_on_windows(),
    )
    _default_link_test(
        name = "partial_linkage_native_test_test",
        target_under_test = ":partial_linkage_native_test",
        expected_level = "error",
        target_compatible_with = not_on_windows(),
    )
    _default_framework_test(
        name = "partial_linkage_framework_test",
        target_under_test = ":partial_linkage_framework",
        expected_level = "error",
        target_compatible_with = not_on_windows(),
    )
    _default_xctest_test(
        name = "partial_linkage_xctest_test",
        target_under_test = ":partial_linkage_xctest",
        expected_level = "error",
        target_compatible_with = not_on_windows(),
    )
    _warning_test(
        name = "partial_linkage_warning_test",
        target_under_test = ":partial_linkage_warning",
        expected_level = "warning",
        target_compatible_with = not_on_windows(),
    )
    _override_test(
        name = "partial_linkage_level_override_test",
        target_under_test = ":partial_linkage_level_override",
        expected_level = "warning",
        expected_option = _PARTIAL_LINKAGE_LOG_LEVEL + "warning",
        target_compatible_with = not_on_windows(),
    )
    _override_test(
        name = "partial_linkage_minor_warning_level_test",
        target_under_test = ":partial_linkage_minor_warning_level",
        expected_option = "-Xwarning-level=MINOR_PARTIAL_LINKAGE_ISSUE:warning",
        target_compatible_with = not_on_windows(),
    )
    _override_test(
        name = "partial_linkage_major_warning_level_test",
        target_under_test = ":partial_linkage_major_warning_level",
        expected_option = "-Xwarning-level=MAJOR_PARTIAL_LINKAGE_ISSUE:warning",
        target_compatible_with = not_on_windows(),
    )
    _override_test(
        name = "partial_linkage_minor_suppression_test",
        target_under_test = ":partial_linkage_minor_suppression",
        expected_option = "-Xsuppress-warning=MINOR_PARTIAL_LINKAGE_ISSUE",
        target_compatible_with = not_on_windows(),
    )
    _override_test(
        name = "partial_linkage_major_suppression_test",
        target_under_test = ":partial_linkage_major_suppression",
        expected_option = "-Xsuppress-warning=MAJOR_PARTIAL_LINKAGE_ISSUE",
        target_compatible_with = not_on_windows(),
    )
    _compile_test(
        name = "partial_linkage_compile_test",
        target_under_test = ":partial_linkage_library",
        target_compatible_with = not_on_windows(),
    )
    _cache_action_target(
        name = "partial_linkage_cache_action",
        library = ":partial_linkage_library",
        tags = ["manual"],
    )
    _static_cache_test(
        name = "partial_linkage_cache_test",
        target_under_test = ":partial_linkage_cache_action",
        target_compatible_with = not_on_windows(),
    )

    native.test_suite(
        name = name,
        tests = [
            ":partial_linkage_binary_test",
            ":partial_linkage_native_test_test",
            ":partial_linkage_framework_test",
            ":partial_linkage_xctest_test",
            ":partial_linkage_warning_test",
            ":partial_linkage_level_override_test",
            ":partial_linkage_minor_warning_level_test",
            ":partial_linkage_major_warning_level_test",
            ":partial_linkage_minor_suppression_test",
            ":partial_linkage_major_suppression_test",
            ":partial_linkage_compile_test",
            ":partial_linkage_cache_test",
        ],
    )
