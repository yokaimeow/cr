#!/usr/bin/env bash
# Asserts that an image keeps the DERP firewall contract:
#   inbound TCP/80, TCP/443 and UDP/3478, exposed and listening by default.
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

# --- 1. The ports are part of the image metadata -----------------------------
exposed="$(jq -r '.ExposedPorts // {} | keys[]' <<< "$config")"
echo "EXPOSE: $(tr '\n' ' ' <<< "$exposed")"
for want in 80/tcp 443/tcp 3478/udp; do
  grep -qx "$want" <<< "$exposed" || fail "$ref does not EXPOSE $want"
done
echo "ok: EXPOSE covers TCP/80, TCP/443 and UDP/3478"

env_tcp="$(jq -r '.Env[] | select(startswith("DERPER_FIREWALL_TCP=")) | split("=")[1:] | join("=")' <<< "$config")"
env_udp="$(jq -r '.Env[] | select(startswith("DERPER_FIREWALL_UDP=")) | split("=")[1:] | join("=")' <<< "$config")"
[[ "$env_tcp" == *80* && "$env_tcp" == *443* ]] || fail "DERPER_FIREWALL_TCP does not mention 80 and 443 (got '$env_tcp')"
[[ "$env_udp" == *3478* ]] || fail "DERPER_FIREWALL_UDP does not mention 3478 (got '$env_udp')"
echo "ok: image metadata declares TCP=[$env_tcp] UDP=[$env_udp]"

# --- 2. The defaults keep all three ports serving ---------------------------
cmd="$(jq -r '[(.Entrypoint // [])[], (.Cmd // [])[]] | join(" ")' <<< "$config")"
case "$cmd" in *"-a :443"*) : ;; *) fail "default command does not listen on :443: $cmd" ;; esac
case "$cmd" in *"-http-port 80"*) : ;; *) fail "default command does not serve HTTP on 80: $cmd" ;; esac
case "$cmd" in *"-stun-port 3478"*) : ;; *) fail "default command does not serve STUN on 3478: $cmd" ;; esac
case "$cmd" in *"-stun"*) : ;; *) fail "default command disables STUN: $cmd" ;; esac
echo "ok: default command keeps TCP/443, TCP/80 and UDP/3478 enabled"
echo "    $cmd"

# --- 3. Smoke test: the listeners really open -------------------------------
name="derper-verify-$$"
cleanup() { docker rm -f "$name" > /dev/null 2>&1 || true; }
trap cleanup EXIT

# No published ports: the ports under test are the container's own listeners.
docker run -d --name "$name" -v /tmp/derper-verify:/var/lib/derper:rw "$ref" > /dev/null \
  || fail "$ref does not start with its default command"

for _ in $(seq 1 30); do
  [[ "$(docker inspect -f '{{.State.Running}}' "$name")" == "true" ]] || { docker logs "$name"; fail "container exited early"; }
  listeners="$(docker exec "$name" netstat -lntu 2> /dev/null || true)"
  if awk '$1 ~ /^tcp/ && $4 ~ /:80$/ {f=1} $1 ~ /^tcp/ && $4 ~ /:443$/ {g=1} $1 ~ /^udp/ && $4 ~ /:3478$/ {h=1} END {exit !(f && g && h)}' <<< "$listeners"; then
    break
  fi
  sleep 1
done

listeners="$(docker exec "$name" netstat -lntu)"
awk '$1 ~ /^tcp/ && $4 ~ /:80$/ {f=1} $1 ~ /^tcp/ && $4 ~ /:443$/ {g=1} $1 ~ /^udp/ && $4 ~ /:3478$/ {h=1} END {exit !(f && g && h)}' <<< "$listeners" \
  || { echo "$listeners"; fail "$ref is not listening on TCP/80, TCP/443 and UDP/3478"; }
echo "ok: listening on TCP/80, TCP/443 and UDP/3478"

docker exec "$name" wget -q -O /dev/null http://127.0.0.1:80/generate_204 \
  || fail "$ref does not answer HTTP on TCP/80"
echo "ok: TCP/80 answers /generate_204"

echo "verified $ref"
