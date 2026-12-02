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

# Defaults: TLS on :443 with ACME, HTTP on :80, STUN on :3478, state under /var/lib/derper.
# Override by passing -c/--hostname/-a etc. to "docker run <image> <flags>".
ENTRYPOINT ["/usr/local/bin/derper"]
CMD ["-a", ":443", "-http-port", "80", "-stun-port", "3478", "-stun", "-c", "/var/lib/derper/derper.key"]

EXPOSE 80/tcp
EXPOSE 443/tcp
EXPOSE 3478/udp

HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD wget -q -O /dev/null http://127.0.0.1:80/generate_204 || exit 1
