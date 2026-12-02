#!/usr/bin/env bash
# Asserts that <image>:latest is the same build as <image>:<version>, i.e. the
# newest release really did move the latest tag.
#
# Usage: verify-latest.sh <image> <version>
set -euo pipefail

image="${1:?usage: verify-latest.sh <image> <version>}"
version="${2:?usage: verify-latest.sh <image> <version>}"

digest() {
  docker buildx imagetools inspect --format '{{json .Manifest}}' "$1" 2> /dev/null \
    | jq -r '.digest // empty'
}

# Remote digests are the source of truth for what was pushed.
version_digest="$(digest "${image}:${version}")"
latest_digest="$(digest "${image}:latest")"
[[ -n "$version_digest" ]] || { echo "FAIL: ${image}:${version} not found in the registry" >&2; exit 1; }
[[ -n "$latest_digest" ]] || { echo "FAIL: ${image}:latest not found in the registry" >&2; exit 1; }

echo "${image}:${version} -> ${version_digest}"
echo "${image}:latest    -> ${latest_digest}"

if [[ "$version_digest" != "$latest_digest" ]]; then
  echo "FAIL: latest does not point at ${version} yet" >&2
  exit 1
fi
echo "ok: latest points at ${version}"
