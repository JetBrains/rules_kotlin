"""Static caches of Kotlin/Native libraries: the native code of a klib, compiled once for every link.

A link compiles the code of every klib below it, each time. With the build setting
//kotlin/settings:experimental_native_static_caches, kt_native_cache_aspect gives each
kt_native_library and kt_klib_import below a linking rule an action of its own that compiles its
klib into a static cache (kt_native_cache of klib.bzl), and the link reads the caches instead
(collect_caches). The linking rules attach the aspect to the attributes that take klibs, so a
kt_klib_import needs no toolchain of its own.

konanc builds the cache of a klib on the caches of every klib it depends on, so a library has a
cache only if all of its deps and exports have one. A library without one, and the libraries above
it, compile in the link as before, next to the caches below them. The toolchain says whether its
konan target has caches at all (its static_caches).
"""

load(":klib.bzl", "collect_compile_klib_deps", "kt_native_cache")
load(":providers.bzl", "KtKlibInfo", "KtNativeCacheInfo")
load(":toolchains.bzl", "KT_NATIVE_TOOLCHAIN_TYPE")

# Turns the cache off for one library, and so for the libraries that depend on it.
STATIC_CACHE_INCOMPATIBLE_TAG = "kt_native_static_cache_incompatible"

# The attributes of the rules of _CACHED_RULES whose targets are the klibs their klib depends on.
_DEP_ATTRS = ["deps", "exports"]

# The rules whose klib has a cache, and whether a declaration it uses and its deps lack fails the
# cache action. konanc otherwise compiles the use into code that throws: with the header klibs of
# the deps that would hide a broken cache. A prebuilt klib keeps the default, as it is compiled
# against the klibs its publisher resolved, which may be other versions than the ones of the build.
_CACHED_RULES = {
    "kt_klib_import": False,
    "kt_native_library": True,
}

def _kt_native_cache_aspect_impl(target, ctx):
    complete_linkage = _CACHED_RULES.get(ctx.rule.kind)
    if complete_linkage == None:
        return [KtNativeCacheInfo(abi_caches = depset(), cached = False, caches = depset())]

    deps = [dep for attr in _DEP_ATTRS for dep in getattr(ctx.rule.attr, attr)]
    dep_infos = [dep[KtNativeCacheInfo] for dep in deps]
    dep_caches = depset(transitive = [info.caches for info in dep_infos])
    dep_abi_caches = depset(transitive = [info.abi_caches for info in dep_infos])

    # The toolchain is optional: a kt_klib_import analyzes on a platform without one.
    tc = ctx.toolchains[KT_NATIVE_TOOLCHAIN_TYPE]
    klib = target[KtKlibInfo]
    if (tc == None or tc.static_caches == None or
        klib.konan_target != tc.konan_target or
        STATIC_CACHE_INCOMPATIBLE_TAG in ctx.rule.attr.tags or
        not all([info.cached for info in dep_infos])):
        return [KtNativeCacheInfo(abi_caches = dep_abi_caches, cached = False, caches = dep_caches)]

    cache = ctx.actions.declare_directory(target.label.name + ".kncache")
    abi_cache = ctx.actions.declare_directory(target.label.name + ".kncache_abi")
    kt_native_cache(
        ctx,
        klib = klib.klib,
        output = cache,
        abi_output = abi_cache,
        klib_deps = collect_compile_klib_deps(tc.konan_target, deps),
        abi_caches = dep_abi_caches,
        complete_linkage = complete_linkage,
        progress_message = "Compiling Kotlin/Native static cache of %{label} (" + tc.konan_target + ")",
    )
    return [KtNativeCacheInfo(
        abi_caches = depset([abi_cache], transitive = [dep_abi_caches]),
        cached = True,
        caches = depset([cache], transitive = [dep_caches]),
    )]

kt_native_cache_aspect = aspect(
    doc = """Compiles the klib of each kt_native_library and kt_klib_import into a static cache, `<name>.kncache`.

    It registers the action for a library of the konan target of a toolchain with static caches, whose
    deps and exports all have a cache, unless the library has the tag `kt_native_static_cache_incompatible`.
    A linking rule attaches it to the attributes that take klibs, and links with the caches of
    KtNativeCacheInfo.""",
    implementation = _kt_native_cache_aspect_impl,
    attr_aspects = _DEP_ATTRS,
    provides = [KtNativeCacheInfo],
    toolchains = [config_common.toolchain_type(KT_NATIVE_TOOLCHAIN_TYPE, mandatory = False)],
)

def collect_caches(deps):
    """The static caches of `deps`, transitively: the ones a link of `deps` reads.

    Args:
      deps: targets of attributes with kt_native_cache_aspect.

    Returns:
      A depset of the cache trees, empty when no library has one.
    """
    return depset(transitive = [dep[KtNativeCacheInfo].caches for dep in deps])
