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
defaults `DERP_ADDR=:443`, `DERP_HTTP_PORT=80`, `DERP_STUN=true`.
`verify-image.sh` starts the container and fails the workflow if any of the three
listeners is missing.

UDP/3478 is fixed: derper's `-stun-port` is always 3478, so `DERP_STUN=false` is
the only way to drop it. Setting `DERP_HTTP_PORT=-1` drops TCP/80 (then no ACME
HTTP-01 challenge is possible).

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
  -e DERP_DOMAIN=derp.example.com \
  -v derper-certs:/app/certs \
  ghcr.io/yokaimeow/derper:latest
```

`DERP_DOMAIN` must be a DNS name that points at the host; it is what the ACME
certificate is issued for. `/app/certs` holds both the certificates and the node
key (`derper.key`), so one volume keeps the relay's identity and avoids
re-issuing certificates on every container recreation.

Passing flags instead of variables still works and bypasses the environment
entirely, which is handy for one-off overrides or `--version`:

```bash
docker run --rm ghcr.io/yokaimeow/derper:latest --version
```

## Environment variables

The entrypoint translates these into derper flags. All of them have defaults, so
an unconfigured container still starts.

| Variable | Required | Default | Meaning |
| --- | --- | --- | --- |
| `DERP_DOMAIN` | yes | `your-hostname.com` | Relay hostname; ACME issues the certificate for it. |
| `DERP_CERT_DIR` | no | `/app/certs` | Certificate and node-key directory. |
| `DERP_CERT_MODE` | no | `letsencrypt` | `manual` or `letsencrypt`. |
| `DERP_ADDR` | no | `:443` | Listen address. Port 443 (or `-certmode manual`) enables TLS. |
| `DERP_STUN` | no | `true` | Also run STUN on UDP/3478. |
| `DERP_HTTP_PORT` | no | `80` | ACME HTTP-01 port; `-1` disables it. |
| `DERP_VERIFY_CLIENTS` | no | `false` | Verify clients through a local tailscaled instance. |

Booleans accept `1/true/yes/on` (case-insensitive) for true and anything else for
false. The container logs the resolved command line on startup:

```
entrypoint: starting: derper -hostname derp.example.com -certmode letsencrypt -certdir /app/certs -a :443 -http-port 80 -stun-port 3478 -c /app/certs/derper.key -stun
```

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
| `Dockerfile` | Build stage (`go install`) + `alpine` runtime, `DERP_*` defaults, `EXPOSE`, `HEALTHCHECK` |
| `docker-entrypoint.sh` | Turns the `DERP_*` variables into derper flags |
| `build.sh` | Build args, multi-arch `buildx` push, tag layout |
| `resolve-version.sh` | Newest (or requested) tailscale release, registry existence check |
| `verify-image.sh` | Runs the image, checks the `DERP_*` defaults, asserts TCP/80, TCP/443 and UDP/3478 listen |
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
- The node key and the ACME certificates both live in `DERP_CERT_DIR`
  (`/app/certs`), so one volume mount is enough to persist the relay.

## Local build

```bash
VERSION=v1.104.7 IMAGE=derper-test PUSH=false ./build.sh   # single-arch, loaded locally
./verify-image.sh derper-test:v1.104.7
```
