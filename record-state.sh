#!/usr/bin/env bash
# Records the release that was resolved for this run in .derper-state and
# commits it. This is not bookkeeping for its own sake: GitHub disables a
# scheduled workflow after 60 days without repository activity, and a derper
# release lands every few weeks at best. One tiny commit per daily run keeps the
# schedule enabled.
#
# Environment:
#   VERSION        resolved tailscale release tag (may be empty)
#   GITHUB_REF_NAME branch to push to (default: current branch)
set -euo pipefail

VERSION="${VERSION:-}"
now="${now:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"

printf 'version=%s\nlast_run=%s\n' "$VERSION" "$now" > .derper-state

git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git add .derper-state

if git diff --cached --quiet; then
  echo "state unchanged, nothing to commit"
  exit 0
fi

git commit -m "chore: derper build state ${now%%T*}"
# actions/checkout leaves a detached HEAD, so name the branch explicitly.
git push origin "HEAD:${GITHUB_REF_NAME:-main}"
echo "committed .derper-state (version=${VERSION:-none})"
