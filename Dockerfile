# syntax=docker/dockerfile:1

# derper is built from a pinned tailscale release by passing
# --build-arg VERSION=<tag> to docker build; see build.sh.

ARG GOVERSION=1.27.4
ARG ALPINE_VERSION=3.22

FROM golang:${GOVERSION}-alpine AS build
ARG VERSION
ARG TARGETARCH=amd64
RUN apk add --no-cache ca-certificates git
WORKDIR /build
ENV CGO_ENABLED=0 \
    GOOS=linux \
    GOARCH=${TARGETARCH} \
    GOTOOLCHAIN=auto \
    GONOSUMDB=* \
    GOPATH=/build/gopath
RUN --mount=type=cache,target=/build/gopath/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    set -eux; \
    test -n "${VERSION}" || { echo "VERSION build arg is required" >&2; exit 1; }; \
    go install "tailscale.com/cmd/derper@${VERSION}"; \
    mkdir -p /out; \
    # go install writes bin/derper natively and bin/<os>_<arch>/derper when cross-compiling. \
    binary="$(find /build/gopath/bin -type f -name derper | head -n 1)"; \
    test -n "$binary" || { echo "derper binary was not produced" >&2; exit 1; }; \
    cp "$binary" /out/derper; \
    go version -m /out/derper | sed -n '2,3p'

FROM alpine:${ALPINE_VERSION}
ARG VERSION
LABEL org.opencontainers.image.title="derper" \
      org.opencontainers.image.description="Tailscale DERP relay server (tailscale.com/cmd/derper)" \
      org.opencontainers.image.url="https://tailscale.com/kb/1232/derp-servers" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.source="https://github.com/tailscale/tailscale"

# ca-certificates: TLS to the ACME directory and the LocalAPI. tzdata: readable timestamps.
RUN apk add --no-cache ca-certificates tzdata

COPY --from=build /out/derper /usr/local/bin/derper

# Contents of this file are declared as EXPOSE/HEALTHCHECK so that clients and
# scanners read the firewall contract straight from the image metadata:
#   TCP/80    HTTP: ACME HTTP-01 challenges and the :443 fallback listener
#   TCP/443   DERP: TLS relay traffic and websockets
#   UDP/3478  STUN for NAT traversal
ENV DERPER_FIREWALL_TCP="80 443" \
    DERPER_FIREWALL_UDP="3478"

# Runtime configuration. The entrypoint turns these into derper flags:
#   DERP_DOMAIN          required by ACME, the relay's public hostname
#   DERP_CERT_DIR        certificate and node-key storage
#   DERP_CERT_MODE       manual | letsencrypt
#   DERP_ADDR            listen address, DERP over TLS on :443
#   DERP_STUN            also run the STUN server (UDP/3478)
#   DERP_HTTP_PORT       ACME HTTP-01 listener, -1 disables it
#   DERP_VERIFY_CLIENTS  verify clients via a local tailscaled instance
ENV DERP_DOMAIN="your-hostname.com" \
    DERP_CERT_DIR="/app/certs" \
    DERP_CERT_MODE="letsencrypt" \
    DERP_ADDR=":443" \
    DERP_STUN="true" \
    DERP_HTTP_PORT="80" \
    DERP_VERIFY_CLIENTS="false"

COPY --chmod=0755 docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

# The entrypoint builds the derper command from the environment above. Passing
# flags at run time bypasses it: "docker run <image> -hostname derp.example.com".
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]

EXPOSE 80/tcp
EXPOSE 443/tcp
EXPOSE 3478/udp

# Only meaningful while DERP_HTTP_PORT is enabled (the default of 80).
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD wget -q -O /dev/null http://127.0.0.1:${DERP_HTTP_PORT:-80}/generate_204 || exit 1
