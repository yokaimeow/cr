#!/usr/bin/env bash
# Builds one tailscale release of cmd/derper with `go install`, then packages it
# as a multi-arch image tagged with the release tag (plus `latest`).
#
# Environment:
#   VERSION            tailscale release tag to build (required)
#   IMAGE              image reference (required), e.g. ghcr.io/owner/repo
#   PLATFORMS          default: linux/amd64,linux/arm64
#   PUSH               default: true
#   LATEST             default: true; when false only the version tag is written
#   GH_TOKEN           optional, raises the GitHub API rate limit
set -euo pipefail

VERSION="${VERSION:?VERSION is required}"
IMAGE="${IMAGE:?IMAGE is required}"
PLATFORMS="${PLATFORMS:-linux/amd64,linux/arm64}"
PUSH="${PUSH:-true}"

# Keep the build image on the Go version the release declares in its go.mod.
go_version() {
  curl -fsSL --retry 3 --max-time 30 -H 'Accept: text/plain' \
    ${GH_TOKEN:+-H "Authorization: Bearer $GH_TOKEN"} \
    "https://proxy.golang.org/tailscale.com/@v/${VERSION}.mod" \
  | sed -n 's/^toolchain go\([0-9][0-9.]*\).*/\1/p; s/^go \([0-9][0-9.]*\).*/\1/p' \
  | head -n 1
}

# The release's go.mod pins an exact patch level (e.g. go 1.27.4). Minimal
# images are only guaranteed per minor line, so build with golang:1.27-alpine
# and let GOTOOLCHAIN=auto fetch the exact toolchain inside the build stage.
MOD_GOVERSION="$(go_version)"
GOVERSION="${GOVERSION:-${MOD_GOVERSION%.*}}"
GOVERSION="${GOVERSION:-stable}"
echo "building derper ${VERSION} for ${PLATFORMS}"
echo "  go.mod toolchain: ${MOD_GOVERSION:-unknown}; builder image: golang:${GOVERSION}-alpine"

if [[ "$PUSH" != "true" && "$PLATFORMS" != "linux/amd64" ]]; then
  # --load can only hold a single platform.
  PLATFORMS="linux/amd64"
fi

LATEST="${LATEST:-true}"

args=(
  --platform "$PLATFORMS"
  --build-arg "VERSION=${VERSION}"
  --build-arg "GOVERSION=${GOVERSION}"
  --label "org.opencontainers.image.revision=${VERSION}"
  --tag "${IMAGE}:${VERSION}"
)

# Only the newest release moves :latest; rebuilding an older tag must not
# roll the tag backwards.
if [[ "$LATEST" == "true" ]]; then
  args+=(--tag "${IMAGE}:latest")
fi

if [[ "$PUSH" == "true" ]]; then
  args+=(--push)
else
  # --load can only hold a single platform and keeps the build local.
  args+=(--load)
fi

printf '>> docker buildx build %s\n' "${args[*]}"
docker buildx build "${args[@]}" .

if [[ "$LATEST" == "true" ]]; then
  echo "pushed ${IMAGE}:${VERSION} and ${IMAGE}:latest"
else
  echo "pushed ${IMAGE}:${VERSION} (latest left untouched)"
fi
