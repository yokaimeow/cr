#!/usr/bin/env bash
# Asserts that an image keeps the DERP firewall contract and honours the
# DERP_* environment variables that drive derper.
#
# Usage: verify-image.sh <image:tag>
set -euo pipefail

ref="${1:?usage: verify-image.sh <image:tag>}"
fail() { echo "FAIL: $*" >&2; exit 1; }

if ! docker image inspect "$ref" > /dev/null 2>&1; then
  echo "pulling $ref"
  docker pull "$ref" > /dev/null
fi

config="$(docker image inspect --format '{{json .Config}}' "$ref")" || fail "cannot inspect $ref"

image_env() {
  # jq needs "--arg name value" as two words; "--arg name=value" makes jq treat
  # the program text as the value and fall back to the identity filter.
  jq -r --arg prefix "$1=" '.Env[] | select(startswith($prefix)) | split("=")[1:] | join("=")' <<< "$config"
}

# --- 1. The ports are part of the image metadata -----------------------------
exposed="$(jq -r '.ExposedPorts // {} | keys[]' <<< "$config")"
echo "EXPOSE: $(tr '\n' ' ' <<< "$exposed")"
for want in 80/tcp 443/tcp 3478/udp; do
  grep -qx "$want" <<< "$exposed" || fail "$ref does not EXPOSE $want"
done
echo "ok: EXPOSE covers TCP/80, TCP/443 and UDP/3478"

env_tcp="$(image_env DERPER_FIREWALL_TCP)"
env_udp="$(image_env DERPER_FIREWALL_UDP)"
[[ "$env_tcp" == *80* && "$env_tcp" == *443* ]] || fail "DERPER_FIREWALL_TCP does not mention 80 and 443 (got '$env_tcp')"
[[ "$env_udp" == *3478* ]] || fail "DERPER_FIREWALL_UDP does not mention 3478 (got '$env_udp')"
echo "ok: image metadata declares TCP=[$env_tcp] UDP=[$env_udp]"

# --- 2. The DERP_* defaults describe the same contract ----------------------
declare -A defaults=(
  [DERP_DOMAIN]=your-hostname.com
  [DERP_CERT_DIR]=/app/certs
  [DERP_CERT_MODE]=letsencrypt
  [DERP_ADDR]=:443
  [DERP_STUN]=true
  [DERP_HTTP_PORT]=80
  [DERP_VERIFY_CLIENTS]=false
)
for key in DERP_ADDR DERP_CERT_DIR DERP_CERT_MODE DERP_DOMAIN DERP_HTTP_PORT DERP_STUN DERP_VERIFY_CLIENTS; do
  got="$(image_env "$key")"
  [[ "$got" == "${defaults[$key]}" ]] || fail "$key defaults to '$got', expected '${defaults[$key]}'"
  echo "  $key=$got"
done
echo "ok: all 7 DERP_* variables are set with the documented defaults"

# --- 3. Helpers -------------------------------------------------------------
listeners_of() {
  docker exec "$1" netstat -lntu 2> /dev/null || true
}

check_ports() { # name, "tcp present", "udp present", "tcp absent", "udp absent"
  local name="$1" tcp="$2" udp="$3" no_tcp="$4" no_udp="$5" listeners port
  listeners="$(listeners_of "$name")"
  for port in $tcp; do
    awk -v p="$port" '$1 ~ /^tcp/ && $4 ~ (":" p "$") {f=1} END {exit !f}' <<< "$listeners" \
      || { echo "  missing tcp/$port" >&2; return 1; }
  done
  for port in $udp; do
    awk -v p="$port" '$1 ~ /^udp/ && $4 ~ (":" p "$") {f=1} END {exit !f}' <<< "$listeners" \
      || { echo "  missing udp/$port" >&2; return 1; }
  done
  for port in $no_tcp; do
    if awk -v p="$port" '$1 ~ /^tcp/ && $4 ~ (":" p "$") {f=1} END {exit !f}' <<< "$listeners"; then
      echo "  unexpected tcp/$port" >&2; return 1
    fi
  done
  for port in $no_udp; do
    if awk -v p="$port" '$1 ~ /^udp/ && $4 ~ (":" p "$") {f=1} END {exit !f}' <<< "$listeners"; then
      echo "  unexpected udp/$port" >&2; return 1
    fi
  done
}

wait_ports() { # name, tcp present, udp present
  local name="$1" tcp="$2" udp="$3" _
  for _ in $(seq 1 30); do
    [[ "$(docker inspect -f '{{.State.Running}}' "$name" 2> /dev/null)" == "true" ]] \
      || { docker logs "$name" >&2; fail "container $name exited early"; }
    if check_ports "$name" "$tcp" "$udp" "" ""; then return 0; fi
    sleep 1
  done
  docker exec "$name" netstat -lntu >&2 || true
  fail "container $name did not open TCP[$tcp] UDP[$udp]"
}

name="derper-verify-$$"
cleanup() { docker rm -f "$name" > /dev/null 2>&1 || true; }
trap cleanup EXIT

# --- 4. Defaults: all three firewall ports serve ----------------------------
start_default() {
  docker rm -f "$name" > /dev/null 2>&1 || true
  docker run -d --name "$name" -v /tmp/derper-verify:/app/certs:rw "$ref" > /dev/null
}

start_default
wait_ports "$name" "80 443" "3478"
echo "ok: TCP/80, TCP/443 and UDP/3478 are listening with the defaults"

docker exec "$name" wget -q -O /dev/null http://127.0.0.1:80/generate_204 \
  || fail "$ref does not answer HTTP on TCP/80"
echo "ok: TCP/80 answers /generate_204"

docker logs "$name" 2>&1 | grep -q -- "-hostname your-hostname.com" \
  || fail "entrypoint did not pass DERP_DOMAIN to derper"
echo "ok: DERP_DOMAIN reaches derper as -hostname"

# --- 5. Overrides really switch listeners off -------------------------------
docker rm -f "$name" > /dev/null 2>&1 || true
docker run -d --name "$name" -e DERP_HTTP_PORT=-1 -e DERP_STUN=false \
  -v /tmp/derper-verify:/app/certs:rw "$ref" > /dev/null
wait_ports "$name" "443" ""
check_ports "$name" "443" "" "80" "3478" \
  || fail "DERP_HTTP_PORT=-1 / DERP_STUN=false did not remove TCP/80 and UDP/3478"
echo "ok: DERP_HTTP_PORT=-1 and DERP_STUN=false disable TCP/80 and UDP/3478"

# --- 6. Explicit flags bypass the environment -------------------------------
docker rm -f "$name" > /dev/null 2>&1 || true
version="$(docker run --rm "$ref" --version 2>&1 | head -n 1)" \
  || fail "cannot run the image with an explicit flag"
[[ -n "$version" ]] || fail "no version output when passing --version"
echo "ok: run-time flags bypass DERP_* (--version -> $version)"

echo "verified $ref"
