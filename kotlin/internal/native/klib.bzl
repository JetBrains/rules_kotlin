"""The actions every Kotlin/Native rule runs: konanc, through the KonanLauncher of the toolchain.

kt_native_compile compiles sources into a klib, kt_native_cache compiles a klib into a static
cache, its native code, and kt_native_link links klibs into an executable, a test runner or a
framework, with the caches of those that have one. The actions are hermetic and reproducible:

- their inputs are only the parts of the distribution their konan target needs (the toolchain's
  compile_inputs), plus the link dependencies of the target when they generate code, and its
  system cache when they use caches;
- konanc never downloads (airplaneMode); the launcher recreates its two scratch directories, or
  three for a dSYM link, and deletes them when the tool is done;
- the paths konanc records (of the sources in a klib, in debug info) are independent of the checkout
  location and sandbox.

The arguments go through a params file, and every path into the output tree in them comes from a
File, so the actions support path mapping (--experimental_output_paths=strip).

With the build setting experimental_native_persistent_workers, the klib compilations and the static
cache actions run in persistent workers: a launcher process gets the params file of one action
after another as a work request, and keeps the compiler loaded between them. A link is a process
either way.
"""

load("//kotlin/internal/utils:utils.bzl", "utils")
load("//src/main/starlark/core/plugin:providers.bzl", "KtCompilerPluginInfo")
load(":providers.bzl", "KtKlibInfo")
load(":targets.bzl", "konan_cache_host")
load(":toolchains.bzl", "KT_NATIVE_TOOLCHAIN_TYPE")

# KonanLauncher replaces it with the absolute working directory of the action, as konanc sees it.
EXECROOT_PLACEHOLDER = "__EXECROOT__"

# The scratch directories, named after the output, so they are unique per target and configuration
# and follow the output under path mapping.
_DATA_DIR = "%s.konan_data"
_AUTO_CACHE_DIR = "%s.konan_cache"
_TEMP_DIR = "%s.konan_tmp"
_DEBUG_EXECROOT = "/__execroot__"
_IR_LINKER_WARNING_LEVEL = "-Xwarning-level=IR_LINKER_WARNING:"
_PARTIAL_LINKAGE_LOG_LEVEL = "-Xpartial-linkage-loglevel="
_WARNING_LEVEL = "-Xwarning-level="
_SUPPRESS_WARNING = "-Xsuppress-warning="
_PARTIAL_LINKAGE_DIAGNOSTICS = [
    "MINOR_PARTIAL_LINKAGE_ISSUE",
    "MAJOR_PARTIAL_LINKAGE_ISSUE",
]
_CACHE_FLAVOR_BINARY_OPTIONS = {
    "cCallMode": True,
    "checkStateAtExternalCalls": True,
    "concurrentWeakSweep": True,
    "disableMmap": True,
    "fixedBlockPageSize": True,
    "gc": True,
    "gcMarkSingleThreaded": True,
    "gcSchedulerType": True,
    "genericSafeCasts": True,
    "latin1Strings": True,
    "macabi": True,
    "minidumpLocation": True,
    "pagedAllocator": True,
    "runtimeAssertionsMode": True,
    "sanitizer": True,
    "stackProtector": True,
    "stripDebugInfoFromNativeLibs": True,
    "swiftExport": True,
}
_CACHE_FLAVOR_OPTIONS = [
    "-Xgc=",
    "-Xallocator=",
    "-Xruntime-logs=",
    "-Xir-property-lazy-initialization=",
]
_CACHE_FLAVOR_FLAGS = [
    "-ea",
    "-enable-assertions",
    "-Xcheck-state-at-external-calls",
]
_DUPLICATED_UNIQUE_NAME_STRATEGY = "-Xklib-duplicated-unique-name-strategy="
_OPTIMIZE = "-opt"

# With -opt, konanc reads and writes caches with this binary option only: without it, it compiles
# every klib in the link and warns that the caches are not used, and a cache action fails.
_RELEASE_BINARY_CACHE = "-Xbinary=enableReleaseBinaryCache=true"

_ENV = {
    # As the distribution's bin/run_konan sets it (the in-process compiler also sets it itself).
    "LIBCLANG_DISABLE_CRASH_RECOVERY": "1",
    # For the processes the compiler starts, e.g. xcrun; the action env is otherwise empty.
    "PATH": "/usr/bin:/bin",
}

_EXECUTION_REQUIREMENTS = {
    "supports-path-mapping": "1",
}

# A singleplex persistent worker: one KonanLauncher process serves one action at a time.
_WORKER_EXECUTION_REQUIREMENTS = {
    "requires-worker-protocol": "proto",
    "supports-workers": "1",
}

def native_module_name(ctx):
    """The module name of a native target: its module_name, or one derived from its label.

    The derived name follows the JVM rules, so klibs of the same name in different packages do not
    clash: konanc tells klibs apart by their unique_name, the module name.

    Args:
      ctx: the context of a rule with a module_name attribute.

    Returns:
      The module name.
    """
    return utils.derive_module_name(ctx)

def check_klib_deps(konan_target, deps):
    """Fails unless every dep is a klib of `konan_target`.

    Args:
      konan_target: the konan target of the compilation or of the link.
      deps: targets providing KtKlibInfo.
    """
    for dep in deps:
        info = dep[KtKlibInfo]
        if info.konan_target != konan_target:
            fail("dep {dep} is for target {dt}, but this target is {t}".format(
                dep = dep.label,
                dt = info.konan_target,
                t = konan_target,
            ))

def collect_klib_deps(konan_target, deps):
    """The klibs of `deps`, transitively: what a link of `deps` reads.

    konanc resolves the `depends=` of a klib by name among the libraries it gets with -l only (it has
    no library search path), so a compilation or a link gets the full transitive closure. The
    `depends=` of the klib a compilation produces then lists that closure too, not only the direct
    deps. A compilation reads the compile klibs of the closure instead (collect_compile_klib_deps),
    which have the same unique_names.

    Args:
      konan_target: the konan target of the compilation.
      deps: targets providing KtKlibInfo, which must be klibs of `konan_target`.

    Returns:
      A depset of the klib Files.
    """
    check_klib_deps(konan_target, deps)
    return depset(transitive = [dep[KtKlibInfo].transitive_klibs for dep in deps])

def collect_compile_klib_deps(konan_target, deps):
    """The compile klibs of `deps`, transitively: what a compilation against `deps` reads.

    The closure is the one of collect_klib_deps, in the same order, with every klib replaced by its
    compile klib (KtKlibInfo.compile_klib): the header klib of a library that writes one, else the
    klib itself.

    Args:
      konan_target: the konan target of the compilation.
      deps: targets providing KtKlibInfo, which must be klibs of `konan_target`.

    Returns:
      A depset of the klib Files.
    """
    check_klib_deps(konan_target, deps)
    return depset(transitive = [dep[KtKlibInfo].transitive_compile_klibs for dep in deps])

def duplicate_declarations_level(tc, opts):
    """The level at which a link reports duplicate top-level declarations among its klibs.

    Args:
      tc: the Kotlin/Native toolchain of the link.
      opts: the konanc options of the link.

    Returns:
      The level `opts` set for IR_LINKER_WARNING, of which konanc accepts one, else the one of the
      build setting experimental_native_duplicate_declarations. Only at `error` does the link fail.
    """
    for opt in opts:
        if opt.startswith(_IR_LINKER_WARNING_LEVEL):
            return opt[len(_IR_LINKER_WARNING_LEVEL):]
    return tc.duplicate_declarations

def partial_linkage_level(tc, opts):
    """The partial linkage level of a link, unless its options target the diagnostics themselves.

    Args:
      tc: the Kotlin/Native toolchain of the link.
      opts: the konanc options of the link.

    Returns:
      The build setting level, or None when `opts` set a partial linkage level, warning level or
      suppression of a partial linkage diagnostic.
    """
    for opt in opts:
        if opt.startswith(_PARTIAL_LINKAGE_LOG_LEVEL):
            return None
        if opt.startswith(_WARNING_LEVEL):
            diagnostic = opt[len(_WARNING_LEVEL):].partition(":")[0]
            if diagnostic in _PARTIAL_LINKAGE_DIAGNOSTICS:
                return None
        if opt.startswith(_SUPPRESS_WARNING):
            diagnostics = opt[len(_SUPPRESS_WARNING):].split(",")
            if any([diagnostic in _PARTIAL_LINKAGE_DIAGNOSTICS for diagnostic in diagnostics]):
                return None
    return tc.partial_linkage

def cache_flavor_options(opts):
    """The options in `opts` that konanc uses to choose the flavor of static caches.

    The list follows `setupCommonOptionsForCaches` of the Kotlin/Native compiler.

    Args:
      opts: konanc options of a link.

    Returns:
      The cache-flavor options, in their original order.
    """
    matches = []
    for opt in opts:
        if opt in _CACHE_FLAVOR_FLAGS:
            matches.append(opt)
            continue
        if any([opt.startswith(prefix) for prefix in _CACHE_FLAVOR_OPTIONS]):
            matches.append(opt)
            continue
        if any([opt.startswith("-Xbinary=%s=" % name) for name in _CACHE_FLAVOR_BINARY_OPTIONS]):
            matches.append(opt)
    return matches

def accepts_duplicate_unique_names(opts):
    """Whether konanc accepts two klibs of one unique_name among its libraries with `opts`.

    Args:
      opts: the konanc options of a compilation or a link.

    Returns:
      True when `opts` set a strategy other than `deny`, the default, at which konanc fails. With
      `allow-first-with-warning` it keeps one of the klibs, the first in -l order where it was
      tried, and drops the others; with `allow-all` and `allow-all-with-warning` it keeps them
      all. Any occurrence counts: which one of two konanc follows is not known here.
    """
    for opt in opts:
        if opt.startswith(_DUPLICATED_UNIQUE_NAME_STRATEGY) and opt[len(_DUPLICATED_UNIQUE_NAME_STRATEGY):] != "deny":
            return True
    return False

def optimizes(opts):
    """Whether konanc generates optimized code with `opts`.

    Args:
      opts: the konanc options of a link.

    Returns:
      True when `opts` have `-opt`.
    """
    return _OPTIMIZE in opts

def _konanc_args(
        ctx,
        tc,
        *,
        output,
        produce = None,
        klib_srcs = None,
        cache_abi = None,
        module_name = None,
        stage_link_deps = False,
        dsym = None):
    """The arguments every konanc action starts with: the launcher's own, then the common konanc ones.

    Args:
      ctx: the context of a rule or an aspect using the Kotlin/Native toolchain type.
      tc: the Kotlin/Native toolchain.
      output: the File konanc produces, a directory for a framework or a static cache.
      produce: the konanc output kind of a link, program, framework or static, or static_cache;
        None for a klib compilation.
      klib_srcs: the source Files of a klib compilation, which the launcher gets with its output and
        the toolchain's Build Tools API implementation; None for a link.
      cache_abi: the directory the launcher writes the ABI of a static cache to, once konanc wrote
        the cache to `output`; None for any other action.
      module_name: the module name, or None for none.
      stage_link_deps: whether the launcher stages the link dependencies of the konan target.
      dsym: the dSYM directory of a link that writes debug symbols, or None.

    Returns:
      The Args, to which the caller adds the arguments of its action.
    """
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")

    # Args.add rejects a directory, the output of a framework, but add_all takes one as it is.
    outputs = [output]

    args.add("--tool", "konanc")
    args.add("--konan-home", tc.konan_home.path)
    args.add_all("--data-dir", outputs, format_each = _DATA_DIR, expand_directories = False)
    args.add_all("--auto-cache-dir", outputs, format_each = _AUTO_CACHE_DIR, expand_directories = False)
    if dsym != None:
        args.add_all("--temp-dir", outputs, format_each = _TEMP_DIR, expand_directories = False)
        args.add_all("--dsym-output", [dsym], expand_directories = False)
    if stage_link_deps:
        args.add_all([d.path for d in tc.konan_deps.dirs], before_each = "--staged-deps")

    if klib_srcs != None:
        args.add("--klib-output", output)
        args.add_all(klib_srcs, before_each = "--source")
        args.add_all(tc.btapi_classpath, before_each = "--btapi-classpath")
    if cache_abi != None:
        args.add_all("--cache-output", outputs, expand_directories = False)
        args.add_all("--cache-abi-output", [cache_abi], expand_directories = False)
        args.add("--cache-host", konan_cache_host(tc.konan_target))
    args.add("--")

    if produce:
        args.add("-produce", produce)
    args.add("-target", tc.konan_target)
    if module_name:
        args.add("-module-name", module_name)
    args.add_all(outputs, format_each = "-Xkonan-data-dir=" + _DATA_DIR, expand_directories = False)
    args.add_all(outputs, format_each = "-Xauto-cache-dir=" + _AUTO_CACHE_DIR, expand_directories = False)

    # A dependency konanc would download fails with its own message, not a network error.
    args.add("-Xoverride-konan-properties=airplaneMode=true")

    # Paths relative to the execroot, independent of the checkout location and the sandbox.
    args.add("-Xklib-relative-path-base=" + EXECROOT_PLACEHOLDER)
    if dsym != None:
        args.add("-Xdebug-prefix-map=%s=%s" % (EXECROOT_PLACEHOLDER, _DEBUG_EXECROOT))
        args.add_all(
            outputs,
            format_each = "-Xtemporary-files-dir=" + EXECROOT_PLACEHOLDER + "/" + _TEMP_DIR,
            expand_directories = False,
        )
        args.add_all(["-linker-option", "-oso_prefix", "-linker-option", EXECROOT_PLACEHOLDER + "/"])
    else:
        args.add("-Xdebug-prefix-map=%s=." % EXECROOT_PLACEHOLDER)
    return args

def konanc_execution_requirements(tc, worker):
    """The execution requirements of a konanc action of the toolchain `tc`.

    Args:
      tc: the Kotlin/Native toolchain of the action.
      worker: whether the action is of a kind that runs in a persistent worker when the toolchain
        has them on: a klib compilation or a static cache, not a link.
    Returns:
      a dict for the `execution_requirements` of the action.
    """
    execution_requirements = dict(_EXECUTION_REQUIREMENTS, **tc.execution_requirements)
    if worker and tc.persistent_workers:
        execution_requirements.update(_WORKER_EXECUTION_REQUIREMENTS)
    return execution_requirements

def _run_konanc(ctx, tc, *, args, inputs, outputs, mnemonic, progress_message, env = {}, worker = False):
    """Registers the konanc action of `args`, which the KonanLauncher of the toolchain runs.

    With `worker`, the action runs in a persistent worker when the toolchain has them on.
    """
    action_env = dict(_ENV, **tc.action_env)
    action_env.update(env)
    ctx.actions.run(
        executable = tc.launcher,
        arguments = [args],
        inputs = inputs,
        outputs = outputs,
        env = action_env,
        execution_requirements = konanc_execution_requirements(tc, worker),
        mnemonic = mnemonic,
        progress_message = progress_message,
        toolchain = KT_NATIVE_TOOLCHAIN_TYPE,
    )

def kt_native_compile(
        ctx,
        *,
        output,
        srcs,
        klib_deps,
        module_name,
        progress_message,
        plugins = [],
        opts = [],
        friends = [],
        fragments = None,
        header = None):
    """Registers the action compiling `srcs` into a klib with konanc, for the konan target of the toolchain.

    The launcher compiles it with the Kotlin/Native Build Tools API implementation of the toolchain
    (btapi_classpath), and with konanc when the build setting experimental_native_build_tools_api
    is off; both get the same flags.

    Args:
      ctx: the context of a rule using the Kotlin/Native toolchain type.
      output: the klib File konanc produces.
      srcs: the Kotlin source Files.
      klib_deps: a depset of the klibs to compile against (see collect_compile_klib_deps).
      module_name: the module name, the unique_name of the klib.
      progress_message: the progress message of the action.
      plugins: targets providing KtCompilerPluginInfo. The plugins of the compile phase run, from
        their embeddable classpath (Kotlin/Native has no kapt stub phase).
      opts: more konanc options, after the ones of the rules.
      friends: klib Files of `klib_deps` whose internal declarations the sources see. konanc
        matches them by the path of their -l argument, so they must be Files of `klib_deps`.
      fragments: the K2 fragments of a multiplatform compilation, from collect_fragments of
        //kotlin/internal/kmp:fragments.bzl, or None. The sources of the fragments, `srcs` among
        them, compile instead of `srcs`, with the fragment flags.
      header: the File konanc also writes the header klib to, the declarations of the klib without
        function bodies (-Xheader-klib-path), or None for none.
    """
    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]
    compile_plugins = [
        plugin
        for plugin in [target[KtCompilerPluginInfo] for target in plugins]
        if plugin.compile
    ]
    plugin_jars = depset(transitive = [plugin.embeddable_classpath for plugin in compile_plugins])

    if fragments:
        srcs = fragments.srcs
    args = _konanc_args(ctx, tc, output = output, klib_srcs = srcs, module_name = module_name)
    if fragments:
        fragments.add_args(args)
    args.add_all(plugin_jars, format_each = "-Xplugin=%s")
    for plugin in compile_plugins:
        for option in plugin.options:
            args.add("-P", "plugin:%s:%s=%s" % (plugin.id, option.key, option.value))
    args.add_all(klib_deps, before_each = "-l")
    args.add_joined("-friend-modules", friends, join_with = ":")
    if header:
        args.add(header, format = "-Xheader-klib-path=%s")
    args.add_all(opts)

    _run_konanc(
        ctx,
        tc,
        args = args,
        inputs = depset(srcs, transitive = [klib_deps, plugin_jars, tc.compile_inputs, tc.btapi_classpath]),
        outputs = [output, header] if header else [output],
        mnemonic = "KotlinNativeKlibCompile",
        worker = True,
        progress_message = progress_message,
    )

def kt_native_cache(
        ctx,
        *,
        klib,
        output,
        abi_output,
        klib_deps,
        abi_caches,
        progress_message,
        complete_linkage = False,
        optimized = False):
    """Registers the action compiling a klib into a static cache with konanc, for the konan target of the toolchain.

    The cache is the native code of the klib, a static library, which a link reads instead of
    compiling the klib (see kt_native_link). konanc builds it on the caches of the klibs it depends
    on, of which it reads what the code is generated from, not the code: the action gets the ABI
    trees of those caches, and the compile klibs of the deps, so it does not run again for a change
    of the code of a dep alone. The toolchain must have static caches (its static_caches), whose
    system cache holds the caches of the libraries of the distribution.

    A cache is debug code or, with `optimized`, optimized code, each built on the caches of the
    same kind. konanc does not tell the two apart when it reads one, so they are different outputs:
    the rules give a link the kind it generates.

    The launcher makes the cache independent of the executor and of the exec host, and writes its
    ABI tree (see StaticCache.kt).

    Args:
      ctx: the context of a rule or an aspect using the Kotlin/Native toolchain type.
      klib: the klib File to compile, a full klib.
      output: the directory konanc writes the cache to, as `<unique_name>-cache`.
      abi_output: the directory the launcher writes the ABI tree of the cache to.
      klib_deps: a depset of the klibs `klib` depends on, transitively, as a compilation against
        them reads them (see collect_compile_klib_deps).
      abi_caches: a depset of the ABI trees of the caches of `klib_deps`: each of them has a cache
        of the kind of this one.
      progress_message: the progress message of the action.
      complete_linkage: whether a declaration that `klib` uses and `klib_deps` lack fails the
        action. konanc otherwise compiles the use into code that throws when it runs, as a link
        does.
      optimized: whether the cache is optimized code, as a link with `-opt` generates it. The
        toolchain must then have the system cache of optimized code (static_caches.optimized).
    """
    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]
    system_cache = tc.static_caches.optimized if optimized else tc.static_caches

    args = _konanc_args(
        ctx,
        tc,
        produce = "static_cache",
        output = output,
        cache_abi = abi_output,
        stage_link_deps = True,
    )

    # The code of the system cache the cache is built on: debug code, as in
    # <target>-gSTATIC-system, or optimized code, as in <target>-optSTATIC-system.
    if optimized:
        args.add(_OPTIMIZE)
        args.add(_RELEASE_BINARY_CACHE)
    else:
        args.add("-g")
    if complete_linkage:
        args.add("-Xpartial-linkage-loglevel=error")

    # konanc looks the klib up among its libraries by its absolute path.
    args.add(klib, format = "-Xadd-cache=" + EXECROOT_PLACEHOLDER + "/%s")

    # The first cache directory is the one konanc writes to.
    args.add_all([output], format_each = "-Xcache-directory=%s", expand_directories = False)
    args.add("-Xcache-directory=" + system_cache.dir)
    args.add_all(abi_caches, format_each = "-Xcache-directory=%s", expand_directories = False)
    args.add_all(klib_deps, before_each = "-l")

    _run_konanc(
        ctx,
        tc,
        args = args,
        inputs = depset(
            [klib],
            transitive = [klib_deps, abi_caches, system_cache.files, tc.compile_inputs, tc.konan_deps.files],
        ),
        outputs = [output, abi_output],
        mnemonic = "KotlinNativeStaticCache",
        worker = True,
        progress_message = progress_message,
    )

def kt_native_link(
        ctx,
        *,
        produce,
        output,
        klib_deps,
        progress_message,
        main_klib = None,
        include_klibs = [],
        export_klibs = depset(),
        caches = None,
        extra_args = [],
        extra_outputs = [],
        opts = [],
        dsym = None):
    """Registers the action linking klibs with konanc, for the konan target of the toolchain.

    The action stages the link dependencies of the target, which the toolchain must stage (see
    KonanDepsInfo.staged). It passes no module name: a framework is named after its output.

    Args:
      ctx: the context of a rule using the Kotlin/Native toolchain type.
      produce: the konanc output kind: program, framework or static.
      output: the File konanc produces: an executable, the directory of a framework, or a static
        library, `lib<name>.a`.
      klib_deps: a depset of the klibs to link (see collect_klib_deps), without `main_klib`.
      progress_message: the progress message of the action.
      main_klib: the klib File whose content the output includes, like the sources of a one-step
        link (the entry point, the tests of a test runner); None to link `klib_deps` only.
      include_klibs: more klib Files whose content the output includes, the test libraries of a
        test runner, whose tests it then has. They are not klibs of `klib_deps`.
      export_klibs: a depset of klib Files of `klib_deps` a framework exports. konanc matches
        them by the path of their -l argument, so they must be Files of `klib_deps`.
      caches: a depset of the static caches of klibs of `klib_deps` (see kt_native_cache), whose
        code the link takes from them, with that of the libraries of the distribution from the
        system cache of the toolchain, which must have static caches. It compiles the other klibs.
        A cache is among them with those of the klibs its klib depends on. konanc finds the cache
        of a klib by the unique_name of the klib, so `klib_deps` must have one klib of each name,
        as konanc requires by default. With `-opt` in `opts`, they are the caches of optimized
        code, and the toolchain must have the system cache of that code: such a link does not
        optimize across the libraries it takes from caches. None links without caches: it compiles
        every klib, as a link that tolerates duplicate declarations or klibs of one unique_name
        must (see link_reads_caches of link.bzl).
      extra_args: the konanc options of the rule, e.g. -generate-test-runner.
      extra_outputs: the Files konanc writes next to `output`, e.g. the C header of a static library,
        `lib<name>_api.h`.
      opts: more konanc options, after the ones of the rules.
      dsym: the dSYM directory of a link that writes debug symbols, or None.
    """
    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]

    args = _konanc_args(ctx, tc, produce = produce, output = output, stage_link_deps = True, dsym = dsym)

    # Light debug info increases the binary size; an Apple dSYM would be empty with the execroot map.
    if dsym == None:
        args.add("-Xadd-light-debug=disable")

    # The level of the build setting, unless the options have one: konanc rejects a second.
    error_level = _IR_LINKER_WARNING_LEVEL + "error"
    if duplicate_declarations_level(tc, extra_args + opts) == "error" and error_level not in extra_args + opts:
        args.add(error_level)
    partial_linkage_log_level = partial_linkage_level(tc, extra_args + opts)
    if partial_linkage_log_level != None:
        args.add(_PARTIAL_LINKAGE_LOG_LEVEL + partial_linkage_log_level)
    args.add_all(extra_args)

    # konanc needs each included klib as an absolute path, and not also with -l: it would see two
    # libraries of the same unique_name.
    included_klibs = ([main_klib] if main_klib else []) + include_klibs
    args.add_all(included_klibs, format_each = "-Xinclude=" + EXECROOT_PLACEHOLDER + "/%s")
    args.add_all(klib_deps, before_each = "-l")
    args.add_all(export_klibs, format_each = "-Xexport-library=%s")
    cache_inputs = []
    if caches != None:
        system_cache = tc.static_caches
        if optimizes(opts):
            system_cache = tc.static_caches.optimized
            args.add(_RELEASE_BINARY_CACHE)
        args.add("-Xcache-directory=" + system_cache.dir)
        args.add_all(caches, format_each = "-Xcache-directory=%s", expand_directories = False)
        cache_inputs = [caches, system_cache.files]
    args.add_all(opts)
    args.add_all("-o", [output], expand_directories = False)

    _run_konanc(
        ctx,
        tc,
        args = args,
        inputs = depset(
            included_klibs,
            transitive = [klib_deps, tc.compile_inputs, tc.konan_deps.files] + cache_inputs,
        ),
        outputs = [output] + ([dsym] if dsym != None else []) + extra_outputs,
        mnemonic = "KotlinNativeLink",
        progress_message = progress_message,
        env = {"ZERO_AR_DATE": "1"} if dsym != None else {},
    )
