#!/usr/bin/env bash
# Manual check (not a Bazel test): the Kotlin/Native outputs of this example do not depend on the
# path of the checkout. It copies the example into two directories whose paths differ in length,
# builds it in each, with an output base of its own and no disk or remote cache, and compares the
# klibs (the private ones too), the executables and test runners and, on macOS, the frameworks and
# dSYMs byte for byte. It then builds both again with static caches on, and compares those outputs and
# the caches of the libraries (.kncache) with their ABI trees (.kncache_abi), for the konan targets
# that have caches, once more with the caches of optimized code on as well (.kncache_opt and
# .kncache_opt_abi, of the libraries below //:hello_release), and a last time with the klib
# compilations and cache actions in persistent workers. It exits with 1 when an output differs.
# Usage: repro_check.sh (bazelisk or bazel on the PATH; it takes a few minutes)
set -euo pipefail

example="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repo="$(cd "$example/../.." && pwd -P)"
work="$(mktemp -d "${TMPDIR:-/tmp}/kt_native_repro.XXXXXX")"
checkouts=("$work/a" "$work/a_much_longer_checkout_path/nested")
flags=(--override_module=rules_kotlin="$repo" --disk_cache= --noremote_accept_cached --lockfile_mode=off)

cleanup() {
  for i in 0 1; do
    if [[ -d "${checkouts[$i]}" ]]; then
      (cd "${checkouts[$i]}" && bazel --output_base="$work/output_base_$i" shutdown >/dev/null 2>&1) || true
    fi
  done
  chmod -R u+w "$work" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# The klibs, executables, dSYMs, frameworks and static caches under the execroot $1, relative to it,
# without runfiles.
outputs() {
  (cd "$1" && find bazel-out/ -name '*.runfiles' -prune -o \
    \( -name '*.framework' -o -name '*.dSYM' -o -name '*.kncache' -o -name '*.kncache_abi' \
    -o -name '*.kncache_opt' -o -name '*.kncache_opt_abi' \) -type d -prune -print -o \
    \( -name '*.klib' -o -name '*.kexe' \) -type f -print) | sort
}

for i in 0 1; do
  dir="${checkouts[$i]}"
  mkdir -p "$dir"
  for f in "$example"/* "$example"/.bazelrc "$example"/.bazelversion; do
    case "$(basename "$f")" in
      bazel-* | MODULE.bazel.lock) continue ;;
    esac
    cp -RL "$f" "$dir/"
  done
done

# Builds the example in both checkouts with the flags $2..., and compares the outputs: $1 says
# which build it is.
check() {
  local mode="$1"
  shift
  local execroots=()
  local i dir
  for i in 0 1; do
    dir="${checkouts[$i]}"
    echo "== building the example in $dir ($mode)"
    (cd "$dir" && bazel --output_base="$work/output_base_$i" build "${flags[@]}" "$@" //...)
    execroots+=("$(cd "$dir" && bazel --output_base="$work/output_base_$i" info "${flags[@]}" "$@" execution_root 2>/dev/null)")
  done

  local a="${execroots[0]}"
  local b="${execroots[1]}"
  local listed
  listed="$(outputs "$a")"
  [[ -n "$listed" ]] || { echo "FAIL: no outputs under $a ($mode)"; exit 1; }
  if [[ "$listed" != "$(outputs "$b")" ]]; then
    echo "FAIL: the checkouts have different outputs ($mode):"
    diff <(echo "$listed") <(outputs "$b") || true
    exit 1
  fi

  local differences=0
  local files=0
  local output file
  while IFS= read -r output; do
    if [[ -d "$a/$output" ]] && [[ "$(cd "$a" && find "$output" | sort)" != "$(cd "$b" && find "$output" | sort)" ]]; then
      echo "DIFFERS: the content of $output"
      differences=$((differences + 1))
      continue
    fi
    while IFS= read -r file; do
      files=$((files + 1))
      if [[ -L "$a/$file" ]]; then
        [[ "$(readlink "$a/$file")" == "$(readlink "$b/$file")" ]] && continue
      elif cmp -s "$a/$file" "$b/$file"; then
        continue
      fi
      echo "DIFFERS: $file"
      differences=$((differences + 1))
    done < <(cd "$a" && find "$output" \( -type f -o -type l \) | sort)
  done <<<"$listed"

  if [[ $differences -gt 0 ]]; then
    echo "FAIL: $differences of $files files differ between the checkouts ($mode)"
    exit 1
  fi
  echo "OK ($mode): $files files of $(wc -l <<<"$listed" | tr -d ' ') outputs are byte-identical in both checkouts"
}

check "default"
check "static caches" --@rules_kotlin//kotlin/settings:experimental_native_static_caches=true
check "optimized static caches" --@rules_kotlin//kotlin/settings:experimental_native_static_caches=true \
  --@rules_kotlin//kotlin/settings:experimental_native_optimized_static_caches=true
check "persistent workers" --@rules_kotlin//kotlin/settings:experimental_native_static_caches=true \
  --@rules_kotlin//kotlin/settings:experimental_native_optimized_static_caches=true \
  --@rules_kotlin//kotlin/settings:experimental_native_persistent_workers=true
