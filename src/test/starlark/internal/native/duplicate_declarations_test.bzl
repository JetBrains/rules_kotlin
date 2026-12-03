"""Analysis tests for the Kotlin/Native duplicate declaration link option."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//kotlin:native.bzl", "kt_native_binary", "kt_native_framework", "kt_native_library", "kt_native_test", "kt_native_xctest_library")
load(
    ":common.bzl",
    "NO_LIGHT_DEBUG",
    "for_target",
    "not_on_windows",
    "single_action",
    "tool_arguments",
    "with_duplicate_declarations",
    "with_fake_cc_toolchain",
)

def _link_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeLink").argv)
    levels = [arg for arg in tool if arg.startswith("-Xwarning-level=IR_LINKER_WARNING:")]

    asserts.equals(env, ["-Xwarning-level=IR_LINKER_WARNING:error"], levels, str(tool))
    asserts.true(env, tool.index(NO_LIGHT_DEBUG) < tool.index(levels[0]), str(tool))
    asserts.true(env, tool.index(levels[0]) < tool.index("-opt"), str(tool))

    return analysistest.end(env)

def _warning_link_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeLink").argv)

    asserts.equals(env, [], [arg for arg in tool if arg.startswith("-Xwarning-level=")], str(tool))

    return analysistest.end(env)

def _override_link_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeLink").argv)

    asserts.equals(
        env,
        ["-Xwarning-level=IR_LINKER_WARNING:warning"],
        [arg for arg in tool if arg.startswith("-Xwarning-level=IR_LINKER_WARNING:")],
        str(tool),
    )

    return analysistest.end(env)

def _compile_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeKlibCompile").argv)

    asserts.equals(env, [], [arg for arg in tool if arg.startswith("-Xwarning-level=")], str(tool))

    return analysistest.end(env)

_LINUX_ARM64 = for_target("linux_arm64")
_IOS_SIMULATOR_ARM64 = for_target("ios_simulator_arm64")
_XCTEST = with_fake_cc_toolchain(_IOS_SIMULATOR_ARM64)

default_binary_test = analysistest.make(_link_test_impl, config_settings = _LINUX_ARM64)
default_native_test = analysistest.make(_link_test_impl, config_settings = _LINUX_ARM64)
default_framework_test = analysistest.make(_link_test_impl, config_settings = _IOS_SIMULATOR_ARM64)
default_xctest_test = analysistest.make(_link_test_impl, config_settings = _XCTEST)
warning_test = analysistest.make(
    _warning_link_test_impl,
    config_settings = with_duplicate_declarations(_LINUX_ARM64, "warning"),
)
override_test = analysistest.make(_override_link_test_impl, config_settings = _LINUX_ARM64)
compile_test = analysistest.make(_compile_test_impl, config_settings = _LINUX_ARM64)

def duplicate_declarations_test_suite(name):
    """Declares analysis tests for the duplicate declaration setting of Native link actions.

    Args:
      name: the name of the test suite.
    """
    kt_native_binary(
        name = "duplicate_declarations_binary",
        srcs = ["testdata/DuplicateMain.kt"],
        link_opts = ["-opt"],
        tags = ["manual"],
    )
    kt_native_test(
        name = "duplicate_declarations_native_test",
        srcs = ["testdata/DuplicateHello.kt"],
        link_opts = ["-opt"],
        tags = ["manual"],
    )
    kt_native_framework(
        name = "duplicate_declarations_framework",
        bundle_id = "org.example.DuplicateDeclarations",
        link_opts = ["-opt"],
        srcs = ["testdata/DuplicateHello.kt"],
        tags = ["manual"],
    )
    kt_native_xctest_library(
        name = "duplicate_declarations_xctest",
        link_opts = ["-opt"],
        srcs = ["testdata/DuplicateHello.kt"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "duplicate_declarations_warning",
        srcs = ["testdata/DuplicateMain.kt"],
        tags = ["manual"],
    )
    kt_native_binary(
        name = "duplicate_declarations_override",
        srcs = ["testdata/DuplicateMain.kt"],
        link_opts = ["-Xwarning-level=IR_LINKER_WARNING:warning"],
        tags = ["manual"],
    )
    kt_native_library(
        name = "duplicate_declarations_library",
        srcs = ["testdata/DuplicateHello.kt"],
        tags = ["manual"],
    )

    default_binary_test(
        name = "duplicate_declarations_binary_test",
        target_under_test = ":duplicate_declarations_binary",
        target_compatible_with = not_on_windows(),
    )
    default_native_test(
        name = "duplicate_declarations_native_test_test",
        target_under_test = ":duplicate_declarations_native_test",
        target_compatible_with = not_on_windows(),
    )
    default_framework_test(
        name = "duplicate_declarations_framework_test",
        target_under_test = ":duplicate_declarations_framework",
        target_compatible_with = not_on_windows(),
    )
    default_xctest_test(
        name = "duplicate_declarations_xctest_test",
        target_under_test = ":duplicate_declarations_xctest",
        target_compatible_with = not_on_windows(),
    )
    warning_test(
        name = "duplicate_declarations_warning_test",
        target_under_test = ":duplicate_declarations_warning",
        target_compatible_with = not_on_windows(),
    )
    override_test(
        name = "duplicate_declarations_override_test",
        target_under_test = ":duplicate_declarations_override",
        target_compatible_with = not_on_windows(),
    )
    compile_test(
        name = "duplicate_declarations_compile_test",
        target_under_test = ":duplicate_declarations_library",
        target_compatible_with = not_on_windows(),
    )

    native.test_suite(
        name = name,
        tests = [
            ":duplicate_declarations_binary_test",
            ":duplicate_declarations_native_test_test",
            ":duplicate_declarations_framework_test",
            ":duplicate_declarations_xctest_test",
            ":duplicate_declarations_warning_test",
            ":duplicate_declarations_override_test",
            ":duplicate_declarations_compile_test",
        ],
    )
