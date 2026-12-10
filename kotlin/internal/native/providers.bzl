"""Providers for Kotlin/Native rules."""

KtKlibInfo = provider(
    doc = "A Kotlin/Native library compiled to a .klib, for one konan target.",
    fields = {
        "compile_klib": "(File) The klib dependents compile against: the header klib of the target, its declarations without function bodies, when it writes one (see the build setting experimental_native_header_klibs), else `klib`.",
        "dep_klibs": "(depset[File]) The klibs of the target's deps, exports and associates, transitively: the full klibs below it, without its own klib.",
        "exported_klibs": "(depset[File]) The klibs this target re-exports to its dependents: its exports and theirs.",
        "klib": "(File) The .klib this target produces.",
        "konan_target": "(str) The konan target the klib is compiled for, e.g. linux_x64.",
        "transitive_compile_klibs": "(depset[File]) The compile_klib of the target and those of its deps, exports and associates, transitively: what a compilation against it reads.",
        "transitive_klibs": "(depset[File]) The klib and the klibs of its deps, exports and associates, transitively: the full klibs, which a link of it reads.",
    },
)

KtNativeCacheInfo = provider(
    doc = "The static caches of a Kotlin/Native library and of the libraries below it: their native code, which a link reads instead of compiling the klibs again. kt_native_cache_aspect provides it.",
    fields = {
        "abi_caches": "(depset[File]) The ABI trees of the caches of `caches`: each cache without its code, which the cache action of a dependent reads.",
        "cached": "(bool) Whether the target has a cache. A library has one only if every library it depends on has one.",
        "caches": "(depset[File]) The cache trees of the target, if it has one, and of its deps, exports and associates, transitively: what a link of it reads.",
        "dep_caches": "(depset[File]) The cache trees of the target's deps, exports and associates, transitively, without its own cache.",
        "optimized_abi_caches": "(depset[File]) The ABI trees of the caches of `optimized_caches`.",
        "optimized_cached": "(bool) Whether the target also has a cache of optimized code (see the build setting experimental_native_optimized_static_caches). A library has one only if it has a cache and every library it depends on has an optimized one.",
        "optimized_caches": "(depset[File]) The trees of the caches of optimized code of the target, if it has one, and of its deps, exports and associates, transitively: what a link of it with `-opt` reads.",
        "optimized_dep_caches": "(depset[File]) The cache trees of optimized code of the target's deps, exports and associates, transitively, without its own cache.",
    },
)
