#!/usr/bin/env bash
set -euo pipefail

default_output=$("$1")
variant_output=$("$2")

if [[ "$default_output" != $'v1\nv1' ]]; then
    printf 'default binary %s printed unexpected output: %s\n' "$1" "$default_output" >&2
    exit 1
fi

if [[ "$variant_output" != $'v2\nv2' ]]; then
    printf 'variant binary %s printed unexpected output: %s\n' "$2" "$variant_output" >&2
    exit 1
fi