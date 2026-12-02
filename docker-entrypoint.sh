#!/bin/sh
# Maps the DERP_* environment variables onto derper's command line flags.
#
# Arguments passed to the container bypass this translation and go straight to
# derper, so "docker run <image> --version" or an explicit flag set still work.
set -eu

log() { echo "entrypoint: $*" >&2; }

if [ "$#" -gt 0 ]; then
  exec /usr/local/bin/derper "$@"
fi

DERP_DOMAIN="${DERP_DOMAIN:-your-hostname.com}"
DERP_CERT_DIR="${DERP_CERT_DIR:-/app/certs}"
DERP_CERT_MODE="${DERP_CERT_MODE:-letsencrypt}"
DERP_ADDR="${DERP_ADDR:-:443}"
DERP_STUN="${DERP_STUN:-true}"
DERP_HTTP_PORT="${DERP_HTTP_PORT:-80}"
DERP_VERIFY_CLIENTS="${DERP_VERIFY_CLIENTS:-false}"

is_true() {
  case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
    1 | true | yes | on) return 0 ;;
    *) return 1 ;;
  esac
}

if [ "$DERP_DOMAIN" = "your-hostname.com" ]; then
  log "warning: DERP_DOMAIN is still the placeholder, ACME certificates will fail until it is set"
fi

# The node key lives next to the certificates so one volume mount
# (DERP_CERT_DIR, /app/certs by default) preserves the relay identity.
mkdir -p "$DERP_CERT_DIR" 2> /dev/null || true

set -- \
  -hostname "$DERP_DOMAIN" \
  -certmode "$DERP_CERT_MODE" \
  -certdir "$DERP_CERT_DIR" \
  -a "$DERP_ADDR" \
  -http-port "$DERP_HTTP_PORT" \
  -stun-port 3478 \
  -c "$DERP_CERT_DIR/derper.key"

if is_true "$DERP_STUN"; then
  set -- "$@" -stun
else
  set -- "$@" -stun=false
fi

if is_true "$DERP_VERIFY_CLIENTS"; then
  set -- "$@" -verify-clients
fi

log "starting: derper $*"
exec /usr/local/bin/derper "$@"
