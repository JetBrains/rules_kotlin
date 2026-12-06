"""Unit tests for the Kotlin/Native tables and the pure helpers of the kotlin_native extension."""

load(
    "@bazel_skylib//lib:unittest.bzl",
    "asserts",
    "unittest",
)
load("@build_bazel_apple_support//configs:platforms.bzl", "APPLE_PLATFORMS_CONSTRAINTS")

# buildifier: disable=bzl-visibility
load(
    "//kotlin/internal/native:targets.bzl",
    "APPLE_VENDOR_CONSTRAINT",
    "EXEC_HOSTS",
    "KONAN_TARGETS",
    "konan_cache_host",
    "konan_platform_constraints",
)
load(
    "//src/main/starlark/core/repositories:native_compiler.bzl",
    "KOTLIN_NATIVE_ARCHIVES",
    "KOTLIN_NATIVE_BTAPI",
    "KOTLIN_NATIVE_BTAPI_API",
    "KOTLIN_NATIVE_BTAPI_RUNTIME",
    "KOTLIN_NATIVE_DEPS",
    "KOTLIN_NATIVE_LLVM",
    "KOTLIN_NATIVE_PREBUILT",
    "KOTLIN_NATIVE_PREBUILT_ARCHIVE",
    "KOTLIN_NATIVE_VERSION",
    "check_bundle_against_properties",
    "collect_kotlin_native_config",
    "konan_link_dependencies",
    "kotlin_native_btapi",
    "kotlin_native_btapi_build_file",
    "kotlin_native_btapi_problems",
    "kotlin_native_btapi_runtime",
    "kotlin_native_bundle",
    "kotlin_native_compiler_build_file",
    "kotlin_native_deps_build_file",
    "kotlin_native_distribution",
    "kotlin_native_llvm",
    "kotlin_native_prebuilt_sha256",
    "parse_konan_properties",
)
load(":native_konan_properties.bzl", "KONAN_PROPERTIES")

# The apple_support platform (@build_bazel_apple_support//platforms) of each Apple konan target.
_APPLE_SUPPORT_PLATFORMS = {
    "ios_arm64": "ios_arm64",
    "ios_simulator_arm64": "ios_sim_arm64",
    "macos_arm64": "darwin_arm64",
}

# apple_support names the arm64 CPU by the alias @platforms//cpu:arm64 of @platforms//cpu:aarch64.
_CONSTRAINT_ALIASES = {
    str(Label("@platforms//cpu:arm64")): str(Label("@platforms//cpu:aarch64")),
}

def _canonical(constraints):
    """The constraint values as sorted canonical label strings, with aliases resolved."""
    names = [str(Label(constraint)) for constraint in constraints]
    return sorted([_CONSTRAINT_ALIASES.get(name, name) for name in names])

def _apple_support_platform_constraints(konan_target):
    """The constraint values of the apple_support platform of an Apple konan target."""
    return _canonical(
        APPLE_PLATFORMS_CONSTRAINTS[_APPLE_SUPPORT_PLATFORMS[konan_target]] + [APPLE_VENDOR_CONSTRAINT],
    )

def _exec_hosts_build_known_targets_test(ctx):
    """Every exec host compiles for itself and for konan targets the platforms package declares."""
    env = unittest.begin(ctx)

    for key, host in EXEC_HOSTS.items():
        asserts.equals(env, key.replace("-", "_"), host.repo_suffix)
        asserts.equals(env, sorted(host.targets), host.targets)
        asserts.true(env, host.konan_host in host.targets, key)
        for target in host.targets:
            asserts.true(env, target in KONAN_TARGETS, "%s: unknown konan target %s" % (key, target))

    return unittest.end(env)

def _every_target_has_an_exec_host_test(ctx):
    """Every konan target is compiled by at least one exec host."""
    env = unittest.begin(ctx)

    for target in KONAN_TARGETS:
        hosts = [key for key, host in EXEC_HOSTS.items() if target in host.targets]
        asserts.true(env, len(hosts) > 0, target)

    return unittest.end(env)

def _cache_host_does_not_depend_on_the_exec_host_test(ctx):
    """The static caches of a target name one host: the target where it is an exec host, else one that builds it."""
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        {
            "ios_arm64": "macos_arm64",
            "ios_simulator_arm64": "macos_arm64",
            "linux_arm64": "linux_x64",
            "linux_x64": "linux_x64",
            "macos_arm64": "macos_arm64",
        },
        {target: konan_cache_host(target) for target in KONAN_TARGETS},
    )

    return unittest.end(env)

def _apple_targets_only_on_macos_test(ctx):
    """Only a macOS exec host compiles for Apple targets, as those need Xcode."""
    env = unittest.begin(ctx)

    macos = str(Label("@platforms//os:macos"))
    for key, host in EXEC_HOSTS.items():
        on_macos = macos in _canonical(host.constraints)
        for target in host.targets:
            if KONAN_TARGETS[target].is_apple:
                asserts.true(env, on_macos, "%s: Apple target %s on a non-macOS host" % (key, target))

    return unittest.end(env)

def _only_apple_platforms_carry_the_apple_vendor_test(ctx):
    """A platform carries apple_support's Apple vendor constraint exactly when its target is Apple."""
    env = unittest.begin(ctx)

    apple = str(APPLE_VENDOR_CONSTRAINT)
    for name, target in KONAN_TARGETS.items():
        asserts.equals(env, target.is_apple, apple in _canonical(konan_platform_constraints(name)), name)
        asserts.false(env, apple in _canonical(target.constraints), name)

    return unittest.end(env)

def _ios_platforms_match_apple_support_test(ctx):
    """The iOS platforms carry exactly the constraints of apple_support's ios_arm64 and ios_sim_arm64."""
    env = unittest.begin(ctx)

    for target in ["ios_arm64", "ios_simulator_arm64"]:
        asserts.equals(
            env,
            _apple_support_platform_constraints(target),
            _canonical(konan_platform_constraints(target)),
        )

    return unittest.end(env)

def _apple_support_platforms_satisfy_the_targets_test(ctx):
    """apple_support's platforms satisfy the constraints the toolchains and config_settings match on."""
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        sorted([name for name, target in KONAN_TARGETS.items() if target.is_apple]),
        sorted(_APPLE_SUPPORT_PLATFORMS.keys()),
    )
    for target in _APPLE_SUPPORT_PLATFORMS:
        theirs = _apple_support_platform_constraints(target)
        for constraint in _canonical(KONAN_TARGETS[target].constraints):
            asserts.true(env, constraint in theirs, "%s: %s" % (target, constraint))

    return unittest.end(env)

_GCC_AARCH64 = "aarch64-unknown-linux-gnu-gcc-8.3.0-glibc-2.25-kernel-4.9-2"
_GCC_X86_64 = "x86_64-unknown-linux-gnu-gcc-8.3.0-glibc-2.19-kernel-4.9-2"
_LIBFFI_LINUX = "libffi-3.2.1-2-linux-x86-64"
_LIBFFI_MACOS = "libffi-3.3-1-macos-arm64"
_LLDB_LINUX = "lldb-4-linux"
_LLDB_MACOS = "lldb-4-macos"
_LLVM_LINUX = "llvm-21-x86_64-linux-essentials-116"
_LLVM_LINUX_DEV = "llvm-21-x86_64-linux-dev-116"
_LLVM_MACOS = "llvm-21-aarch64-macos-essentials-97"
_QEMU_AARCH64 = "qemu-aarch64-static-5.1.0-linux-2"

# A fake release rules_kotlin pins nothing for, and the LLVM its konan.properties would name.
_UNPINNED_RELEASE = "9.9.0"
_LLVM_MACOS_UNPINNED = "llvm-22-aarch64-macos-essentials-1"

# A fake dev build rules_kotlin pins nothing for.
_UNPINNED_DEV_BUILD = "9.9.20-dev-1"

# A release older than the first Kotlin/Native Build Tools API (2.5.20-dev-4986).
_PRE_BTAPI_RELEASE = "2.4.21"

# The Build Tools API runtime checksums of a version tag, by artifact id.
_BTAPI_TAG = {
    "kotlin-build-tools-cri-impl": "cri",
    "kotlin-build-tools-impl": "impl",
    "kotlin-daemon-client": "daemon",
}

_KONAN_PROPERTIES = KONAN_PROPERTIES

# The konan.properties of each exec host's distribution of the default release, which the tests
# below that name its link dependencies read.
_KONAN_PROPERTIES_DEFAULT = KONAN_PROPERTIES[KOTLIN_NATIVE_VERSION]

# The konan.properties of the macOS distribution of a release linking with another LLVM.
_KONAN_PROPERTIES_MACOS_UNPINNED = _KONAN_PROPERTIES_DEFAULT["macos-aarch64"].replace(_LLVM_MACOS, _LLVM_MACOS_UNPINNED)

def _native_module(name, is_root, version = None, targets = None):
    return struct(
        name = name,
        is_root = is_root,
        tags = struct(version = version or [], targets = targets or []),
    )

def _version_tag(version, sha256 = None, btapi_sha256 = None):
    """A kotlin_native.version tag, with the defaults of its attributes."""
    return struct(version = version, sha256 = sha256 or {}, btapi_sha256 = btapi_sha256 or {})

def _tables_belong_to_the_default_release_test(ctx):
    """The pinned tables and the konan.properties excerpts cover the default release.

    A Kotlin/Native release bump changes the distributions: update KOTLIN_NATIVE_PREBUILT,
    KOTLIN_NATIVE_ARCHIVES, KOTLIN_NATIVE_LLVM, KOTLIN_NATIVE_DEPS and the excerpts together with
    it, as scripts/upgrade_kotlin.sh upgrade-native does. The JVM compiler release moves apart.
    """
    env = unittest.begin(ctx)

    asserts.true(env, KOTLIN_NATIVE_VERSION in _KONAN_PROPERTIES, "add the konan.properties excerpts of the new release")
    asserts.true(env, KOTLIN_NATIVE_VERSION in KOTLIN_NATIVE_PREBUILT, "pin the distributions of the new release")
    asserts.true(env, KOTLIN_NATIVE_VERSION in KOTLIN_NATIVE_LLVM, "pin the LLVM of the new release")

    # The launcher is compiled against the Build Tools API of the default release, which needs one.
    asserts.true(env, KOTLIN_NATIVE_VERSION in KOTLIN_NATIVE_BTAPI, "pin the Build Tools API of the new release")
    asserts.equals(env, sorted(KOTLIN_NATIVE_LLVM.keys()), sorted(KOTLIN_NATIVE_PREBUILT.keys()))
    asserts.equals(env, sorted(KOTLIN_NATIVE_LLVM.keys()), sorted(_KONAN_PROPERTIES.keys()))
    asserts.false(env, _UNPINNED_RELEASE in KOTLIN_NATIVE_PREBUILT)
    asserts.false(env, _UNPINNED_RELEASE in KOTLIN_NATIVE_LLVM)

    return unittest.end(env)

def _deps_cover_every_exec_host_target_test(ctx):
    """Every exec host has a distribution, an LLVM per pinned release and pinned link dependencies for exactly its targets."""
    env = unittest.begin(ctx)

    asserts.equals(env, sorted(EXEC_HOSTS.keys()), sorted(KOTLIN_NATIVE_PREBUILT_ARCHIVE.keys()))
    for version, prebuilt in KOTLIN_NATIVE_PREBUILT.items():
        asserts.equals(env, sorted(EXEC_HOSTS.keys()), sorted(prebuilt.keys()), version)
    for version, properties_of in _KONAN_PROPERTIES.items():
        asserts.equals(env, sorted(EXEC_HOSTS.keys()), sorted(properties_of.keys()), version)
    asserts.equals(env, sorted(EXEC_HOSTS.keys()), sorted(KOTLIN_NATIVE_DEPS.keys()))
    used = {}
    for version, llvm in KOTLIN_NATIVE_LLVM.items():
        asserts.equals(env, sorted(EXEC_HOSTS.keys()), sorted(llvm.keys()), version)
        for key, name in llvm.items():
            asserts.true(env, name.startswith("llvm-"), "%s: %s is not an LLVM" % (version, name))
            asserts.true(env, name in KOTLIN_NATIVE_ARCHIVES, "%s: %s is not pinned" % (key, name))
            used[name] = None
    for key, host in EXEC_HOSTS.items():
        deps = KOTLIN_NATIVE_DEPS[key]
        asserts.equals(env, host.targets, sorted(deps.targets.keys()), key)
        for name in deps.host + [name for names in deps.targets.values() for name in names]:
            asserts.false(env, name.startswith("llvm-"), "%s: the LLVM %s belongs in KOTLIN_NATIVE_LLVM" % (key, name))
            asserts.true(env, name in KOTLIN_NATIVE_ARCHIVES, "%s: %s is not pinned" % (key, name))
            used[name] = None
        for target in host.targets:
            if KONAN_TARGETS[target].is_apple and target != host.konan_host:
                asserts.equals(env, [], deps.targets[target], "%s: %s links with Xcode" % (key, target))
    asserts.equals(env, sorted(KOTLIN_NATIVE_ARCHIVES.keys()), sorted(used.keys()))

    return unittest.end(env)

def _llvm_follows_the_release_test(ctx):
    """The pinned release has its LLVM per exec host; another release has none."""
    env = unittest.begin(ctx)

    asserts.equals(env, _LLVM_MACOS, kotlin_native_llvm("macos-aarch64", KOTLIN_NATIVE_VERSION))
    asserts.equals(env, _LLVM_LINUX, kotlin_native_llvm("linux-x86_64", KOTLIN_NATIVE_VERSION))
    asserts.equals(env, None, kotlin_native_llvm("macos-aarch64", _UNPINNED_RELEASE))
    asserts.equals(env, None, kotlin_native_llvm("linux-x86_64", _UNPINNED_RELEASE))

    return unittest.end(env)

def _archives_are_pinned_test(ctx):
    """Every archive downloads over https, is named after its directory and has a sha256."""
    env = unittest.begin(ctx)

    for name, (url, sha256) in KOTLIN_NATIVE_ARCHIVES.items():
        asserts.true(env, url.startswith("https://"), url)
        asserts.true(env, url.endswith("/%s.tar.gz" % name), url)
        asserts.equals(env, 64, len(sha256), name)
        asserts.equals(env, "", sha256.lstrip("0123456789abcdef"), name)
    for version, prebuilt in KOTLIN_NATIVE_PREBUILT.items():
        for key, sha256 in prebuilt.items():
            asserts.equals(env, 64, len(sha256), "%s: %s" % (version, key))
            asserts.equals(env, "", sha256.lstrip("0123456789abcdef"), "%s: %s" % (version, key))
    for key, archive in KOTLIN_NATIVE_PREBUILT_ARCHIVE.items():
        asserts.equals(env, "kotlin-native-prebuilt-%s-{version}" % key, archive, key)
    for version, jars in KOTLIN_NATIVE_BTAPI.items():
        asserts.equals(env, sorted([KOTLIN_NATIVE_BTAPI_API] + KOTLIN_NATIVE_BTAPI_RUNTIME), sorted(jars.keys()), version)
        for artifact, sha256 in jars.items():
            asserts.equals(env, 64, len(sha256), "%s: %s" % (version, artifact))
            asserts.equals(env, "", sha256.lstrip("0123456789abcdef"), "%s: %s" % (version, artifact))

    return unittest.end(env)

def _distribution_follows_the_version_kind_test(ctx):
    """A release downloads from GitHub, a dev build from the Kotlin dev Maven repository; both strip the same directory."""
    env = unittest.begin(ctx)

    for key in EXEC_HOSTS:
        release = kotlin_native_distribution(key, _UNPINNED_RELEASE, "abc")
        asserts.equals(
            env,
            ["https://github.com/JetBrains/kotlin/releases/download/v9.9.0/kotlin-native-prebuilt-%s-9.9.0.tar.gz" % key],
            release.urls,
        )
        asserts.equals(env, "kotlin-native-prebuilt-%s-9.9.0" % key, release.strip_prefix)
        asserts.equals(env, "abc", release.sha256)

        dev = kotlin_native_distribution(key, _UNPINNED_DEV_BUILD, "")
        asserts.equals(
            env,
            [
                "https://redirector.kotlinlang.org/maven/dev/org/jetbrains/kotlin/kotlin-native-prebuilt/" +
                "9.9.20-dev-1/kotlin-native-prebuilt-9.9.20-dev-1-%s.tar.gz" % key,
            ],
            dev.urls,
        )
        asserts.equals(env, "kotlin-native-prebuilt-%s-9.9.20-dev-1" % key, dev.strip_prefix)
        asserts.equals(env, "", dev.sha256)

    # Betas and release candidates are GitHub releases.
    beta = kotlin_native_distribution("macos-aarch64", "2.5.20-Beta1", "")
    asserts.equals(
        env,
        ["https://github.com/JetBrains/kotlin/releases/download/v2.5.20-Beta1/kotlin-native-prebuilt-macos-aarch64-2.5.20-Beta1.tar.gz"],
        beta.urls,
    )

    return unittest.end(env)

def _btapi_follows_the_release_test(ctx):
    """A pinned release gets its pinned Build Tools API jars, an unpinned one those of the checksums of its tag."""
    env = unittest.begin(ctx)

    for version, pinned in KOTLIN_NATIVE_BTAPI.items():
        btapi = kotlin_native_btapi(version, {})
        asserts.equals(env, sorted(pinned.keys()), sorted(btapi.keys()), version)
        for artifact, jar in btapi.items():
            asserts.equals(env, pinned[artifact], jar.sha256, "%s: %s" % (version, artifact))
            asserts.equals(env, 1, len(jar.urls), "%s: %s" % (version, artifact))
            asserts.true(env, jar.urls[0].endswith("/%s/%s/%s-%s.jar" % (artifact, version, artifact, version)), jar.urls[0])

        # The checksums of a tag win over the pinned runtime ones; the API jar keeps its pinned one.
        overridden = kotlin_native_btapi(version, _BTAPI_TAG)
        asserts.equals(env, pinned[KOTLIN_NATIVE_BTAPI_API], overridden[KOTLIN_NATIVE_BTAPI_API].sha256, version)
        for artifact, sha256 in _BTAPI_TAG.items():
            asserts.equals(env, sha256, overridden[artifact].sha256, "%s: %s" % (version, artifact))

    # A release without a row needs the checksums of a tag, which give it its runtime: from Maven
    # Central for a release and from the Kotlin dev Maven repository for a dev build.
    for version in [_UNPINNED_RELEASE, _UNPINNED_DEV_BUILD]:
        asserts.false(env, version in KOTLIN_NATIVE_BTAPI, version)
    release = kotlin_native_btapi(_UNPINNED_RELEASE, _BTAPI_TAG)
    asserts.equals(env, sorted([KOTLIN_NATIVE_BTAPI_API] + KOTLIN_NATIVE_BTAPI_RUNTIME), sorted(release.keys()))
    asserts.equals(
        env,
        struct(
            urls = ["https://repo1.maven.org/maven2/org/jetbrains/kotlin/kotlin-build-tools-impl/9.9.0/kotlin-build-tools-impl-9.9.0.jar"],
            sha256 = "impl",
        ),
        release["kotlin-build-tools-impl"],
    )
    asserts.equals(env, "", release[KOTLIN_NATIVE_BTAPI_API].sha256)
    dev = kotlin_native_btapi(_UNPINNED_DEV_BUILD, _BTAPI_TAG)
    asserts.equals(
        env,
        struct(
            urls = [
                "https://redirector.kotlinlang.org/maven/dev/org/jetbrains/kotlin/kotlin-build-tools-cri-impl/" +
                "9.9.20-dev-1/kotlin-build-tools-cri-impl-9.9.20-dev-1.jar",
            ],
            sha256 = "cri",
        ),
        dev["kotlin-build-tools-cri-impl"],
    )
    asserts.equals(
        env,
        [
            "https://redirector.kotlinlang.org/maven/dev/org/jetbrains/kotlin/kotlin-build-tools-api/" +
            "9.9.20-dev-1/kotlin-build-tools-api-9.9.20-dev-1.jar",
        ],
        dev[KOTLIN_NATIVE_BTAPI_API].urls,
    )

    return unittest.end(env)

def _btapi_tag_problems_test(ctx):
    """The btapi_sha256 of a tag for a pinned release names every runtime artifact or none, and nothing else."""
    env = unittest.begin(ctx)

    asserts.equals(env, [], kotlin_native_btapi_problems(KOTLIN_NATIVE_VERSION, {}))
    asserts.equals(env, [], kotlin_native_btapi_problems(KOTLIN_NATIVE_VERSION, _BTAPI_TAG))

    # The API jar is pinned with the launcher, not per release.
    with_api = dict(_BTAPI_TAG)
    with_api[KOTLIN_NATIVE_BTAPI_API] = "api"
    asserts.equals(
        env,
        [
            "kotlin-build-tools-api is not a Build Tools API runtime artifact " +
            "(kotlin-build-tools-cri-impl, kotlin-build-tools-impl, kotlin-daemon-client)",
        ],
        kotlin_native_btapi_problems(KOTLIN_NATIVE_VERSION, with_api),
    )
    asserts.equals(
        env,
        [
            "the checksum of kotlin-build-tools-cri-impl, kotlin-daemon-client is missing: " +
            "give the one of every runtime artifact, or none",
        ],
        kotlin_native_btapi_problems(KOTLIN_NATIVE_VERSION, {"kotlin-build-tools-impl": "impl"}),
    )
    asserts.equals(
        env,
        [
            "kotlin-stdlib is not a Build Tools API runtime artifact " +
            "(kotlin-build-tools-cri-impl, kotlin-build-tools-impl, kotlin-daemon-client)",
            "the checksum of kotlin-build-tools-impl is missing: give the one of every runtime artifact, or none",
        ],
        kotlin_native_btapi_problems(KOTLIN_NATIVE_VERSION, {
            "kotlin-build-tools-cri-impl": "cri",
            "kotlin-daemon-client": "daemon",
            "kotlin-stdlib": "stdlib",
        }),
    )

    return unittest.end(env)

def _btapi_is_required_test(ctx):
    """A release without pinned Build Tools API checksums needs the ones of every runtime artifact in its tag."""
    env = unittest.begin(ctx)

    # With the checksums of the tag, a release or a dev build without a row has no problem.
    for version in [_UNPINNED_RELEASE, _UNPINNED_DEV_BUILD]:
        asserts.equals(env, [], kotlin_native_btapi_problems(version, _BTAPI_TAG), version)

    # Without them, the problem names what to give and where, the pinned releases and the oldest
    # Kotlin/Native with a Build Tools API.
    for version in [_UNPINNED_RELEASE, _UNPINNED_DEV_BUILD, _PRE_BTAPI_RELEASE]:
        problems = kotlin_native_btapi_problems(version, {})
        asserts.equals(env, 1, len(problems), version)
        for expected in [
            "the checksum of kotlin-build-tools-cri-impl, kotlin-build-tools-impl, kotlin-daemon-client is missing",
            "every Kotlin/Native release needs its Build Tools API implementation",
            "pins the one of Kotlin/Native %s only" % ", ".join(sorted(KOTLIN_NATIVE_BTAPI.keys())),
            "KOTLIN_NATIVE_BTAPI in src/main/starlark/core/repositories/native_compiler.bzl",
            "btapi_sha256 of kotlin_native.version",
            "or use a pinned release",
            "Kotlin/Native older than 2.5.20-dev-4986 has no Build Tools API and is not supported",
        ]:
            asserts.true(env, expected in problems[0], "%s: %s in %s" % (version, expected, problems[0]))

    # A tag naming some of the artifacts lacks the others, as no row gives them.
    problems = kotlin_native_btapi_problems(_UNPINNED_RELEASE, {"kotlin-build-tools-impl": "impl"})
    asserts.equals(env, 1, len(problems))
    asserts.true(
        env,
        problems[0].startswith("the checksum of kotlin-build-tools-cri-impl, kotlin-daemon-client is missing: every Kotlin/Native release"),
        problems[0],
    )

    # An artifact that is no runtime artifact is a problem of its own.
    with_api = dict(_BTAPI_TAG)
    with_api[KOTLIN_NATIVE_BTAPI_API] = "api"
    asserts.equals(
        env,
        [
            "kotlin-build-tools-api is not a Build Tools API runtime artifact " +
            "(kotlin-build-tools-cri-impl, kotlin-build-tools-impl, kotlin-daemon-client)",
        ],
        kotlin_native_btapi_problems(_UNPINNED_RELEASE, with_api),
    )

    return unittest.end(env)

def _btapi_runtime_holds_the_implementation_test(ctx):
    """The runtime repository gets the implementation jars of a release, not its API jar."""
    env = unittest.begin(ctx)

    btapi = kotlin_native_btapi(_UNPINNED_DEV_BUILD, _BTAPI_TAG)
    runtime = kotlin_native_btapi_runtime(btapi)
    asserts.equals(env, sorted(KOTLIN_NATIVE_BTAPI_RUNTIME), sorted(runtime.urls.keys()))
    asserts.equals(env, _BTAPI_TAG, runtime.sha256)
    for artifact in KOTLIN_NATIVE_BTAPI_RUNTIME:
        asserts.equals(env, btapi[artifact].urls, runtime.urls[artifact], artifact)

    # The pinned release has a runtime, with the checksum of every jar.
    pinned = kotlin_native_btapi_runtime(kotlin_native_btapi(KOTLIN_NATIVE_VERSION, {}))
    asserts.equals(env, sorted(KOTLIN_NATIVE_BTAPI_RUNTIME), sorted(pinned.urls.keys()))
    asserts.equals(
        env,
        {artifact: KOTLIN_NATIVE_BTAPI[KOTLIN_NATIVE_VERSION][artifact] for artifact in KOTLIN_NATIVE_BTAPI_RUNTIME},
        pinned.sha256,
    )

    return unittest.end(env)

def _btapi_build_file_declares_the_runtime_test(ctx):
    """The runtime repository BUILD file has a `runtime` filegroup of its jars."""
    env = unittest.begin(ctx)

    build_file = kotlin_native_btapi_build_file(_UNPINNED_DEV_BUILD, ["kotlin-daemon-client", "kotlin-build-tools-impl"])
    for expected in [
        'package(default_visibility = ["//visibility:public"])',
        'name = "runtime"',
        'srcs = [":kotlin-build-tools-impl.jar", ":kotlin-daemon-client.jar"]',
        "Kotlin/Native 9.9.20-dev-1",
    ]:
        asserts.true(env, expected in build_file, "%s in %s" % (expected, build_file))

    return unittest.end(env)

def _parser_follows_java_properties_test(ctx):
    """The parser reads separators, comments and continued lines as java.util.Properties does."""
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        {
            "a": "1",
            "b": "2",
            "c": "3",
            "d": "4",
            "e": "x yz",
            "f": "",
            "g": "last",
            "h": "",
            "i": "a=b",
        },
        parse_konan_properties("\n".join([
            "# a comment does not continue \\",
            "a = 1",
            "! nor does this one \\",
            "b=2",
            "c: 3",
            "d 4",
            "  e =  x \\",
            "       y\\",
            "z",
            "f = \\",
            "",
            "g = 7",
            "g = last",
            "i = a=b",
            "h = \\",
        ])),
    )

    return unittest.end(env)

def _parser_reads_konan_properties_test(ctx):
    """The parser reads the entries of konan.properties and joins their continued values."""
    env = unittest.begin(ctx)

    properties = parse_konan_properties(_KONAN_PROPERTIES_DEFAULT["macos-aarch64"])
    asserts.equals(env, "https://download.jetbrains.com/kotlin/native", properties["dependenciesUrl"])
    asserts.equals(env, "lldb-4-macos", properties["dependencies.macos_arm64"])
    asserts.equals(env, "$toolchainDependency.linux_x64 lldb-4-linux", properties["dependencies.linux_x64"])
    asserts.equals(env, "$llvm.linux_x64.dev", properties["llvmHome.linux_x64"])
    asserts.equals(env, "$llvm.macos_arm64.user", properties["llvmHome.macos_arm64"])
    asserts.equals(env, _LLVM_LINUX, properties["llvm.linux_x64.user"])
    asserts.equals(env, [], [key for key in properties if key.startswith("#")])

    linux = parse_konan_properties(_KONAN_PROPERTIES_DEFAULT["linux-x86_64"])
    asserts.equals(env, "$llvm.linux_x64.user", linux["llvmHome.linux_x64"])
    asserts.equals(env, "$llvm.macos_arm64.dev", linux["llvmHome.macos_arm64"])

    return unittest.end(env)

def _link_dependencies_resolve_references_test(ctx):
    """References resolve recursively and missing ones to nothing; circular ones stay unresolved."""
    env = unittest.begin(ctx)

    properties = {
        "a": "$b x",
        "b": "$a",
        "dependencies": "fallback",
        "dependencies.h-t": "$missing dep",
        "libffiDir.h": "ffi",
        "llvmHome.h": "$a",
    }
    asserts.equals(env, ["$a", "dep", "ffi", "x"], konan_link_dependencies(properties, "h", "t"))
    asserts.equals(env, ["$a", "fallback", "ffi", "x"], konan_link_dependencies(properties, "h", "other"))

    return unittest.end(env)

def _link_dependencies_add_the_emulator_test(ctx):
    """A Linux target also needs the emulator of its host, as konan's GCC configurables add it; other targets do not."""
    env = unittest.begin(ctx)

    properties = {
        "emulatorDependency.h-ios_t": "simulator",
        "emulatorDependency.h-linux_t": "$qemu",
        "qemu": "qemu-t",
    }
    asserts.equals(env, ["qemu-t"], konan_link_dependencies(properties, "h", "linux_t"))
    asserts.equals(env, [], konan_link_dependencies(properties, "h", "linux_other"))
    asserts.equals(env, [], konan_link_dependencies(properties, "h", "ios_t"))

    return unittest.end(env)

def _link_dependencies_match_the_table_test(ctx):
    """konan.properties of each pinned release requires exactly the tables' dependencies for every host and target."""
    env = unittest.begin(ctx)

    for version, properties_of in _KONAN_PROPERTIES.items():
        for key, host in EXEC_HOSTS.items():
            properties = parse_konan_properties(properties_of[key])
            deps = KOTLIN_NATIVE_DEPS[key]
            for target in host.targets:
                asserts.equals(
                    env,
                    sorted(deps.host + [KOTLIN_NATIVE_LLVM[version][key]] + deps.targets[target]),
                    konan_link_dependencies(properties, host.konan_host, target),
                    "%s: %s -> %s" % (version, key, target),
                )

    linux = parse_konan_properties(_KONAN_PROPERTIES_DEFAULT["linux-x86_64"])
    asserts.equals(
        env,
        [_LIBFFI_LINUX, _LLDB_LINUX, _LLVM_LINUX, _GCC_X86_64],
        konan_link_dependencies(linux, "linux_x64", "linux_x64"),
    )

    # Only a Linux host has an emulator for another Linux target.
    asserts.equals(
        env,
        [_GCC_AARCH64, _LIBFFI_LINUX, _LLVM_LINUX, _QEMU_AARCH64],
        konan_link_dependencies(linux, "linux_x64", "linux_arm64"),
    )
    macos = parse_konan_properties(_KONAN_PROPERTIES_DEFAULT["macos-aarch64"])
    asserts.equals(
        env,
        [_GCC_AARCH64, _LIBFFI_MACOS, _LLVM_MACOS],
        konan_link_dependencies(macos, "macos_arm64", "linux_arm64"),
    )
    for target in ["ios_arm64", "ios_simulator_arm64"]:
        asserts.equals(env, [_LIBFFI_MACOS, _LLVM_MACOS], konan_link_dependencies(macos, "macos_arm64", target))

    # The LLVM follows konan.properties: another release links with its own and otherwise the same dependencies.
    other = parse_konan_properties(_KONAN_PROPERTIES_MACOS_UNPINNED)
    asserts.equals(env, [_LIBFFI_MACOS, _LLVM_MACOS_UNPINNED], konan_link_dependencies(other, "macos_arm64", "ios_arm64"))
    asserts.equals(env, [_GCC_AARCH64, _LIBFFI_MACOS, _LLVM_MACOS_UNPINNED], konan_link_dependencies(other, "macos_arm64", "linux_arm64"))

    return unittest.end(env)

def _cross_check_accepts_the_bundles_test(ctx):
    """The bundles of every exec host pass the cross-check against konan.properties of their release."""
    env = unittest.begin(ctx)

    for version, properties_of in _KONAN_PROPERTIES.items():
        for key, host in EXEC_HOSTS.items():
            properties = parse_konan_properties(properties_of[key])
            views = kotlin_native_bundle(key, host.targets, version).views
            asserts.equals(env, [], check_bundle_against_properties(properties, host.konan_host, views), "%s: %s" % (version, key))

    # The default bundle is the one of the pinned release.
    for key, host in EXEC_HOSTS.items():
        asserts.equals(env, kotlin_native_bundle(key, host.targets, KOTLIN_NATIVE_VERSION).views, kotlin_native_bundle(key, host.targets).views, key)

    return unittest.end(env)

def _cross_check_rejects_the_llvm_of_another_release_test(ctx):
    """A bundle of one release checked against the konan.properties of another reports both LLVMs."""
    env = unittest.begin(ctx)

    properties = parse_konan_properties(_KONAN_PROPERTIES_MACOS_UNPINNED)
    views = kotlin_native_bundle("macos-aarch64", ["ios_arm64"], KOTLIN_NATIVE_VERSION).views
    asserts.equals(
        env,
        [
            "ios_arm64: konan.properties requires %s, which rules_kotlin does not stage" % _LLVM_MACOS_UNPINNED,
            "ios_arm64: rules_kotlin stages %s, which konan.properties does not require" % _LLVM_MACOS,
        ],
        check_bundle_against_properties(properties, "macos_arm64", views),
    )

    # A release without a pinned LLVM stages none, which the check reports as the one to pin.
    views = kotlin_native_bundle("macos-aarch64", ["ios_arm64"], _UNPINNED_RELEASE).views
    asserts.equals(
        env,
        ["ios_arm64: konan.properties requires %s, which rules_kotlin does not stage" % _LLVM_MACOS_UNPINNED],
        check_bundle_against_properties(properties, "macos_arm64", views),
    )

    return unittest.end(env)

def _cross_check_reports_differences_test(ctx):
    """The cross-check names every dependency konan.properties requires but the bundle lacks, and vice versa."""
    env = unittest.begin(ctx)

    properties = dict(parse_konan_properties(_KONAN_PROPERTIES_DEFAULT["macos-aarch64"]))
    properties["dependencies.macos_arm64"] = "lldb-4-macos lldb-5-macos"
    views = dict(kotlin_native_bundle("macos-aarch64", ["linux_x64", "macos_arm64"]).views)
    views["linux_x64"] = views["linux_x64"] + ["zlib-extra"]
    asserts.equals(
        env,
        [
            "linux_x64: rules_kotlin stages zlib-extra, which konan.properties does not require",
            "macos_arm64: konan.properties requires lldb-5-macos, which rules_kotlin does not stage",
        ],
        check_bundle_against_properties(properties, "macos_arm64", views),
    )

    return unittest.end(env)

def _cross_check_needs_the_host_distribution_test(ctx):
    """A bundle checked against another host's distribution reports the LLVM variant that one expects."""
    env = unittest.begin(ctx)

    macos = parse_konan_properties(_KONAN_PROPERTIES_DEFAULT["macos-aarch64"])
    views = kotlin_native_bundle("linux-x86_64", ["linux_arm64"]).views
    asserts.equals(
        env,
        [
            "linux_arm64: konan.properties requires %s, which rules_kotlin does not stage" % _LLVM_LINUX_DEV,
            "linux_arm64: rules_kotlin stages %s, which konan.properties does not require" % _LLVM_LINUX,
        ],
        check_bundle_against_properties(macos, "linux_x64", views),
    )

    return unittest.end(env)

def _bundle_stages_the_requested_targets_test(ctx):
    """A bundle holds the requested targets' dependencies, plus the host ones if any target is requested."""
    env = unittest.begin(ctx)

    ios = kotlin_native_bundle("macos-aarch64", ["ios_arm64"])
    asserts.equals(env, [_LIBFFI_MACOS, _LLVM_MACOS], sorted(ios.archives.keys()))
    asserts.equals(env, {"ios_arm64": [_LIBFFI_MACOS, _LLVM_MACOS]}, ios.views)
    asserts.equals(env, ["ios_simulator_arm64", "linux_arm64", "linux_x64", "macos_arm64"], ios.unstaged)

    linux = kotlin_native_bundle("linux-x86_64", ["ios_arm64"])
    asserts.equals(env, {}, linux.archives)
    asserts.equals(env, {}, linux.views)
    asserts.equals(env, ["linux_arm64", "linux_x64"], linux.unstaged)

    example = kotlin_native_bundle("macos-aarch64", ["linux_x64", "macos_arm64"])
    asserts.equals(env, [_LIBFFI_MACOS, _LLDB_MACOS, _LLVM_MACOS, _GCC_X86_64], sorted(example.archives.keys()))
    asserts.equals(env, [_LIBFFI_MACOS, _LLVM_MACOS, _GCC_X86_64], example.views["linux_x64"])
    asserts.equals(env, [_LIBFFI_MACOS, _LLDB_MACOS, _LLVM_MACOS], example.views["macos_arm64"])
    for name, archive in example.archives.items():
        asserts.equals(env, list(KOTLIN_NATIVE_ARCHIVES[name]), archive, name)

    return unittest.end(env)

def _bundle_stages_the_llvm_of_the_release_test(ctx):
    """A bundle of the pinned release holds its LLVM; one of an unpinned release holds none."""
    env = unittest.begin(ctx)

    ios = kotlin_native_bundle("macos-aarch64", ["ios_arm64", "ios_simulator_arm64"], KOTLIN_NATIVE_VERSION)
    asserts.equals(env, [_LIBFFI_MACOS, _LLVM_MACOS], sorted(ios.archives.keys()))
    asserts.equals(
        env,
        {"ios_arm64": [_LIBFFI_MACOS, _LLVM_MACOS], "ios_simulator_arm64": [_LIBFFI_MACOS, _LLVM_MACOS]},
        ios.views,
    )
    asserts.equals(env, ["linux_arm64", "linux_x64", "macos_arm64"], ios.unstaged)
    asserts.equals(env, list(KOTLIN_NATIVE_ARCHIVES[_LLVM_MACOS]), ios.archives[_LLVM_MACOS])

    unpinned = kotlin_native_bundle("macos-aarch64", ["ios_arm64"], _UNPINNED_RELEASE)
    asserts.equals(env, [_LIBFFI_MACOS], sorted(unpinned.archives.keys()))
    asserts.equals(env, {"ios_arm64": [_LIBFFI_MACOS]}, unpinned.views)

    # Without targets, no release downloads anything.
    asserts.equals(env, {}, kotlin_native_bundle("macos-aarch64", [], _UNPINNED_RELEASE).archives)

    return unittest.end(env)

def _bundle_stages_every_target_by_default_test(ctx):
    """With the default targets, every target of every exec host links."""
    env = unittest.begin(ctx)

    targets = collect_kotlin_native_config([]).targets
    for key, host in EXEC_HOSTS.items():
        bundle = kotlin_native_bundle(key, targets)
        asserts.equals(env, host.targets, sorted(bundle.views.keys()), key)
        asserts.equals(env, [], bundle.unstaged, key)

    return unittest.end(env)

def _config_defaults_test(ctx):
    """Without tags, the extension provides the pinned release and stages every konan target."""
    env = unittest.begin(ctx)

    config = collect_kotlin_native_config([_native_module("root", True), _native_module("dependency", False)])
    asserts.equals(env, KOTLIN_NATIVE_VERSION, config.version)
    asserts.equals(env, KOTLIN_NATIVE_PREBUILT[KOTLIN_NATIVE_VERSION], config.sha256)
    asserts.equals(env, kotlin_native_btapi(KOTLIN_NATIVE_VERSION, {}), config.btapi)
    asserts.equals(env, sorted(KONAN_TARGETS.keys()), config.targets)

    return unittest.end(env)

def _config_reads_the_btapi_checksums_test(ctx):
    """The btapi_sha256 of the root tag gives its release a Build Tools API runtime, a release or a dev build."""
    env = unittest.begin(ctx)

    config = collect_kotlin_native_config([
        _native_module("root", True, version = [_version_tag(_UNPINNED_DEV_BUILD, btapi_sha256 = _BTAPI_TAG)]),
    ])
    asserts.equals(env, kotlin_native_btapi(_UNPINNED_DEV_BUILD, _BTAPI_TAG), config.btapi)
    for artifact, sha256 in _BTAPI_TAG.items():
        asserts.equals(env, sha256, config.btapi[artifact].sha256, artifact)

    config = collect_kotlin_native_config([
        _native_module("root", True, version = [_version_tag(_UNPINNED_RELEASE, btapi_sha256 = _BTAPI_TAG)]),
    ])
    asserts.equals(env, kotlin_native_btapi(_UNPINNED_RELEASE, _BTAPI_TAG), config.btapi)
    asserts.equals(env, _BTAPI_TAG, kotlin_native_btapi_runtime(config.btapi).sha256)

    return unittest.end(env)

def _config_reads_the_root_tags_test(ctx):
    """The root module's tags pick the release, its checksums and the targets to stage."""
    env = unittest.begin(ctx)

    config = collect_kotlin_native_config([
        _native_module(
            "root",
            True,
            version = [_version_tag(_UNPINNED_RELEASE, sha256 = {"macos-aarch64": "abc"}, btapi_sha256 = _BTAPI_TAG)],
            targets = [struct(targets = ["macos_arm64", "linux_x64", "linux_x64"])],
        ),
        _native_module("dependency", False),
    ])
    asserts.equals(env, _UNPINNED_RELEASE, config.version)
    asserts.equals(env, {"linux-x86_64": "", "macos-aarch64": "abc"}, config.sha256)
    asserts.equals(env, ["linux_x64", "macos_arm64"], config.targets)

    dist = kotlin_native_distribution("macos-aarch64", config.version, config.sha256["macos-aarch64"])
    asserts.equals(
        env,
        ["https://github.com/JetBrains/kotlin/releases/download/v9.9.0/kotlin-native-prebuilt-macos-aarch64-9.9.0.tar.gz"],
        dist.urls,
    )
    asserts.equals(env, "abc", dist.sha256)
    asserts.equals(env, "kotlin-native-prebuilt-macos-aarch64-9.9.0", dist.strip_prefix)

    return unittest.end(env)

def _config_keeps_the_pinned_checksums_test(ctx):
    """A version tag for the pinned release keeps the pinned checksums it does not override."""
    env = unittest.begin(ctx)

    config = collect_kotlin_native_config([
        _native_module("root", True, version = [_version_tag(KOTLIN_NATIVE_VERSION)]),
    ])
    asserts.equals(env, KOTLIN_NATIVE_PREBUILT[KOTLIN_NATIVE_VERSION], config.sha256)
    asserts.equals(env, KOTLIN_NATIVE_PREBUILT[KOTLIN_NATIVE_VERSION], kotlin_native_prebuilt_sha256(KOTLIN_NATIVE_VERSION))
    for key in EXEC_HOSTS:
        asserts.equals(env, 64, len(config.sha256[key]), key)
        dist = kotlin_native_distribution(key, config.version, config.sha256[key])
        asserts.equals(env, KOTLIN_NATIVE_PREBUILT[KOTLIN_NATIVE_VERSION][key], dist.sha256, key)

    # A checksum of the tag wins over the pinned one of its host only.
    config = collect_kotlin_native_config([
        _native_module("root", True, version = [_version_tag(KOTLIN_NATIVE_VERSION, sha256 = {"macos-aarch64": "abc"})]),
    ])
    asserts.equals(
        env,
        {"linux-x86_64": KOTLIN_NATIVE_PREBUILT[KOTLIN_NATIVE_VERSION]["linux-x86_64"], "macos-aarch64": "abc"},
        config.sha256,
    )

    return unittest.end(env)

def _config_leaves_an_unpinned_release_unverified_test(ctx):
    """A version tag naming a release without pinned checksums and giving none for its distribution downloads it unverified."""
    env = unittest.begin(ctx)

    config = collect_kotlin_native_config([
        _native_module("root", True, version = [_version_tag(_UNPINNED_RELEASE, btapi_sha256 = _BTAPI_TAG)]),
    ])
    asserts.equals(env, _UNPINNED_RELEASE, config.version)
    asserts.equals(env, {key: "" for key in EXEC_HOSTS}, config.sha256)
    asserts.equals(env, {key: "" for key in EXEC_HOSTS}, kotlin_native_prebuilt_sha256(_UNPINNED_RELEASE))

    return unittest.end(env)

def _config_stages_no_target_on_request_test(ctx):
    """An empty targets tag stages no link bundle, for builds that only compile klibs."""
    env = unittest.begin(ctx)

    config = collect_kotlin_native_config([_native_module("root", True, targets = [struct(targets = [])])])
    asserts.equals(env, [], config.targets)
    for key, host in EXEC_HOSTS.items():
        bundle = kotlin_native_bundle(key, config.targets)
        asserts.equals(env, {}, bundle.archives, key)
        asserts.equals(env, host.targets, bundle.unstaged, key)

    return unittest.end(env)

def _compiler_build_file_declares_the_trees_test(ctx):
    """The distribution BUILD file exposes konan/, the stdlib and each target's platform libraries and system caches."""
    env = unittest.begin(ctx)

    build_file = kotlin_native_compiler_build_file(["linux_arm64", "linux_x64"])
    for expected in [
        'exports_files(["konan/konan.properties"])',
        'srcs = glob(["konan/**", "klib/common/stdlib/**", "klib/platform/linux_arm64/**", "klib/platform/linux_x64/**"])',
        'name = "konan"',
        'path = "klib/common/stdlib"',
        'name = "platform_linux_arm64"',
        'path = "klib/platform/linux_x64"',
        'name = "system_cache_linux_arm64"',
        '["klib/cache/linux_x64-gSTATIC-system/**"]',
        'name = "optimized_system_cache_linux_arm64"',
        '["klib/cache/linux_x64-optSTATIC-system/**"]',
    ]:
        asserts.true(env, expected in build_file, expected)

    # Each system cache of a target is a filegroup apart from the tree, empty without the directory.
    asserts.equals(env, 4, build_file.count("allow_empty = True"))
    for excluded in ['"bin/**"', '"klib/cache/**"', "macos_arm64"]:
        asserts.false(env, excluded in build_file, excluded)

    return unittest.end(env)

def _deps_build_file_declares_a_view_per_target_test(ctx):
    """The bundle BUILD file has a directory per archive and a view per target of its host."""
    env = unittest.begin(ctx)

    bundle = kotlin_native_bundle("macos-aarch64", ["linux_x64", "macos_arm64"])
    build_file = kotlin_native_deps_build_file(bundle.views, bundle.unstaged)
    asserts.true(env, '"kt_native_deps_view")' in build_file, build_file)
    asserts.true(env, 'name = "root"' in build_file, build_file)
    for name in bundle.archives:
        asserts.true(env, 'path = "dependencies/%s"' % name in build_file, name)
    for target in EXEC_HOSTS["macos-aarch64"].targets:
        asserts.true(env, 'name = "%s"' % target in build_file, target)
    asserts.true(
        env,
        'deps = [":%s", ":%s", ":%s"]' % (_LIBFFI_MACOS, _LLDB_MACOS, _LLVM_MACOS) in build_file,
        build_file,
    )
    asserts.equals(env, len(bundle.unstaged), build_file.count("staged = False"))

    nothing = kotlin_native_deps_build_file({}, ["linux_arm64", "linux_x64"])
    asserts.false(env, 'name = "root"' in nothing, nothing)
    asserts.equals(env, 2, nothing.count("staged = False"))

    return unittest.end(env)

exec_hosts_build_known_targets_test = unittest.make(_exec_hosts_build_known_targets_test)
every_target_has_an_exec_host_test = unittest.make(_every_target_has_an_exec_host_test)
cache_host_does_not_depend_on_the_exec_host_test = unittest.make(_cache_host_does_not_depend_on_the_exec_host_test)
apple_targets_only_on_macos_test = unittest.make(_apple_targets_only_on_macos_test)
only_apple_platforms_carry_the_apple_vendor_test = unittest.make(_only_apple_platforms_carry_the_apple_vendor_test)
ios_platforms_match_apple_support_test = unittest.make(_ios_platforms_match_apple_support_test)
apple_support_platforms_satisfy_the_targets_test = unittest.make(_apple_support_platforms_satisfy_the_targets_test)
tables_belong_to_the_default_release_test = unittest.make(_tables_belong_to_the_default_release_test)
deps_cover_every_exec_host_target_test = unittest.make(_deps_cover_every_exec_host_target_test)
llvm_follows_the_release_test = unittest.make(_llvm_follows_the_release_test)
archives_are_pinned_test = unittest.make(_archives_are_pinned_test)
distribution_follows_the_version_kind_test = unittest.make(_distribution_follows_the_version_kind_test)
btapi_follows_the_release_test = unittest.make(_btapi_follows_the_release_test)
btapi_tag_problems_test = unittest.make(_btapi_tag_problems_test)
btapi_is_required_test = unittest.make(_btapi_is_required_test)
btapi_runtime_holds_the_implementation_test = unittest.make(_btapi_runtime_holds_the_implementation_test)
btapi_build_file_declares_the_runtime_test = unittest.make(_btapi_build_file_declares_the_runtime_test)
parser_follows_java_properties_test = unittest.make(_parser_follows_java_properties_test)
parser_reads_konan_properties_test = unittest.make(_parser_reads_konan_properties_test)
link_dependencies_resolve_references_test = unittest.make(_link_dependencies_resolve_references_test)
link_dependencies_add_the_emulator_test = unittest.make(_link_dependencies_add_the_emulator_test)
link_dependencies_match_the_table_test = unittest.make(_link_dependencies_match_the_table_test)
cross_check_accepts_the_bundles_test = unittest.make(_cross_check_accepts_the_bundles_test)
cross_check_reports_differences_test = unittest.make(_cross_check_reports_differences_test)
cross_check_needs_the_host_distribution_test = unittest.make(_cross_check_needs_the_host_distribution_test)
cross_check_rejects_the_llvm_of_another_release_test = unittest.make(_cross_check_rejects_the_llvm_of_another_release_test)
bundle_stages_the_requested_targets_test = unittest.make(_bundle_stages_the_requested_targets_test)
bundle_stages_the_llvm_of_the_release_test = unittest.make(_bundle_stages_the_llvm_of_the_release_test)
bundle_stages_every_target_by_default_test = unittest.make(_bundle_stages_every_target_by_default_test)
config_defaults_test = unittest.make(_config_defaults_test)
config_reads_the_btapi_checksums_test = unittest.make(_config_reads_the_btapi_checksums_test)
config_reads_the_root_tags_test = unittest.make(_config_reads_the_root_tags_test)
config_keeps_the_pinned_checksums_test = unittest.make(_config_keeps_the_pinned_checksums_test)
config_leaves_an_unpinned_release_unverified_test = unittest.make(_config_leaves_an_unpinned_release_unverified_test)
config_stages_no_target_on_request_test = unittest.make(_config_stages_no_target_on_request_test)
compiler_build_file_declares_the_trees_test = unittest.make(_compiler_build_file_declares_the_trees_test)
deps_build_file_declares_a_view_per_target_test = unittest.make(_deps_build_file_declares_a_view_per_target_test)

def native_repositories_test_suite(name):
    unittest.suite(
        name,
        exec_hosts_build_known_targets_test,
        every_target_has_an_exec_host_test,
        cache_host_does_not_depend_on_the_exec_host_test,
        apple_targets_only_on_macos_test,
        only_apple_platforms_carry_the_apple_vendor_test,
        ios_platforms_match_apple_support_test,
        apple_support_platforms_satisfy_the_targets_test,
        tables_belong_to_the_default_release_test,
        deps_cover_every_exec_host_target_test,
        llvm_follows_the_release_test,
        archives_are_pinned_test,
        distribution_follows_the_version_kind_test,
        btapi_follows_the_release_test,
        btapi_tag_problems_test,
        btapi_is_required_test,
        btapi_runtime_holds_the_implementation_test,
        btapi_build_file_declares_the_runtime_test,
        parser_follows_java_properties_test,
        parser_reads_konan_properties_test,
        link_dependencies_resolve_references_test,
        link_dependencies_add_the_emulator_test,
        link_dependencies_match_the_table_test,
        cross_check_accepts_the_bundles_test,
        cross_check_reports_differences_test,
        cross_check_needs_the_host_distribution_test,
        cross_check_rejects_the_llvm_of_another_release_test,
        bundle_stages_the_requested_targets_test,
        bundle_stages_the_llvm_of_the_release_test,
        bundle_stages_every_target_by_default_test,
        config_defaults_test,
        config_reads_the_btapi_checksums_test,
        config_reads_the_root_tags_test,
        config_keeps_the_pinned_checksums_test,
        config_leaves_an_unpinned_release_unverified_test,
        config_stages_no_target_on_request_test,
        compiler_build_file_declares_the_trees_test,
        deps_build_file_declares_a_view_per_target_test,
    )
