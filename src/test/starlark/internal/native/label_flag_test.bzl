"""Analysis tests for a label_flag that selects a Kotlin/Native library dependency."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load(
    ":common.bzl",
    "SYSTEM_CACHE",
    "for_target",
    "libraries",
    "not_on_windows",
    "prefixed",
    "single_action",
    "tool_arguments",
    "with_static_caches",
)

_BACKEND_FLAG = str(Label("//src/test/starlark/internal/native:backend"))
_BACKEND_V2 = str(Label("//src/test/starlark/internal/native:backend_v2"))
_CACHE_DIRECTORY = "-Xcache-directory="

def _with_backend(config_settings):
    settings = dict(config_settings)
    settings[_BACKEND_FLAG] = _BACKEND_V2
    return settings

def _basenames(paths):
    return sorted([path.rpartition("/")[2] for path in paths])

def _backend_link_test_impl(ctx):
    env = analysistest.begin(ctx)
    tool = tool_arguments(single_action(env, "KotlinNativeLink").argv)

    asserts.equals(
        env,
        sorted([ctx.attr.backend + ".klib", "consumer.klib"]),
        _basenames(libraries(tool)),
        str(tool),
    )
    cache_directories = prefixed(tool, _CACHE_DIRECTORY)
    if ctx.attr.uses_caches:
        asserts.equals(env, SYSTEM_CACHE % "linux_arm64", cache_directories[0])
        asserts.equals(
            env,
            sorted([ctx.attr.backend + ".kncache", "consumer.kncache"]),
            _basenames(cache_directories[1:]),
            str(cache_directories),
        )
    else:
        asserts.equals(env, [], cache_directories, str(tool))

    return analysistest.end(env)

_TEST_ATTRS = {
    "backend": attr.string(doc = "the implementation klib in the link"),
    "uses_caches": attr.bool(doc = "whether the link reads static caches"),
}

default_backend_test = analysistest.make(
    _backend_link_test_impl,
    attrs = _TEST_ATTRS,
    config_settings = for_target("linux_arm64"),
)
swapped_backend_test = analysistest.make(
    _backend_link_test_impl,
    attrs = _TEST_ATTRS,
    config_settings = _with_backend(for_target("linux_arm64")),
)
swapped_backend_with_caches_test = analysistest.make(
    _backend_link_test_impl,
    attrs = _TEST_ATTRS,
    config_settings = with_static_caches(_with_backend(for_target("linux_arm64"))),
)

def label_flag_test_suite(name):
    """Declares analysis tests for the default and swapped link dependencies and caches.

    Args:
      name: the name of the test suite.
    """
    default_backend_test(
        name = "label_flag_default_test",
        target_under_test = ":label_flag_app",
        backend = "backend_v1",
        uses_caches = False,
        target_compatible_with = not_on_windows(),
    )
    swapped_backend_test(
        name = "label_flag_swapped_test",
        target_under_test = ":label_flag_app",
        backend = "backend_v2",
        uses_caches = False,
        target_compatible_with = not_on_windows(),
    )
    swapped_backend_with_caches_test(
        name = "label_flag_swapped_with_caches_test",
        target_under_test = ":label_flag_app",
        backend = "backend_v2",
        uses_caches = True,
        target_compatible_with = not_on_windows(),
    )

    native.test_suite(
        name = name,
        tests = [
            ":label_flag_default_test",
            ":label_flag_swapped_test",
            ":label_flag_swapped_with_caches_test",
        ],
    )
