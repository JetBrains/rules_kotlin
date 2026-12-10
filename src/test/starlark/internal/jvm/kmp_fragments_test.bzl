"""Analysis tests for the kmp_fragments and the kmp_opts of JVM libraries, including test libraries."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_java//java:defs.bzl", "java_library", "java_plugin")
load("//kotlin:core.bzl", "define_kt_toolchain", "kt_kotlinc_options", "kt_ksp_plugin")
load("//kotlin:jvm.bzl", "kt_jvm_library", "kt_jvm_test")

# buildifier: disable=bzl-visibility
load("//kotlin/internal/kmp:fragment.bzl", "kt_kmp_fragment")

def _kotlin_compile(env):
    actions = [action for action in analysistest.target_actions(env) if action.mnemonic == "KotlinCompile"]
    asserts.equals(env, 1, len(actions), "KotlinCompile actions")
    return actions[0]

def _values(argv, flag):
    """The values of every occurrence of a KotlinBuilder flag, which the worker concatenates."""
    values = []
    current = None
    for arg in argv:
        if arg.startswith("--"):
            current = arg
        elif current == flag:
            values.append(arg)
    return values

def _basename(path):
    return path.rpartition("/")[2]

def _is_fragment_flag(value):
    return value in ["-Xmulti-platform", "-Xexpect-actual-classes"] or value.startswith("-Xfragment")

def _fragments_test_impl(ctx):
    env = analysistest.begin(ctx)

    action = _kotlin_compile(env)
    argv = action.argv

    # The sources of the fragments, in the order of the fragments: those of the library, the leaf,
    # last.
    fragment_sources = [
        (fragment, source)
        for fragment in ctx.attr.fragments
        for source in ctx.attr.fragment_sources.get(fragment, [])
    ]
    sources = _values(argv, "--sources")
    asserts.equals(env, [source for _, source in fragment_sources], [_basename(path) for path in sources])
    inputs = [f.path for f in action.inputs.to_list()]
    for source in sources:
        asserts.true(env, source in inputs, "%s should be an input" % source)

    # The fragment flags are values of --kotlin_passthrough_flags, with the paths of --sources.
    path_of = {_basename(path): path for path in sources}
    expected = [
        "-Xmulti-platform",
        "-Xexpect-actual-classes",
        "-Xfragments=" + ",".join(ctx.attr.fragments),
    ] + [
        "-Xfragment-sources=%s:%s" % (fragment, path_of.get(source))
        for fragment, source in fragment_sources
    ] + [
        "-Xfragment-refines=" + refinement
        for refinement in ctx.attr.refines
    ]
    passthrough = _values(argv, "--kotlin_passthrough_flags")
    start = passthrough.index("-Xmulti-platform")
    asserts.equals(env, expected, passthrough[start:start + len(expected)])
    asserts.equals(env, expected, [value for value in passthrough if _is_fragment_flag(value)])

    # The fragments have no deps: they compile against those of the library.
    for flag in ["--classpath", "--direct_dependencies"]:
        jars = [_basename(path) for path in _values(argv, flag)]
        for jar in ctx.attr.dep_jars:
            asserts.true(env, jar in jars, "the dep %s of the library should be in %s" % (jar, flag))

    # The fragments see the internal declarations of the associates, as the srcs do.
    asserts.equals(env, ctx.attr.friend_jars, [_basename(path) for path in _values(argv, "--kotlin_friend_paths")])

    return analysistest.end(env)

def _no_fragments_test_impl(ctx):
    env = analysistest.begin(ctx)

    argv = _kotlin_compile(env).argv
    asserts.equals(env, [], [value for value in argv if _is_fragment_flag(value)])

    return analysistest.end(env)

def _opts_test_impl(ctx):
    env = analysistest.begin(ctx)

    # The options are one occurrence of --kotlin_passthrough_flags, as written. The same target
    # without them has the other arguments, in their order: those of the toolchain or of
    # kotlinc_opts come before the options, and the fragment flags after them.
    argv = _kotlin_compile(env).argv
    added = ["--kotlin_passthrough_flags"] + ctx.attr.opts
    starts = [index for index in range(len(argv)) if argv[index:index + len(added)] == added]
    asserts.equals(env, 1, len(starts), "occurrences of %s" % added)
    start = starts[0] if starts else 0

    twin = ctx.attr.twin
    twin_actions = [action for action in twin[_ActionsInfo].actions if action.mnemonic == "KotlinCompile"]
    asserts.equals(env, 1, len(twin_actions), "KotlinCompile actions of %s" % twin.label)
    name = analysistest.target_under_test(env).label.name
    asserts.equals(
        env,
        [arg.replace(twin.label.name, "<name>") for arg in twin_actions[0].argv],
        [arg.replace(name, "<name>") for arg in argv[:start] + argv[start + len(added):]],
    )

    before = _values(argv[:start], "--kotlin_passthrough_flags")
    after = _values(argv[start + len(added):], "--kotlin_passthrough_flags")
    asserts.true(env, before, "the options of the toolchain should come first")
    asserts.equals(env, [], [value for value in before if _is_fragment_flag(value)])
    asserts.equals(env, ctx.attr.fragments, bool(after))
    asserts.equals(env, after, [value for value in after if _is_fragment_flag(value)])

    return analysistest.end(env)

_ActionsInfo = provider("The actions of a target.", fields = ["actions"])

def _actions_aspect_impl(target, _ctx):
    return [_ActionsInfo(actions = target.actions)]

_actions_aspect = aspect(_actions_aspect_impl)

def _expect_failure_test_impl(ctx):
    env = analysistest.begin(ctx)

    asserts.expect_failure(env, ctx.attr.message)

    return analysistest.end(env)

def _abi_jar_test_impl(ctx):
    env = analysistest.begin(ctx)

    action = _kotlin_compile(env)
    abi_jar = analysistest.target_under_test(env).label.name + "-kt.abi.jar"
    outputs = [_basename(f.path) for f in action.outputs.to_list()]
    abi_jar_values = [_basename(path) for path in _values(action.argv, "--abi_jar")]
    if ctx.attr.abi_jar:
        asserts.true(env, abi_jar in outputs, "%s should be an output of KotlinCompile" % abi_jar)
        asserts.equals(env, [abi_jar], abi_jar_values)
    else:
        asserts.false(env, abi_jar in outputs, "%s should not be an output of KotlinCompile" % abi_jar)
        asserts.equals(env, [], abi_jar_values)

    return analysistest.end(env)

def _class_jar_of_associate_test_impl(ctx):
    env = analysistest.begin(ctx)

    # The ABI jar of the associate lacks its internal declarations, so the class jar replaces it.
    argv = _kotlin_compile(env).argv
    class_jar = ctx.attr.associate + ".jar"
    abi_jar = ctx.attr.associate + ".abi.jar"
    asserts.equals(env, [class_jar], [_basename(path) for path in _values(argv, "--kotlin_friend_paths")])
    classpath = [_basename(path) for path in _values(argv, "--classpath")]
    asserts.true(env, class_jar in classpath, "%s should be in --classpath" % class_jar)
    asserts.false(env, abi_jar in classpath, "%s should not be in --classpath" % abi_jar)

    return analysistest.end(env)

_fragments_test = analysistest.make(
    _fragments_test_impl,
    attrs = {
        # The basenames of the compile jars of the deps of the library.
        "dep_jars": attr.string_list(),
        # The basenames of the sources of each fragment.
        "fragment_sources": attr.string_list_dict(),
        # The fragment names, most shared first, then by name, the leaf last.
        "fragments": attr.string_list(),
        # The basenames of the compile jars of the associates.
        "friend_jars": attr.string_list(),
        # The refinements, <fragment>:<refined fragment>, in the order of the flags.
        "refines": attr.string_list(),
    },
)
_no_fragments_test = analysistest.make(_no_fragments_test_impl)
_opts_test = analysistest.make(
    _opts_test_impl,
    attrs = {
        # Whether the action has fragment flags.
        "fragments": attr.bool(),
        # The kmp_opts of the target.
        "opts": attr.string_list(),
        # The target of the same attributes without kmp_opts, whose name is no part of that of
        # the target under test.
        "twin": attr.label(aspects = [_actions_aspect]),
    },
)
_expect_failure_test = analysistest.make(
    _expect_failure_test_impl,
    attrs = {"message": attr.string()},
    expect_failure = True,
)
_abi_jar_test = analysistest.make(
    _abi_jar_test_impl,
    attrs = {
        # Whether KotlinCompile writes <name>-kt.abi.jar.
        "abi_jar": attr.bool(),
    },
)

_ABI_TOOLCHAIN = str(Label("//src/test/starlark/internal/jvm:kf_abi_toolchain"))

# The toolchain turns ABI jars on and removes internal declarations from them.
_PUBLIC_ONLY_ABI_TOOLCHAIN = str(Label("//src/test/starlark/internal/jvm:kf_public_only_abi_toolchain"))

_abi_jar_enabled_test = analysistest.make(
    _abi_jar_test_impl,
    attrs = {
        # Whether KotlinCompile writes <name>-kt.abi.jar.
        "abi_jar": attr.bool(),
    },
    config_settings = {
        "//command_line_option:extra_toolchains": [_ABI_TOOLCHAIN],
    },
)

_class_jar_of_associate_test = analysistest.make(
    _class_jar_of_associate_test_impl,
    attrs = {
        "associate": attr.string(),
    },
    config_settings = {
        "//command_line_option:extra_toolchains": [_PUBLIC_ONLY_ABI_TOOLCHAIN],
    },
)

_OPTS = [
    "-opt-in=kf.Experimental",
    "-opt-in",
    "kf.Internal",
    "-opt-in",
    "kf.Delicate",
]

def _kmp_fragments_contents():
    for name, out, content in [
        ("kf_platform_kt", "Platform.kt", ["package kf", "", "expect fun platformName(): String"]),
        ("kf_greeting_kt", "Greeting.kt", ["package kf", "", "fun greeting(): String = \"Hello from \" + platformName()"]),
        ("kf_jvm_platform_kt", "Platform.jvm.kt", ["package kf", "", "actual fun platformName(): String = \"JVM\""]),
        ("kf_associating_kt", "Associating.kt", ["package kf", "", "fun associating(): String = greeting()"]),
        ("kf_greeting_test_kt", "GreetingTest.kt", ["package kf", "", "expect fun expected(): String"]),
        ("kf_jvm_greeting_test_kt", "GreetingTest.jvm.kt", ["package kf", "", "actual fun expected(): String = greeting()"]),
        ("kf_dep_java", "Dep.java", ["package kf;", "", "public class Dep {}"]),
        ("kf_processor_java", "Processor.java", ["package kf;", "", "public class Processor {}"]),
        ("kf_srcjar", "Gen.srcjar", [""]),
    ]:
        write_file(
            name = name,
            out = "kmp_fragments/" + out,
            content = content,
            tags = ["manual"],
        )

    java_library(
        name = "kf_java_dep",
        srcs = [":kf_dep_java"],
        tags = ["manual"],
    )

    # The expect declarations of every platform, and the sources the JVM shares with linux_x64,
    # which use them.
    kt_kmp_fragment(
        name = "kf_common",
        srcs = [":kf_platform_kt"],
        platforms = [
            "android",
            "jvm",
            "linux_x64",
        ],
        tags = ["manual"],
    )
    kt_kmp_fragment(
        name = "kf_jvm_native",
        srcs = [":kf_greeting_kt"],
        platforms = [
            "jvm",
            "linux_x64",
        ],
        refines = [":kf_common"],
        tags = ["manual"],
    )

    kt_jvm_library(
        name = "kf_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_fragments = [":kf_jvm_native"],
        tags = ["manual"],
    )

    # The actual declarations the JVM shares with Android: the JVM library has no srcs of its own,
    # and compiles the fragments against its deps.
    kt_kmp_fragment(
        name = "kf_jvm_android",
        srcs = [":kf_jvm_platform_kt"],
        platforms = [
            "android",
            "jvm",
        ],
        refines = [":kf_common"],
        tags = ["manual"],
    )
    kt_jvm_library(
        name = "kf_sourceless_library",
        kmp_fragments = [
            ":kf_jvm_android",
            ":kf_jvm_native",
        ],
        tags = ["manual"],
        deps = [":kf_java_dep"],
    )
    kt_jvm_library(
        name = "kf_free_library",
        srcs = [":kf_jvm_platform_kt"],
        tags = ["manual"],
    )

    # A library with fragments that opts out of the ABI jar.
    kt_jvm_library(
        name = "kf_abi_incompatible_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_fragments = [":kf_jvm_native"],
        tags = [
            "kt_abi_plugin_incompatible",
            "manual",
        ],
    )

    define_kt_toolchain(
        name = "kf_abi_toolchain",
        experimental_use_abi_jars = True,
    )

    # A test library of kf_library, under a toolchain whose ABI jars keep no internal declarations.
    define_kt_toolchain(
        name = "kf_public_only_abi_toolchain",
        experimental_remove_private_classes_in_abi_jars = True,
        experimental_treat_internal_as_private_in_abi_jars = True,
        experimental_use_abi_jars = True,
    )
    kt_jvm_library(
        name = "kf_associating_library",
        srcs = [":kf_associating_kt"],
        associates = [":kf_library"],
        tags = ["manual"],
    )

    # Test libraries of kf_library, with a runner for each; one library has sources of its own,
    # one compiles fragments only, and one has no fragments.
    kt_kmp_fragment(
        name = "kf_test_common",
        testonly = True,
        srcs = [":kf_greeting_test_kt"],
        fragment_name = "common",
        platforms = [
            "jvm",
            "linux_x64",
        ],
        tags = ["manual"],
    )
    kt_kmp_fragment(
        name = "kf_test_jvm_android",
        testonly = True,
        srcs = [":kf_jvm_greeting_test_kt"],
        fragment_name = "jvm_android",
        platforms = ["jvm"],
        refines = [":kf_test_common"],
        tags = ["manual"],
    )
    kt_jvm_library(
        name = "kf_test_lib",
        testonly = True,
        srcs = [":kf_jvm_greeting_test_kt"],
        associates = [":kf_library"],
        kmp_fragments = [":kf_test_common"],
        tags = ["manual"],
    )
    kt_jvm_test(
        name = "kf_test",
        runtime_deps = [":kf_test_lib"],
        tags = ["manual"],
        test_class = "kf.GreetingTest",
    )
    kt_jvm_library(
        name = "kf_sourceless_test_lib",
        testonly = True,
        associates = [":kf_library"],
        kmp_fragments = [":kf_test_jvm_android"],
        tags = ["manual"],
    )
    kt_jvm_test(
        name = "kf_sourceless_test",
        runtime_deps = [":kf_sourceless_test_lib"],
        tags = ["manual"],
        test_class = "kf.GreetingTest",
    )
    kt_jvm_library(
        name = "kf_free_test_lib",
        testonly = True,
        srcs = [":kf_associating_kt"],
        associates = [":kf_library"],
        tags = ["manual"],
    )
    kt_jvm_test(
        name = "kf_free_test",
        runtime_deps = [":kf_free_test_lib"],
        tags = ["manual"],
        test_class = "kf.GreetingTest",
    )

    # The options of a multiplatform library or test library for the platform: with fragments, after the
    # options of kotlinc_opts, and in a test. A flag and its value are two options, so a list
    # repeats a token.
    kt_jvm_library(
        name = "kf_opts_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_fragments = [":kf_jvm_native"],
        kmp_opts = _OPTS,
        tags = ["manual"],
    )
    kt_kotlinc_options(
        name = "kf_kotlinc_options",
        warn = "off",
    )
    kt_jvm_library(
        name = "kf_kotlinc_free_library",
        srcs = [":kf_jvm_platform_kt"],
        kotlinc_opts = ":kf_kotlinc_options",
        tags = ["manual"],
    )
    kt_jvm_library(
        name = "kf_opts_free_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_opts = _OPTS,
        kotlinc_opts = ":kf_kotlinc_options",
        tags = ["manual"],
    )
    kt_jvm_library(
        name = "kf_opts_test_lib",
        testonly = True,
        srcs = [":kf_jvm_greeting_test_kt"],
        associates = [":kf_library"],
        kmp_fragments = [":kf_test_common"],
        kmp_opts = _OPTS,
        tags = ["manual"],
    )
    kt_jvm_test(
        name = "kf_opts_test",
        runtime_deps = [":kf_opts_test_lib"],
        tags = ["manual"],
        test_class = "kf.GreetingTest",
    )

    # An option that the worker would read as its own flag.
    kt_jvm_library(
        name = "kf_worker_flag_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_opts = [
            "-opt-in=kf.Experimental",
            "--module_name",
        ],
        tags = ["manual"],
    )

    # What a compilation with kmp_fragments rejects.
    kt_jvm_library(
        name = "kf_srcjar_library",
        srcs = [
            ":kf_jvm_platform_kt",
            ":kf_srcjar",
        ],
        kmp_fragments = [":kf_common"],
        tags = ["manual"],
    )
    java_plugin(
        name = "kf_kapt_processor",
        srcs = [":kf_processor_java"],
        processor_class = "kf.Processor",
        tags = ["manual"],
    )
    kt_jvm_library(
        name = "kf_kapt_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_fragments = [":kf_common"],
        plugins = [":kf_kapt_processor"],
        tags = ["manual"],
    )
    java_library(
        name = "kf_ksp_processor_lib",
        srcs = [":kf_processor_java"],
        tags = ["manual"],
    )
    kt_ksp_plugin(
        name = "kf_ksp_processor",
        processor_class = "kf.Processor",
        tags = ["manual"],
        deps = [":kf_ksp_processor_lib"],
    )
    kt_jvm_library(
        name = "kf_ksp_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_fragments = [":kf_common"],
        plugins = [":kf_ksp_processor"],
        tags = ["manual"],
    )

    # The srcs list a source of kf_common.
    kt_jvm_library(
        name = "kf_source_in_two_fragments_library",
        srcs = [":kf_platform_kt"],
        kmp_fragments = [":kf_common"],
        tags = ["manual"],
    )

    # macOS does not share kf_common, which jvm-macos_arm64 cannot refine.
    kt_kmp_fragment(
        name = "kf_not_superset",
        platforms = [
            "jvm",
            "macos_arm64",
        ],
        refines = [":kf_common"],
        tags = ["manual"],
    )
    kt_jvm_library(
        name = "kf_not_superset_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_fragments = [":kf_not_superset"],
        tags = ["manual"],
    )

    # Another fragment of the platforms of kf_common, with other sources.
    kt_kmp_fragment(
        name = "kf_common_twin",
        srcs = [":kf_greeting_kt"],
        platforms = [
            "android",
            "jvm",
            "linux_x64",
        ],
        tags = ["manual"],
    )
    kt_jvm_library(
        name = "kf_duplicate_fragment_library",
        srcs = [":kf_jvm_platform_kt"],
        kmp_fragments = [
            ":kf_common",
            ":kf_common_twin",
        ],
        tags = ["manual"],
    )

    _fragments_test(
        name = "kmp_fragments_library_test",
        target_under_test = ":kf_library",
        fragment_sources = {
            "android-jvm-linux_x64": ["Platform.kt"],
            "jvm": ["Platform.jvm.kt"],
            "jvm-linux_x64": ["Greeting.kt"],
        },
        fragments = ["android-jvm-linux_x64", "jvm-linux_x64", "jvm"],
        refines = ["jvm-linux_x64:android-jvm-linux_x64", "jvm:jvm-linux_x64"],
    )
    _fragments_test(
        name = "kmp_fragments_sourceless_library_test",
        target_under_test = ":kf_sourceless_library",
        dep_jars = ["libkf_java_dep-hjar.jar"],
        fragment_sources = {
            "android-jvm": ["Platform.jvm.kt"],
            "android-jvm-linux_x64": ["Platform.kt"],
            "jvm-linux_x64": ["Greeting.kt"],
        },
        fragments = ["android-jvm-linux_x64", "android-jvm", "jvm-linux_x64", "jvm"],
        refines = [
            "android-jvm:android-jvm-linux_x64",
            "jvm-linux_x64:android-jvm-linux_x64",
            "jvm:android-jvm",
            "jvm:jvm-linux_x64",
        ],
    )
    _no_fragments_test(
        name = "kmp_fragments_none_test",
        target_under_test = ":kf_free_library",
    )
    _fragments_test(
        name = "kmp_fragments_jvm_test_test",
        target_under_test = ":kf_test_lib",
        fragment_sources = {
            "common": ["GreetingTest.kt"],
            "jvm": ["GreetingTest.jvm.kt"],
        },
        fragments = ["common", "jvm"],
        friend_jars = ["kf_library.abi.jar"],
        refines = ["jvm:common"],
    )
    _fragments_test(
        name = "kmp_fragments_sourceless_jvm_test_test",
        target_under_test = ":kf_sourceless_test_lib",
        fragment_sources = {
            "common": ["GreetingTest.kt"],
            "jvm_android": ["GreetingTest.jvm.kt"],
        },
        fragments = ["common", "jvm_android", "jvm"],
        friend_jars = ["kf_library.abi.jar"],
        refines = ["jvm_android:common", "jvm:jvm_android"],
    )
    _no_fragments_test(
        name = "kmp_fragments_none_jvm_test_test",
        target_under_test = ":kf_free_test_lib",
    )
    _opts_test(
        name = "kmp_opts_library_test",
        target_under_test = ":kf_opts_library",
        fragments = True,
        opts = _OPTS,
        twin = ":kf_library",
    )
    _opts_test(
        name = "kmp_opts_after_kotlinc_opts_test",
        target_under_test = ":kf_opts_free_library",
        opts = _OPTS,
        twin = ":kf_kotlinc_free_library",
    )
    _opts_test(
        name = "kmp_opts_jvm_test_test",
        target_under_test = ":kf_opts_test_lib",
        fragments = True,
        opts = _OPTS,
        twin = ":kf_test_lib",
    )
    _expect_failure_test(
        name = "kmp_opts_worker_flag_fails_test",
        target_under_test = ":kf_worker_flag_library",
        message = "kmp_opts has the option '--module_name', which the Kotlin compiler worker would read as a flag of its own",
    )
    _abi_jar_test(
        name = "kmp_fragments_default_no_abi_jar_test",
        target_under_test = ":kf_library",
        abi_jar = False,
    )
    _abi_jar_test(
        name = "kmp_fragments_none_abi_jar_test",
        target_under_test = ":kf_free_library",
        abi_jar = False,
    )
    _abi_jar_enabled_test(
        name = "kmp_fragments_abi_jar_test",
        target_under_test = ":kf_library",
        abi_jar = True,
    )
    _abi_jar_enabled_test(
        name = "kmp_fragments_abi_jar_incompatible_test",
        target_under_test = ":kf_abi_incompatible_library",
        abi_jar = False,
    )
    _abi_jar_enabled_test(
        name = "kmp_fragments_sourceless_abi_jar_test",
        target_under_test = ":kf_sourceless_library",
        abi_jar = True,
    )
    _class_jar_of_associate_test(
        name = "kmp_fragments_public_only_associate_test",
        target_under_test = ":kf_associating_library",
        associate = "kf_library",
    )
    _expect_failure_test(
        name = "kmp_fragments_srcjar_fails_test",
        target_under_test = ":kf_srcjar_library",
        message = "kmp_fragments cannot be combined with .srcjar sources",
    )
    _expect_failure_test(
        name = "kmp_fragments_kapt_fails_test",
        target_under_test = ":kf_kapt_library",
        message = "kmp_fragments cannot be combined with kapt",
    )
    _expect_failure_test(
        name = "kmp_fragments_ksp_fails_test",
        target_under_test = ":kf_ksp_library",
        message = "kmp_fragments cannot be combined with the KSP compiler plugin",
    )
    _expect_failure_test(
        name = "kmp_fragments_source_in_two_fragments_fails_test",
        target_under_test = ":kf_source_in_two_fragments_library",
        message = "is in both fragment 'android-jvm-linux_x64' and 'jvm'",
    )
    _expect_failure_test(
        name = "kmp_fragments_not_superset_fails_test",
        target_under_test = ":kf_not_superset_library",
        message = "the fragment 'jvm-macos_arm64' cannot refine 'android-jvm-linux_x64', which macos_arm64 does not compile",
    )
    _expect_failure_test(
        name = "kmp_fragments_duplicate_fragment_fails_test",
        target_under_test = ":kf_duplicate_fragment_library",
        message = "fragment names must be unique in a compilation, but two fragments are named 'android-jvm-linux_x64'",
    )

def kmp_fragments_test_suite(name):
    _kmp_fragments_contents()

    native.test_suite(
        name = name,
        tests = [
            ":kmp_fragments_abi_jar_incompatible_test",
            ":kmp_fragments_abi_jar_test",
            ":kmp_fragments_default_no_abi_jar_test",
            ":kmp_fragments_duplicate_fragment_fails_test",
            ":kmp_fragments_jvm_test_test",
            ":kmp_fragments_kapt_fails_test",
            ":kmp_fragments_ksp_fails_test",
            ":kmp_fragments_library_test",
            ":kmp_fragments_none_abi_jar_test",
            ":kmp_fragments_none_jvm_test_test",
            ":kmp_fragments_none_test",
            ":kmp_fragments_not_superset_fails_test",
            ":kmp_fragments_public_only_associate_test",
            ":kmp_fragments_source_in_two_fragments_fails_test",
            ":kmp_fragments_sourceless_abi_jar_test",
            ":kmp_fragments_sourceless_jvm_test_test",
            ":kmp_fragments_sourceless_library_test",
            ":kmp_fragments_srcjar_fails_test",
            ":kmp_opts_after_kotlinc_opts_test",
            ":kmp_opts_jvm_test_test",
            ":kmp_opts_library_test",
            ":kmp_opts_worker_flag_fails_test",
        ],
    )
