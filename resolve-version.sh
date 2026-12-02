#!/usr/bin/env bash
# Resolves the tailscale release to build and reports whether it already exists.
#
# Outputs (written to $GITHUB_OUTPUT when set, otherwise to stdout):
#   version  tailscale release tag, e.g. v1.104.7 (empty when nothing to do)
#   exists   true when $IMAGE:$version is already in the registry
#   latest   true when $version is the newest stable tailscale release
#
# Environment:
#   REQUESTED_VERSION  optional explicit tag (workflow_dispatch input)
#   IMAGE              optional registry image used for the "exists" check
#   GH_TOKEN           optional GitHub token, raises the API rate limit
set -euo pipefail

emit() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
  fi
  printf '%s=%s\n' "$1" "$2"
}

latest_release() {
  # Newest non-draft, non-prerelease release. The API already returns the list
  # newest-first, but sort defensively so an API ordering change cannot pin us
  # to an old tag.
  curl -fsSL --retry 3 --retry-delay 2 --max-time 30 \
    -H 'Accept: application/vnd.github+json' \
    ${GH_TOKEN:+-H "Authorization: Bearer $GH_TOKEN"} \
    "https://api.github.com/repos/tailscale/tailscale/releases?per_page=30" \
  | jq -r '[.[] | select(.draft == false and .prerelease == false)] | sort_by(.published_at) | reverse | .[0].tag_name // empty'
}

normalize() {
  local tag="$1"
  tag="${tag#v}"
  printf 'v%s\n' "$tag"
}

resolve_version() {
  local requested="${REQUESTED_VERSION:-}"

  if [[ -n "$requested" ]]; then
    local tag
    tag="$(normalize "$requested")"
    # Accept any tag the caller names, but reject obvious typos early.
    if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
      echo "error: '$requested' does not look like a tailscale release tag" >&2
      return 1
    fi
    if ! curl -fsSL --retry 3 --max-time 30 -o /dev/null \
        -H 'Accept: application/vnd.github+json' \
        ${GH_TOKEN:+-H "Authorization: Bearer $GH_TOKEN"} \
        "https://api.github.com/repos/tailscale/tailscale/releases/tags/${tag}"; then
      echo "error: tailscale release ${tag} not found" >&2
      return 1
    fi
    printf '%s\n' "$tag"
    return 0
  fi

  local tag
  tag="$(latest_release)"
  if [[ -z "$tag" ]]; then
    echo "error: could not determine the newest tailscale release" >&2
    return 1
  fi
  printf '%s\n' "$tag"
}

image_exists() {
  local ref="$1"
  # imagetools handles OCI index manifests (multi-arch) and private packages;
  # the workflow logs in to the registry before calling this.
  if command -v docker > /dev/null 2>&1 && docker buildx imagetools inspect "$ref" > /dev/null 2>&1; then
    return 0
  fi
  return 1
}

main() {
  local version exists="false" is_latest="false" newest
  version="$(resolve_version)"
  echo "resolved tailscale release: ${version}"

  # A rate-limited lookup must not silently suppress the latest tag update.
  newest="$(latest_release 2> /dev/null || true)"
  if [[ -z "$newest" ]]; then
    echo "warning: could not re-read the newest release; keeping the latest tag" >&2
    is_latest="true"
  elif [[ "$version" == "$newest" ]]; then
    is_latest="true"
  fi

  if [[ -n "${IMAGE:-}" ]] && image_exists "${IMAGE}:${version}"; then
    exists="true"
    echo "${IMAGE}:${version} already exists, nothing to build"
  fi

  emit version "$version"
  emit exists "$exists"
  emit latest "$is_latest"
}

main "$@"
