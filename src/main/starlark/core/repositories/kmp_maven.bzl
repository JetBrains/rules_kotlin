"""Module extension kmp_maven: the Maven dependencies of Kotlin Multiplatform code, resolved once into MODULE.bazel.lock.

kmp_maven.install declares Maven coordinates as the commonMain source set of a Kotlin Gradle build
does, e.g. `org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2`, and the platforms to resolve
them for. The extension resolves them with bazel-kmp-resolver and returns the resolved libraries as
facts, which Bazel keeps in MODULE.bazel.lock; from those facts, it creates:
- `<name>`, the hub: per library, a kt_klib_import per klib and konan target, a kt_jvm_import or
  aar_import per Android and JVM variant, and the alias `@<name>//:<group>_<artifact>` (letters
  and digits, the rest replaced by `_`), which selects the klib for the Kotlin/Native rules, the
  Android variant on Android and the JVM variant otherwise;
- a repository per Maven module, which downloads its files by URL and integrity when a build
  needs them, so a build only downloads the artifacts of the platforms it builds for.

The resolver runs only when the lockfile has no facts for the inputs of an install: on the machine
of whoever changes them, who commits the lockfile. A checkout with that lockfile resolves nothing
and downloads no resolver. With `--lockfile_mode=error`, Bazel fails on a stale lockfile and names
the command updating it, `bazel mod deps --lockfile_mode=update`. See docs/kmp_dependencies.md.
"""

load("@bazel_tools//tools/build_defs/repo:utils.bzl", "get_auth", "read_netrc", "read_user_netrc", "use_netrc")
load(
    ":kmp_maven_impl.bzl",
    "KMP_DEFAULT_REPOSITORIES",
    "KMP_PLATFORMS",
    "collect_kmp_maven_config",
    "hub_build_file",
    "install_facts",
    "manifest_libraries",
    "module_build_file",
    "module_repositories",
    "repository_credentials",
    "resolver_arguments",
    "resolver_cache_dir",
    "resolver_download",
    "resolver_failure",
    "reusable_libraries",
)

# A resolution downloads the artifacts it resolves into the cache of the resolver, gigabytes for
# an app on a cold cache, so it gets an hour instead of the ten minutes of module_ctx.execute.
_RESOLVE_TIMEOUT_SECONDS = 3600

def _reproducible(repository_ctx):
    # Bazel <8.3.0 lacks repository_ctx.repo_metadata
    if not hasattr(repository_ctx, "repo_metadata"):
        return None
    return repository_ctx.repo_metadata(reproducible = True)

def _kmp_maven_module_repository_impl(repository_ctx):
    files = repository_ctx.attr.files
    for file_name, download in files.items():
        urls = download[1:]
        repository_ctx.download(
            urls,
            output = file_name,
            integrity = download[0],
            auth = get_auth(repository_ctx, urls),
        )
    repository_ctx.file("BUILD.bazel", module_build_file(files.keys()), executable = False)
    return _reproducible(repository_ctx)

kmp_maven_module_repository = repository_rule(
    doc = "The files of a Maven module of a kmp_maven.install, downloaded by URL and integrity.",
    implementation = _kmp_maven_module_repository_impl,
    attrs = {
        "files": attr.string_list_dict(
            doc = "the files to download, as file name -> [integrity, url, ...]",
            mandatory = True,
        ),
    },
)

def _kmp_maven_hub_repository_impl(repository_ctx):
    repository_ctx.file("BUILD.bazel", repository_ctx.attr.build_file, executable = False)
    return _reproducible(repository_ctx)

kmp_maven_hub_repository = repository_rule(
    doc = "The hub of a kmp_maven.install: the imports and aliases of its libraries.",
    implementation = _kmp_maven_hub_repository_impl,
    attrs = {
        "build_file": attr.string(doc = "the content of the BUILD file of the root package", mandatory = True),
    },
)

def _netrc(module_ctx):
    """The netrc file of the user, parsed: the one the downloads of Bazel authenticate with (see get_auth of @bazel_tools)."""
    if "NETRC" in module_ctx.os.environ:
        return read_netrc(module_ctx, module_ctx.os.environ["NETRC"])
    return read_user_netrc(module_ctx)

def _resolver(module_ctx, release, netrc):
    """Downloads the resolver binary of the host, checked against its sha256, and returns its path."""
    download = resolver_download(module_ctx.os.name, module_ctx.os.arch, release)
    if download.error:
        fail("kmp_maven: " + download.error)
    module_ctx.report_progress("Downloading bazel-kmp-resolver %s" % release.version)
    binary = module_ctx.path("resolver/" + download.executable)
    module_ctx.download(
        download.url,
        output = binary,
        sha256 = download.sha256,
        executable = True,
        auth = use_netrc(netrc, [download.url], {}),
    )
    return binary

def _resolve(module_ctx, install, release, resolver, netrc):
    """Runs the resolver for the inputs of an install and returns the libraries of its manifest.

    The credentials reach the resolver the way they reach the downloads of Bazel: the netrc entries
    of the repositories, through a file that is emptied after the run, and the credential helper of
    KMP_MAVEN_CREDENTIAL_HELPER. Neither is part of the facts or of a message.
    """
    inputs = install.inputs
    module_ctx.report_progress("Resolving %d artifacts of kmp_maven.install(name = \"%s\") for %s" % (
        len(inputs.coordinates),
        install.name,
        ", ".join(inputs.platforms),
    ))
    directory = "installs/" + install.name
    manifest = module_ctx.path(directory + "/manifest.json")
    cache_dir = resolver_cache_dir(
        module_ctx.os.name,
        {name: module_ctx.getenv(name) for name in ["HOME", "LOCALAPPDATA", "XDG_CACHE_HOME"]},
    ) or str(module_ctx.path("cache"))

    credentials = repository_credentials(use_netrc(netrc, inputs.repositories, {}))
    credentials_file = module_ctx.path(directory + "/credentials.json") if credentials else None
    if credentials_file:
        module_ctx.file(credentials_file, json.encode(credentials), executable = False)
    result = module_ctx.execute(
        [resolver] + resolver_arguments(
            inputs,
            cache_dir,
            str(manifest),
            credentials_file = str(credentials_file) if credentials_file else None,
            credential_helper = module_ctx.getenv("KMP_MAVEN_CREDENTIAL_HELPER"),
        ),
        timeout = _RESOLVE_TIMEOUT_SECONDS,
    )
    if credentials_file:
        module_ctx.file(credentials_file, "", executable = False)
    if result.return_code != 0:
        fail(resolver_failure(install.name, inputs, release, result.return_code, result.stderr))
    return manifest_libraries(json.decode(module_ctx.read(manifest, watch = "no")))

def _kmp_maven_impl(module_ctx):
    config = collect_kmp_maven_config(module_ctx.modules)
    if not config.installs:
        return module_ctx.extension_metadata(reproducible = True)
    if not hasattr(module_ctx, "facts"):
        fail("kmp_maven keeps the resolved libraries of an install as facts in MODULE.bazel.lock, which needs " +
             "Bazel 8.5 or newer: upgrade Bazel, e.g. in .bazelversion")
    facts = {}
    resolver = None
    netrc = None
    for install in config.installs:
        libraries = reusable_libraries(module_ctx.facts.get, install.name, install.inputs, config.resolver.version)
        if libraries == None:
            if resolver == None:
                netrc = _netrc(module_ctx)
                resolver = _resolver(module_ctx, config.resolver, netrc)
            libraries = _resolve(module_ctx, install, config.resolver, resolver, netrc)
        facts.update(install_facts(install.name, install.inputs, config.resolver.version, libraries))
        for name, files in module_repositories(install.name, libraries, install.fetch_sources).items():
            kmp_maven_module_repository(
                name = name,
                files = {file_name: [download.integrity] + download.urls for file_name, download in files.items()},
            )
        kmp_maven_hub_repository(
            name = install.name,
            build_file = hub_build_file(install.name, libraries, install.fetch_sources, install.extra_dependencies, install.excluded_artifacts),
        )
    return module_ctx.extension_metadata(reproducible = True, facts = facts)

_install_tag = tag_class(
    doc = """Maven libraries of Kotlin Multiplatform code, resolved for platforms once, into `MODULE.bazel.lock`.

    Only the root module may declare installs, each with its own name: the hub repository to
    `use_repo`. After adding the tag or changing its artifacts, repositories, platforms,
    substitutions or ignored published checksums, run `bazel mod deps --lockfile_mode=update`,
    which resolves the install with bazel-kmp-resolver, and commit `MODULE.bazel.lock`. A build
    with that lockfile resolves nothing. Needs Bazel 8.5 or newer.""",
    attrs = {
        "artifacts": attr.string_list(
            doc = "The Maven coordinates, `group:artifact:version`, e.g. `org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2`.",
            mandatory = True,
        ),
        "excluded_artifacts": attr.string_list(
            doc = "Resolved libraries the hub leaves out, `group:artifact` each, as the `exclude` of a Gradle " +
                  "configuration: the library has no targets and the variants of the other libraries have no dep on it, " +
                  "e.g. `net.java.dev.jna:jna-jpms`, which the natives of vlcj depend on and which carries the packages of " +
                  "the `jna` other libraries depend on. No input of the resolver: changing it resolves nothing.",
        ),
        "extra_dependencies": attr.string_list_dict(
            doc = "Dependencies the published metadata of a library omits, `{\"group:artifact\": [\"group:artifact\", ...]}`, " +
                  "e.g. the Compose libraries a library compiled against without declaring them. Each is a dep of every " +
                  "variant of the library, for its platform, as the dependencies of the metadata are, and must be a " +
                  "resolved library: an artifact of the install or a dependency of one. The dexing of an " +
                  "android_binary desugars each library against its own dependencies, and fails on a type they lack.",
        ),
        "fetch_sources": attr.bool(
            doc = "Whether to download the sources jars, as the srcjar of the JVM and Android imports.",
        ),
        "ignore_published_checksums": attr.string_list(
            doc = "Libraries whose artifacts do not match the checksums their repository publishes, `group:artifact:version` " +
                  "of the exact library (the platform-specific variant of a KMP library, e.g. " +
                  "`me.tatarka.inject:kotlin-inject-runtime-iosarm64:0.9.0`, not its umbrella). The resolver ignores the mismatch " +
                  "of these libraries only, and records the sha256 of the content it downloads as the integrity of their " +
                  "artifacts, which Bazel verifies every download against. Every other library keeps failing on a mismatch.",
        ),
        "name": attr.string(
            doc = "The name of the hub repository, e.g. `kmp_maven`.",
            mandatory = True,
        ),
        "platforms": attr.string_list(
            doc = "The platforms to resolve the artifacts for: `jvm`, `android` and the konan targets of " +
                  "`@rules_kotlin//kotlin/native/platforms`; all of them by default.",
            default = KMP_PLATFORMS,
        ),
        "repositories": attr.string_list(
            doc = "The Maven repositories, in the order the artifacts are looked up in.",
            default = KMP_DEFAULT_REPOSITORIES,
        ),
        "substitutions": attr.string_list(
            doc = "Libraries resolved in place of other libraries, `group:artifact=group:artifact:version`: the " +
                  "second library, with its own dependencies, replaces the first wherever the graph asks for " +
                  "it. It forces no version: the resolver rejects a substitution of a library by a version of " +
                  "itself. The install resolves a library to the highest version the graph asks for, so a " +
                  "version is raised by listing the higher one among the `artifacts`, e.g. the " +
                  "`org.jetbrains.kotlin:kotlin-stdlib` of the Kotlin toolchain.",
        ),
    },
)

_resolver_tag = tag_class(
    doc = """The release of bazel-kmp-resolver that resolves the installs, instead of the one rules_kotlin pins.

    Only the root module may declare it. Its checksums override those rules_kotlin pins for the same
    version; on a host without checksum, resolving fails with the asset to add. The lockfile records
    the version that resolved an install, so another version resolves it again.""",
    attrs = {
        "sha256": attr.string_dict(
            doc = "The sha256 of the release asset per host: linux-arm64, linux-x64, macos-arm64, macos-x64, windows-x64.",
        ),
        "version": attr.string(
            doc = "The release, e.g. 0.5.0.",
            mandatory = True,
        ),
    },
)

kmp_maven = module_extension(
    doc = "The Maven dependencies of Kotlin Multiplatform code: see kmp_maven.install.",
    implementation = _kmp_maven_impl,
    tag_classes = {
        "install": _install_tag,
        "resolver": _resolver_tag,
    },
)
