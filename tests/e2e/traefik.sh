#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Alex Lane (modem7)

# troubleshoot.sh traefik against a real Traefik. See Dockerfile.traefik.
set -uo pipefail
mkdir -p /tmp/t && cd /tmp/t || exit 1

cert() { # name days
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$1.key" -out "$1.crt" \
    -days "$2" -subj "/CN=$1" -addext "subjectAltName=DNS:$1" 2>/dev/null
}
cert good.test 90
cert soon.test 3
cert mtls.test 90

cat >dynamic.yml <<'YML'
tls:
  certificates:
    - {certFile: /tmp/t/good.test.crt, keyFile: /tmp/t/good.test.key}
    - {certFile: /tmp/t/soon.test.crt, keyFile: /tmp/t/soon.test.key}
    - {certFile: /tmp/t/mtls.test.crt, keyFile: /tmp/t/mtls.test.key}
  options:
    mutual: {clientAuth: {caFiles: [/tmp/t/good.test.crt], clientAuthType: RequireAndVerifyClientCert}}
http:
  routers:
    good: {rule: "Host(`good.test`)", service: up, entryPoints: [websecure], tls: {}}
    soon: {rule: "Host(`soon.test`)", service: up, entryPoints: [websecure], tls: {}}
    mtls: {rule: "Host(`mtls.test`)", service: up, entryPoints: [websecure], tls: {options: mutual}}
    nocert: {rule: "Host(`nocert.test`)", service: up, entryPoints: [websecure], tls: {}}
    nomw: {rule: "Host(`nomw.test`)", service: up, middlewares: [ghost], entryPoints: [web]}
    nosvc: {rule: "Host(`nosvc.test`)", service: ghost, entryPoints: [web]}
    badrule: {rule: "Hots(`x.test`)", service: up, entryPoints: [web]}
    down: {rule: "Host(`down.test`)", service: dead, entryPoints: [web]}
    gone: {rule: "Host(`gone.test`)", service: closed, entryPoints: [web]}
  services:
    up: {loadBalancer: {servers: [{url: "http://127.0.0.1:8080"}]}}
    dead: {loadBalancer: {healthCheck: {path: /, interval: 1s}, servers: [{url: "http://127.0.0.1:1"}]}}
    closed: {loadBalancer: {servers: [{url: "http://127.0.0.1:2"}]}}
YML

traefik --api.insecure=true --providers.file.filename=/tmp/t/dynamic.yml \
  --entrypoints.web.address=:80 --entrypoints.websecure.address=:443 \
  --entrypoints.spare.address=:9000 >traefik.log 2>&1 &
for _ in $(seq 1 30); do
  curl -fsS http://127.0.0.1:8080/api/version >/dev/null 2>&1 && break
  sleep 1
done
sleep 3

export TRAEFIK_API_URL=http://127.0.0.1:8080
out="$(bash /app/troubleshoot.sh traefik --json gone.test down.test good.test mtls.test nowhere.test)"
code=$?
failed=0
expect() { # name jq-filter
  if jq -e "$2" <<<"$out" >/dev/null; then echo "ok - $1"; else echo "not ok - $1"; failed=1; fi
}
has() { # level subject-regex message-regex
  printf 'any(.findings[]; .level == "%s" and (.subject | test("%s")) and (.message | test("%s")))' "$1" "$2" "$3"
}
[[ "$code" == 1 ]] && echo "ok - exits 1 when something is broken" || { echo "not ok - exit $code"; failed=1; }
expect "missing middleware" "$(has crit '^router nomw@file' 'ghost')"
expect "missing service" "$(has crit '^router nosvc@file' 'ghost')"
expect "bad rule" "$(has crit '^router badrule@file' 'unsupported function')"
expect "failed health check" "$(has crit '^service dead@file' 'health check fails')"
expect "unused entry point" "$(has info '^entry point spare' 'no HTTP router')"
expect "good certificate" "$(has ok '^certificate good.test:443' 'valid until')"
expect "good request" "$(has ok '^request https://good.test:443/' 'answered')"
expect "certificate behind mutual TLS" "$(has ok '^certificate mtls.test:443' 'valid until')"
expect "client certificate is not a failure" "$(has info '^request https://mtls.test:443/' 'client certificate')"
expect "unreachable app" "$(has crit 'gone.test' '502')"
expect "no healthy server" "$(has crit 'down.test' '503')"
expect "unknown host" "$(has crit '^host nowhere.test' 'no working HTTP router')"
expect "unnamed hosts are not checked when hosts are named" '[.findings[] | select(.subject | test("soon|nocert"))] | length == 0'

all="$(bash /app/troubleshoot.sh traefik)"
echo "$all"
out="$(bash /app/troubleshoot.sh traefik --json)"
expect "expiring certificate" "$(has warn '^certificate soon.test:443' 'expires within')"
expect "default certificate" "$(has crit '^certificate nocert.test:443' 'default certificate')"

bash /app/troubleshoot.sh traefik 'bad;host' >/dev/null
[[ $? == 2 ]] && echo "ok - rejects a bad host name" || { echo "not ok - bad host accepted"; failed=1; }
TRAEFIK_API_URL=http://127.0.0.1:1 bash /app/troubleshoot.sh traefik >/dev/null
[[ $? == 2 ]] && echo "ok - no API exits 2" || { echo "not ok - unreachable API"; failed=1; }
exit "$failed"
