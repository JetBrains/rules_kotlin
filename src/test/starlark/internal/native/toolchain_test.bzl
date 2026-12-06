"""Analysis tests for the Kotlin/Native toolchain.

See common.bzl for the fake toolchains, and binary_test.bzl for the link action.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load(
    ":common.bzl",
    "BTAPI_RUNTIME",
    "DEPS",
    "DEP_NAMES",
    "FAKE_HOST",
    "HOME",
    "OPTIMIZED_SYSTEM_CACHE",
    "OPTIMIZED_SYSTEM_CACHE_FILE",
    "SYSTEM_CACHE",
    "SYSTEM_CACHE_FILE",
    "not_on_windows",
    "with_header_klibs",
    "with_native_btapi",
    "with_optimized_static_caches",
    "with_persistent_workers",
    "with_static_caches",
)

def _toolchain_info_test_impl(ctx):
    env = analysistest.begin(ctx)

    info = analysistest.target_under_test(env)[platform_common.ToolchainInfo]
    asserts.equals(env, "linux_arm64", info.konan_target)
    asserts.equals(env, FAKE_HOST, info.konan_host)
    asserts.false(env, info.is_apple)
    asserts.equals(env, HOME, info.konan_home.path)
    asserts.equals(env, HOME + "/konan", info.konan.path)
    asserts.equals(env, HOME + "/klib/common/stdlib", info.stdlib.path)
    asserts.equals(env, HOME + "/klib/platform/linux_arm64", info.platform_libs.path)

    # Only what klib compilation for linux_arm64 reads: no other target, no bin/, no klib/cache.
    asserts.equals(
        env,
        [
            HOME + "/klib/common/stdlib/default/manifest",
            HOME + "/klib/platform/linux_arm64/posix/default/manifest",
            HOME + "/konan/konan.properties",
            HOME + "/konan/lib/kotlin-native-compiler-embeddable.jar",
        ],
        sorted([f.path for f in info.compile_inputs.to_list()]),
    )

    asserts.true(env, info.konan_deps.staged)
    asserts.equals(env, "linux_arm64", info.konan_deps.konan_target)
    asserts.equals(env, DEP_NAMES, info.konan_deps.names)
    asserts.equals(env, [DEPS + "/dependencies/" + name for name in DEP_NAMES], [d.path for d in info.konan_deps.dirs])
    asserts.equals(env, 3, len(info.konan_deps.files.to_list()))

    # Every action runs the KonanLauncher; a non-Apple target needs nothing of Xcode.
    asserts.equals(env, "konan_launcher", info.launcher.executable.basename)
    asserts.equals(env, {}, info.action_env)
    asserts.equals(env, {}, info.execution_requirements)

    # Header klibs, static caches and persistent workers are off by default.
    asserts.false(env, info.header_klibs)
    asserts.equals(env, None, info.static_caches)
    asserts.false(env, info.persistent_workers)

    # The Build Tools API is on by default: klib compilations load the runtime of the release.
    asserts.equals(env, BTAPI_RUNTIME, [f.path for f in info.btapi_classpath.to_list()])

    return analysistest.end(env)

def _btapi_off_toolchain_info_test_impl(ctx):
    env = analysistest.begin(ctx)

    info = analysistest.target_under_test(env)[platform_common.ToolchainInfo]
    asserts.equals(env, [], info.btapi_classpath.to_list())

    return analysistest.end(env)

def _persistent_workers_toolchain_info_test_impl(ctx):
    env = analysistest.begin(ctx)

    info = analysistest.target_under_test(env)[platform_common.ToolchainInfo]
    asserts.true(env, info.persistent_workers)

    return analysistest.end(env)

def _header_klibs_toolchain_info_test_impl(ctx):
    env = analysistest.begin(ctx)

    info = analysistest.target_under_test(env)[platform_common.ToolchainInfo]
    asserts.true(env, info.header_klibs)

    return analysistest.end(env)

def _static_caches_toolchain_info_test_impl(ctx):
    env = analysistest.begin(ctx)

    info = analysistest.target_under_test(env)[platform_common.ToolchainInfo]
    asserts.equals(env, SYSTEM_CACHE % "linux_arm64", info.static_caches.dir)
    asserts.equals(
        env,
        [SYSTEM_CACHE_FILE % "linux_arm64"],
        [f.path for f in info.static_caches.files.to_list()],
    )

    # The system cache of optimized code, with the build setting of the caches of that code.
    optimized = info.static_caches.optimized
    asserts.equals(env, ctx.attr.optimized, optimized != None)
    if optimized != None:
        asserts.equals(env, OPTIMIZED_SYSTEM_CACHE % "linux_arm64", optimized.dir)
        asserts.equals(
            env,
            [OPTIMIZED_SYSTEM_CACHE_FILE % "linux_arm64"],
            [f.path for f in optimized.files.to_list()],
        )

    # The compilation of a klib still reads no cache.
    asserts.equals(
        env,
        [],
        [f.path for f in info.compile_inputs.to_list() if "/klib/cache/" in f.path],
    )

    return analysistest.end(env)

def _no_static_caches_toolchain_info_test_impl(ctx):
    env = analysistest.begin(ctx)

    info = analysistest.target_under_test(env)[platform_common.ToolchainInfo]
    asserts.equals(env, None, info.static_caches)

    return analysistest.end(env)

def _unstaged_toolchain_info_test_impl(ctx):
    env = analysistest.begin(ctx)

    info = analysistest.target_under_test(env)[platform_common.ToolchainInfo]
    asserts.equals(env, "macos_arm64", info.konan_target)
    asserts.equals(env, FAKE_HOST, info.konan_host)
    asserts.true(env, info.is_apple)
    asserts.false(env, info.konan_deps.staged)
    asserts.equals(env, [], info.konan_deps.dirs)
    asserts.equals(env, [], info.konan_deps.files.to_list())

    # The actions of an Apple target run on darwin, with the Xcode SDK of the target.
    asserts.true(env, "requires-darwin" in info.execution_requirements, str(info.execution_requirements))
    asserts.equals(env, "MacOSX", info.action_env.get("APPLE_SDK_PLATFORM"), str(info.action_env))

    return analysistest.end(env)

toolchain_info_test = analysistest.make(_toolchain_info_test_impl)
unstaged_toolchain_info_test = analysistest.make(_unstaged_toolchain_info_test_impl)
header_klibs_toolchain_info_test = analysistest.make(
    _header_klibs_toolchain_info_test_impl,
    config_settings = with_header_klibs({}),
)

_OPTIMIZED_ATTRS = {
    "optimized": attr.bool(doc = "whether the toolchain has the system cache of optimized code"),
}

static_caches_toolchain_info_test = analysistest.make(
    _static_caches_toolchain_info_test_impl,
    attrs = _OPTIMIZED_ATTRS,
    config_settings = with_static_caches({}),
)
optimized_static_caches_toolchain_info_test = analysistest.make(
    _static_caches_toolchain_info_test_impl,
    attrs = _OPTIMIZED_ATTRS,
    config_settings = with_optimized_static_caches(with_static_caches({})),
)

# With static caches on, but no system cache for the target or no link dependencies to compile one with.
no_static_caches_toolchain_info_test = analysistest.make(
    _no_static_caches_toolchain_info_test_impl,
    config_settings = with_static_caches({}),
)

# With the caches of optimized code on, and static caches off.
optimized_static_caches_alone_toolchain_info_test = analysistest.make(
    _no_static_caches_toolchain_info_test_impl,
    config_settings = with_optimized_static_caches({}),
)

persistent_workers_toolchain_info_test = analysistest.make(
    _persistent_workers_toolchain_info_test_impl,
    config_settings = with_persistent_workers({}),
)

# With the Build Tools API off: klib compilations run the konanc command line.
btapi_off_toolchain_info_test = analysistest.make(
    _btapi_off_toolchain_info_test_impl,
    config_settings = with_native_btapi({}, False),
)

def native_toolchain_test_suite(name):
    """Declares the analysis tests of the toolchain.

    The fake toolchains (common.bzl: define_fake_toolchains) must be declared in the package.

    Args:
      name: the name of the generated test_suite target.
    """
    toolchain_info_test(
        name = "toolchain_info_test",
        target_under_test = ":fake_linux_arm64_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )
    unstaged_toolchain_info_test(
        name = "unstaged_toolchain_info_test",
        target_under_test = ":fake_macos_arm64_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )

    # The toolchain reads the build setting experimental_native_header_klibs.
    header_klibs_toolchain_info_test(
        name = "header_klibs_toolchain_info_test",
        target_under_test = ":fake_linux_arm64_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )

    # The toolchain reads the build setting experimental_native_build_tools_api: off, it carries no
    # runtime (toolchain_info_test has the default, on).
    btapi_off_toolchain_info_test(
        name = "btapi_off_toolchain_info_test",
        target_under_test = ":fake_linux_arm64_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )

    # The toolchain reads the build setting experimental_native_static_caches, and has no caches
    # for a target without a system cache or without staged link dependencies, whatever the
    # setting says: the fake macos_arm64 has a system cache and is not staged.
    static_caches_toolchain_info_test(
        name = "static_caches_toolchain_info_test",
        target_under_test = ":fake_linux_arm64_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )
    no_static_caches_toolchain_info_test(
        name = "static_caches_without_system_cache_toolchain_info_test",
        target_under_test = ":fake_linux_arm64_without_system_cache_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )
    no_static_caches_toolchain_info_test(
        name = "static_caches_unstaged_toolchain_info_test",
        target_under_test = ":fake_macos_arm64_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )

    # With the build setting experimental_native_optimized_static_caches as well, it has the system
    # cache of optimized code, unless the distribution has none for the target. That setting alone
    # gives no caches.
    optimized_static_caches_toolchain_info_test(
        name = "optimized_static_caches_toolchain_info_test",
        target_under_test = ":fake_linux_arm64_toolchain_impl",
        optimized = True,
        target_compatible_with = not_on_windows(),
    )
    optimized_static_caches_toolchain_info_test(
        name = "optimized_static_caches_without_system_cache_toolchain_info_test",
        target_under_test = ":fake_linux_arm64_without_optimized_system_cache_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )
    optimized_static_caches_alone_toolchain_info_test(
        name = "optimized_static_caches_alone_toolchain_info_test",
        target_under_test = ":fake_linux_arm64_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )

    # The toolchain reads the build setting experimental_native_persistent_workers.
    persistent_workers_toolchain_info_test(
        name = "persistent_workers_toolchain_info_test",
        target_under_test = ":fake_linux_arm64_toolchain_impl",
        target_compatible_with = not_on_windows(),
    )

    native.test_suite(
        name = name,
        tests = [
            ":btapi_off_toolchain_info_test",
            ":header_klibs_toolchain_info_test",
            ":optimized_static_caches_alone_toolchain_info_test",
            ":optimized_static_caches_toolchain_info_test",
            ":optimized_static_caches_without_system_cache_toolchain_info_test",
            ":persistent_workers_toolchain_info_test",
            ":static_caches_toolchain_info_test",
            ":static_caches_unstaged_toolchain_info_test",
            ":static_caches_without_system_cache_toolchain_info_test",
            ":toolchain_info_test",
            ":unstaged_toolchain_info_test",
        ],
    )
