# Kotlin Multiplatform dependencies

Experimental. The `kmp_maven` module extension is the Bazel counterpart of the dependencies of the
`commonMain` source set of a Kotlin Gradle build: Maven libraries that the common code of a
[`kt_multiplatform_library`](../kotlin/kmp.bzl) uses, and that each platform compiles against in
its own variant, the klib of a konan target for the Kotlin/Native rules and the jar or aar for the
JVM and Android rules. [`examples/kmp`](../examples/kmp) uses it for `kotlinx-coroutines-core`.

The libraries are resolved once, by
[bazel-kmp-resolver](https://github.com/JetBrains/bazel-kmp-resolver), on the machine of whoever
changes the dependencies. The extension returns the result to Bazel as *facts*, which Bazel keeps in
`MODULE.bazel.lock`, with every artifact by URL and integrity. Commit that lockfile: a build from a
checkout that has it needs neither the resolver nor Maven metadata, and downloads only the artifacts
of the platforms it builds for. There is no other lockfile, and no command of its own: the lockfile
is updated as for any change of `MODULE.bazel`, with `bazel mod deps --lockfile_mode=update`.

Facts need Bazel 8.5 or newer.

## Declaring the dependencies

In the `MODULE.bazel` of the root module:

```starlark
kmp_maven = use_extension("@rules_kotlin//src/main/starlark/core/repositories:kmp_maven.bzl", "kmp_maven")
kmp_maven.install(
    name = "kmp_maven",
    artifacts = ["org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2"],
)
use_repo(kmp_maven, "kmp_maven")
```

| Attribute       | Content                                                                                                                                                                                                      |
|-----------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `name`          | The hub repository of the libraries, to `use_repo`. Each install has its own name, and is resolved on its own.                                                                                               |
| `artifacts`     | The Maven coordinates, `group:artifact:version`.                                                                                                                                                             |
| `repositories`  | The Maven repositories, in the order the artifacts are looked up in; `https://repo1.maven.org/maven2` by default. Add `https://dl.google.com/dl/android/maven2` for AndroidX libraries.                        |
| `platforms`     | The platforms to resolve the artifacts for: `jvm`, `android` and the konan targets of `@rules_kotlin//kotlin/native/platforms` (`ios_arm64`, `ios_simulator_arm64`, `linux_arm64`, `linux_x64`, `macos_arm64`); all of them by default. |
| `substitutions` | Libraries resolved in place of other libraries, `group:artifact=group:artifact:version`: the second library, with its own dependencies, replaces the first wherever the graph asks for it. It forces no version: the resolver rejects a substitution of a library by a version of itself. A version is raised among the `artifacts`: see [conflicting libraries](#conflicting-libraries). |
| `extra_dependencies` | Dependencies the published metadata of a library omits, `{"group:artifact": ["group:artifact", ...]}`. Each is a dep of every variant of the library, for its platform, as the dependencies of the metadata are, and must be a resolved library (an artifact of the install or a dependency of one). The dexing of an `android_binary` desugars each library against its own dependencies and fails on a type they lack, e.g. a Compose type used by a Markdown renderer that does not declare Compose. |
| `excluded_artifacts` | Resolved libraries the hub leaves out, `group:artifact` each, as the `exclude` of a Gradle configuration: the library has no targets and the variants of the other libraries have no dep on it. E.g. `net.java.dev.jna:jna-jpms`, which the natives of vlcj depend on and which carries the packages of the `jna` other libraries depend on: shipping both leaves the winner to the classpath order. Not an input of the resolver, like `extra_dependencies`; the library must be a resolved one. |
| `ignore_published_checksums` | Libraries whose artifacts do not match the checksums their repository publishes, `group:artifact:version` of the exact library (the platform-specific variant of a KMP library, e.g. `me.tatarka.inject:kotlin-inject-runtime-iosarm64:0.9.0`, not its umbrella). The resolver ignores the mismatch of these libraries only, and records the sha256 of the content it downloads as the integrity of their artifacts, which Bazel verifies every download against. Every other library keeps failing on a mismatch. |
| `fetch_sources` | Whether to download the sources jars, as the `srcjar` of the JVM and Android imports; `False` by default.                                                                                                    |

Then depend on the alias of a library, `@<name>//:<group>_<artifact>` with every character but
letters and digits replaced by `_`, from any Kotlin rule. A multiplatform library lists it once in
the `deps` of the macro when the common code uses it, or in the deps of the group or the platform
whose sources use it, e.g. `deps_apple` or `deps_jvm`: a fragment has no deps of its own, and each
platform compiles the sources it shares against the deps of its lineage, from those of the macro
down to its own, in which the alias is the variant of the platform:

```starlark
COROUTINES = "@kmp_maven//:org_jetbrains_kotlinx_kotlinx_coroutines_core"

kt_multiplatform_library(
    name = "shared",
    srcs = ["common/Greeting.kt"],
    platforms = ["jvm", "linux_x64"],
    srcs_jvm = ["jvm/Platform.jvm.kt"],
    srcs_linux = ["linux/Platform.linux.kt"],
    deps = [COROUTINES],
)
```

The alias is the JVM variant for `shared_jvm`, a `kt_jvm_test` or any other JVM target, the Android
variant for an Android target, and the klib of the konan target for `shared_native` or any other
Kotlin/Native target: see [the generated targets](#the-generated-targets).

## Resolving into the lockfile

After adding an install, or changing its artifacts, repositories, platforms, substitutions or
ignored published checksums, update the lockfile and commit it:

```shell
bazel mod deps --lockfile_mode=update
```

The extension then finds no facts for the new inputs in `MODULE.bazel.lock`, so it downloads the
resolver, runs `bazel-kmp-resolver generate-bazel-manifest` with the inputs of the install, and
returns the resolved libraries to Bazel, which writes them into the lockfile. Any later evaluation,
on this machine or on a checkout of the commit, finds the facts and runs nothing: no resolver is
downloaded, and no Maven metadata is read.

`extra_dependencies`, `excluded_artifacts` and `fetch_sources` are no inputs of the resolver: the
hub applies them to the resolved libraries, so changing them resolves nothing and leaves the
lockfile as it is. The libraries they name must be resolved ones.

### A stale lockfile

By default (`--lockfile_mode=update`), any Bazel command updates the lockfile on the way: a build
after a change of the install resolves again, and leaves a modified `MODULE.bazel.lock` to commit.
To have Bazel fail instead, so that a lockfile is only ever updated on purpose and CI rejects a
change committed without its lockfile, set the mode in `.bazelrc`, or on the command line of CI:

```
common --lockfile_mode=error
```

A build with a stale lockfile then fails with the command to run:

```
ERROR: MODULE.bazel.lock is no longer up-to-date because the extension '@@rules_kotlin+//src/main/starlark/core/repositories:kmp_maven.bzl%kmp_maven' has changed its facts: {...} != {...}. Please run `bazel mod deps --lockfile_mode=update` to update your lockfile.
```

Bazel prints the new and the old facts in full in that message, which ends with the command. In
this mode the extension still resolves before Bazel compares the facts, so the failing command
takes the time of a resolution, which the cache of the resolver shortens for the update that
follows.

The lockfile is stale for an install when:

- an input of the resolver differs from the one the facts record;
- the release of the resolver differs: after an upgrade of rules_kotlin that pins another one, or
  with another `kmp_maven.resolver`;
- its libraries are not the ones that were resolved together, as a merge of two branches that both
  changed the install can leave them. The facts carry a digest of the libraries for this.

With `--lockfile_mode=off`, Bazel gives the extension no facts and stores none, so every Bazel
server resolves again: keep the lockfile on.

To resolve again without changing the install, e.g. after a repository republished a library,
delete `MODULE.bazel.lock`, or the facts of the extension in it, and update.

### What the lockfile holds

Under `facts`, for the extension `...kmp_maven.bzl%kmp_maven`, and sorted by key:

| Fact                        | Content                                                                                                                                                              |
|-----------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `<name>`                    | `resolver`, the release that resolved the install; `inputs`, the normalized inputs, named after the attributes of the install; `libraries`, the IDs of the resolved libraries; `digest`, a digest of them. |
| `<name> <group:artifact:version>` | The variants of a resolved library, as [the manifest of the resolver](https://github.com/avan1235/bazel-kmp-resolver/blob/0.5.0/docs/manifest.md) lists them: per platform, its artifacts with their URLs and `integrity`, and its dependencies. |

A change of the dependencies shows in a review as the libraries, URLs and checksums that changed.
The facts hold nothing of the machine or the user that resolved them: no path and no credentials.
`examples/kmp` and `examples/kmp_app` commit their lockfiles. They leave the lockfile mode at its
default: their integration tests build them against the release archive of rules_kotlin, whose
module graph is not the one their lockfiles record for the checkout.

The lockfile has the format of the Bazel version that wrote it. A Bazel with another format does
not read it: Bazel 8 fails on a lockfile of Bazel 9 with `--lockfile_mode=error`, and otherwise
writes its own and resolves again. So pin the version in `.bazelversion`.

### The resolver binary

Only a resolution needs the resolver. The extension downloads the release asset of the host
(`bazel-kmp-resolver-linux-x64`, `-linux-arm64`, `-macos-x64`, `-macos-arm64` or
`-windows-x64.exe`) of the release rules_kotlin pins,
[0.5.0](https://github.com/avan1235/bazel-kmp-resolver/releases/tag/0.5.0), and checks it against
its sha256. Nothing needs to be set. rules_kotlin and the resolver are upgraded together, so the
manifest of the resolver has no schema version. Another release is pinned in the root module with
the sha256 of its assets:

```starlark
kmp_maven.resolver(
    version = "<version>",
    sha256 = {
        "linux-x64": "...",
        "macos-arm64": "...",
    },
)
```

The checksums of the tag override those rules_kotlin pins for the same version. A host without an
asset or a checksum cannot resolve, and the extension fails with what is missing; a build with an
up-to-date lockfile never needs the resolver.

The resolver caches the Maven metadata and artifacts it downloads under
`${XDG_CACHE_HOME:-~/.cache}/rules_kotlin/bazel-kmp-resolver`, `%LOCALAPPDATA%` on Windows. A
resolution gets an hour. When it fails, the extension fails with the error of the resolver.

### Private repositories

A resolution authenticates the way the downloads of Bazel do, and no credential is declared in
`MODULE.bazel` or stored in the lockfile:

- **netrc**: the login and password of the host of a repository of the install, from the file of
  `NETRC` or `~/.netrc`, are sent as basic authentication with the requests of that repository.
- **Credential helper**: `KMP_MAVEN_CREDENTIAL_HELPER` names a
  [Bazel credential helper](https://github.com/EngFlow/credential-helper-spec) as `[scope=]path`,
  like `--credential_helper`, with an absolute path or a name on the `PATH`. Set it in the
  environment, or with `--repo_env=KMP_MAVEN_CREDENTIAL_HELPER=...`. A host the helper applies to is
  authenticated by the helper alone; a token without login takes a helper.

Builds download the artifacts with the credentials of the netrc file.

### Downloads

A build fetches the repository of a Maven module, `<name>__<group>_<artifact>_<version>`, the first
time it builds a target that uses it, downloading its files from their URLs, checked against their
`integrity`, with the credentials of the netrc file for private repositories. A Linux build of
`examples/kmp` downloads the Linux klibs and the JVM jars, and no Apple klib.

## The generated targets

Per resolved library, with `<lib>` its name, the group:artifact with every character but
letters and digits replaced by `_`, e.g. `org_jetbrains_kotlinx_kotlinx_coroutines_core`:

| Target                      | Content                                                                                                                                                                                  |
|-----------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `<lib>`                     | The alias of the library: `<lib>.native` for the Kotlin/Native rules, `<lib>.android` for an Android consumer (`@rules_kotlin//kotlin/settings:android`), `<lib>.jvm` otherwise; `<lib>.jvm` alone for a JVM library. |
| `<lib>.native`              | The alias of the klibs of the library: `<lib>.<t>` on `@rules_kotlin//kotlin/native/platforms:native_<t>`.                                                                                |
| `<lib>.<t>`                 | A `kt_klib_import` of the klib of konan target `<t>`, which exports the libraries the library exposes, and depends on its cinterop klibs and its other dependencies of `<t>`.             |
| `<lib>.<t>.cinterop_<n>`    | A `kt_klib_import` of the cinterop klib at position `<n>` (from 0) of the library for `<t>`, which binds a C library it uses.                                                              |
| `<lib>.android`             | An `aar_import` of the Android library, or a `kt_jvm_import` of its jar, with its dependencies of Android; an `android_library` exporting its dependencies of Android when the variant has no artifact (see below). |
| `<lib>.jvm`                 | A `kt_jvm_import` of the JVM jar of the library, with its dependencies of the JVM; a `kt_jvm_library` exporting its dependencies of the JVM when the variant has no artifact (see below). |

The targets of the variants are `<lib>.<platform>`, with a `.` the name of a library never
contains, so that a library whose artifact ends in `-android` or `-jvm` keeps its own alias: the
platform artifact of an AndroidX multiplatform library is one when a POM-only library depends on
it, e.g. `androidx.datastore:datastore-preferences-android`
(`androidx_datastore_datastore_preferences_android`) next to `androidx.datastore:datastore-preferences`
(whose Android variant is `androidx_datastore_datastore_preferences.android`).

The alias fails with the library, the platforms it was resolved for and the install when it has no
variant for its consumer, e.g. a Kotlin/Native target of a konan target missing from `platforms`,
or a JVM target of a library without JVM variant. `bazel query @kmp_maven//:all` lists the targets.

A library can publish a variant without artifact, which only declares dependencies: the Android
variants of the JetBrains Compose libraries (`org.jetbrains.compose.runtime:runtime`, …) redirect to
the AndroidX Compose ones (`androidx.compose.runtime:runtime`, …), and a POM-only library aggregates
others. The resolver records such a variant as a `redirect`, and its target is an `android_library`
or a `kt_jvm_library` without sources that exports the libraries it stands for, so that a consumer
of `@kmp_maven//:org_jetbrains_compose_runtime_runtime` on Android gets the AndroidX AARs, and the
JVM jar of the JetBrains library otherwise. An `android_library` has no runtime-only dependencies,
so the Android target exports every dependency of the variant; the `kt_jvm_library` keeps the
runtime-only ones in its `runtime_deps`. The `exports` of an `aar_import` can only be
imports (`aar_import`, `java_import`, `kt_jvm_import`), so an `aar_import` exporting a redirect
exports the imports the redirect stands for instead (following redirects to redirects), e.g. the
Android target of Coil's `coil-compose-core` exports `androidx_compose_foundation_foundation.android`
rather than `org_jetbrains_compose_foundation_foundation.android`; its `deps` keep the redirect.

## The Kotlin platform type

`--@rules_kotlin//kotlin/settings:kotlin_platform_type`, `jvm` or `native`, is the Bazel form of
the Gradle attribute `org.jetbrains.kotlin.platform.type`. It is `jvm` by default, which the JVM and
Android rules leave as it is, and the Kotlin/Native rules (`kt_native_library`, `kt_native_binary`,
`kt_native_test`, `kt_native_framework`, `kt_klib_import`) set it to `native` for themselves and
their deps with a rule transition. A `select()` tells a Kotlin/Native consumer from a JVM one with
the config_settings of `@rules_kotlin//kotlin/native/platforms`:

| config_setting | Matches                                                                                                    |
|----------------|------------------------------------------------------------------------------------------------------------|
| `native`       | The Kotlin/Native rules and their deps, whatever their konan target.                                       |
| `native_<t>`   | The Kotlin/Native rules building for konan target `<t>`, and their deps.                                   |
| `is_<t>`       | Any target built for the platform of `<t>`: the OS and CPU of a host of `<t>` included, JVM targets too.   |

Among the JVM and Android rules, `@rules_kotlin//kotlin/settings:android` tells an Android consumer
from a JVM one. It matches where the platform type is `jvm` and either holds:

- the platform is an Android one (`@platforms//os:android`), as for the deps of an `android_binary`
  built with `--android_platforms`;
- the host hybrid mode of rules_android is on
  (`@rules_android//rules/flags:android_host_hybrid_mode`, rules_android 0.8.0 and newer), which the
  rules of `android_local_test` and `kt_android_local_test` set for the test and its deps: a local
  test builds for the host platform.

It never matches together with `native`, so the two can be keys of one `select()`. The tools of a
compilation, `kt_compiler_plugin`, `kt_plugin_cfg` and `kt_ksp_plugin`, match neither: their rules
reset the platform type and the hybrid mode for themselves and their deps, so a tool of an Android
or a Kotlin/Native target gets the JVM variants, in the configuration of a tool of a JVM target.
On Bazel 7 and 8, which keep both settings in the exec configuration, a tool of another rule, e.g.
a `java_plugin` annotation processor of an Android local test, still matches the condition of its
consumer: give it the JVM variant by its own label, e.g. `@kmp_maven//:<lib>.jvm`.

A dependency that differs per platform, written by hand, selects on `native` between its klibs and
its other variants, on `android` for its Android variant, and on `native_<t>` among its klibs, as
the aliases of `kmp_maven` do:

```starlark
alias(
    name = "sqlite",
    actual = select({
        "@rules_kotlin//kotlin/native/platforms:native": ":sqlite_native",
        "@rules_kotlin//kotlin/settings:android": ":sqlite_android",
        "//conditions:default": ":sqlite_jvm",
    }),
)

alias(
    name = "sqlite_native",
    actual = select(
        {
            "@rules_kotlin//kotlin/native/platforms:native_linux_x64": ":sqlite_linux_x64",
            "@rules_kotlin//kotlin/native/platforms:native_macos_arm64": ":sqlite_macos_arm64",
        },
        no_match_error = "sqlite has no klib for this konan target",
    ),
)
```

A single `select()` with the `native_<t>` keys next to the default would give a Kotlin/Native
consumer of another konan target the JVM library, which fails on its providers. The alias of a
`kt_multiplatform_library` selects its native library on `native` for the same reason: that library
builds for every konan target it lists and is incompatible with the others.

`is_<t>` is no such key: a Linux x86_64 or macOS arm64 host platform matches `is_linux_x64` or
`is_macos_arm64`, so a JVM target built for the host would get the klib. Nor is
`@platforms//os:android` the key of the Android variant: an Android local test builds for the host
platform and would get the JVM one.

## Importing a klib by hand

`kt_klib_import` (`@rules_kotlin//kotlin:native.bzl`) makes a prebuilt klib of a konan target, e.g.
one pinned with `http_file`, a dependency of the Kotlin/Native rules, which compile against it and
link it like the klib of a `kt_native_library`:

```starlark
load("@rules_kotlin//kotlin:native.bzl", "kt_klib_import")

kt_klib_import(
    name = "foo_linux_x64",
    klib = "@foo_linux_x64_klib//file",  # an http_file with downloaded_file_path = "foo-linuxx64-1.0.klib"
    konan_target = "linux_x64",
    deps = [":foo_linux_x64_cinterop"],  # klibs it depends on, linked with it
    exports = [":bar_linux_x64"],  # klibs its consumers also compile against
)
```

Its deps and exports are klibs of the same konan target, and so are its consumers: a mismatch fails
the analysis, as for `kt_native_library`.

## Conflicting libraries

Two conflicts look alike and have different remedies. The attributes and their formats are
described in [Declaring the dependencies](#declaring-the-dependencies).

**Two libraries with the same declarations.** When two Maven klibs of different libraries bring the
same declarations, do not rely on Kotlin/Native link order to choose the implementation: a link
fails on them by default (see [duplicate declarations](kmp.md#duplicate-declarations)). Resolve the
graph in the root module's `kmp_maven.install`: use `excluded_artifacts` to leave an unwanted
library out, or `substitutions` to replace it by the library that should remain.

**Two versions of one library.** An install resolves each library to one version, the highest one
its graph asks for, as Gradle does, and reports nothing when the `artifacts` name two.

- To raise a version, list the higher one among the `artifacts`: with
  `org.jetbrains.kotlin:kotlin-stdlib:2.4.21` next to `kotlinx-coroutines-core:1.10.2`, the install
  resolves `kotlin-stdlib` to 2.4.21 instead of 2.1.0. A lower version among the `artifacts` changes
  nothing, and nothing forces one.
- `substitutions` chooses no version. The resolver rejects `g:a=g:a:<version>`: `substitutes a
  library by another version of itself, which is not supported`.
- First-party sources compile against the version the install resolves, and fail to compile on a
  declaration that only a lower one has. A published library compiled against a lower version
  gets the higher one too, as with Gradle, and a declaration it calls that only the lower version
  has fails when the program calls it: `NoSuchMethodError` on the JVM. Kotlin/Native reports the
  unresolved use at link time by default; with partial linkage set to `warning`, it can still throw
  `IrLinkageError` at runtime (see [partial linkage](kmp.md#partial-linkage)).

**Two installs.** Each install is resolved on its own and imports its libraries into repositories
of its own, so two installs can resolve one library to two versions, and import the same version
twice. Their libraries cannot meet in one Kotlin/Native link: two klibs of one library have one
`unique_name`, and konanc fails with `The same 'unique_name=<name>' found in more than one
library` in the first compilation or link that gets both, also when both installs resolved the
same version of it. Take every library of a link, through all of its deps, from one install. The
launcher of the Kotlin/Native actions names these remedies after the error; the konanc option that
error names is none of them (see [Options, data and inputs](kmp.md#options-data-and-inputs)).

The class path of a JVM or Android target is not checked. A target above two installs builds with
the jars of both versions on it, the classes of the library come from the jar that is first in
the order of the `deps`, and a call of a declaration that only the other version has fails at run
time with `NoSuchMethodError`. One `kt_multiplatform_library` graph can so build for the JVM and
fail for Kotlin/Native.

If binaries intentionally need different Maven graphs, declare a second named `kmp_maven.install`
and use the aliases of one hub in the whole dependency graph of each binary. For first-party
libraries, use the `label_flag` pattern in the
[duplicate declarations guide](kmp.md#duplicate-declarations) instead.

## Limitations

- Only the root module declares installs, as its `MODULE.bazel.lock` is the one that keeps them, and
  each install is resolved on its own. The resolution has no exclusions and no conflict resolution
  between installs.
- Bazel 8.5 or newer, with the lockfile on. On an older Bazel the extension fails and says so.
- `wasmjs` is not supported, as rules_kotlin has no Kotlin/Wasm rules: its variants and NPM packages
  are left out of the hub.
- The other options of the resolver (its timeouts, its number of connections) are not exposed.
- The platform type follows the rule transition of the Kotlin/Native rules. The `data` of a
  `kt_native_binary` or a `kt_native_test` is built with `native` too, so an alias in it resolves to
  its klib. The tools of a Kotlin/Native target, its compiler plugins and KSP processors, are JVM
  code and are built with `jvm`, so an alias among their deps resolves to its JVM library: the build
  setting has the scope `target`, which the exec transition of Bazel 9 resets, and
  `kt_compiler_plugin`, `kt_plugin_cfg` and `kt_ksp_plugin` set it to `jvm` themselves for Bazel 7
  and 8, which ignore the scope. On those, the other tools of a Kotlin/Native target, the launcher
  of its actions and the KSP command-line tool, build in an exec configuration that keeps `native`,
  so they build a second time next to those of a JVM target.
- A rule that only changes the platform, like `platform_transition_filegroup`, keeps `jvm`:
  transition a Kotlin/Native target, e.g. `//shared:shared_native`, rather than an alias.
- The JVM variants depend on the resolved `kotlin-stdlib` jar (2.1.0 for
  `kotlinx-coroutines-core:1.10.2`) next to the standard library of the Kotlin toolchain, as with
  `rules_jvm_external`; the version of the toolchain among the `artifacts` of the install, e.g.
  `org.jetbrains.kotlin:kotlin-stdlib:2.4.21`, raises it to that one (see
  [conflicting libraries](#conflicting-libraries)).
- The klibs of Maven libraries are built by the Kotlin release of each library, which the Kotlin/Native
  compiler of the toolchain must be able to read.
- A resolution fails with `Hashes do not match` on a library published with checksums its files do
  not match (Gradle, verifying nothing, resolves it anyway). Check the file against its published
  checksum (`curl -s <url> | shasum -a 256` vs `<url>.sha256`) and, if the publisher is at fault,
  list that exact library in `ignore_published_checksums`: its mismatch alone is ignored, and the
  lockfile records the sha256 of the downloaded content.
