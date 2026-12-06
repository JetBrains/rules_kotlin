"""Unit tests for the execution requirements of the konanc actions.

With the build setting experimental_native_persistent_workers, which the toolchain reads (see
toolchain_test.bzl), a klib compilation and a static cache action run in a singleplex persistent
worker, and a link stays a process. All of them support path mapping either way. An analysis test
cannot read the execution requirements of an action: NativeCompilationModesTest checks those of
the actions of a build, with the setting and without it.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("//kotlin/internal/native:klib.bzl", "konanc_execution_requirements")

_APPLE = {
    "requires-darwin": "",
    "supports-xcode-requirements-set": "",
}

def _toolchain(persistent_workers, execution_requirements = {}):
    return struct(
        execution_requirements = execution_requirements,
        persistent_workers = persistent_workers,
    )

def _process_test_impl(ctx):
    env = unittest.begin(ctx)

    # Without the setting, every action is a process, as before the setting existed.
    for worker in [True, False]:
        asserts.equals(
            env,
            {"supports-path-mapping": "1"},
            konanc_execution_requirements(_toolchain(False), worker),
        )

    # A link stays a process with the setting too.
    asserts.equals(
        env,
        {"supports-path-mapping": "1"},
        konanc_execution_requirements(_toolchain(True), False),
    )
    asserts.equals(
        env,
        dict(_APPLE, **{"supports-path-mapping": "1"}),
        konanc_execution_requirements(_toolchain(True, _APPLE), False),
    )

    return unittest.end(env)

def _worker_test_impl(ctx):
    env = unittest.begin(ctx)

    # A singleplex worker: no supports-multiplex-workers, no supports-multiplex-sandboxing.
    worker = {
        "requires-worker-protocol": "proto",
        "supports-path-mapping": "1",
        "supports-workers": "1",
    }
    asserts.equals(env, worker, konanc_execution_requirements(_toolchain(True), True))

    # An Apple target keeps the requirements of its toolchain next to those of a worker.
    toolchain = _toolchain(True, _APPLE)
    asserts.equals(env, dict(_APPLE, **worker), konanc_execution_requirements(toolchain, True))
    asserts.equals(env, _APPLE, toolchain.execution_requirements)

    return unittest.end(env)

process_test = unittest.make(_process_test_impl)
worker_test = unittest.make(_worker_test_impl)

def native_worker_test_suite(name):
    """Declares the unit tests of the execution requirements of the konanc actions.

    Args:
      name: the name of the generated test_suite target.
    """
    unittest.suite(name, process_test, worker_test)
