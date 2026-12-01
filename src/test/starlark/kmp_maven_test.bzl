"""Unit tests for the pure helpers of the kmp_maven extension (kmp_maven_impl.bzl), against a manifest of bazel-kmp-resolver."""

load(
    "@bazel_skylib//lib:unittest.bzl",
    "asserts",
    "unittest",
)

# buildifier: disable=bzl-visibility
load("//kotlin/internal/native:targets.bzl", "KONAN_TARGETS")
load(
    "//src/main/starlark/core/repositories:kmp_maven_impl.bzl",
    "KMP_DEFAULT_REPOSITORIES",
    "KMP_PLATFORMS",
    "KMP_RESOLVER_ASSETS",
    "KMP_RESOLVER_SHA256",
    "KMP_RESOLVER_VERSION",
    "PLATFORM_ORDER",
    "collect_kmp_maven_config",
    "hub_contents",
    "install_error",
    "install_facts",
    "library_target_name",
    "manifest_libraries",
    "module_build_file",
    "module_repositories",
    "module_repository_name",
    "normalized_inputs",
    "repository_credentials",
    "resolved_libraries",
    "resolver_arguments",
    "resolver_asset",
    "resolver_cache_dir",
    "resolver_download",
    "resolver_failure",
    "resolver_release",
    "reusable_libraries",
    "variant_target_name",
)
load(":kmp_maven_manifest.bzl", "COROUTINES_MANIFEST")

_HUB = "kmp_maven"
_COROUTINES = "org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2"

# The targets of the libraries of the manifest, and the repositories of their Maven modules.
_COROUTINES_LIB = "org_jetbrains_kotlinx_kotlinx_coroutines_core"
_ATOMICFU_LIB = "org_jetbrains_kotlinx_atomicfu"
_ATOMICFU_LINUX_REPO = "kmp_maven__org_jetbrains_kotlinx_atomicfu_linuxx64_0_26_1"
_COROUTINES_JVM_REPO = "kmp_maven__org_jetbrains_kotlinx_kotlinx_coroutines_core_jvm_1_10_2"
_COROUTINES_LINUX_REPO = "kmp_maven__org_jetbrains_kotlinx_kotlinx_coroutines_core_linuxx64_1_10_2"

# The labels of the generated BUILD files, as canonical as the helpers write them.
_JVM_BZL = str(Label("//kotlin:jvm.bzl"))
_NATIVE_BZL = str(Label("//kotlin:native.bzl"))
_ANDROID_BZL = str(Label("@rules_android//rules:rules.bzl"))
_NATIVE = str(Label("//kotlin/native/platforms:native"))
_ANDROID = str(Label("//kotlin/settings:android"))

def _native_setting(konan_target):
    return str(Label("//kotlin/native/platforms:native_" + konan_target))

def _libraries():
    """The libraries of the manifest, their variants by library ID, as the facts of an install keep them."""
    return manifest_libraries(json.decode(COROUTINES_MANIFEST))

def _inputs(
        artifacts = [_COROUTINES],
        repositories = KMP_DEFAULT_REPOSITORIES,
        platforms = ["jvm", "android", "linux_x64", "ios_arm64"],
        substitutions = [],
        ignore_published_checksums = []):
    """The normalized inputs of an install; by default the ones the manifest is resolved from."""
    return normalized_inputs(artifacts, repositories, platforms, substitutions, ignore_published_checksums)

def _artifact(file_name):
    return {
        "integrity": "sha256-" + file_name,
        "urls": ["https://repo.example/maven/" + file_name],
    }

def _variant(kind, library_id, variant_id, dependencies = [], exported = [], **fields):
    """A variant of synthetic libraries, given as a dict of library ID to variants: its fields of every type, and the ones of its type."""
    return dict(
        type = kind,
        id = library_id,
        variantId = variant_id,
        dependencies = dependencies,
        exportedDependencies = exported,
        **fields
    )

def _jvm_variant(library_id, variant_id, file_name, **kwargs):
    return _variant("jvm", library_id, variant_id, jar = _artifact(file_name), **kwargs)

def _android_variant(library_id, variant_id, file_name, **kwargs):
    packaging = "aar" if file_name.endswith(".aar") else "jar"
    return _variant("android", library_id, variant_id, artifact = _artifact(file_name), packaging = packaging, **kwargs)

def _redirect_variant(platform, library_id, dependencies = [], exported = []):
    """A variant without artifact, standing for its dependencies."""
    return _variant("redirect", library_id, library_id, dependencies, exported, platform = platform)

def _install(
        name = _HUB,
        artifacts = [_COROUTINES],
        repositories = KMP_DEFAULT_REPOSITORIES,
        platforms = KMP_PLATFORMS,
        substitutions = [],
        fetch_sources = False,
        extra_dependencies = {},
        ignore_published_checksums = [],
        excluded_artifacts = []):
    return struct(
        name = name,
        artifacts = artifacts,
        repositories = repositories,
        platforms = platforms,
        substitutions = substitutions,
        fetch_sources = fetch_sources,
        extra_dependencies = extra_dependencies,
        ignore_published_checksums = ignore_published_checksums,
        excluded_artifacts = excluded_artifacts,
    )

def _module(name, is_root, install = [], resolver = []):
    return struct(name = name, is_root = is_root, tags = struct(install = install, resolver = resolver))

def _platforms_follow_the_manifest_order_test(ctx):
    """The platforms are those of the resolver but wasmjs, the konan targets named as in KONAN_TARGETS."""
    env = unittest.begin(ctx)

    konan_targets = ["ios_arm64", "ios_simulator_arm64", "linux_arm64", "linux_x64", "macos_arm64"]
    asserts.equals(env, konan_targets, sorted(KONAN_TARGETS.keys()))
    asserts.equals(env, konan_targets + ["android", "jvm"], PLATFORM_ORDER)
    asserts.equals(env, ["jvm", "android"] + konan_targets, KMP_PLATFORMS)
    asserts.equals(env, ["https://repo1.maven.org/maven2"], KMP_DEFAULT_REPOSITORIES)

    return unittest.end(env)

def _inputs_are_normalized_test(ctx):
    """Platforms in platform order, coordinates sorted, repositories in order, without duplicates; substitutions and ignored checksums sorted, the last substitution wins."""
    env = unittest.begin(ctx)

    inputs = normalized_inputs(
        ["org.example:b:1", "org.example:a:1", "org.example:b:1"],
        ["https://r2.example", "https://r1.example", "https://r2.example"],
        ["jvm", "linux_x64", "android", "ios_arm64", "jvm"],
        ["org.example:y=org.example:y:2", "org.example:a=org.example:a:3", "org.example:y=org.example:y:4"],
        ["org.example:z:1", "org.example:b:1", "org.example:z:1"],
    )
    asserts.equals(env, ["ios_arm64", "linux_x64", "android", "jvm"], inputs.platforms)
    asserts.equals(env, ["org.example:a:1", "org.example:b:1"], inputs.coordinates)
    asserts.equals(env, ["https://r2.example", "https://r1.example"], inputs.repositories)
    asserts.equals(env, ["org.example:a=org.example:a:3", "org.example:y=org.example:y:4"], inputs.substitutions)
    asserts.equals(env, ["org.example:b:1", "org.example:z:1"], inputs.ignored_published_checksums)
    asserts.equals(env, [], normalized_inputs(["org.example:a:1"], [], ["jvm"], []).ignored_published_checksums)

    return unittest.end(env)

def _facts(inputs = None, resolver = KMP_RESOLVER_VERSION, libraries = None):
    """The facts of the install, by default of the libraries of the manifest for its inputs, as the lockfile gives them back."""
    return json.decode(json.encode(install_facts(_HUB, inputs or _inputs(), resolver, libraries or _libraries())))

def _manifest_libraries_are_the_variants_without_null_test(ctx):
    """The libraries of a manifest are their variants by ID, without the None values Bazel drops from a fact, at any depth."""
    env = unittest.begin(ctx)

    manifest = json.decode(COROUTINES_MANIFEST)
    libraries = manifest_libraries(manifest)
    asserts.equals(env, sorted(manifest["libraries"].keys()), sorted(libraries.keys()))
    asserts.equals(env, manifest["libraries"][_COROUTINES]["variants"], libraries[_COROUTINES])

    stripped = manifest_libraries({"libraries": {
        "org.example:lib:1": {
            "id": "org.example:lib:1",
            "variants": [
                {"klibs": [{"artifact": {"extra": None, "urls": ["u"]}, "role": "main"}], "sourceJar": None, "type": "klib"},
                {"dependencies": [], "jar": {"urls": []}, "sourceJar": {"urls": ["s"]}, "type": "jvm"},
            ],
        },
        "org.example:none:1": {"id": "org.example:none:1"},
    }})
    asserts.equals(
        env,
        {
            "org.example:lib:1": [
                {"klibs": [{"artifact": {"urls": ["u"]}, "role": "main"}], "type": "klib"},
                {"dependencies": [], "jar": {"urls": []}, "sourceJar": {"urls": ["s"]}, "type": "jvm"},
            ],
            "org.example:none:1": [],
        },
        stripped,
    )
    asserts.equals(env, {}, manifest_libraries({}))

    return unittest.end(env)

def _facts_record_what_the_libraries_are_resolved_from_test(ctx):
    """An install has a fact of its inputs, resolver version and library IDs, and a fact per library: its variants."""
    env = unittest.begin(ctx)

    libraries = _libraries()
    ignored = ["me.tatarka.inject:kotlin-inject-runtime-iosarm64:0.9.0"]
    facts = install_facts(_HUB, _inputs(ignore_published_checksums = ignored), KMP_RESOLVER_VERSION, libraries)
    asserts.equals(env, [_HUB] + sorted(["kmp_maven " + library_id for library_id in libraries]), sorted(facts.keys()))
    install = facts[_HUB]
    asserts.equals(env, ["digest", "inputs", "libraries", "resolver"], sorted(install.keys()))
    asserts.equals(env, KMP_RESOLVER_VERSION, install["resolver"])
    asserts.equals(
        env,
        [
            "org.jetbrains.kotlin:kotlin-stdlib:2.1.0",
            "org.jetbrains.kotlinx:atomicfu:0.26.1",
            _COROUTINES,
            "org.jetbrains:annotations:23.0.0",
        ],
        install["libraries"],
    )
    asserts.equals(
        env,
        {
            "artifacts": [_COROUTINES],
            "ignore_published_checksums": ignored,
            "platforms": ["ios_arm64", "linux_x64", "android", "jvm"],
            "repositories": ["https://repo1.maven.org/maven2"],
            "substitutions": [],
        },
        install["inputs"],
    )
    asserts.equals(env, libraries[_COROUTINES], facts["kmp_maven " + _COROUTINES])

    # The facts are what Bazel stores in MODULE.bazel.lock: they survive its JSON unchanged, and
    # none is nested deeper than the six levels Bazel allows below the facts of an extension.
    asserts.equals(env, facts, json.decode(json.encode(facts)))
    klib = facts["kmp_maven org.jetbrains.kotlinx:atomicfu:0.26.1"][0]
    asserts.equals(env, "string", type(klib["klibs"][0]["artifact"]["urls"][0]))

    # The facts of two installs do not collide.
    other = install_facts("other", _inputs(), KMP_RESOLVER_VERSION, libraries)
    asserts.equals(env, [], [key for key in other if key in facts])

    return unittest.end(env)

def _facts_are_reused_for_the_same_inputs_and_resolver_test(ctx):
    """The libraries of the facts are reused when the install declares the inputs they are resolved from, in any order, and runs the same resolver."""
    env = unittest.begin(ctx)

    libraries = _libraries()
    facts = _facts()
    asserts.equals(env, libraries, reusable_libraries(facts.get, _HUB, _inputs(), KMP_RESOLVER_VERSION))

    # The order and the duplicates of the artifacts and platforms are no inputs.
    same = _inputs(artifacts = [_COROUTINES, _COROUTINES], platforms = ["ios_arm64", "jvm", "linux_x64", "android", "jvm"])
    asserts.equals(env, libraries, reusable_libraries(facts.get, _HUB, same, KMP_RESOLVER_VERSION))

    # What the hub applies to the resolved libraries is no input: the config of an install that only
    # differs by it has the inputs of the facts.
    def inputs_of(**kwargs):
        return collect_kmp_maven_config([_module("root", True, install = [_install(platforms = ["jvm", "android", "linux_x64", "ios_arm64"], **kwargs)])]).installs[0].inputs

    for hub_time in [
        dict(fetch_sources = True),
        dict(extra_dependencies = {"org.jetbrains.kotlinx:kotlinx-coroutines-core": ["org.jetbrains.kotlinx:atomicfu"]}),
        dict(excluded_artifacts = ["org.jetbrains:annotations"]),
    ]:
        asserts.equals(env, libraries, reusable_libraries(facts.get, _HUB, inputs_of(**hub_time), KMP_RESOLVER_VERSION), str(hub_time))

    # An install is reused by its own facts only.
    asserts.equals(env, None, reusable_libraries(facts.get, "other", _inputs(), KMP_RESOLVER_VERSION))

    return unittest.end(env)

def _facts_of_other_inputs_or_another_resolver_are_resolved_again_test(ctx):
    """Missing facts, a changed input or another resolver version leave no libraries to reuse."""
    env = unittest.begin(ctx)

    facts = _facts()
    asserts.equals(env, None, reusable_libraries({}.get, _HUB, _inputs(), KMP_RESOLVER_VERSION))

    google = "https://dl.google.com/dl/android/maven2"
    for changed in [
        dict(artifacts = ["org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.1"]),
        dict(artifacts = [_COROUTINES, "org.jetbrains.kotlinx:atomicfu:0.26.1"]),
        dict(platforms = ["jvm", "android", "linux_x64", "ios_arm64", "macos_arm64"]),
        dict(platforms = ["jvm"]),
        dict(repositories = KMP_DEFAULT_REPOSITORIES + [google]),
        dict(substitutions = ["org.jetbrains.kotlin:kotlin-stdlib=org.jetbrains.kotlin:kotlin-stdlib:2.4.21"]),
        dict(ignore_published_checksums = ["me.tatarka.inject:kotlin-inject-runtime-iosarm64:0.9.0"]),
    ]:
        asserts.equals(env, None, reusable_libraries(facts.get, _HUB, _inputs(**changed), KMP_RESOLVER_VERSION), str(changed))

    # The order of the repositories is the order artifacts are looked up in.
    two_repositories = _facts(inputs = _inputs(repositories = KMP_DEFAULT_REPOSITORIES + [google]))
    asserts.true(env, reusable_libraries(two_repositories.get, _HUB, _inputs(repositories = KMP_DEFAULT_REPOSITORIES + [google]), KMP_RESOLVER_VERSION) != None)
    asserts.equals(env, None, reusable_libraries(two_repositories.get, _HUB, _inputs(repositories = [google] + KMP_DEFAULT_REPOSITORIES), KMP_RESOLVER_VERSION))

    # The release of kmp_maven.resolver, or of an upgraded rules_kotlin, resolves again.
    asserts.equals(env, None, reusable_libraries(facts.get, _HUB, _inputs(), "0.6.0"))
    asserts.equals(env, None, reusable_libraries(_facts(resolver = "0.6.0").get, _HUB, _inputs(), KMP_RESOLVER_VERSION))

    # A fact of another shape, e.g. of another rules_kotlin, is no fact.
    install = facts[_HUB]
    for unusable in ["0.5.0", {}, {"resolver": KMP_RESOLVER_VERSION}, dict(install, libraries = None), dict(install, inputs = [])]:
        asserts.equals(env, None, reusable_libraries(dict(facts, **{_HUB: unusable}).get, _HUB, _inputs(), KMP_RESOLVER_VERSION), str(unusable)[:80])

    return unittest.end(env)

def _facts_merged_from_two_resolutions_are_resolved_again_test(ctx):
    """The libraries of the facts are reused as they were resolved: one that is missing, added or changed, as a merge of two lockfiles leaves it, resolves again."""
    env = unittest.begin(ctx)

    facts = _facts()
    atomicfu = "kmp_maven org.jetbrains.kotlinx:atomicfu:0.26.1"

    missing = {key: fact for key, fact in facts.items() if key != atomicfu}
    asserts.equals(env, None, reusable_libraries(missing.get, _HUB, _inputs(), KMP_RESOLVER_VERSION))

    # A variant of the other side of a merge: the inputs still match, the libraries are not the resolved ones.
    changed = dict(facts, **{atomicfu: facts[atomicfu][:1]})
    asserts.equals(env, None, reusable_libraries(changed.get, _HUB, _inputs(), KMP_RESOLVER_VERSION))

    # A library both sides added, listed and present.
    extra = "org.example:lib:1"
    added = dict(facts, **{
        _HUB: dict(facts[_HUB], libraries = sorted(facts[_HUB]["libraries"] + [extra])),
        "kmp_maven " + extra: [],
    })
    asserts.equals(env, None, reusable_libraries(added.get, _HUB, _inputs(), KMP_RESOLVER_VERSION))

    # A fact that no install lists is ignored: Bazel drops it when it writes the lockfile.
    stray = dict(facts, **{"kmp_maven " + extra: []})
    asserts.equals(env, _libraries(), reusable_libraries(stray.get, _HUB, _inputs(), KMP_RESOLVER_VERSION))

    return unittest.end(env)

def _names_test(ctx):
    """Target names are the group:artifact sanitized, repository names the hub and the Maven module."""
    env = unittest.begin(ctx)

    asserts.equals(env, _COROUTINES_LIB, library_target_name("org.jetbrains.kotlinx:kotlinx-coroutines-core"))
    asserts.equals(env, "io_ktor_ktor_client_curl", library_target_name("io.ktor:ktor-client-curl"))
    asserts.equals(env, _ATOMICFU_LINUX_REPO, module_repository_name(_HUB, "org.jetbrains.kotlinx:atomicfu-linuxx64:0.26.1"))
    asserts.equals(env, "kmp_maven__org_jetbrains_kotlin_kotlin_stdlib_2_1_0", module_repository_name(_HUB, "org.jetbrains.kotlin:kotlin-stdlib:2.1.0"))

    return unittest.end(env)

def _libraries_merge_versions_and_skip_wasm_test(ctx):
    """The versions of a group:artifact are one library; wasm_js variants are left out."""
    env = unittest.begin(ctx)

    libraries = resolved_libraries(_libraries())
    asserts.equals(env, None, libraries.error)
    asserts.equals(
        env,
        ["org_jetbrains_annotations", "org_jetbrains_kotlin_kotlin_stdlib", _ATOMICFU_LIB, _COROUTINES_LIB],
        sorted(libraries.libraries.keys()),
    )
    coroutines = libraries.libraries[_COROUTINES_LIB]
    asserts.equals(env, "org.jetbrains.kotlinx:kotlinx-coroutines-core", coroutines.group_artifact)
    asserts.equals(env, ["ios_arm64", "linux_x64", "android", "jvm"], list(coroutines.variants.keys()))

    merged = resolved_libraries({
        "org.example:lib:1": [_jvm_variant("org.example:lib:1", "org.example:lib-jvm:1", "lib-jvm-1.jar")],
        "org.example:lib:2": [_variant("klib", "org.example:lib:2", "org.example:lib-linuxx64:2", platform = "linux_x64", klibs = [
            {"artifact": _artifact("lib-linuxx64-2.klib"), "role": "main"},
        ])],
    })
    asserts.equals(env, None, merged.error)
    asserts.equals(env, ["org.example:lib:1", "org.example:lib:2"], merged.libraries["org_example_lib"].ids)
    asserts.equals(env, ["linux_x64", "jvm"], list(merged.libraries["org_example_lib"].variants.keys()))

    return unittest.end(env)

def _libraries_naming_the_same_target_fail_test(ctx):
    """Two group:artifacts sanitized to one name, or two versions with a variant of one platform, are an error."""
    env = unittest.begin(ctx)

    same_name = resolved_libraries({
        "org.example:a.b:1": [_jvm_variant("org.example:a.b:1", "org.example:a.b:1", "a.b-1.jar")],
        "org.example:a_b:1": [_jvm_variant("org.example:a_b:1", "org.example:a_b:1", "a_b-1.jar")],
    })
    asserts.equals(env, "libraries org.example:a.b:1 and org.example:a_b:1 both name the target org_example_a_b", same_name.error)

    same_platform = resolved_libraries({
        "org.example:lib:1": [_jvm_variant("org.example:lib:1", "org.example:lib:1", "lib-1.jar")],
        "org.example:lib:2": [_jvm_variant("org.example:lib:2", "org.example:lib:2", "lib-2.jar")],
    })
    asserts.equals(env, "libraries org.example:lib:1 and org.example:lib:2 both have a variant for jvm", same_platform.error)

    return unittest.end(env)

def _hub_keeps_a_library_named_like_a_variant_apart_test(ctx):
    """A library whose artifact ends in -jvm or -android has its own alias next to the variants of the library it is named after."""
    env = unittest.begin(ctx)

    # The platform artifact of an AndroidX multiplatform library, which a POM-only library depends on:
    # androidx.datastore:datastore-preferences-android next to androidx.datastore:datastore-preferences.
    preferences = "androidx.datastore:datastore-preferences"
    preferences_android = preferences + "-android"
    resolved = {
        preferences + ":1.1.7": [_variant(
            "android",
            preferences + ":1.1.7",
            preferences + ":1.1.7",
            artifact = _artifact("datastore-preferences-1.1.7.jar"),
            packaging = "jar",
            dependencies = [preferences_android],
        )],
        preferences_android + ":1.1.7": [_variant(
            "android",
            preferences_android + ":1.1.7",
            preferences_android + ":1.1.7",
            artifact = _artifact("datastore-preferences-android-1.1.7.aar"),
            packaging = "aar",
        )],
        "org.example:lib-jvm:1": [_jvm_variant("org.example:lib-jvm:1", "org.example:lib-jvm:1", "lib-jvm-1.jar")],
        "org.example:lib:1": [_jvm_variant("org.example:lib:1", "org.example:lib-jvm:1", "lib-jvm-1.jar")],
    }
    asserts.equals(env, "androidx_datastore_datastore_preferences_android", library_target_name(preferences_android))
    asserts.equals(env, "androidx_datastore_datastore_preferences.android", variant_target_name(library_target_name(preferences), "android"))

    contents = hub_contents(_HUB, resolved, False)
    asserts.equals(env, None, contents.error)
    _assert_contains(env, contents.build_file, [
        """kt_jvm_import(
    name = "androidx_datastore_datastore_preferences.android",
    jars = ["@kmp_maven__androidx_datastore_datastore_preferences_1_1_7//:datastore-preferences-1.1.7.jar"],
    deps = [":androidx_datastore_datastore_preferences_android.android"],
)""",
        """aar_import(
    name = "androidx_datastore_datastore_preferences_android.android",
    aar = "@kmp_maven__androidx_datastore_datastore_preferences_android_1_1_7//:datastore-preferences-android-1.1.7.aar",
)""",
        """alias(
    name = "androidx_datastore_datastore_preferences_android",
    actual = select(
        {
            "%s": ":androidx_datastore_datastore_preferences_android.android",
        },""" % _ANDROID,
        """alias(
    name = "org_example_lib_jvm",
    actual = ":org_example_lib_jvm.jvm",
)""",
        """alias(
    name = "org_example_lib",
    actual = ":org_example_lib.jvm",
)""",
    ])

    return unittest.end(env)

def _module_repositories_group_the_files_of_a_module_test(ctx):
    """A repository per Maven module: the klibs of a variant together, a module shared by android and jvm."""
    env = unittest.begin(ctx)

    resolved = _libraries()
    repositories = module_repositories(_HUB, resolved, False)
    asserts.equals(
        env,
        [
            "kmp_maven__org_jetbrains_annotations_23_0_0",
            "kmp_maven__org_jetbrains_kotlin_kotlin_stdlib_2_1_0",
            "kmp_maven__org_jetbrains_kotlinx_atomicfu_iosarm64_0_26_1",
            _ATOMICFU_LINUX_REPO,
            "kmp_maven__org_jetbrains_kotlinx_kotlinx_coroutines_core_iosarm64_1_10_2",
            _COROUTINES_JVM_REPO,
            _COROUTINES_LINUX_REPO,
        ],
        repositories.keys(),
    )
    asserts.equals(
        env,
        ["atomicfu-linuxx64-0.26.1-cinterop-interop.klib", "atomicfu-linuxx64-0.26.1.klib"],
        sorted(repositories[_ATOMICFU_LINUX_REPO].keys()),
    )
    asserts.equals(env, ["kotlinx-coroutines-core-jvm-1.10.2.jar"], repositories[_COROUTINES_JVM_REPO].keys())

    jar = resolved[_COROUTINES][-1]["jar"]
    downloaded = repositories[_COROUTINES_JVM_REPO]["kotlinx-coroutines-core-jvm-1.10.2.jar"]
    asserts.equals(env, jar["integrity"], downloaded.integrity)
    asserts.equals(env, jar["urls"], downloaded.urls)

    with_sources = module_repositories(_HUB, resolved, True)
    asserts.equals(
        env,
        ["kotlinx-coroutines-core-jvm-1.10.2-sources.jar", "kotlinx-coroutines-core-jvm-1.10.2.jar"],
        sorted(with_sources[_COROUTINES_JVM_REPO].keys()),
    )
    asserts.true(env, "atomicfu-linuxx64-0.26.1-sources.jar" in with_sources[_ATOMICFU_LINUX_REPO])

    build_file = module_build_file(repositories[_ATOMICFU_LINUX_REPO].keys())
    asserts.true(
        env,
        "[\"atomicfu-linuxx64-0.26.1-cinterop-interop.klib\", \"atomicfu-linuxx64-0.26.1.klib\"]" in build_file,
        build_file,
    )

    return unittest.end(env)

def _assert_contains(env, build_file, snippets):
    for snippet in snippets:
        asserts.true(env, snippet in build_file, "%s\n--- is not in ---\n%s" % (snippet, build_file))

def _hub_imports_the_variants_test(ctx):
    """The klib imports, with the cinterop ones in the deps of the main one, and the JVM and Android imports."""
    env = unittest.begin(ctx)

    build_file = hub_contents(_HUB, _libraries(), False).build_file
    _assert_contains(env, build_file, [
        "load(%s, \"kt_jvm_import\")\nload(%s, \"kt_klib_import\")\n" % (repr(_JVM_BZL), repr(_NATIVE_BZL)),
        "package(default_visibility = [\"//visibility:public\"])",
        """# org.jetbrains.kotlinx:atomicfu:0.26.1
kt_klib_import(
    name = "org_jetbrains_kotlinx_atomicfu.ios_arm64.cinterop_0",
""",
        """kt_klib_import(
    name = "org_jetbrains_kotlinx_atomicfu.linux_x64.cinterop_0",
    klib = "@kmp_maven__org_jetbrains_kotlinx_atomicfu_linuxx64_0_26_1//:atomicfu-linuxx64-0.26.1-cinterop-interop.klib",
    konan_target = "linux_x64",
)

kt_klib_import(
    name = "org_jetbrains_kotlinx_atomicfu.linux_x64",
    klib = "@kmp_maven__org_jetbrains_kotlinx_atomicfu_linuxx64_0_26_1//:atomicfu-linuxx64-0.26.1.klib",
    konan_target = "linux_x64",
    deps = [":org_jetbrains_kotlinx_atomicfu.linux_x64.cinterop_0"],
)
""",
        """kt_klib_import(
    name = "org_jetbrains_kotlinx_kotlinx_coroutines_core.linux_x64",
    klib = "@kmp_maven__org_jetbrains_kotlinx_kotlinx_coroutines_core_linuxx64_1_10_2//:kotlinx-coroutines-core-linuxx64-1.10.2.klib",
    konan_target = "linux_x64",
    exports = [":org_jetbrains_kotlinx_atomicfu.linux_x64"],
)
""",
        """kt_jvm_import(
    name = "org_jetbrains_kotlinx_kotlinx_coroutines_core.android",
    jars = ["@kmp_maven__org_jetbrains_kotlinx_kotlinx_coroutines_core_jvm_1_10_2//:kotlinx-coroutines-core-jvm-1.10.2.jar"],
    exports = [
        ":org_jetbrains_annotations.android",
        ":org_jetbrains_kotlin_kotlin_stdlib.android",
    ],
    deps = [
        ":org_jetbrains_annotations.android",
        ":org_jetbrains_kotlin_kotlin_stdlib.android",
    ],
)
""",
        """kt_jvm_import(
    name = "org_jetbrains_kotlinx_kotlinx_coroutines_core.jvm",
    jars = ["@kmp_maven__org_jetbrains_kotlinx_kotlinx_coroutines_core_jvm_1_10_2//:kotlinx-coroutines-core-jvm-1.10.2.jar"],
""",
        """kt_jvm_import(
    name = "org_jetbrains_annotations.jvm",
    jars = ["@kmp_maven__org_jetbrains_annotations_23_0_0//:annotations-23.0.0.jar"],
)
""",
        # kotlin-stdlib has no klib variant: the native imports do not depend on it.
        """kt_jvm_import(
    name = "org_jetbrains_kotlin_kotlin_stdlib.jvm",
    jars = ["@kmp_maven__org_jetbrains_kotlin_kotlin_stdlib_2_1_0//:kotlin-stdlib-2.1.0.jar"],
    exports = [":org_jetbrains_annotations.jvm"],
    deps = [":org_jetbrains_annotations.jvm"],
)
""",
    ])
    for absent in ["aar_import", "srcjar", "wasm", "stdlib.linux_x64", "stdlib.ios_arm64"]:
        asserts.false(env, absent in build_file, absent)

    return unittest.end(env)

def _hub_aliases_select_the_variant_of_the_consumer_test(ctx):
    """The alias of a library selects its klib for the Kotlin/Native rules, its android variant on Android, its jvm one otherwise."""
    env = unittest.begin(ctx)

    build_file = hub_contents(_HUB, _libraries(), False).build_file
    resolved = "kmp_maven.install(name = \\\"kmp_maven\\\") resolved it for"
    _assert_contains(env, build_file, [
        """alias(
    name = "org_jetbrains_kotlinx_kotlinx_coroutines_core.native",
    actual = select(
        {
            "%s": ":org_jetbrains_kotlinx_kotlinx_coroutines_core.ios_arm64",
            "%s": ":org_jetbrains_kotlinx_kotlinx_coroutines_core.linux_x64",
        },
        no_match_error = "org.jetbrains.kotlinx:kotlinx-coroutines-core has no klib for the konan target of this Kotlin/Native target: %s ios_arm64, linux_x64, android, jvm. Add the target to the platforms of the install, if the library publishes it.",
    ),
)""" % (_native_setting("ios_arm64"), _native_setting("linux_x64"), resolved),
        """alias(
    name = "org_jetbrains_kotlinx_kotlinx_coroutines_core",
    actual = select(
        {
            "%s": ":org_jetbrains_kotlinx_kotlinx_coroutines_core.native",
            "%s": ":org_jetbrains_kotlinx_kotlinx_coroutines_core.android",
            "//conditions:default": ":org_jetbrains_kotlinx_kotlinx_coroutines_core.jvm",
        },
    ),
)""" % (_NATIVE, _ANDROID),
        # A library without jvm variant fails for the other consumers.
        """alias(
    name = "org_jetbrains_kotlinx_atomicfu",
    actual = select(
        {
            "%s": ":org_jetbrains_kotlinx_atomicfu.native",
        },
        no_match_error = "org.jetbrains.kotlinx:atomicfu has no variant for this target: %s ios_arm64, linux_x64. A Kotlin/Native target takes its klib, an Android target its android variant, any other target its jvm variant.",
    ),
)""" % (_NATIVE, resolved),
        # A library without klib variant has no native branch.
        """alias(
    name = "org_jetbrains_annotations",
    actual = select(
        {
            "%s": ":org_jetbrains_annotations.android",
            "//conditions:default": ":org_jetbrains_annotations.jvm",
        },
    ),
)""" % _ANDROID,
    ])

    # A JVM library has a plain alias.
    jvm_only = hub_contents(_HUB, {
        "org.jetbrains:annotations:23.0.0": [_jvm_variant("org.jetbrains:annotations:23.0.0", "org.jetbrains:annotations:23.0.0", "annotations-23.0.0.jar")],
    }, False).build_file
    _assert_contains(env, jvm_only, [
        """alias(
    name = "org_jetbrains_annotations",
    actual = ":org_jetbrains_annotations.jvm",
)""",
    ])
    asserts.false(env, "kt_klib_import" in jvm_only, jvm_only)

    return unittest.end(env)

def _hub_imports_sources_and_aars_test(ctx):
    """With fetch_sources, the sources jars are the srcjar of the JVM and Android imports; an aar is an aar_import."""
    env = unittest.begin(ctx)

    with_sources = hub_contents(_HUB, _libraries(), True).build_file
    _assert_contains(env, with_sources, [
        """    jars = ["@kmp_maven__org_jetbrains_kotlinx_kotlinx_coroutines_core_jvm_1_10_2//:kotlinx-coroutines-core-jvm-1.10.2.jar"],
    srcjar = "@kmp_maven__org_jetbrains_kotlinx_kotlinx_coroutines_core_jvm_1_10_2//:kotlinx-coroutines-core-jvm-1.10.2-sources.jar",
""",
    ])
    asserts.false(env, "klib-sources" in with_sources or "0.26.1-sources.jar" in with_sources, with_sources)

    stdlib = "org.jetbrains.kotlin:kotlin-stdlib:2.1.0"
    aar = hub_contents(_HUB, {
        "org.example:widget:1.0": [
            _variant(
                "android",
                "org.example:widget:1.0",
                "org.example:widget-android:1.0",
                dependencies = ["org.jetbrains.kotlin:kotlin-stdlib"],
                artifact = _artifact("widget-android-1.0.aar"),
                packaging = "aar",
            ),
        ],
        stdlib: [_variant("android", stdlib, stdlib, artifact = _artifact("kotlin-stdlib-2.1.0.jar"), packaging = "jar")],
    }, False).build_file
    _assert_contains(env, aar, [
        "load(%s, \"aar_import\")\nload(%s, \"kt_jvm_import\")\n" % (repr(_ANDROID_BZL), repr(_JVM_BZL)),
        """aar_import(
    name = "org_example_widget.android",
    aar = "@kmp_maven__org_example_widget_android_1_0//:widget-android-1.0.aar",
    deps = [":org_jetbrains_kotlin_kotlin_stdlib.android"],
)""",
        # A library with only an android variant fails for the other consumers.
        """    actual = select(
        {
            "%s": ":org_example_widget.android",
        },
        no_match_error = "org.example:widget has no variant for this target:""" % _ANDROID,
    ])
    asserts.false(env, "kt_klib_import" in aar, aar)

    return unittest.end(env)

def _hub_redirects_the_variants_without_artifact_test(ctx):
    """A redirect variant is an android_library or a kt_jvm_library of its dependencies, without repository; the alias selects it."""
    env = unittest.begin(ctx)

    compose = "org.jetbrains.compose.runtime:runtime:1.11.0-beta01"
    androidx = "androidx.compose.runtime:runtime:1.11.0-beta01"
    stdlib = "org.jetbrains.kotlin:kotlin-stdlib:2.1.0"
    runtime_only = "org.example:runtime-only:1"
    aggregate = "org.example:aggregate:1"
    resolved = {
        # The Android variant of the JetBrains Compose runtime redirects to the AndroidX one.
        compose: [
            _redirect_variant(
                "android",
                compose,
                dependencies = ["org.example:runtime-only"],
                exported = ["androidx.compose.runtime:runtime", "org.jetbrains.kotlin:kotlin-stdlib"],
            ),
            _jvm_variant(compose, "org.jetbrains.compose.runtime:runtime-desktop:1.11.0-beta01", "runtime-desktop-1.11.0-beta01.jar"),
        ],
        androidx: [_android_variant(androidx, "androidx.compose.runtime:runtime-android:1.11.0-beta01", "runtime-android-1.11.0-beta01.aar")],
        stdlib: [_android_variant(stdlib, stdlib, "kotlin-stdlib-2.1.0.jar"), _jvm_variant(stdlib, stdlib, "kotlin-stdlib-2.1.0.jar")],
        runtime_only: [_android_variant(runtime_only, runtime_only, "runtime-only-1.jar"), _jvm_variant(runtime_only, runtime_only, "runtime-only-1.jar")],
        # A POM-only library aggregating others.
        aggregate: [_redirect_variant("jvm", aggregate, dependencies = ["org.example:runtime-only"], exported = ["org.jetbrains.kotlin:kotlin-stdlib"])],
    }

    libraries = resolved_libraries(resolved)
    asserts.equals(env, None, libraries.error)
    asserts.equals(env, ["android", "jvm"], list(libraries.libraries["org_jetbrains_compose_runtime_runtime"].variants.keys()))
    asserts.equals(env, ["jvm"], list(libraries.libraries["org_example_aggregate"].variants.keys()))

    # A redirect has nothing to download: its module has no repository unless another variant has files.
    repositories = module_repositories(_HUB, resolved, True)
    asserts.equals(
        env,
        [
            "kmp_maven__androidx_compose_runtime_runtime_android_1_11_0_beta01",
            "kmp_maven__org_example_runtime_only_1",
            "kmp_maven__org_jetbrains_compose_runtime_runtime_desktop_1_11_0_beta01",
            "kmp_maven__org_jetbrains_kotlin_kotlin_stdlib_2_1_0",
        ],
        repositories.keys(),
    )

    build_file = hub_contents(_HUB, resolved, False).build_file
    _assert_contains(env, build_file, [
        # The JVM redirect is a kt_jvm_library, not a java_library: it forwards KtJvmInfo too.
        "load(%s, \"aar_import\", \"android_library\")\nload(%s, \"kt_jvm_import\", \"kt_jvm_library\")\n" % (
            repr(_ANDROID_BZL),
            repr(_JVM_BZL),
        ),
        # android_library has no runtime_deps: every dependency is exported.
        """android_library(
    name = "org_jetbrains_compose_runtime_runtime.android",
    exports = [
        ":androidx_compose_runtime_runtime.android",
        ":org_example_runtime_only.android",
        ":org_jetbrains_kotlin_kotlin_stdlib.android",
    ],
)

kt_jvm_import(
    name = "org_jetbrains_compose_runtime_runtime.jvm",
    jars = ["@kmp_maven__org_jetbrains_compose_runtime_runtime_desktop_1_11_0_beta01//:runtime-desktop-1.11.0-beta01.jar"],
)

alias(
    name = "org_jetbrains_compose_runtime_runtime",
    actual = select(
        {
            "%s": ":org_jetbrains_compose_runtime_runtime.android",
            "//conditions:default": ":org_jetbrains_compose_runtime_runtime.jvm",
        },
    ),
)""" % _ANDROID,
        """kt_jvm_library(
    name = "org_example_aggregate.jvm",
    exports = [":org_jetbrains_kotlin_kotlin_stdlib.jvm"],
    runtime_deps = [":org_example_runtime_only.jvm"],
)

alias(
    name = "org_example_aggregate",
    actual = ":org_example_aggregate.jvm",
)""",
        """aar_import(
    name = "androidx_compose_runtime_runtime.android",
    aar = "@kmp_maven__androidx_compose_runtime_runtime_android_1_11_0_beta01//:runtime-android-1.11.0-beta01.aar",
)""",
    ])
    for absent in ["kt_klib_import", "java_library", "org_jetbrains_compose_runtime_runtime_1_11_0_beta01", "org_example_aggregate_1"]:
        asserts.false(env, absent in build_file, absent)

    return unittest.end(env)

def _hub_aar_exports_the_targets_of_a_redirect_test(ctx):
    """aar_import only exports imports: an android redirect in its exports is replaced by the imports it forwards to, through nested redirects."""
    env = unittest.begin(ctx)

    coil = "io.coil-kt.coil3:coil-compose-core-android:3.4.0"
    foundation = "org.jetbrains.compose.foundation:foundation:1.11.0-beta01"
    runtime = "org.jetbrains.compose.runtime:runtime:1.11.0-beta01"
    androidx_foundation = "androidx.compose.foundation:foundation:1.11.0-beta01"
    androidx_runtime = "androidx.compose.runtime:runtime:1.11.0-beta01"
    stdlib = "org.jetbrains.kotlin:kotlin-stdlib:2.1.0"
    resolved = {
        coil: [_android_variant(coil, coil, "coil-compose-core-android-3.4.0.aar", exported = [
            "org.jetbrains.compose.foundation:foundation",
            "org.jetbrains.kotlin:kotlin-stdlib",
        ])],
        # Redirects to AndroidX and to another redirect, which redirects back (a cycle is followed once).
        foundation: [_redirect_variant("android", foundation, exported = [
            "androidx.compose.foundation:foundation",
            "org.jetbrains.compose.runtime:runtime",
        ])],
        runtime: [_redirect_variant("android", runtime, dependencies = [
            "org.jetbrains.compose.foundation:foundation",
            "org.example:missing",
        ], exported = ["androidx.compose.runtime:runtime"])],
        androidx_foundation: [_android_variant(androidx_foundation, "androidx.compose.foundation:foundation-android:1.11.0-beta01", "foundation-android-1.11.0-beta01.aar")],
        androidx_runtime: [_android_variant(androidx_runtime, "androidx.compose.runtime:runtime-android:1.11.0-beta01", "runtime-android-1.11.0-beta01.aar")],
        stdlib: [_android_variant(stdlib, stdlib, "kotlin-stdlib-2.1.0.jar")],
    }

    build_file = hub_contents(_HUB, resolved, False).build_file
    _assert_contains(env, build_file, [
        """aar_import(
    name = "io_coil_kt_coil3_coil_compose_core_android.android",
    aar = "@kmp_maven__io_coil_kt_coil3_coil_compose_core_android_3_4_0//:coil-compose-core-android-3.4.0.aar",
    exports = [
        ":androidx_compose_foundation_foundation.android",
        ":androidx_compose_runtime_runtime.android",
        ":org_jetbrains_kotlin_kotlin_stdlib.android",
    ],
    deps = [
        ":org_jetbrains_compose_foundation_foundation.android",
        ":org_jetbrains_kotlin_kotlin_stdlib.android",
    ],
)""",
    ])

    return unittest.end(env)

def _hub_adds_the_extra_dependencies_test(ctx):
    """The extra dependencies of a library are deps of each of its variants, for its platform; one that is not resolved is an error."""
    env = unittest.begin(ctx)

    markdown = "com.mikepenz:multiplatform-markdown-renderer:0.39.2"
    foundation = "org.jetbrains.compose.foundation:foundation:1.11.0-beta01"
    runtime = "org.jetbrains.compose.runtime:runtime:1.11.0-beta01"
    stdlib = "org.jetbrains.kotlin:kotlin-stdlib:2.1.0"
    resolved = {
        # The metadata of the markdown renderer declares the standard library alone.
        markdown: [
            _jvm_variant(markdown, "com.mikepenz:multiplatform-markdown-renderer-jvm:0.39.2", "multiplatform-markdown-renderer-jvm-0.39.2.jar", exported = ["org.jetbrains.kotlin:kotlin-stdlib"]),
            _android_variant(markdown, "com.mikepenz:multiplatform-markdown-renderer-android:0.39.2", "multiplatform-markdown-renderer-android-0.39.2.aar", exported = ["org.jetbrains.kotlin:kotlin-stdlib"]),
            _variant("klib", markdown, "com.mikepenz:multiplatform-markdown-renderer-iosarm64:0.39.2", platform = "ios_arm64", klibs = [{"artifact": _artifact("multiplatform-markdown-renderer-iosarm64-0.39.2.klib")}]),
        ],
        foundation: [
            _jvm_variant(foundation, "org.jetbrains.compose.foundation:foundation-desktop:1.11.0-beta01", "foundation-desktop-1.11.0-beta01.jar"),
            _android_variant(foundation, "org.jetbrains.compose.foundation:foundation-android:1.11.0-beta01", "foundation-android-1.11.0-beta01.aar"),
            _variant("klib", foundation, "org.jetbrains.compose.foundation:foundation-uikitarm64:1.11.0-beta01", platform = "ios_arm64", klibs = [{"artifact": _artifact("foundation-uikitarm64-1.11.0-beta01.klib")}]),
        ],
        # A library without klib: the klib of the markdown renderer gets no dep on it.
        runtime: [_jvm_variant(runtime, "org.jetbrains.compose.runtime:runtime-desktop:1.11.0-beta01", "runtime-desktop-1.11.0-beta01.jar")],
        stdlib: [
            _jvm_variant(stdlib, stdlib, "kotlin-stdlib-2.1.0.jar"),
            _android_variant(stdlib, stdlib, "kotlin-stdlib-2.1.0.jar"),
        ],
    }
    extra_dependencies = {"com.mikepenz:multiplatform-markdown-renderer": [
        "org.jetbrains.compose.runtime:runtime",
        "org.jetbrains.compose.foundation:foundation",
    ]}

    build_file = hub_contents(_HUB, resolved, False, extra_dependencies).build_file
    _assert_contains(env, build_file, [
        """kt_jvm_import(
    name = "com_mikepenz_multiplatform_markdown_renderer.jvm",
    jars = ["@kmp_maven__com_mikepenz_multiplatform_markdown_renderer_jvm_0_39_2//:multiplatform-markdown-renderer-jvm-0.39.2.jar"],
    exports = [":org_jetbrains_kotlin_kotlin_stdlib.jvm"],
    deps = [
        ":org_jetbrains_compose_foundation_foundation.jvm",
        ":org_jetbrains_compose_runtime_runtime.jvm",
        ":org_jetbrains_kotlin_kotlin_stdlib.jvm",
    ],
)""",
        """aar_import(
    name = "com_mikepenz_multiplatform_markdown_renderer.android",
    aar = "@kmp_maven__com_mikepenz_multiplatform_markdown_renderer_android_0_39_2//:multiplatform-markdown-renderer-android-0.39.2.aar",
    exports = [":org_jetbrains_kotlin_kotlin_stdlib.android"],
    deps = [
        ":org_jetbrains_compose_foundation_foundation.android",
        ":org_jetbrains_kotlin_kotlin_stdlib.android",
    ],
)""",
        """kt_klib_import(
    name = "com_mikepenz_multiplatform_markdown_renderer.ios_arm64",
    klib = "@kmp_maven__com_mikepenz_multiplatform_markdown_renderer_iosarm64_0_39_2//:multiplatform-markdown-renderer-iosarm64-0.39.2.klib",
    konan_target = "ios_arm64",
    deps = [":org_jetbrains_compose_foundation_foundation.ios_arm64"],
)""",
    ])

    # The other libraries keep their deps.
    _assert_contains(env, build_file, [
        """aar_import(
    name = "org_jetbrains_compose_foundation_foundation.android",
    aar = "@kmp_maven__org_jetbrains_compose_foundation_foundation_android_1_11_0_beta01//:foundation-android-1.11.0-beta01.aar",
)""",
    ])

    # Without extra dependencies, the metadata alone.
    plain = hub_contents(_HUB, resolved, False).build_file
    _assert_contains(env, plain, [
        """aar_import(
    name = "com_mikepenz_multiplatform_markdown_renderer.android",
    aar = "@kmp_maven__com_mikepenz_multiplatform_markdown_renderer_android_0_39_2//:multiplatform-markdown-renderer-android-0.39.2.aar",
    exports = [":org_jetbrains_kotlin_kotlin_stdlib.android"],
    deps = [":org_jetbrains_kotlin_kotlin_stdlib.android"],
)""",
    ])

    # A library that is not resolved, as a dependency or as the library with extra dependencies.
    prefix = "kmp_maven.install(name = \"kmp_maven\"): its resolution has no library "
    pin = "; add it to the artifacts of the install"
    missing_dependency = hub_contents(_HUB, resolved, False, {"com.mikepenz:multiplatform-markdown-renderer": ["org.example:missing"]})
    asserts.equals(env, None, missing_dependency.build_file)
    asserts.equals(env, prefix + "org.example:missing, which extra_dependencies names" + pin, missing_dependency.error)
    missing_library = hub_contents(_HUB, resolved, False, {"org.example:missing": ["org.jetbrains.compose.runtime:runtime"]})
    asserts.equals(env, prefix + "org.example:missing, which extra_dependencies names" + pin, missing_library.error)

    return unittest.end(env)

def _hub_leaves_out_the_excluded_artifacts_test(ctx):
    """An excluded library has no targets and no other variant depends on it; one that is not resolved is an error."""
    env = unittest.begin(ctx)

    vlcj = "uk.co.caprica:vlcj:4.12.1"
    natives = "uk.co.caprica:vlcj-natives:4.12.0"
    jna_jpms = "net.java.dev.jna:jna-jpms:5.16.0"
    jna_platform_jpms = "net.java.dev.jna:jna-platform-jpms:5.16.0"
    filekit = "io.github.vinceglb:filekit-dialogs:0.16.0"
    jna = "net.java.dev.jna:jna:5.19.1"
    resolved = {
        vlcj: [_jvm_variant(vlcj, vlcj, "vlcj-4.12.1.jar", exported = ["uk.co.caprica:vlcj-natives"])],
        natives: [_jvm_variant(natives, natives, "vlcj-natives-4.12.0.jar", dependencies = ["net.java.dev.jna:jna-jpms", "net.java.dev.jna:jna-platform-jpms"])],
        jna_platform_jpms: [_jvm_variant(jna_platform_jpms, jna_platform_jpms, "jna-platform-jpms-5.16.0.jar", dependencies = ["net.java.dev.jna:jna-jpms"])],
        jna_jpms: [_jvm_variant(jna_jpms, jna_jpms, "jna-jpms-5.16.0.jar")],
        filekit: [
            _jvm_variant(filekit, "io.github.vinceglb:filekit-dialogs-jvm:0.16.0", "filekit-dialogs-jvm-0.16.0.jar", dependencies = ["net.java.dev.jna:jna"]),
            _android_variant(filekit, "io.github.vinceglb:filekit-dialogs-android:0.16.0", "filekit-dialogs-android-0.16.0.aar"),
        ],
        jna: [_jvm_variant(jna, jna, "jna-5.19.1.jar")],
    }
    excluded = ["net.java.dev.jna:jna-jpms", "net.java.dev.jna:jna-platform-jpms"]

    build_file = hub_contents(_HUB, resolved, False, {}, excluded).build_file
    _assert_contains(env, build_file, [
        """kt_jvm_import(
    name = "uk_co_caprica_vlcj_natives.jvm",
    jars = ["@kmp_maven__uk_co_caprica_vlcj_natives_4_12_0//:vlcj-natives-4.12.0.jar"],
)""",
        """kt_jvm_import(
    name = "io_github_vinceglb_filekit_dialogs.jvm",
    jars = ["@kmp_maven__io_github_vinceglb_filekit_dialogs_jvm_0_16_0//:filekit-dialogs-jvm-0.16.0.jar"],
    deps = [":net_java_dev_jna_jna.jvm"],
)""",
        """kt_jvm_import(
    name = "net_java_dev_jna_jna.jvm",
""",
    ])
    asserts.false(env, "jna_jpms" in build_file, build_file)
    asserts.false(env, "jna_platform_jpms" in build_file, build_file)

    # Without exclusions, the metadata alone.
    plain = hub_contents(_HUB, resolved, False).build_file
    _assert_contains(env, plain, [
        """kt_jvm_import(
    name = "uk_co_caprica_vlcj_natives.jvm",
    jars = ["@kmp_maven__uk_co_caprica_vlcj_natives_4_12_0//:vlcj-natives-4.12.0.jar"],
    deps = [
        ":net_java_dev_jna_jna_jpms.jvm",
        ":net_java_dev_jna_jna_platform_jpms.jvm",
    ],
)""",
        """kt_jvm_import(
    name = "net_java_dev_jna_jna_jpms.jvm",
""",
    ])

    # A library that is not resolved.
    missing = hub_contents(_HUB, resolved, False, {}, ["org.example:missing"])
    asserts.equals(env, None, missing.build_file)
    asserts.equals(
        env,
        "kmp_maven.install(name = \"kmp_maven\"): its resolution has no library org.example:missing, which excluded_artifacts names; " +
        "only a resolved library, an artifact of the install or a dependency of one, can be excluded",
        missing.error,
    )

    return unittest.end(env)

def _resolver_runs_with_the_inputs_test(ctx):
    """The resolver gets one option per input, its cache and the manifest to write; the credentials only when there are some."""
    env = unittest.begin(ctx)

    inputs = _inputs(
        repositories = KMP_DEFAULT_REPOSITORIES + ["https://maven.example/repo?a=1&b=2"],
        substitutions = ["org.jetbrains.kotlin:kotlin-stdlib=org.jetbrains.kotlin:kotlin-stdlib:2.1.21"],
    )
    asserts.equals(
        env,
        [
            "generate-bazel-manifest",
            "--coordinate=org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2",
            "--repository=https://repo1.maven.org/maven2",
            # An argument is passed as it is, without a shell: no quoting.
            "--repository=https://maven.example/repo?a=1&b=2",
            "--platform=ios_arm64",
            "--platform=linux_x64",
            "--platform=android",
            "--platform=jvm",
            "--substitution=org.jetbrains.kotlin:kotlin-stdlib=org.jetbrains.kotlin:kotlin-stdlib:2.1.21",
            "--cache-dir=/home/me/.cache/rules_kotlin/bazel-kmp-resolver",
            "--output-manifest-file=/work/installs/kmp_maven/manifest.json",
        ],
        resolver_arguments(inputs, "/home/me/.cache/rules_kotlin/bazel-kmp-resolver", "/work/installs/kmp_maven/manifest.json"),
    )

    # Ignored published checksums are passed after the substitutions, the credentials last.
    ignoring = resolver_arguments(
        _inputs(ignore_published_checksums = ["me.tatarka.inject:kotlin-inject-runtime-iosarm64:0.9.0"]),
        "/cache",
        "/work/manifest.json",
        credentials_file = "/work/credentials.json",
        credential_helper = "*.example.com=/usr/local/bin/helper",
    )
    asserts.equals(
        env,
        [
            "--platform=jvm",
            "--ignore-published-checksums=me.tatarka.inject:kotlin-inject-runtime-iosarm64:0.9.0",
            "--cache-dir=/cache",
            "--output-manifest-file=/work/manifest.json",
            "--repository-credentials-file=/work/credentials.json",
            "--credential-helper=*.example.com=/usr/local/bin/helper",
        ],
        ignoring[-6:],
    )
    for absent in [None, ""]:
        arguments = resolver_arguments(_inputs(), "/cache", "/work/manifest.json", credentials_file = absent, credential_helper = absent)
        asserts.false(env, any([argument.startswith("--repository-credentials-file") or argument.startswith("--credential-helper") for argument in arguments]), str(arguments))

    return unittest.end(env)

def _resolver_cache_is_in_the_cache_home_of_the_user_test(ctx):
    """The cache of the resolver outlives the extension: below XDG_CACHE_HOME or ~/.cache, LOCALAPPDATA on Windows."""
    env = unittest.begin(ctx)

    asserts.equals(env, "/home/me/.cache/rules_kotlin/bazel-kmp-resolver", resolver_cache_dir("linux", {"HOME": "/home/me"}))
    asserts.equals(env, "/Users/me/.cache/rules_kotlin/bazel-kmp-resolver", resolver_cache_dir("Mac OS X", {"HOME": "/Users/me", "XDG_CACHE_HOME": None}))
    asserts.equals(env, "/caches/rules_kotlin/bazel-kmp-resolver", resolver_cache_dir("linux", {"HOME": "/home/me", "XDG_CACHE_HOME": "/caches"}))
    asserts.equals(
        env,
        "C:\\Users\\me\\AppData\\Local/rules_kotlin/bazel-kmp-resolver",
        resolver_cache_dir("Windows 11", {"HOME": "C:\\msys\\home\\me", "LOCALAPPDATA": "C:\\Users\\me\\AppData\\Local"}),
    )

    # Without a home, the extension falls back to its own directory.
    asserts.equals(env, None, resolver_cache_dir("linux", {}))
    asserts.equals(env, None, resolver_cache_dir("linux", {"HOME": "", "LOCALAPPDATA": "C:\\Users\\me\\AppData\\Local"}))
    asserts.equals(env, None, resolver_cache_dir("windows server 2022", {"HOME": "/home/me"}))

    return unittest.end(env)

def _repository_credentials_are_the_netrc_logins_test(ctx):
    """The repositories with a login and a password in the netrc file are the credentials of the resolver."""
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        [{"password": "secret", "repositoryUrl": "https://maven.example/private", "username": "me"}],
        repository_credentials({
            "https://maven.example/private": {"login": "me", "password": "secret", "type": "basic"},
            # A token without login is not basic authentication, which is all the file holds.
            "https://token.example/maven": {"password": "token", "pattern": "Bearer <password>", "type": "pattern"},
        }),
    )
    asserts.equals(env, [], repository_credentials({}))

    return unittest.end(env)

def _resolver_failure_names_the_install_and_the_error_test(ctx):
    """A failed resolution fails the extension with the install, what it resolves and the error of the resolver."""
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        ("kmp_maven.install(name = \"kmp_maven\"): bazel-kmp-resolver %s failed to resolve 1 artifacts for " +
         "ios_arm64, linux_x64, android, jvm (exit code 1):\nUnable to resolve dependency org.example:nope:1") % KMP_RESOLVER_VERSION,
        resolver_failure(_HUB, _inputs(), resolver_release(), 1, "\nUnable to resolve dependency org.example:nope:1\n"),
    )
    silent = resolver_failure(_HUB, _inputs(), resolver_release("0.6.0", {}), 137, " \n")
    asserts.true(env, silent.endswith("bazel-kmp-resolver 0.6.0 failed to resolve 1 artifacts for ios_arm64, linux_x64, android, jvm (exit code 137):\nit wrote no error"), silent)

    return unittest.end(env)

def _resolver_is_the_release_asset_of_the_host_test(ctx):
    """The asset of the host of the pinned release, checked against its sha256, otherwise why there is none."""
    env = unittest.begin(ctx)

    asserts.equals(env, struct(version = KMP_RESOLVER_VERSION, sha256 = KMP_RESOLVER_SHA256), resolver_release())
    asserts.equals(env, struct(version = "0.6.0", sha256 = {"linux-x64": "abc"}), resolver_release("0.6.0", {"linux-x64": "abc"}))

    # A tag of the pinned version keeps the checksums rules_kotlin pins for the hosts it omits.
    asserts.equals(env, dict(KMP_RESOLVER_SHA256, **{"linux-x64": "abc"}), resolver_release(KMP_RESOLVER_VERSION, {"linux-x64": "abc"}).sha256)

    # rules_kotlin pins the sha256 of every asset of its release, as the release page publishes them.
    asserts.equals(env, sorted(KMP_RESOLVER_ASSETS.keys()), sorted(KMP_RESOLVER_SHA256.keys()))
    for host, sha256 in KMP_RESOLVER_SHA256.items():
        asserts.true(env, len(sha256) == 64 and all([character in "0123456789abcdef" for character in sha256.elems()]), host + ": " + sha256)
    for os_name, arch, host, sha256 in [
        ("linux", "aarch64", "linux-arm64", "e93dd7b5458a4db117ae8cc9c4f74384f9478315e209e5bdc6957db4ec984433"),
        ("linux", "amd64", "linux-x64", "8ea052211c632dd8dc814f1b861e837d022510f220e9459a61b6f309c1721c5b"),
        ("Mac OS X", "aarch64", "macos-arm64", "763f7b552aebf0b17c8ecdf972914186a3c6fafbde03678bbeee9a98d198e711"),
        ("mac os x", "x86_64", "macos-x64", "8e498251a823dd693460e5dc32d943d48f6593c5db5e67fe64587ad939e379b4"),
        ("windows 11", "amd64", "windows-x64", "c8f7f1d1d2cf4daa675a48ed3b6b576f69515fcde7c91138bd7331e5e7469541"),
    ]:
        pinned = resolver_download(os_name, arch, resolver_release())
        asserts.equals(env, None, pinned.error)
        asserts.equals(env, "https://github.com/avan1235/bazel-kmp-resolver/releases/download/0.5.0/" + KMP_RESOLVER_ASSETS[host], pinned.url)
        asserts.equals(env, sha256, pinned.sha256, host)

    mac = resolver_asset("Mac OS X", "aarch64", KMP_RESOLVER_VERSION)
    asserts.equals(env, "macos-arm64", mac.host)
    asserts.equals(env, "https://github.com/avan1235/bazel-kmp-resolver/releases/download/0.5.0/bazel-kmp-resolver-macos-arm64", mac.url)
    asserts.equals(env, "bazel-kmp-resolver", mac.executable)
    windows = resolver_asset("windows 11", "amd64", KMP_RESOLVER_VERSION)
    asserts.equals(env, "bazel-kmp-resolver-windows-x64.exe", windows.file_name)
    asserts.equals(env, "bazel-kmp-resolver.exe", windows.executable)
    asserts.equals(env, "linux-x64", resolver_asset("linux", "x86_64", KMP_RESOLVER_VERSION).host)
    asserts.equals(env, None, resolver_asset("freebsd", "amd64", KMP_RESOLVER_VERSION))
    asserts.equals(env, None, resolver_asset("linux", "ppc64le", KMP_RESOLVER_VERSION))

    # Another release downloads with the checksums of its tag.
    download = resolver_download("linux", "amd64", resolver_release("0.6.0", {"linux-x64": "abc"}))
    asserts.equals(env, None, download.error)
    asserts.equals(env, "https://github.com/avan1235/bazel-kmp-resolver/releases/download/0.6.0/bazel-kmp-resolver-linux-x64", download.url)
    asserts.equals(env, "abc", download.sha256)

    # Without the checksum of the host, the only remedy is the tag, which pins it.
    unpinned = resolver_download("mac os x", "aarch64", resolver_release("0.6.0", {"linux-x64": "abc"}))
    asserts.equals(env, None, unpinned.url)
    asserts.equals(
        env,
        "bazel-kmp-resolver 0.6.0 has no pinned checksum for macos-arm64: add the sha256 of its asset " +
        "bazel-kmp-resolver-macos-arm64 to kmp_maven.resolver(version, sha256)",
        unpinned.error,
    )

    # A host without asset names the hosts with one.
    unsupported = resolver_download("linux", "ppc64le", resolver_release())
    asserts.equals(env, None, unsupported.url)
    asserts.equals(
        env,
        "bazel-kmp-resolver publishes no binary for linux on ppc64le: its releases have one for " +
        "linux-arm64, linux-x64, macos-arm64, macos-x64, windows-x64",
        unsupported.error,
    )
    asserts.equals(env, None, resolver_download("freebsd", "amd64", resolver_release()).url)
    asserts.true(env, resolver_download("freebsd", "amd64", resolver_release()).error.startswith("bazel-kmp-resolver publishes no binary for freebsd on amd64: "))

    return unittest.end(env)

def _install_attributes_are_validated_test(ctx):
    """Malformed coordinates and substitutions and unsupported platforms are errors."""
    env = unittest.begin(ctx)

    def error(**kwargs):
        tag = _install(**kwargs)
        return install_error(tag.name, tag.artifacts, tag.repositories, tag.platforms, tag.substitutions, tag.extra_dependencies, tag.ignore_published_checksums, tag.excluded_artifacts)

    asserts.equals(env, None, error())
    asserts.equals(env, None, error(excluded_artifacts = ["net.java.dev.jna:jna-jpms"]))
    asserts.equals(
        env,
        "kmp_maven.install(name = \"kmp_maven\"): the library 'net.java.dev.jna:jna-jpms:5.16.0' of excluded_artifacts is not group:artifact",
        error(excluded_artifacts = ["net.java.dev.jna:jna-jpms:5.16.0"]),
    )
    asserts.equals(
        env,
        "kmp_maven.install(name = \"kmp_maven\"): the library 'org.example:b' is excluded, yet extra_dependencies names it",
        error(excluded_artifacts = ["org.example:b"], extra_dependencies = {"org.example:a": ["org.example:b"]}),
    )
    asserts.equals(
        env,
        "kmp_maven.install(name = \"kmp_maven\"): the library 'org.example:a' is excluded, yet extra_dependencies names it",
        error(excluded_artifacts = ["org.example:a"], extra_dependencies = {"org.example:a": ["org.example:b"]}),
    )
    asserts.equals(env, None, error(extra_dependencies = {"org.example:a": ["org.example:b", "org.example:c"]}))
    asserts.equals(
        env,
        "kmp_maven.install(name = \"kmp_maven\"): the library 'org.example:a:1' of extra_dependencies is not group:artifact",
        error(extra_dependencies = {"org.example:a:1": ["org.example:b"]}),
    )
    asserts.equals(
        env,
        "kmp_maven.install(name = \"kmp_maven\"): extra dependency 'org.example:b:1' of org.example:a is not group:artifact",
        error(extra_dependencies = {"org.example:a": ["org.example:b:1"]}),
    )
    asserts.equals(env, None, error(substitutions = ["org.example:a=org.example:b:1"]))
    prefix = "kmp_maven.install(name = \"kmp_maven\"): "
    asserts.equals(env, None, error(ignore_published_checksums = ["me.tatarka.inject:kotlin-inject-runtime-iosarm64:0.9.0"]))
    asserts.equals(
        env,
        prefix + "the library 'me.tatarka.inject:kotlin-inject-runtime' of ignore_published_checksums is not group:artifact:version",
        error(ignore_published_checksums = ["me.tatarka.inject:kotlin-inject-runtime"]),
    )
    asserts.equals(env, prefix + "platform 'wasmjs' is not supported yet: rules_kotlin has no Kotlin/Wasm rules", error(platforms = ["jvm", "wasmjs"]))
    asserts.equals(
        env,
        prefix + "platform 'linux_x86' is not supported; use jvm, android or a konan target: ios_arm64, ios_simulator_arm64, linux_arm64, linux_x64, macos_arm64",
        error(platforms = ["linux_x86"]),
    )
    asserts.equals(
        env,
        prefix + "artifact 'org.jetbrains.kotlinx:kotlinx-coroutines-core' is not group:artifact:version",
        error(artifacts = ["org.jetbrains.kotlinx:kotlinx-coroutines-core"]),
    )
    asserts.equals(env, prefix + "artifact 'a::1' is not group:artifact:version", error(artifacts = ["a::1"]))
    asserts.equals(env, prefix + "it declares no artifacts", error(artifacts = []))
    asserts.equals(env, prefix + "it declares no platforms", error(platforms = []))
    asserts.equals(
        env,
        prefix + "substitution 'org.example:a:1=org.example:b:1' is not group:artifact=group:artifact:version",
        error(substitutions = ["org.example:a:1=org.example:b:1"]),
    )

    return unittest.end(env)

def _config_reads_the_root_tags_test(ctx):
    """The installs of the root module, normalized, and its resolver release; the pinned release by default."""
    env = unittest.begin(ctx)

    default = collect_kmp_maven_config([_module("root", True), _module("dependency", False)])
    asserts.equals(env, [], default.installs)
    asserts.equals(env, resolver_release(), default.resolver)

    config = collect_kmp_maven_config([
        _module(
            "root",
            True,
            install = [
                _install(platforms = ["jvm", "linux_x64", "jvm"]),
                _install(
                    name = "tools",
                    fetch_sources = True,
                    extra_dependencies = {"org.example:a": ["org.example:c", "org.example:b", "org.example:c"]},
                    excluded_artifacts = ["org.example:e", "org.example:d", "org.example:e"],
                ),
            ],
            resolver = [struct(version = "0.6.0", sha256 = {"macos-arm64": "abc"})],
        ),
        _module("dependency", False),
    ])
    asserts.equals(env, ["kmp_maven", "tools"], [install.name for install in config.installs])
    first = config.installs[0]
    asserts.equals(env, ["linux_x64", "jvm"], first.inputs.platforms)
    asserts.equals(env, [_COROUTINES], first.inputs.coordinates)
    asserts.false(env, first.fetch_sources)
    asserts.equals(env, {}, first.extra_dependencies)
    asserts.equals(env, [], first.excluded_artifacts)
    asserts.equals(env, PLATFORM_ORDER, config.installs[1].inputs.platforms)
    asserts.true(env, config.installs[1].fetch_sources)

    # The extra dependencies of a library are sorted, each once; they are no input of the resolution.
    asserts.equals(env, {"org.example:a": ["org.example:b", "org.example:c"]}, config.installs[1].extra_dependencies)
    asserts.equals(env, ["org.example:d", "org.example:e"], config.installs[1].excluded_artifacts)
    asserts.equals(env, [_COROUTINES], config.installs[1].inputs.coordinates)
    asserts.equals(env, struct(version = "0.6.0", sha256 = {"macos-arm64": "abc"}), config.resolver)

    return unittest.end(env)

platforms_follow_the_manifest_order_test = unittest.make(_platforms_follow_the_manifest_order_test)
inputs_are_normalized_test = unittest.make(_inputs_are_normalized_test)
manifest_libraries_are_the_variants_without_null_test = unittest.make(_manifest_libraries_are_the_variants_without_null_test)
facts_record_what_the_libraries_are_resolved_from_test = unittest.make(_facts_record_what_the_libraries_are_resolved_from_test)
facts_are_reused_for_the_same_inputs_and_resolver_test = unittest.make(_facts_are_reused_for_the_same_inputs_and_resolver_test)
facts_of_other_inputs_or_another_resolver_are_resolved_again_test = unittest.make(_facts_of_other_inputs_or_another_resolver_are_resolved_again_test)
facts_merged_from_two_resolutions_are_resolved_again_test = unittest.make(_facts_merged_from_two_resolutions_are_resolved_again_test)
names_test = unittest.make(_names_test)
libraries_merge_versions_and_skip_wasm_test = unittest.make(_libraries_merge_versions_and_skip_wasm_test)
libraries_naming_the_same_target_fail_test = unittest.make(_libraries_naming_the_same_target_fail_test)
hub_keeps_a_library_named_like_a_variant_apart_test = unittest.make(_hub_keeps_a_library_named_like_a_variant_apart_test)
module_repositories_group_the_files_of_a_module_test = unittest.make(_module_repositories_group_the_files_of_a_module_test)
hub_imports_the_variants_test = unittest.make(_hub_imports_the_variants_test)
hub_aliases_select_the_variant_of_the_consumer_test = unittest.make(_hub_aliases_select_the_variant_of_the_consumer_test)
hub_imports_sources_and_aars_test = unittest.make(_hub_imports_sources_and_aars_test)
hub_redirects_the_variants_without_artifact_test = unittest.make(_hub_redirects_the_variants_without_artifact_test)
hub_aar_exports_the_targets_of_a_redirect_test = unittest.make(_hub_aar_exports_the_targets_of_a_redirect_test)
hub_adds_the_extra_dependencies_test = unittest.make(_hub_adds_the_extra_dependencies_test)
hub_leaves_out_the_excluded_artifacts_test = unittest.make(_hub_leaves_out_the_excluded_artifacts_test)
resolver_runs_with_the_inputs_test = unittest.make(_resolver_runs_with_the_inputs_test)
resolver_cache_is_in_the_cache_home_of_the_user_test = unittest.make(_resolver_cache_is_in_the_cache_home_of_the_user_test)
repository_credentials_are_the_netrc_logins_test = unittest.make(_repository_credentials_are_the_netrc_logins_test)
resolver_failure_names_the_install_and_the_error_test = unittest.make(_resolver_failure_names_the_install_and_the_error_test)
resolver_is_the_release_asset_of_the_host_test = unittest.make(_resolver_is_the_release_asset_of_the_host_test)
install_attributes_are_validated_test = unittest.make(_install_attributes_are_validated_test)
config_reads_the_root_tags_test = unittest.make(_config_reads_the_root_tags_test)

def kmp_maven_test_suite(name):
    unittest.suite(
        name,
        platforms_follow_the_manifest_order_test,
        inputs_are_normalized_test,
        manifest_libraries_are_the_variants_without_null_test,
        facts_record_what_the_libraries_are_resolved_from_test,
        facts_are_reused_for_the_same_inputs_and_resolver_test,
        facts_of_other_inputs_or_another_resolver_are_resolved_again_test,
        facts_merged_from_two_resolutions_are_resolved_again_test,
        names_test,
        libraries_merge_versions_and_skip_wasm_test,
        libraries_naming_the_same_target_fail_test,
        hub_keeps_a_library_named_like_a_variant_apart_test,
        module_repositories_group_the_files_of_a_module_test,
        hub_imports_the_variants_test,
        hub_aliases_select_the_variant_of_the_consumer_test,
        hub_imports_sources_and_aars_test,
        hub_redirects_the_variants_without_artifact_test,
        hub_aar_exports_the_targets_of_a_redirect_test,
        hub_adds_the_extra_dependencies_test,
        hub_leaves_out_the_excluded_artifacts_test,
        resolver_runs_with_the_inputs_test,
        resolver_cache_is_in_the_cache_home_of_the_user_test,
        repository_credentials_are_the_netrc_logins_test,
        resolver_failure_names_the_install_and_the_error_test,
        resolver_is_the_release_asset_of_the_host_test,
        install_attributes_are_validated_test,
        config_reads_the_root_tags_test,
    )
