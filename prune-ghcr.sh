#!/usr/bin/env bash
# Deletes the GHCR package versions that carry only stale tags, so the package
# keeps just the newest release and latest. Untagged manifests left behind by
# earlier pushes are removed too.
#
# Environment:
#   IMAGE       image reference, e.g. ghcr.io/owner/repo (required)
#   KEEP_TAGS   space separated tags to keep (default: latest)
#   GH_TOKEN    token with packages:read/write (default: GITHUB_TOKEN)
#   GH_API      API base, overridable for testing (default: https://api.github.com)
set -euo pipefail

IMAGE="${IMAGE:?IMAGE is required}"
KEEP_TAGS="${KEEP_TAGS:-latest}"
TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
API="${GH_API:-https://api.github.com}"
: "${TOKEN:?GH_TOKEN or GITHUB_TOKEN is required}"

# ghcr.io/owner/repo  ->  OWNER=owner PACKAGE=repo
path="${IMAGE#ghcr.io/}"
OWNER="${path%%/*}"
PACKAGE="${path##*/}"
if [[ "$OWNER" == "$PACKAGE" || -z "$OWNER" || -z "$PACKAGE" ]]; then
  echo "error: '${IMAGE}' is not of the form ghcr.io/<owner>/<package>" >&2
  exit 1
fi
echo "package: ${OWNER}/${PACKAGE}, keeping: ${KEEP_TAGS}"

# The package may be owned by the user or by the organisation.
package_url=""
for owner_type in users organizations; do
  candidate="${API}/${owner_type}/${OWNER}/packages/container/${PACKAGE}"
  if curl -fsSL --retry 3 --max-time 30 -H "Authorization: Bearer ${TOKEN}" \
      "${candidate}" > /dev/null 2>&1; then
    package_url="$candidate"
    break
  fi
done
if [[ -z "$package_url" ]]; then
  echo "error: container package ${OWNER}/${PACKAGE} not found (check packages:write scope)" >&2
  exit 1
fi

declare -A keep=()
for tag in $KEEP_TAGS; do keep["$tag"]=1; done

page=1
while :; do
  body="$(curl -fsSL --retry 3 --max-time 30 -H "Authorization: Bearer ${TOKEN}" \
    "${package_url}/versions?per_page=100&page=${page}")" || { echo "error: listing versions failed" >&2; exit 1; }
  count="$(jq 'length' <<< "$body")"
  (( count == 0 )) && break

  while IFS= read -r row; do
    id="$(jq -r '.id' <<< "$row")"
    tags="$(jq -r '.metadata.container.tags // [] | join(" ")' <<< "$row")"

    # Keep a version as soon as it carries one of the tags we must preserve.
    kept="false"
    for tag in $tags; do
      if [[ -n "${keep[$tag]:-}" ]]; then kept="true"; break; fi
    done
    [[ "$kept" == "true" ]] && continue

    echo "deleting version ${id} (tags: ${tags:-<untagged>})"
    curl -fsSL --retry 3 --max-time 30 -X DELETE -H "Authorization: Bearer ${TOKEN}" \
      "${package_url}/versions/${id}" > /dev/null || echo "warning: failed to delete ${id}" >&2
  done < <(jq -c '.[]' <<< "$body")

  (( count < 100 )) && break
  page=$(( page + 1 ))
done

echo "kept: ${KEEP_TAGS}"
