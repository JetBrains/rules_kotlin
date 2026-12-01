"""The pure part of the kmp_maven module extension (kmp_maven.bzl): inputs, facts, names and generated files.

The extension generates the repositories of an install from its resolved libraries, the `libraries`
of the manifest bazel-kmp-resolver (https://github.com/JetBrains/bazel-kmp-resolver) writes, the
contract of its docs/manifest.md. It keeps them as facts in MODULE.bazel.lock and runs the resolver
only when the lockfile has none for the inputs of the install (see kmp_maven.bzl).

These functions take no repository or module context, so //src/test/starlark:kmp_maven_tests
tests them against an excerpt of a manifest of the resolver.
"""

# buildifier: disable=bzl-visibility
load("//kotlin/internal/native:targets.bzl", "KONAN_TARGETS")

# The --platform values of the resolver that rules_kotlin supports.
KMP_PLATFORMS = ["jvm", "android"] + sorted(KONAN_TARGETS.keys())

# The order of the platforms in a manifest: the konan targets, then android, then jvm.
PLATFORM_ORDER = sorted(KONAN_TARGETS.keys()) + ["android", "jvm"]

# The --platform values of the resolver that rules_kotlin does not support yet, and why.
_UNSUPPORTED_PLATFORMS = {
    "wasmjs": "rules_kotlin has no Kotlin/Wasm rules",
}

KMP_DEFAULT_REPOSITORIES = ["https://repo1.maven.org/maven2"]

# The release of bazel-kmp-resolver the extension runs, the first one whose manifests are the
# resolved libraries alone, and the sha256 of its asset of each host, as its release page publishes
# them. rules_kotlin and the resolver are upgraded together: the manifest has no schema version, and
# the facts record the release that resolved them. kmp_maven.resolver(version, sha256) pins another one.
KMP_RESOLVER_VERSION = "0.5.0"
KMP_RESOLVER_SHA256 = {
    "linux-arm64": "e93dd7b5458a4db117ae8cc9c4f74384f9478315e209e5bdc6957db4ec984433",
    "linux-x64": "8ea052211c632dd8dc814f1b861e837d022510f220e9459a61b6f309c1721c5b",
    "macos-arm64": "763f7b552aebf0b17c8ecdf972914186a3c6fafbde03678bbeee9a98d198e711",
    "macos-x64": "8e498251a823dd693460e5dc32d943d48f6593c5db5e67fe64587ad939e379b4",
    "windows-x64": "c8f7f1d1d2cf4daa675a48ed3b6b576f69515fcde7c91138bd7331e5e7469541",
}

# The release asset of each host, by the keys of KMP_RESOLVER_SHA256.
KMP_RESOLVER_ASSETS = {
    "linux-arm64": "bazel-kmp-resolver-linux-arm64",
    "linux-x64": "bazel-kmp-resolver-linux-x64",
    "macos-arm64": "bazel-kmp-resolver-macos-arm64",
    "macos-x64": "bazel-kmp-resolver-macos-x64",
    "windows-x64": "bazel-kmp-resolver-windows-x64.exe",
}
KMP_RESOLVER_URL = "https://github.com/avan1235/bazel-kmp-resolver/releases/download/{version}/{asset}"

# The directory of the cache of the resolver, below the cache home of the user.
_RESOLVER_CACHE = "rules_kotlin/bazel-kmp-resolver"

# The generated BUILD files load and select by canonical label, which resolves in any repository.
_JVM_BZL = str(Label("//kotlin:jvm.bzl"))
_NATIVE_BZL = str(Label("//kotlin:native.bzl"))
_ANDROID_BZL = str(Label("@rules_android//rules:rules.bzl"))

# The kinds of target of a hub by the .bzl file they load from, in the order of the load statements,
# each loaded when the hub has a target of the kind.
_LOADS = [
    (_ANDROID_BZL, ["aar_import", "android_library"]),
    (_JVM_BZL, ["kt_jvm_import", "kt_jvm_library"]),
    (_NATIVE_BZL, ["kt_klib_import"]),
]
_NATIVE = str(Label("//kotlin/native/platforms:native"))
_ANDROID = str(Label("//kotlin/settings:android"))
_DEFAULT = "//conditions:default"

_ALPHANUMERICS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

def _native_setting(konan_target):
    return str(Label("//kotlin/native/platforms:native_" + konan_target))

def _unique(values):
    return {value: None for value in values}.keys()

def _is_coordinate(value, parts = 3):
    segments = value.split(":")
    return len(segments) == parts and all([segment and segment.strip() == segment and " " not in segment for segment in segments])

def library_target_name(name):
    """The name of the alias of a library: its group:artifact, every character but letters and digits replaced by `_`.

    Args:
      name: a group:artifact, or a group:artifact:version.

    Returns:
      The name, e.g. org_jetbrains_kotlinx_kotlinx_coroutines_core.
    """
    return "".join([character if character in _ALPHANUMERICS else "_" for character in name.elems()])

def variant_target_name(library_name, platform):
    """The name of the target of a variant of a library: `<lib>.<platform>`.

    The `.` keeps the targets of the variants apart from the aliases of the libraries, whose names
    are letters, digits and `_` only: a library whose artifact ends in `-android` or `-jvm`, as the
    platform artifact of an AndroidX multiplatform library does when a POM-only library depends on
    it (`androidx.datastore:datastore-preferences-android` next to
    `androidx.datastore:datastore-preferences`), would otherwise name the same target as the
    variant of the library it is named after.

    Args:
      library_name: the name of the library, from library_target_name.
      platform: the platform of the variant, `jvm`, `android` or a konan target; or `native`, for the
        alias of the klibs of the library.

    Returns:
      The name, e.g. org_jetbrains_kotlinx_kotlinx_coroutines_core.jvm.
    """
    return "%s.%s" % (library_name, platform)

def module_repository_name(hub, variant_id):
    """The repository of the files of a Maven module: `<hub>__<group>_<artifact>_<version>`.

    Args:
      hub: the name of the install.
      variant_id: the group:artifact:version of the module, the variantId of its variants.

    Returns:
      The repository name.
    """
    return hub + "__" + library_target_name(variant_id)

def install_error(name, artifacts, repositories, platforms, substitutions, extra_dependencies = {}, ignore_published_checksums = [], excluded_artifacts = []):
    """The error of the attributes of a kmp_maven.install tag, or None when they are valid.

    Args:
      name: the name of the install.
      artifacts: its Maven coordinates.
      repositories: its Maven repositories.
      platforms: its platforms.
      substitutions: its substitutions.
      extra_dependencies: its extra dependencies, `{"group:artifact": ["group:artifact", ...]}`.
      ignore_published_checksums: the libraries whose published checksums are ignored, `group:artifact:version`.
      excluded_artifacts: the libraries the hub leaves out, `group:artifact`.

    Returns:
      The message of the error, or None.
    """
    prefix = "kmp_maven.install(name = \"%s\"): " % name
    if not artifacts:
        return prefix + "it declares no artifacts"
    for artifact in artifacts:
        if not _is_coordinate(artifact):
            return prefix + "artifact '%s' is not group:artifact:version" % artifact
    if not repositories:
        return prefix + "it declares no repositories"
    if not platforms:
        return prefix + "it declares no platforms"
    for platform in platforms:
        if platform in _UNSUPPORTED_PLATFORMS:
            return prefix + "platform '%s' is not supported yet: %s" % (platform, _UNSUPPORTED_PLATFORMS[platform])
        if platform not in KMP_PLATFORMS:
            return prefix + "platform '%s' is not supported; use jvm, android or a konan target: %s" % (
                platform,
                ", ".join(sorted(KONAN_TARGETS.keys())),
            )
    for substitution in substitutions:
        substituted, separator, substitute = substitution.partition("=")
        if not separator or not _is_coordinate(substituted, parts = 2) or not _is_coordinate(substitute):
            return prefix + "substitution '%s' is not group:artifact=group:artifact:version" % substitution
    for library, dependencies in extra_dependencies.items():
        if not _is_coordinate(library, parts = 2):
            return prefix + "the library '%s' of extra_dependencies is not group:artifact" % library
        for dependency in dependencies:
            if not _is_coordinate(dependency, parts = 2):
                return prefix + "extra dependency '%s' of %s is not group:artifact" % (dependency, library)
    for library in ignore_published_checksums:
        if not _is_coordinate(library):
            return prefix + "the library '%s' of ignore_published_checksums is not group:artifact:version" % library
    for library in excluded_artifacts:
        if not _is_coordinate(library, parts = 2):
            return prefix + "the library '%s' of excluded_artifacts is not group:artifact" % library
        if library in extra_dependencies:
            return prefix + "the library '%s' is excluded, yet extra_dependencies names it" % library
        for dependencies in extra_dependencies.values():
            if library in dependencies:
                return prefix + "the library '%s' is excluded, yet extra_dependencies names it" % library
    return None

def normalized_inputs(artifacts, repositories, platforms, substitutions, ignore_published_checksums = []):
    """The resolution inputs of an install, normalized so that the installs resolving the same libraries have equal inputs.

    A resolution depends neither on the order of the artifacts, platforms, substitutions and ignored
    checksums nor on their duplicates, while the order of the repositories is the order artifacts
    are looked up in. The attributes applied when the hub is generated (extra_dependencies,
    excluded_artifacts, fetch_sources) are no inputs: changing them resolves nothing.

    Args:
      artifacts: the Maven coordinates.
      repositories: the Maven repositories.
      platforms: the platforms.
      substitutions: the substitutions, `group:artifact=group:artifact:version`.
      ignore_published_checksums: the libraries whose published checksums are ignored, `group:artifact:version`.

    Returns:
      struct(platforms, coordinates, repositories, substitutions, ignored_published_checksums): the
      platforms in platform order, the coordinates sorted and the repositories in their order, each
      without duplicates, the substitutions sorted, the last one of a substituted library winning,
      and the libraries whose published checksums are ignored sorted, without duplicates.
    """
    substitute_of = {}
    for substitution in substitutions:
        substituted, _, substitute = substitution.partition("=")
        substitute_of[substituted] = substitute
    return struct(
        platforms = [platform for platform in PLATFORM_ORDER if platform in platforms],
        coordinates = sorted(_unique(artifacts)),
        repositories = list(_unique(repositories)),
        substitutions = sorted(["%s=%s" % (substituted, substitute) for substituted, substitute in substitute_of.items()]),
        ignored_published_checksums = sorted(_unique(ignore_published_checksums)),
    )

def resolver_release(version = None, sha256 = {}):
    """The release of bazel-kmp-resolver the extension runs to resolve an install.

    Args:
      version: the version of the kmp_maven.resolver tag, or None without tag.
      sha256: the checksums by host of the tag.

    Returns:
      struct(version, sha256): KMP_RESOLVER_VERSION and its checksums without tag; otherwise the
      version of the tag, with its checksums over those rules_kotlin pins for the same version.
    """
    if version == None:
        return struct(version = KMP_RESOLVER_VERSION, sha256 = dict(KMP_RESOLVER_SHA256))
    pinned = KMP_RESOLVER_SHA256 if version == KMP_RESOLVER_VERSION else {}
    return struct(version = version, sha256 = dict(pinned, **sha256))

def collect_kmp_maven_config(modules):
    """Collects the install and resolver tags of the kmp_maven extension.

    Only the root module may declare the tags, as its MODULE.bazel.lock is the one that keeps the
    resolved libraries: each install name once, and the resolver tag at most once.

    Args:
      modules: the modules of the module extension context.

    Returns:
      struct(installs, resolver): the installs in their order, each a struct(name, inputs,
      fetch_sources, extra_dependencies, excluded_artifacts) with the normalized inputs, and the
      resolver release (see resolver_release).
    """
    installs = []
    names = {}
    resolver_tag = None
    for mod in modules:
        for tag in mod.tags.install:
            if not mod.is_root:
                fail("kmp_maven.install is available to the root module only; module %s declares %s" % (mod.name, tag.name))
            if tag.name in names:
                fail("kmp_maven.install %s is declared twice" % tag.name)
            names[tag.name] = True
            extra_dependencies = getattr(tag, "extra_dependencies", {})
            ignore_published_checksums = getattr(tag, "ignore_published_checksums", [])
            excluded_artifacts = getattr(tag, "excluded_artifacts", [])
            error = install_error(tag.name, tag.artifacts, tag.repositories, tag.platforms, tag.substitutions, extra_dependencies, ignore_published_checksums, excluded_artifacts)
            if error:
                fail(error)
            installs.append(struct(
                name = tag.name,
                inputs = normalized_inputs(tag.artifacts, tag.repositories, tag.platforms, tag.substitutions, ignore_published_checksums),
                fetch_sources = tag.fetch_sources,
                extra_dependencies = {library: sorted(_unique(dependencies)) for library, dependencies in extra_dependencies.items()},
                excluded_artifacts = sorted(_unique(excluded_artifacts)),
            ))
        for tag in mod.tags.resolver:
            if not mod.is_root:
                fail("kmp_maven.resolver is available to the root module only; module %s declares %s" % (mod.name, tag.version))
            if resolver_tag != None:
                fail("kmp_maven.resolver is declared twice")
            for host in tag.sha256:
                if host not in KMP_RESOLVER_ASSETS:
                    fail("kmp_maven.resolver: unsupported host %s in sha256 (supported: %s)" %
                         (host, ", ".join(sorted(KMP_RESOLVER_ASSETS.keys()))))
            resolver_tag = tag
    if resolver_tag == None:
        return struct(installs = installs, resolver = resolver_release())
    return struct(installs = installs, resolver = resolver_release(resolver_tag.version, resolver_tag.sha256))

def _fact_inputs(inputs):
    """The normalized inputs of an install as a fact records them, named after the attributes of kmp_maven.install."""
    return {
        "artifacts": inputs.coordinates,
        "ignore_published_checksums": inputs.ignored_published_checksums,
        "platforms": inputs.platforms,
        "repositories": inputs.repositories,
        "substitutions": inputs.substitutions,
    }

def _library_fact(hub, library_id):
    """The key of the fact of a library of an install. The name of an install, a repository name, has no space."""
    return "%s %s" % (hub, library_id)

def _digest(libraries):
    """A digest of resolved libraries: json.encode writes dicts in key order, so equal libraries have equal digests."""
    return hash(json.encode(libraries))

def _without_nulls(value):
    """A copy of a decoded JSON value without the None values of its dicts, at any depth."""
    result = [None]
    pending = [(result, 0, value)]

    # Starlark has no recursion: each container is copied when it is taken from the list.
    for _ in range(1 << 30):
        if not pending:
            break
        parent, key, node = pending.pop()
        if type(node) == "dict":
            copy = {name: None for name, item in node.items() if item != None}
            pending.extend([(copy, name, node[name]) for name in copy])
        elif type(node) == "list":
            copy = [None] * len(node)
            pending.extend([(copy, index, item) for index, item in enumerate(node)])
        else:
            copy = node
        parent[key] = copy
    return result[0]

def manifest_libraries(manifest):
    """The resolved libraries of a manifest of the resolver, as the extension keeps and reads them.

    Args:
      manifest: the decoded manifest, `{"libraries": {<library ID>: {"id", "variants"}}}`.

    Returns:
      A dict of library ID to its variants, without the None values Bazel drops from the facts it
      stores: a fact with one would differ from the stored one forever. The resolver rules_kotlin
      pins writes none.
    """
    return {
        library_id: _without_nulls(library.get("variants", []))
        for library_id, library in manifest.get("libraries", {}).items()
    }

def install_facts(hub, inputs, resolver, libraries):
    """The facts of an install, which MODULE.bazel.lock keeps: its resolved libraries, with what they are resolved from.

    Bazel limits the depth of a fact, which a whole resolution exceeds, so an install has a fact
    per library, its variants, next to the fact named after the install: the inputs, the resolver
    version, the IDs of the libraries and a digest of them. A lockfile then reads and merges as a
    list of libraries, and the digest tells a resolution from what a merge of two leaves behind.

    The facts hold strings, numbers, lists and dicts, and nothing of the host or of the user: no
    path, no credentials. So a lockfile written on one machine serves every checkout.

    Args:
      hub: the name of the install.
      inputs: the normalized inputs of the install (see normalized_inputs).
      resolver: the version of the resolver release that resolved them.
      libraries: the resolved libraries (see manifest_libraries).

    Returns:
      A dict of fact key to fact: `{<hub>: {"resolver", "inputs", "libraries", "digest"},
      "<hub> <library ID>": [<variant>, ...], ...}`.
    """
    facts = {
        hub: {
            "digest": _digest(libraries),
            "inputs": _fact_inputs(inputs),
            "libraries": sorted(libraries.keys()),
            "resolver": resolver,
        },
    }
    for library_id, variants in libraries.items():
        facts[_library_fact(hub, library_id)] = variants
    return facts

def reusable_libraries(fact_of, hub, inputs, resolver):
    """The libraries of the facts of an install when they are resolved from its inputs by its resolver release.

    Otherwise the install has to be resolved: its facts are missing, the inputs or the resolver
    release changed since, or the libraries are not the ones that were resolved, as after a merge
    of two lockfiles. A new release may resolve the same inputs differently, and rules_kotlin
    reads the manifests of the release it pins, so the version is part of what the facts are valid
    for.

    Args:
      fact_of: a function of a fact key that returns the fact of the lockfile, None without one:
        `module_ctx.facts.get`.
      hub: the name of the install.
      inputs: the normalized inputs of the install (see normalized_inputs).
      resolver: the version of the resolver release of the extension.

    Returns:
      The resolved libraries (see manifest_libraries), or None.
    """
    install = fact_of(hub)
    if type(install) != "dict" or install.get("resolver") != resolver or install.get("inputs") != _fact_inputs(inputs):
        return None
    if type(install.get("libraries")) != "list":
        return None
    libraries = {}
    for library_id in install["libraries"]:
        variants = fact_of(_library_fact(hub, library_id))
        if type(variants) != "list":
            return None
        libraries[library_id] = variants
    return libraries if _digest(libraries) == install.get("digest") else None

def _platform(variant):
    """The platform of a variant: its konan target, android or jvm; None for a platform rules_kotlin does not support."""
    kind = variant.get("type")
    platform = variant.get("platform") if kind in ("klib", "redirect") else kind
    return platform if platform in PLATFORM_ORDER else None

def resolved_libraries(libraries):
    """The resolved libraries of an install, by the name of their targets.

    The variants of a library are the ones of the platforms rules_kotlin supports: the `wasm_js`
    ones are left out. The versions of a group:artifact are one library, as each platform is
    resolved once, so a group:artifact has at most one variant per platform.

    Args:
      libraries: the resolved libraries, their variants by library ID (see manifest_libraries).

    Returns:
      struct(libraries, error): a dict of target name to struct(name, group_artifact, ids,
      variants), the variants a dict of platform to variant in platform order; and the message of
      two libraries naming the same targets or having a variant of the same platform, or None.
    """
    by_name = {}
    for library_id in sorted(libraries.keys()):
        variants = [variant for variant in libraries[library_id] if _platform(variant)]
        if not variants:
            continue
        group_artifact = library_id.rpartition(":")[0]
        name = library_target_name(group_artifact)
        library = by_name.get(name)
        if library == None:
            library = struct(name = name, group_artifact = group_artifact, ids = [], variants = {})
            by_name[name] = library
        elif library.group_artifact != group_artifact:
            return struct(libraries = {}, error = "libraries %s and %s both name the target %s" % (library.ids[0], library_id, name))
        library.ids.append(library_id)
        for variant in variants:
            platform = _platform(variant)
            if platform in library.variants:
                return struct(
                    libraries = {},
                    error = "libraries %s and %s both have a variant for %s" % (library.ids[0], library_id, platform),
                )
            library.variants[platform] = variant
    for library in by_name.values():
        ordered = {platform: library.variants[platform] for platform in PLATFORM_ORDER if platform in library.variants}
        library.variants.clear()
        library.variants.update(ordered)
    return struct(libraries = by_name, error = None)

def _file_name(artifact):
    """The name of the file of a Maven artifact, the last segment of its URLs."""
    return artifact["urls"][0].rpartition("/")[2]

def _variant_artifacts(variant, fetch_sources):
    """The Maven artifacts of a variant to download: its klibs, aar or jar, and its sources jar when fetched; none for a redirect."""
    kind = variant["type"]
    if kind == "klib":
        artifacts = [klib["artifact"] for klib in variant["klibs"]]
    elif kind == "android":
        artifacts = [variant["artifact"]]
    elif kind == "jvm":
        artifacts = [variant["jar"]]
    else:
        artifacts = []
    if fetch_sources and variant.get("sourceJar"):
        artifacts.append(variant["sourceJar"])
    return artifacts

def module_repositories(hub, libraries, fetch_sources):
    """The repositories of the Maven modules of the resolved libraries of an install, with the files each downloads.

    Args:
      hub: the name of the install.
      libraries: the resolved libraries (see manifest_libraries).
      fetch_sources: whether the sources jars are downloaded too.

    Returns:
      A dict of repository name to a dict of file name to struct(integrity, urls): per Maven module
      (variantId) of the variants of the supported platforms, the klibs of a klib variant, the
      artifact of an android one and the jar of a jvm one, with their sources jars when
      fetch_sources. The android and jvm variants of a module share its repository. A redirect
      variant has no file, so a module of redirects alone has no repository.
    """
    repositories = {}
    for library in resolved_libraries(libraries).libraries.values():
        for variant in library.variants.values():
            artifacts = _variant_artifacts(variant, fetch_sources)
            if not artifacts:
                continue
            files = repositories.setdefault(module_repository_name(hub, variant["variantId"]), {})
            for artifact in artifacts:
                files[_file_name(artifact)] = struct(integrity = artifact["integrity"], urls = artifact["urls"])
    return {name: repositories[name] for name in sorted(repositories.keys())}

def module_build_file(file_names):
    """The BUILD file of the repository of a Maven module, which exports its files.

    Args:
      file_names: the names of the files of the repository.

    Returns:
      The content of the BUILD file.
    """
    return "\n".join([
        "# The files of a Maven module of kmp_maven. Generated by rules_kotlin.",
        "exports_files(",
        "    %s," % repr(sorted(file_names)),
        "    visibility = [\"//visibility:public\"],",
        ")",
        "",
    ])

def _value(value):
    """A Starlark literal of a string or a list of strings, for an attribute of a BUILD file."""
    if type(value) != "list":
        return repr(value)
    if len(value) == 1:
        return "[%s]" % repr(value[0])
    return "[\n" + "".join(["        %s,\n" % repr(item) for item in value]) + "    ]"

def _target(kind, name, attrs):
    """A target of a BUILD file, `kind(name = name, ...)`, with the attributes that have a value."""
    lines = ["%s(" % kind, "    name = %s," % repr(name)]
    for key, value in attrs:
        if value:
            lines.append("    %s = %s," % (key, _value(value)))
    lines.append(")")
    return "\n".join(lines)

def _select_alias(name, branches, no_match_error):
    """An alias of a select() of the branches, (condition, target) pairs."""
    lines = [
        "alias(",
        "    name = %s," % repr(name),
        "    actual = select(",
        "        {",
    ]
    lines.extend(["            %s: %s," % (repr(condition), repr(actual)) for condition, actual in branches])
    lines.append("        },")
    if no_match_error:
        lines.append("        no_match_error = %s," % repr(no_match_error))
    lines.extend(["    ),", ")"])
    return "\n".join(lines)

def _repository_file(hub, variant, artifact):
    return "@%s//:%s" % (module_repository_name(hub, variant["variantId"]), _file_name(artifact))

def _library_targets(hub, library, variant_of, fetch_sources, extra_dependencies = []):
    """The targets of a library, as (name, BUILD text) pairs: its imports, per variant, and its aliases.

    The extra dependencies, group:artifact each, are deps of every variant of the library, for its
    platform, as the dependencies of the metadata of the variant are: the dependencies its metadata
    omits, which the consumer declares (see hub_contents).
    """
    targets = []

    def dependencies_of(group_artifacts, platform):
        names = [library_target_name(group_artifact) for group_artifact in group_artifacts]
        return sorted([":" + variant_target_name(name, platform) for name in _unique(names) if variant_of(name, platform)])

    def aar_exports_of(group_artifacts):
        # The exports of an aar_import can only be imports: an android redirect is replaced by the
        # targets it forwards to (all its dependencies, as its android_library exports them),
        # following the redirects among them.
        names = {}
        pending = [library_target_name(group_artifact) for group_artifact in group_artifacts]
        seen = {}
        for _ in range(len(pending) + 10000):
            if not pending:
                break
            name = pending.pop()
            if name in seen:
                continue
            seen[name] = True
            variant = variant_of(name, "android")
            if not variant:
                continue
            if variant["type"] == "redirect":
                pending.extend([
                    library_target_name(group_artifact)
                    for group_artifact in variant.get("dependencies", []) + variant.get("exportedDependencies", [])
                ])
            else:
                names[name] = True
        return sorted([":" + variant_target_name(name, "android") for name in names])

    for platform, variant in library.variants.items():
        name = variant_target_name(library.name, platform)
        dependencies = variant.get("dependencies", []) + extra_dependencies
        exported = variant.get("exportedDependencies", [])
        if variant["type"] == "redirect":
            # android_library has no runtime_deps, so it exports every dependency; kt_jvm_library,
            # which unlike java_library forwards KtJvmInfo too, keeps the runtime-only ones in
            # runtime_deps. An aar_import exports the imports a redirect stands for (aar_exports_of).
            if platform == "android":
                targets.append((name, _target("android_library", name, [
                    ("exports", dependencies_of(dependencies + exported, platform)),
                ])))
            else:
                targets.append((name, _target("kt_jvm_library", name, [
                    ("exports", dependencies_of(exported, platform)),
                    ("runtime_deps", dependencies_of(dependencies, platform)),
                ])))
        elif variant["type"] == "klib":
            # The main klib is first; the cinterop klibs are imports of their own, deps of the main one.
            cinterops = []
            for position, klib in enumerate(variant["klibs"][1:]):
                cinterop = "%s.cinterop_%d" % (name, position)
                cinterops.append(":" + cinterop)
                targets.append((cinterop, _target("kt_klib_import", cinterop, [
                    ("klib", _repository_file(hub, variant, klib["artifact"])),
                    ("konan_target", platform),
                ])))
            targets.append((name, _target("kt_klib_import", name, [
                ("klib", _repository_file(hub, variant, variant["klibs"][0]["artifact"])),
                ("konan_target", platform),
                ("exports", dependencies_of(exported, platform)),
                ("deps", cinterops + dependencies_of(dependencies, platform)),
            ])))
        else:
            is_aar = variant["type"] == "android" and variant.get("packaging") == "aar"
            if is_aar:
                kind, files = "aar_import", ("aar", _repository_file(hub, variant, variant["artifact"]))
            else:
                artifact = variant["artifact"] if variant["type"] == "android" else variant["jar"]
                kind, files = "kt_jvm_import", ("jars", [_repository_file(hub, variant, artifact)])
            source_jar = variant.get("sourceJar") if fetch_sources else None
            targets.append((name, _target(kind, name, [
                files,
                ("srcjar", _repository_file(hub, variant, source_jar) if source_jar else None),
                ("exports", aar_exports_of(exported) if is_aar else dependencies_of(exported, platform)),
                ("deps", dependencies_of(dependencies + exported, platform)),
            ])))

    platforms = list(library.variants.keys())
    if platforms == ["jvm"]:
        targets.append((library.name, _target("alias", library.name, [("actual", ":" + variant_target_name(library.name, "jvm"))])))
        return targets

    resolved = "kmp_maven.install(name = \"%s\") resolved it for %s" % (hub, ", ".join(platforms))
    konan_targets = [platform for platform in platforms if platform in KONAN_TARGETS]
    branches = []
    if konan_targets:
        native = variant_target_name(library.name, "native")
        branches.append((_NATIVE, ":" + native))
        targets.append((native, _select_alias(
            native,
            [(_native_setting(target), ":" + variant_target_name(library.name, target)) for target in konan_targets],
            ("%s has no klib for the konan target of this Kotlin/Native target: %s. Add the target to the platforms " +
             "of the install, if the library publishes it.") % (library.group_artifact, resolved),
        )))
    if "android" in library.variants:
        branches.append((_ANDROID, ":" + variant_target_name(library.name, "android")))
    if "jvm" in library.variants:
        branches.append((_DEFAULT, ":" + variant_target_name(library.name, "jvm")))
    targets.append((library.name, _select_alias(
        library.name,
        branches,
        None if "jvm" in library.variants else (
            "%s has no variant for this target: %s. A Kotlin/Native target takes its klib, an Android target its " +
            "android variant, any other target its jvm variant."
        ) % (library.group_artifact, resolved),
    )))
    return targets

def hub_contents(hub, libraries, fetch_sources, extra_dependencies = {}, excluded_artifacts = []):
    """The BUILD file of the hub repository of an install, from its resolved libraries, or why there is none.

    Per library `<lib>`, from its variants (the targets of the variants are `<lib>.<platform>`, see
    variant_target_name):
    - a kt_klib_import `<lib>.<t>` of the main klib of konan target `<t>`, and a kt_klib_import
      `<lib>.<t>.cinterop_<n>` per cinterop klib, in the deps of the main one;
    - an aar_import, or a kt_jvm_import for a jar, `<lib>.android`, and a kt_jvm_import `<lib>.jvm`;
    - for a redirect variant, a variant without artifact standing for its dependencies (the Android
      variants of the JetBrains Compose libraries redirect to the AndroidX ones, a POM-only library
      aggregates others), an android_library `<lib>.android` exporting its dependencies, or a
      kt_jvm_library `<lib>.jvm` without sources exporting the exported ones and keeping the others
      at runtime;
    - with klib variants, the alias `<lib>.native`, which selects `<lib>.<t>` on
      @rules_kotlin//kotlin/native/platforms:native_<t>;
    - the alias `<lib>`, which selects `<lib>.native` for the Kotlin/Native rules
      (@rules_kotlin//kotlin/native/platforms:native), `<lib>.android` on an Android platform and
      below an Android local test (@rules_kotlin//kotlin/settings:android) and `<lib>.jvm` by
      default; of `<lib>.jvm` alone for a JVM library.

    A dependency of a variant is the target of the same platform of its library: the exported ones
    are the exports of the import, and also its deps for the JVM and Android imports. The extra
    dependencies of a library, the ones its metadata omits, are deps of each of its variants as the
    dependencies of the metadata are; they must be resolved libraries.

    An excluded library has no targets, and the variants of the other libraries have no dep on it
    (the `exclude` of a Gradle configuration): e.g. the `jna-jpms` the natives of vlcj depend on,
    which carries the packages of the `jna` another library depends on. Its own dependencies go
    with it, unless another library depends on them; it must be a resolved library.

    Args:
      hub: the name of the install.
      libraries: the resolved libraries of the install (see manifest_libraries).
      fetch_sources: whether the sources jars are the srcjar of the JVM and Android imports.
      extra_dependencies: the extra dependencies of the install, `{"group:artifact": ["group:artifact", ...]}`.
      excluded_artifacts: the libraries the hub leaves out, `group:artifact` each.

    Returns:
      struct(build_file, error): the content of the BUILD file, or the message of two libraries
      naming the same target, or of an extra dependency or an exclusion naming a library that is
      not resolved.
    """
    prefix = "kmp_maven.install(name = \"%s\"): its resolution has " % hub
    collected = resolved_libraries(libraries)
    if collected.error:
        return struct(build_file = None, error = prefix + collected.error)
    libraries = dict(collected.libraries)
    for group_artifact in excluded_artifacts:
        name = library_target_name(group_artifact)
        if name not in libraries:
            return struct(
                build_file = None,
                error = prefix + "no library %s, which excluded_artifacts names; only a resolved library, an artifact of the install or a dependency of one, can be excluded" % group_artifact,
            )
        libraries.pop(name)

    def variant_of(name, platform):
        return libraries[name].variants.get(platform) if name in libraries else None

    extra_of = {}
    for group_artifact, dependencies in extra_dependencies.items():
        for coordinate in [group_artifact] + dependencies:
            if library_target_name(coordinate) not in libraries:
                return struct(
                    build_file = None,
                    error = prefix + "no library %s, which extra_dependencies names; add it to the artifacts of the install" % coordinate,
                )
        extra_of[library_target_name(group_artifact)] = dependencies

    owners = {}
    sections = []
    kinds = {}
    for name in sorted(libraries.keys()):
        library = libraries[name]
        texts = ["# " + ", ".join(library.ids)]
        for target, text in _library_targets(hub, library, variant_of, fetch_sources, extra_of.get(name, [])):
            if target in owners:
                return struct(
                    build_file = None,
                    error = prefix + "libraries %s and %s that both name the target %s" % (owners[target], library.group_artifact, target),
                )
            owners[target] = library.group_artifact
            kinds[text.partition("(")[0]] = True
            texts.append(text)
        sections.append("\n".join(texts[:2]) + "".join(["\n\n" + text for text in texts[2:]]))

    lines = [
        "# The libraries of kmp_maven.install(name = \"%s\"), as MODULE.bazel.lock keeps them. Generated by rules_kotlin." % hub,
    ]
    for bzl, bzl_kinds in _LOADS:
        loaded = [kind for kind in bzl_kinds if kind in kinds]
        if loaded:
            lines.append("load(%s, %s)" % (repr(bzl), ", ".join([repr(kind) for kind in loaded])))
    lines.extend(["", "package(default_visibility = [\"//visibility:public\"])"])
    return struct(
        build_file = "\n".join(lines) + "".join(["\n\n" + section for section in sections]) + "\n",
        error = None,
    )

def hub_build_file(hub, libraries, fetch_sources, extra_dependencies = {}, excluded_artifacts = []):
    """The BUILD file of the hub repository of an install, from its resolved libraries (see hub_contents).

    Args:
      hub: the name of the install.
      libraries: the resolved libraries of the install (see manifest_libraries).
      fetch_sources: whether the sources jars are the srcjar of the JVM and Android imports.
      extra_dependencies: the extra dependencies of the install (see hub_contents).
      excluded_artifacts: the libraries the hub leaves out (see hub_contents).

    Returns:
      The content of the BUILD file. Fails when two libraries name the same target, or when an extra
      dependency or an exclusion names a library that is not resolved.
    """
    contents = hub_contents(hub, libraries, fetch_sources, extra_dependencies, excluded_artifacts)
    if contents.error:
        fail(contents.error)
    return contents.build_file

def resolver_arguments(inputs, cache_dir, output, credentials_file = None, credential_helper = None):
    """The arguments of `bazel-kmp-resolver` resolving the inputs of an install into a manifest.

    Args:
      inputs: the normalized inputs of the install (see normalized_inputs).
      cache_dir: the directory of the cache of Maven metadata and artifacts of the resolver.
      output: the path of the manifest to write.
      credentials_file: the path of the JSON file of repository_credentials, or None without credentials.
      credential_helper: a Bazel credential helper, `[scope=]path`, or None.

    Returns:
      The arguments: the command, one option per input, then the options that only change how the
      resolution runs.
    """
    return (
        ["generate-bazel-manifest"] +
        ["--coordinate=" + coordinate for coordinate in inputs.coordinates] +
        ["--repository=" + repository for repository in inputs.repositories] +
        ["--platform=" + platform for platform in inputs.platforms] +
        ["--substitution=" + substitution for substitution in inputs.substitutions] +
        ["--ignore-published-checksums=" + library for library in inputs.ignored_published_checksums] +
        ["--cache-dir=" + cache_dir, "--output-manifest-file=" + output] +
        (["--repository-credentials-file=" + credentials_file] if credentials_file else []) +
        (["--credential-helper=" + credential_helper] if credential_helper else [])
    )

def resolver_cache_dir(os_name, environment):
    """The directory of the cache of the resolver, which outlives the extension: resolving downloads the artifacts.

    Args:
      os_name: the OS of the host, as module_ctx.os.name.
      environment: the values of XDG_CACHE_HOME, HOME and LOCALAPPDATA, None or absent when unset.

    Returns:
      `rules_kotlin/bazel-kmp-resolver` below LOCALAPPDATA on Windows, and below XDG_CACHE_HOME or
      `~/.cache` elsewhere; None when the environment names none of them.
    """
    if os_name.lower().startswith("windows"):
        home = environment.get("LOCALAPPDATA")
    elif environment.get("XDG_CACHE_HOME"):
        home = environment["XDG_CACHE_HOME"]
    elif environment.get("HOME"):
        home = environment["HOME"] + "/.cache"
    else:
        home = None
    return home + "/" + _RESOLVER_CACHE if home else None

def repository_credentials(auth):
    """The credentials of the Maven repositories of an install, as the `--repository-credentials-file` of the resolver lists them.

    Args:
      auth: the auth dict of the repositories from the netrc file of the user, as `use_netrc` of
        @bazel_tools returns it and the downloads of Bazel take it.

    Returns:
      A `{"repositoryUrl", "username", "password"}` per repository with a login and a password,
      which the resolver sends as basic authentication. The file has no other form of credentials:
      a repository with a token alone takes a credential helper.
    """
    return [
        {"password": entry["password"], "repositoryUrl": url, "username": entry["login"]}
        for url, entry in auth.items()
        if entry.get("type") == "basic"
    ]

def resolver_failure(hub, inputs, release, return_code, stderr):
    """The message of a resolution that failed.

    Args:
      hub: the name of the install.
      inputs: the normalized inputs of the install (see normalized_inputs).
      release: the release of the resolver (see resolver_release).
      return_code: the exit code of the resolver.
      stderr: what the resolver wrote on its standard error.

    Returns:
      The message: the install, what it resolves and the error of the resolver. It has no argument
      of the resolver, which name the credentials.
    """
    return "kmp_maven.install(name = \"%s\"): bazel-kmp-resolver %s failed to resolve %d artifacts for %s (exit code %d):\n%s" % (
        hub,
        release.version,
        len(inputs.coordinates),
        ", ".join(inputs.platforms),
        return_code,
        stderr.strip() or "it wrote no error",
    )

def resolver_asset(os_name, arch, version):
    """The release asset of bazel-kmp-resolver of a host.

    Args:
      os_name: the OS of the host, as module_ctx.os.name, e.g. "mac os x", "linux" or
        "windows 11".
      arch: the CPU of the host, as module_ctx.os.arch, e.g. "aarch64", "amd64" or "x86_64".
      version: the release.

    Returns:
      struct(host, file_name, url, executable), the host being a key of KMP_RESOLVER_ASSETS and the
      executable the name to give the binary on the host; None for a host without asset.
    """
    os_name = os_name.lower()
    if os_name.startswith("mac os"):
        os = "macos"
    elif os_name.startswith("linux"):
        os = "linux"
    elif os_name.startswith("windows"):
        os = "windows"
    else:
        return None
    cpu = {"aarch64": "arm64", "amd64": "x64", "arm64": "arm64", "x86_64": "x64"}.get(arch.lower())
    host = "%s-%s" % (os, cpu)
    if host not in KMP_RESOLVER_ASSETS:
        return None
    asset = KMP_RESOLVER_ASSETS[host]
    return struct(
        host = host,
        file_name = asset,
        url = KMP_RESOLVER_URL.format(version = version, asset = asset),
        executable = "bazel-kmp-resolver.exe" if os == "windows" else "bazel-kmp-resolver",
    )

def resolver_download(os_name, arch, release):
    """The download of the resolver binary of a host: the asset of the release, checked against its sha256.

    Args:
      os_name: the OS of the host, as module_ctx.os.name.
      arch: the CPU of the host, as module_ctx.os.arch.
      release: the release of the resolver (see resolver_release).

    Returns:
      struct(url, sha256, executable, error): what to download and the name of the binary, or the
      message of why there is nothing to download.
    """
    asset = resolver_asset(os_name, arch, release.version)
    if asset == None:
        return struct(url = None, sha256 = None, executable = None, error = "bazel-kmp-resolver publishes no binary for %s on %s: its releases have one for %s" % (
            os_name,
            arch,
            ", ".join(sorted(KMP_RESOLVER_ASSETS.keys())),
        ))
    sha256 = release.sha256.get(asset.host)
    if not sha256:
        return struct(url = None, sha256 = None, executable = None, error = "bazel-kmp-resolver %s has no pinned checksum for %s: add the sha256 of its asset %s to kmp_maven.resolver(version, sha256)" % (
            release.version,
            asset.host,
            asset.file_name,
        ))
    return struct(url = asset.url, sha256 = sha256, executable = asset.executable, error = None)
