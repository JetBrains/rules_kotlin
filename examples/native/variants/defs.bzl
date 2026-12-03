"""A per-binary Kotlin/Native implementation selector."""

_BACKEND_FLAG = "//variants:backend"

def _backend_transition_impl(
        settings,  # @unused
        attr):
    return {_BACKEND_FLAG: str(attr.backend)}

_backend_transition = transition(
    implementation = _backend_transition_impl,
    inputs = [],
    outputs = [_BACKEND_FLAG],
)

def _with_backend_impl(ctx):
    binary_executable = ctx.executable.binary
    executable = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.symlink(
        output = executable,
        target_file = binary_executable,
    )
    runfiles = ctx.runfiles(files = [executable])
    return [DefaultInfo(executable = executable, runfiles = runfiles)]

with_backend = rule(
    implementation = _with_backend_impl,
    attrs = {
        "backend": attr.label(mandatory = True),
        "binary": attr.label(
            cfg = _backend_transition,
            executable = True,
            mandatory = True,
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    executable = True,
)
