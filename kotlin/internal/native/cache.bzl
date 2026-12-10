"""Static caches of Kotlin/Native libraries: the native code of a klib, compiled once for every link.

A link compiles the code of every klib below it, each time. With the build setting
//kotlin/settings:experimental_native_static_caches, kt_native_cache_aspect gives each
kt_native_library and kt_klib_import below a linking rule an action of its own that compiles its
klib into a static cache (kt_native_cache of klib.bzl), and the link reads the caches instead
(collect_caches). The linking rules attach the aspect to the attributes that take klibs, so a
kt_klib_import needs no toolchain of its own. A link reads no cache of a klib it includes, a test
library of a test, only those of the libraries below it (collect_dep_caches).

konanc builds the cache of a klib on the caches of every klib it depends on, so a library has a
cache only if all of its deps, exports and associates have one. A library without one, and the
libraries above it, compile in the link as before, next to the caches below them. The toolchain
says whether its konan target has caches at all (its static_caches).

A cache is debug code, which a link with -opt cannot use. With the build setting
//kotlin/settings:experimental_native_optimized_static_caches as well, each library with a cache
gets a second action, which compiles its klib into a cache of optimized code, on the caches of that
kind of its deps and of the distribution. Only a link with -opt reads those, so only below one do
the actions run. Such a link does not optimize across the libraries it takes from caches.
"""

load(":klib.bzl", "collect_compile_klib_deps", "kt_native_cache")
load(":providers.bzl", "KtKlibInfo", "KtNativeCacheInfo")
load(":toolchains.bzl", "KT_NATIVE_TOOLCHAIN_TYPE")

# Turns the cache off for one library, and so for the libraries that depend on it.
STATIC_CACHE_INCOMPATIBLE_TAG = "kt_native_static_cache_incompatible"

# The attributes of the rules of _CACHED_RULES whose targets are the klibs their klib depends on.
_DEP_ATTRS = ["deps", "exports", "associates"]

# The rules whose klib has a cache, and whether a declaration it uses and its deps lack fails the
# cache action. konanc otherwise compiles the use into code that throws: with the header klibs of
# the deps that would hide a broken cache. A prebuilt klib keeps the default, as it is compiled
# against the klibs its publisher resolved, which may be other versions than the ones of the build.
_CACHED_RULES = {
    "kt_klib_import": False,
    "kt_native_library": True,
}

def _caches(ctx, target, deps, *, cached, optimized, complete_linkage, dep_caches, dep_abi_caches):
    """The caches of one kind of a library and of the libraries below it, with the cache action of the library.

    Args:
      ctx: the context of the aspect.
      target: the library.
      deps: the targets of its _DEP_ATTRS.
      cached: whether the library has a cache of the kind, for which the action is registered.
      optimized: whether the kind is optimized code, not debug code.
      complete_linkage: see kt_native_cache.
      dep_caches: the depsets of the caches of the kind of `deps`.
      dep_abi_caches: the depsets of their ABI trees.

    Returns:
      A depset of the cache trees and one of their ABI trees.
    """
    if not cached:
        return depset(transitive = dep_caches), depset(transitive = dep_abi_caches)

    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]
    suffix = ".kncache_opt" if optimized else ".kncache"
    cache = ctx.actions.declare_directory(target.label.name + suffix)
    abi_cache = ctx.actions.declare_directory(target.label.name + suffix + "_abi")
    kt_native_cache(
        ctx,
        klib = target[KtKlibInfo].klib,
        output = cache,
        abi_output = abi_cache,
        klib_deps = collect_compile_klib_deps(tc.konan_target, deps),
        abi_caches = depset(transitive = dep_abi_caches),
        complete_linkage = complete_linkage,
        optimized = optimized,
        progress_message = "Compiling Kotlin/Native %sstatic cache of %%{label} (%s)" %
                           ("optimized " if optimized else "", tc.konan_target),
    )
    return depset([cache], transitive = dep_caches), depset([abi_cache], transitive = dep_abi_caches)

def _kt_native_cache_aspect_impl(target, ctx):
    complete_linkage = _CACHED_RULES.get(ctx.rule.kind)
    if complete_linkage == None:
        return [KtNativeCacheInfo(
            abi_caches = depset(),
            cached = False,
            caches = depset(),
            dep_caches = depset(),
            optimized_abi_caches = depset(),
            optimized_cached = False,
            optimized_caches = depset(),
            optimized_dep_caches = depset(),
        )]

    deps = [dep for attr in _DEP_ATTRS for dep in getattr(ctx.rule.attr, attr, [])]
    dep_infos = [dep[KtNativeCacheInfo] for dep in deps]
    dep_caches = depset(transitive = [info.caches for info in dep_infos])
    optimized_dep_caches = depset(transitive = [info.optimized_caches for info in dep_infos])

    # The toolchain is optional: a kt_klib_import analyzes on a platform without one.
    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]
    cached = (tc != None and tc.static_caches != None and
              target[KtKlibInfo].konan_target == tc.konan_target and
              STATIC_CACHE_INCOMPATIBLE_TAG not in ctx.rule.attr.tags and
              all([info.cached for info in dep_infos]))
    optimized_cached = (cached and tc.static_caches.optimized != None and
                        all([info.optimized_cached for info in dep_infos]))

    caches, abi_caches = _caches(
        ctx,
        target,
        deps,
        cached = cached,
        optimized = False,
        complete_linkage = complete_linkage,
        dep_caches = [info.caches for info in dep_infos],
        dep_abi_caches = [info.abi_caches for info in dep_infos],
    )
    optimized_caches, optimized_abi_caches = _caches(
        ctx,
        target,
        deps,
        cached = optimized_cached,
        optimized = True,
        complete_linkage = complete_linkage,
        dep_caches = [info.optimized_caches for info in dep_infos],
        dep_abi_caches = [info.optimized_abi_caches for info in dep_infos],
    )
    return [KtNativeCacheInfo(
        abi_caches = abi_caches,
        cached = cached,
        caches = caches,
        dep_caches = dep_caches,
        optimized_abi_caches = optimized_abi_caches,
        optimized_cached = optimized_cached,
        optimized_caches = optimized_caches,
        optimized_dep_caches = optimized_dep_caches,
    )]

kt_native_cache_aspect = aspect(
    doc = """Compiles the klib of each kt_native_library and kt_klib_import into a static cache, `<name>.kncache`.

    It registers the action for a library of the konan target of a toolchain with static caches, whose
    deps, exports and associates all have a cache, unless the library has the tag `kt_native_static_cache_incompatible`.
    For a toolchain with static caches of optimized code, it registers a second action, which compiles
    the klib into such a cache, `<name>.kncache_opt`. A linking rule attaches it to the attributes that
    take klibs, and links with the caches of KtNativeCacheInfo.""",
    implementation = _kt_native_cache_aspect_impl,
    attr_aspects = _DEP_ATTRS,
    provides = [KtNativeCacheInfo],
    toolchains = [config_common.toolchain_type(KT_NATIVE_TOOLCHAIN_TYPE, mandatory = False)],
)

def collect_caches(deps, optimized = False):
    """The static caches of `deps`, transitively: the ones a link of `deps` reads.

    Args:
      deps: targets of attributes with kt_native_cache_aspect.
      optimized: whether the link reads the caches of optimized code, as one with `-opt` does.

    Returns:
      A depset of the cache trees, empty when no library has one.
    """
    if optimized:
        return depset(transitive = [dep[KtNativeCacheInfo].optimized_caches for dep in deps])
    return depset(transitive = [dep[KtNativeCacheInfo].caches for dep in deps])

def collect_dep_caches(libraries, optimized = False):
    """The static caches of the libraries below `libraries`: the ones a link that includes `libraries` reads.

    A link compiles the klibs it includes, e.g. the test libraries of a test, whose tests the runner
    has only then: it reads no cache of theirs, so their cache actions do not run for it.

    Args:
      libraries: targets of attributes with kt_native_cache_aspect.
      optimized: whether the link reads the caches of optimized code, as one with `-opt` does.

    Returns:
      A depset of the cache trees, empty when no library has one.
    """
    if optimized:
        return depset(transitive = [library[KtNativeCacheInfo].optimized_dep_caches for library in libraries])
    return depset(transitive = [library[KtNativeCacheInfo].dep_caches for library in libraries])
