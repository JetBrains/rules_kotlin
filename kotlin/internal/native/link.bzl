"""What the linking rules (kt_native_binary, kt_native_test, kt_native_xctest_library, kt_native_framework) share.

They link in two actions, as the Kotlin Gradle plugin does: their srcs compile into a private klib,
_kt_native/<name>.klib, against the compile klibs of the deps, and the link includes that klib in
the output with -Xinclude, next to the full klibs of the deps. A link can also use existing klibs as
its main content, so a binary can take its entry point from a dep, and a framework can consist of
its exports alone.

The test runner that konanc generates has the tests of the klibs the link includes, not those of
the klibs it links. So a test rule also includes the klibs of its test_libraries, the libraries
whose tests it runs, and links the klibs below them. It never reads the static cache of a klib it
includes: konanc then takes the code of the klib from the cache, and the runner has none of its
tests, without an error.

With the build setting //kotlin/settings:experimental_native_static_caches, the link takes the code
of the klibs of the deps from their static caches instead of compiling it (see cache.bzl). The
caches are debug code, so a link with `-opt` in its link_opts does not use them, and neither does
one for a konan target without caches. With experimental_native_optimized_static_caches as well, a
link with `-opt` takes the code from the caches of optimized code instead, and gives up optimizing
across the libraries it takes from them. A cache has the code of its klib against the declarations of
the klibs below it, so only a link that fails on duplicate top-level declarations uses them: one
that tolerates duplicates can pick the declaration of another klib, and compiles every klib itself.
So does a link whose link_opts accept two klibs of one unique_name: konanc finds a cache by the
unique_name of its klib, and was seen to take the cache of the klib it dropped.

Linking needs the link dependencies of the konan target (LLVM, libffi, the cross-toolchain), which
the `com_github_jetbrains_kotlin_native_deps_<host>` repository of each exec host stages for the
targets of kotlin_native.targets(...), so the link action runs sandboxed with no network. Apple
targets also need the SDK of the local Xcode, which konanc finds with xcrun.
"""

load("//src/main/starlark/core/plugin:providers.bzl", "KtCompilerPluginInfo")
load(":cache.bzl", "STATIC_CACHE_INCOMPATIBLE_TAG", "collect_caches", "collect_dep_caches", "kt_native_cache_aspect")
load(
    ":klib.bzl",
    "accepts_duplicate_unique_names",
    "cache_flavor_options",
    "check_klib_deps",
    "collect_compile_klib_deps",
    "collect_klib_deps",
    "duplicate_declarations_level",
    "kt_native_compile",
    "kt_native_link",
    "native_module_name",
    "optimizes",
)
load(":providers.bzl", "KtKlibInfo")
load(":toolchains.bzl", "KT_NATIVE_TOOLCHAIN_TYPE")
load(":transition.bzl", "TRANSITION_ATTRS")

LINK_ATTRS = dict(TRANSITION_ATTRS, **{
    "deps": attr.label_list(
        doc = "The klibs to link, e.g. kt_native_library targets, which the srcs compile against. They are for the same konan target.",
        providers = [KtKlibInfo],
        aspects = [kt_native_cache_aspect],
    ),
    "link_opts": attr.string_list(
        doc = """More konanc options of the link, e.g. `-opt`. They follow the options of the rule. An argument of the
        linker itself is the value of the konanc option `-linker-option`: `["-linker-option", "-dead_strip"]`. With
        `-opt`, the link does not use static caches (see the build setting experimental_native_static_caches), which
        are debug code, unless the build setting experimental_native_optimized_static_caches is on as well: it then
        takes the optimized code of each library from a cache of its own, and does not optimize across the libraries
        it takes from caches, so the binary is larger and can be slower than one of a link that compiles every klib.
        The caches are compiled with the options of the rules alone: an option that changes the code
        konanc generates reaches the code the link compiles, not the code of the caches. For an Apple `kt_native_binary`
        or `kt_native_test`, `link_opts = ["-g"]` also writes `<name>.kexe.dSYM` as a default output and runfile, with
        debug paths relative to the workspace. There is no dSYM for frameworks, XCTest libraries or Linux targets.
        With static caches, the dSYM covers only code compiled by the link, not cached libraries. Kotlin/Native links
        treat duplicate top-level declarations as errors by default; use the build setting
        experimental_native_duplicate_declarations or set `-Xwarning-level=IR_LINKER_WARNING:<level>` here to change
        that level. A link whose level is not `error` does not use static caches either: it compiles every klib
        itself, as in a build without them. So does a link with `-Xklib-duplicated-unique-name-strategy=<strategy>`
        here and a strategy other than `deny`, with which konanc accepts two klibs of one `unique_name`, e.g. two
        versions of a library, instead of failing. That option chooses no version: with `allow-first-with-warning`
        the link keeps one of the klibs for all its libraries, by an order konanc does not promise, and with
        `allow-all` or `allow-all-with-warning` it links them all.""",
    ),
    "module_name": attr.string(
        doc = """The Kotlin module name of the srcs, the unique_name of the klib they compile into. By default it is derived
        from the label, as for the JVM rules.""",
    ),
    "opts": attr.string_list(
        doc = "More konanc options of the compilation of the srcs, e.g. `-opt-in=kotlin.ExperimentalStdlibApi`.",
    ),
    "plugins": attr.label_list(
        doc = """Kotlin compiler plugins (kt_compiler_plugin) to run during the compilation of the srcs. The Kotlin/Native
        compiler loads them in the embeddable compiler dialect.""",
        providers = [KtCompilerPluginInfo],
        cfg = "exec",
    ),
    "srcs": attr.label_list(
        doc = "Kotlin sources.",
        allow_files = [".kt"],
    ),
})

# The attribute of the rules that link a test runner.
TEST_LIBRARY_ATTRS = {
    "test_libraries": attr.label_list(
        doc = """kt_native_library targets whose tests run with those of the srcs, e.g. a testonly library of test sources
        that several tests run. The link includes their klibs, as it does the klib of the srcs, and links the libraries
        below them: the tests of a library in `deps` or `associates` do not run. A test library cannot also be a library
        below the deps, the associates or another test library. With static caches, the link compiles the test libraries
        itself and reads the caches of the libraries below them.""",
        providers = [KtKlibInfo],
        aspects = [kt_native_cache_aspect],
    ),
}

EXECUTABLE_ATTRS = {
    "data": attr.label_list(
        doc = """Files the executable reads when it runs, with their own runfiles. They are in its runfiles tree, where
        `bazel run` and `bazel test` start it: a file of the main repository is at its path from the root of the
        workspace, e.g. `testdata/input.txt`.""",
        allow_files = True,
    ),
}

def declare_dsym(ctx, binary):
    """Declares the dSYM directory of `binary` when its link writes debug symbols.

    Args:
      ctx: the context of a `kt_native_binary` or `kt_native_test` rule.
      binary: the executable file of the rule.

    Returns:
      The dSYM directory, or None when the link writes none.
    """
    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]
    if tc.is_apple and "-g" in ctx.attr.link_opts:
        return ctx.actions.declare_directory(binary.basename + ".dSYM", sibling = binary)
    return None

def executable_runfiles(ctx, dsym = None):
    """The runfiles of an executable of a rule with EXECUTABLE_ATTRS: its data, and the runfiles of its data.

    Args:
      ctx: the context of a rule with EXECUTABLE_ATTRS.
      dsym: the dSYM directory of the executable, or None.

    Returns:
      The runfiles.
    """
    return ctx.runfiles(files = ctx.files.data + ([dsym] if dsym != None else [])).merge_all(
        [data[DefaultInfo].default_runfiles for data in ctx.attr.data],
    )

def link_reads_caches(ctx):
    """Whether the link of a rule reads static caches, those of the distribution and of its libraries.

    Args:
      ctx: the context of a rule with LINK_ATTRS, using the Kotlin/Native toolchain type.

    Returns:
      True when the konan target has static caches (see the toolchain), of the code the link
      generates, and the link is not tagged `kt_native_static_cache_incompatible`: the caches are
      debug code, and a link with `-opt` reads those of optimized code, which the toolchain has
      with the build setting experimental_native_optimized_static_caches alone. The link also
      fails on duplicate top-level declarations (see
      duplicate_declarations_level) and on two klibs of one unique_name (see
      accepts_duplicate_unique_names). Without a duplicate among its klibs, each declaration a
      cache refers to is the one the link resolves; a link that tolerates a duplicate can resolve
      it to another klib, with another layout, than the cache was compiled against. With one klib
      of each unique_name, the cache konanc finds by that name is the one of the klib it links; a
      link that accepts two was seen to take the cache of the klib it dropped, and the caches of
      the libraries above that klib are compiled against it.
    """
    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]
    if STATIC_CACHE_INCOMPATIBLE_TAG in ctx.attr.tags:
        return False
    return (tc.static_caches != None and
            (not optimizes(ctx.attr.link_opts) or tc.static_caches.optimized != None) and
            duplicate_declarations_level(tc, ctx.attr.link_opts) == "error" and
            not accepts_duplicate_unique_names(ctx.attr.link_opts))

def link_native(
        ctx,
        *,
        produce,
        output,
        progress_message,
        extra_deps = [],
        friends = [],
        test_libraries = [],
        export_klibs = depset(),
        extra_args = [],
        extra_outputs = [],
        extra_srcs = [],
        dsym = None):
    """Registers the actions of a linking rule: the compilation of its srcs, if any, and the link.

    Args:
      ctx: the context of a rule with LINK_ATTRS, using the Kotlin/Native toolchain type.
      produce: the konanc output kind of the link: program, framework or static.
      output: the File the link produces: an executable, the directory of a framework, or a static
        library.
      progress_message: the progress message of the link.
      extra_deps: more targets providing KtKlibInfo that the srcs compile against and the link
        links, e.g. the exports of a framework. Their attribute has kt_native_cache_aspect, like
        the deps.
      test_libraries: the targets of the test_libraries of a test rule (TEST_LIBRARY_ATTRS), whose
        klibs the link includes, next to the private klib, and whose own caches it does not read.
      friends: compile klibs (KtKlibInfo.compile_klib) of the deps whose internal declarations the
        srcs see.
      export_klibs: a depset of klib Files of the deps that a framework exports.
      extra_args: the konanc options of the rule for the link.
      extra_outputs: the Files the link writes next to `output` (see kt_native_link).
      extra_srcs: the Kotlin sources of the rules that compile into the private klib with the
        srcs, after them, e.g. the launcher of a test.
      dsym: the dSYM directory of a link that writes debug symbols, or None.

    Returns:
      The private klib the srcs compile into, or None when the rule has no srcs and no
      `extra_srcs`.
    """
    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]
    if not tc.konan_deps.staged:
        fail(("%s: the Kotlin/Native link dependencies of %s are not staged, so nothing links for it; " +
              "add '%s' to kotlin_native.targets(...) in the root MODULE.bazel") %
             (ctx.label, tc.konan_target, tc.konan_target))

    klib_deps = collect_klib_deps(tc.konan_target, ctx.attr.deps + extra_deps)
    include_klibs = [library[KtKlibInfo].klib for library in test_libraries]
    if test_libraries:
        check_klib_deps(tc.konan_target, test_libraries)
        klib_deps = depset(transitive = [klib_deps] + [library[KtKlibInfo].dep_klibs for library in test_libraries])

        # konanc takes a klib with -Xinclude or with -l, not both, and the link reads the cache of
        # a klib it links: the runner would have none of the tests of the library.
        linked = klib_deps.to_list()
        for library in test_libraries:
            if library[KtKlibInfo].klib in linked:
                fail(("%s: %s is one of the test_libraries, whose tests the link includes, and also a library " +
                      "below the deps, the associates or another test library, which the link only links: its " +
                      "tests would not run. Remove it from test_libraries and run its tests in a test of its " +
                      "own, or remove the dependency on it") % (ctx.label, library.label))
    caches = None
    if link_reads_caches(ctx):
        incompatible_options = cache_flavor_options(extra_args + ctx.attr.link_opts)
        if incompatible_options:
            fail(("%s: cache-flavor option(s) %s change the code generated by this link, which reads static " +
                  "caches built with different options. Remove the option(s), add the tag %s to this linking " +
                  "rule to compile its klibs without caches, or disable " +
                  "--@rules_kotlin//kotlin/settings:experimental_native_static_caches=false for the build.") %
                 (ctx.label, ", ".join(incompatible_options), STATIC_CACHE_INCOMPATIBLE_TAG))
        optimized = optimizes(ctx.attr.link_opts)
        caches = depset(transitive = [
            collect_caches(ctx.attr.deps + extra_deps, optimized = optimized),
            collect_dep_caches(test_libraries, optimized = optimized),
        ])
    main_klib = None
    srcs = ctx.files.srcs + extra_srcs
    if srcs:
        main_klib = ctx.actions.declare_file("_kt_native/%s.klib" % ctx.label.name)
        kt_native_compile(
            ctx,
            output = main_klib,
            srcs = srcs,
            klib_deps = collect_compile_klib_deps(tc.konan_target, ctx.attr.deps + extra_deps),
            module_name = native_module_name(ctx),
            plugins = ctx.attr.plugins,
            opts = ctx.attr.opts,
            friends = friends,
            progress_message = "Compiling Kotlin/Native sources of %{label} (" + tc.konan_target + ")",
        )
    kt_native_link(
        ctx,
        produce = produce,
        output = output,
        klib_deps = klib_deps,
        main_klib = main_klib,
        include_klibs = include_klibs,
        export_klibs = export_klibs,
        caches = caches,
        extra_args = extra_args,
        extra_outputs = extra_outputs,
        opts = ctx.attr.link_opts,
        dsym = dsym,
        progress_message = progress_message,
    )
    return main_klib
