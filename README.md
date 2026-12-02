# derper image

A daily-built, multi-arch container image of the Tailscale DERP relay —
`go install tailscale.com/cmd/derper@<release>` — published to **GitHub
Container Registry** as `:vX.Y.Z` and `:latest`.

## What it does

`.github/workflows/derper.yml` runs **every day at 05:00 Asia/Shanghai (UTC+8)**:

| Job | What happens |
| --- | --- |
| `resolve` | Reads the newest stable release from the [tailscale releases API](https://github.com/tailscale/tailscale/releases) (e.g. `v1.104.7`). Skips the build when `<image>:<tag>` already exists. |
| `build` | Cross-compiles with `go install` inside a `golang` build stage, copies the static binary into `alpine`, pushes `linux/amd64` + `linux/arm64` under the release tag **and** `latest`, then verifies the image. |
| `keepalive` | Commits `.derper-state` so the scheduled workflow is not disabled after 60 days of repository inactivity. |
| `prune` | Deletes old GHCR package versions so only the newest release and `latest` remain. |

The schedule entry `cron: "0 21 * * *"` is UTC on purpose — GitHub Actions cron
has no timezone support, and 21:00 UTC is exactly 05:00 in UTC+8 (China has no
DST, so this mapping is stable year-round).

Rebuilding an older tag by hand (`workflow_dispatch` with `version`) never rolls
`:latest` backwards: only the newest release moves it.

## Image name

The image is **`ghcr.io/<owner>/derper`** — the package name is pinned to
`derper` and does not follow the repository name, so cloning or renaming the repo
does not rename the image. For this repo that is:

```
ghcr.io/yokaimeow/derper:v1.104.7
ghcr.io/yokaimeow/derper:latest
```

The owner comes from the repository, lower-cased because Docker requires a
lower-case repository path. To use a different package name, set an
`IMAGE_PACKAGE` repository variable; the default is `derper`.

No other configuration is needed: the workflow authenticates with the built-in
`GITHUB_TOKEN` and the `packages: write` permission. Nothing is pushed to
Docker Hub.

> GHCR packages are **private by default**. If the relay must be pullable without
> credentials, open the package in *Profile → Packages → derper → Package
> settings* and set its visibility to public (and link it to the repository).

## Firewall

The image declares and defaults to the ports a DERP relay must accept:

| Port | Proto | Why |
| --- | --- | --- |
| 80 | TCP | ACME HTTP-01 challenges and the fallback `http://` listener |
| 443 | TCP | DERP relay traffic over TLS/WebSocket |
| 3478 | UDP | STUN, used for NAT traversal |

They are set in three places so clients and scanners see the same contract:
`EXPOSE 80/tcp`, `EXPOSE 443/tcp`, `EXPOSE 3478/udp`; the `DERPER_FIREWALL_TCP` /
`DERPER_FIREWALL_UDP` environment variables baked into the image metadata; and the
default command `derper -a :443 -http-port 80 -stun-port 3478 -stun`.
`verify-image.sh` starts the container and fails the workflow if any of the three
listeners is missing.

Open them on the host as well:

```bash
# nftables
nft add rule inet filter input tcp dport { 80, 443 } accept
nft add rule inet filter input udp dport 3478 accept

# or ufw
ufw allow 80/tcp && ufw allow 443/tcp && ufw allow 3478/udp
```

## Usage

```bash
# private package: authenticate first
echo "$GITHUB_TOKEN" | docker login ghcr.io -u <your-user> --password-stdin

docker run -d --name derper --restart unless-stopped \
  -p 80:80 -p 443:443 -p 3478:3478/udp \
  -v derper-data:/var/lib/derper \
  -v derper-certs:/root/.cache/tailscale \
  ghcr.io/yokaimeow/derper:latest \
  -a :443 -http-port 80 -stun-port 3478 -stun \
  -hostname derp.example.com -c /var/lib/derper/derper.key
```

`-hostname` must be a DNS name that points at the host (it is used for the ACME
certificate). Put `/var/lib/derper` on a volume so the node key survives restarts,
and persist `/root/.cache/tailscale` so certificates are not re-issued on every
container recreation.

## Manual runs

`workflow_dispatch` takes an optional `version` (e.g. `v1.104.7`) and a `force`
flag to rebuild a tag that already exists:

```bash
gh workflow run derper -f version=v1.104.7 -f force=true
```

## Layout

| File | Role |
| --- | --- |
| `.github/workflows/derper.yml` | Schedule, jobs, GHCR login, image naming |
| `Dockerfile` | Build stage (`go install`) + `alpine` runtime, `EXPOSE`, `HEALTHCHECK` |
| `build.sh` | Build args, multi-arch `buildx` push, tag layout |
| `resolve-version.sh` | Newest (or requested) tailscale release, registry existence check |
| `verify-image.sh` | Runs the image and asserts TCP/80, TCP/443 and UDP/3478 listen |
| `verify-latest.sh` | Asserts `:latest` is the same digest as the version just built |
| `prune-ghcr.sh` | Deletes stale GHCR package versions through the GitHub API |
| `record-state.sh` | Daily commit that keeps the schedule enabled |

## Notes

- The builder image is chosen per Go minor line (`golang:1.27-alpine`) and
  `GOTOOLCHAIN=auto` fetches the exact patch release the release's `go.mod` asks
  for, so a brand-new patch never breaks the build.
- `derper -version` prints e.g. `1.104.7-ERR-BuildInfo`. That suffix is upstream's
  behaviour for binaries built from the module proxy rather than Tailscale's own
  release pipeline; the code is the tagged release and the image is labelled with
  the exact tag.
- derper writes its node key to `/var/lib/derper/derper.key` (root default) and its
  ACME certificates to `/root/.cache/tailscale/derper-certs`; mount both.

## Local build

```bash
VERSION=v1.104.7 IMAGE=derper-test PUSH=false ./build.sh   # single-arch, loaded locally
./verify-image.sh derper-test:v1.104.7
```
