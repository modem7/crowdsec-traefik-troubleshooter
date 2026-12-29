#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Alex Lane (modem7)

# Starts examples/starter and proves that a ban blocks a request.
# Usage: tests/starter/run.sh [--https] [--appsec] [-f extra.yml]
# TROUBLESHOOTER_IMAGE: if set, also run that image against the stack.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
dir=examples/starter

# This test ends with `down -v`: never run it over an install that exists.
existing="$(docker ps -aq --filter label=com.docker.compose.project=crowdsec-starter
  docker volume ls -q --filter label=com.docker.compose.project=crowdsec-starter)"
if [[ -n "$existing" ]]; then
  echo "A crowdsec-starter stack or its volumes already exist here. This test would delete them."
  exit 2
fi

files=(-f "$dir/compose.yml")
https=false
appsec=false
# The troubleshooter needs Traefik's API.
[[ -n "${TROUBLESHOOTER_IMAGE:-}" ]] && files+=(-f "$dir/compose.api.yml")
while (($#)); do
  case "$1" in
    --https) https=true; files+=(-f "$dir/compose.https.yml") ;;
    --appsec) appsec=true; files+=(-f "$dir/compose.appsec.yml") ;;
    -f) files+=(-f "$2"); shift ;;
    *) echo "Unknown option: $1"; exit 2 ;;
  esac
  shift
done

# A throwaway key, and no registration with CrowdSec's central API from CI.
BOUNCER_KEY="$(openssl rand -hex 32)"
export BOUNCER_KEY DISABLE_ONLINE_API=true BOUNCER_UPDATE_SECONDS=2
export ACME_EMAIL=ci@example.com

compose() { docker compose --project-directory "$dir" "${files[@]}" "$@"; }

cleanup() {
  local code=$?
  ((code == 0)) || compose logs --tail 60
  compose down -v >/dev/null 2>&1
  exit "$code"
}
trap cleanup EXIT SIGTERM SIGINT

if [[ "$https" == true ]]; then
  # No certificate can be issued here, so Traefik serves its default one.
  opts=(-k --resolve whoami.localhost:443:127.0.0.1)
  base=https://whoami.localhost
else
  opts=(-H 'Host: whoami.localhost')
  base=http://127.0.0.1
fi

status() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${opts[@]}" "$base${1:-/}"; }

wait_status() { # code path
  local got=""
  for _ in $(seq 1 90); do
    got="$(status "${2:-/}")"
    [[ "$got" == "$1" ]] && return 0
    sleep 1
  done
  echo "Last status for ${2:-/}: $got, wanted $1"
  return 1
}

fail() { echo "FAIL: $1"; exit 1; }

compose up -d --wait --wait-timeout 300 || fail "the stack did not start"
wait_status 200 || fail "whoami does not answer"
echo "ok - whoami answers"

ip="$(curl -s --max-time 5 "${opts[@]}" "$base/" | sed -n 's/^X-Real-Ip: //p' | tr -d '\r')"
[[ -n "$ip" ]] || fail "no client address in the answer"

compose exec -T crowdsec cscli decisions add --ip "$ip" --duration 10m || fail "could not add the ban"
wait_status 403 || fail "banned address still answers"
echo "ok - a banned address is refused"

compose exec -T crowdsec cscli decisions delete --ip "$ip" || fail "could not remove the ban"
wait_status 200 || fail "still refused after the ban was removed"
echo "ok - removing the ban lets it back in"

if [[ "$appsec" == true ]]; then
  wait_status 403 /.env || fail "AppSec did not refuse a request for /.env"
  [[ "$(status /)" == 200 ]] || fail "AppSec also refuses a normal request"
  echo "ok - AppSec refuses a probe"
fi

read_log() {
  compose exec -T crowdsec cscli metrics show acquisition -o json |
    jq -e '[.acquisition | to_entries[] | select(.key | endswith("/var/log/traefik/access.log")) | .value.reads] | add > 0' >/dev/null
}
ok=false
for _ in $(seq 1 30); do
  read_log && { ok=true; break; }
  sleep 1
done
[[ "$ok" == true ]] || { compose exec -T crowdsec cscli metrics; fail "CrowdSec is not reading Traefik's access log"; }
echo "ok - CrowdSec reads the access log"

if [[ -n "${TROUBLESHOOTER_IMAGE:-}" ]]; then
  out="$(docker run --rm --network crowdsec-starter-crowdsec \
    -e CROWDSEC_LAPI_URL=http://crowdsec:8080 -e CROWDSEC_LAPI_KEY="$BOUNCER_KEY" \
    -e TRAEFIK_API_URL=http://traefik:8080 "$TROUBLESHOOTER_IMAGE" --tier 1 2>&1)"
  echo "$out"
  if [[ "$out" != *"Traefik plugin bouncer detected"* ]]; then
    fail "the troubleshooter did not detect the bouncer"
  fi
  echo "ok - the troubleshooter detects the bouncer"
  # Over HTTPS there is no real certificate here, which it rightly reports.
  if [[ "$https" == false ]]; then
    docker run --rm --network crowdsec-starter-crowdsec -e TRAEFIK_API_URL=http://traefik:8080 \
      "$TROUBLESHOOTER_IMAGE" traefik whoami.localhost || fail "traefik diagnosis reports a fault on a working stack"
    echo "ok - the troubleshooter finds no Traefik fault"
  fi
fi
