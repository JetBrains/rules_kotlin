#!/usr/bin/env bash
# Manual Kotlin/Native Linux e2e: run every compatible example test in linux/amd64 under Docker,
# with the modes used by repro_check.sh. On arm64 Docker engines this emulates an x86_64 exec host.
# Requires Docker, network access for the first run, and the Bazel image pinned by .bazelversion.
set -euo pipefail

example="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repo="$(cd "$example/../.." && pwd -P)"
version="$(<"$example/.bazelversion")"
image="gcr.io/bazel-public/bazel:$version"
cache_volume="${RULES_KOTLIN_LINUX_BAZEL_CACHE_VOLUME:-rules_kotlin_native_linux_bazel_cache}"

git -C "$repo" archive HEAD |
  docker run --rm --platform linux/amd64 -i --user 0:0 \
    --mount "type=volume,src=$cache_volume,dst=/root/.cache/bazel" \
    --entrypoint /bin/bash "$image" -lc '
set -euo pipefail
export HOME=/root
output_user_root=/tmp/rules-kotlin-bazel-user
repository_cache=/root/.cache/bazel/_bazel_root/cache/repos/v1
mkdir -p /workspace
tar -xf - -C /workspace
cd /workspace/examples/native

expected_version="$(<.bazelversion)"
actual_version="$(bazel --output_user_root="$output_user_root" info release)"
[[ "$actual_version" == "release $expected_version" ]]
[[ "$(uname -m)" == "x86_64" ]]
printf "Docker exec environment: linux/%s, Bazel %s\n" "$(uname -m)" "$expected_version"

run_mode() {
  local mode="$1"
  shift
  printf "\n== %s ==\n" "$mode"
  bazel --output_user_root="$output_user_root" test \
    --jobs=2 \
    --noshow_progress \
    --test_output=errors \
    --lockfile_mode=off \
    --repository_cache="$repository_cache" \
    "$@" \
    //...
}

run_mode "default"
run_mode "static caches" \
  --@rules_kotlin//kotlin/settings:experimental_native_static_caches=true
run_mode "optimized static caches" \
  --@rules_kotlin//kotlin/settings:experimental_native_static_caches=true \
  --@rules_kotlin//kotlin/settings:experimental_native_optimized_static_caches=true
run_mode "persistent workers" \
  --@rules_kotlin//kotlin/settings:experimental_native_static_caches=true \
  --@rules_kotlin//kotlin/settings:experimental_native_optimized_static_caches=true \
  --@rules_kotlin//kotlin/settings:experimental_native_persistent_workers=true \
  --strategy=KotlinNativeKlibCompile=worker \
  --strategy=KotlinNativeStaticCache=worker \
  --worker_sandboxing \
  --noworker_multiplex \
  --experimental_output_paths=strip

'