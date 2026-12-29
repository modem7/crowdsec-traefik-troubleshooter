#!/usr/bin/env bats
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Alex Lane (modem7)

# `troubleshoot.sh traefik`. What Traefik really answers is checked by
# tests/e2e/traefik.sh; this covers what a real one does not easily produce.

load test_helper.bash

setup() {
  cd "$BATS_TEST_DIRNAME/.."
  unset TRAEFIK_API_URL TRAEFIK_ADDRESS TRAEFIK_API_USER TRAEFIK_API_PASSWORD CROWDSEC_LAPI_URL
}

teardown() {
  stop_mock_lapi
  [[ -z "${TLS_PID:-}" ]] || kill "$TLS_PID" 2>/dev/null || true
}

# A TLS server with a certificate for app.test, and an API with one router on it.
tls_and_api() { # tls-port api-port rule
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$BATS_TEST_TMPDIR/k" \
    -out "$BATS_TEST_TMPDIR/c" -days 90 -subj /CN=app.test \
    -addext subjectAltName=DNS:app.test 2>/dev/null
  openssl s_server -accept "$1" -cert "$BATS_TEST_TMPDIR/c" -key "$BATS_TEST_TMPDIR/k" \
    -www -quiet >/dev/null 2>&1 3>&- &
  TLS_PID=$!
  start_mock_lapi "$2" "    def do_GET(self):
        path = self.path.partition('?')[0]
        body = b'[]'
        if path == '/api/version':
            body = b'{\"Version\": \"3.8.3\"}'
        elif path == '/api/entrypoints':
            body = b'[{\"name\": \"websecure\", \"address\": \"[::1]:$1\"}]'
        elif path == '/api/http/routers':
            body = b'''[{\"name\": \"a@docker\", \"status\": \"enabled\", \"using\": [\"websecure\"], \"tls\": {}, \"rule\": \"$3\"}]'''
        self.send_response(200); self.end_headers()
        self.wfile.write(body)"
  sleep 0.5
}

@test "a healthy host exits 0, and excluded or negated hosts are ignored" {
  tls_and_api 8241 8242 'host(`app.test`) && !(Host(`no.test`) || Path(`/x`)) && !Host(`not.test`)'
  TRAEFIK_API_URL=http://127.0.0.1:8242 run bash troubleshoot.sh traefik --json
  echo "$output"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '[.findings[] | select(.subject | startswith("certificate"))]
    | length == 1 and .[0].level == "ok" and .[0].subject == "certificate app.test:8241"'
}

@test "a certificate for another name is CRIT" {
  tls_and_api 8243 8244 'Host(`other.test`)'
  TRAEFIK_API_URL=http://127.0.0.1:8244 run bash troubleshoot.sh traefik
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"for another name"* ]]
}

@test "refuses a password in TRAEFIK_API_URL and never prints it" {
  for url in http://admin:S3cretPw@127.0.0.1:8080 'http://admin:S3cret/Pw@127.0.0.1:8080'; do
    TRAEFIK_API_URL="$url" run bash troubleshoot.sh traefik --json
    [ "$status" -eq 2 ]
    [[ "$output" == *"TRAEFIK_API_USER"* ]]
    [[ "$output" != *"S3cret"* ]]
  done
}

@test "signs in with basic auth, and strips control characters from names" {
  # A made-up password with characters that need escaping. The header is worked
  # out here so that no encoded value sits in the file for secret scanners.
  local password='p"w\d' want
  want="$(printf 'admin:%s' "$password" | base64)"
  start_mock_lapi 8245 "    def do_GET(self):
        if self.headers.get('Authorization') != 'Basic ${want}':
            self.send_response(401); self.end_headers(); return
        path = self.path.partition('?')[0]
        body = b'[]'
        if path == '/api/version':
            body = b'{\"Version\": \"3.8.3\"}'
        elif path == '/api/http/routers':
            body = b'[{\"name\": \"a\\\\u001b[2Jb\", \"status\": \"disabled\", \"rule\": \"x\"}]'
        self.send_response(200); self.end_headers()
        self.wfile.write(body)"
  TRAEFIK_API_URL=http://127.0.0.1:8245 TRAEFIK_API_USER=admin TRAEFIK_API_PASSWORD="$password" \
    run bash troubleshoot.sh traefik
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"router a[2Jb"* ]]
  [[ "$output" != *$'\e[2J'* ]]
}

@test "needs TRAEFIK_API_URL, and nothing from CrowdSec" {
  run bash troubleshoot.sh traefik
  [ "$status" -eq 2 ]
  [[ "$output" == *"TRAEFIK_API_URL"* ]]
  [[ "$output" != *"CROWDSEC_LAPI_URL"* ]]
}

@test "says how to sign in when the API answers 401" {
  start_mock_lapi 8231 "    def do_GET(self):
        self.send_response(401); self.end_headers()"
  TRAEFIK_API_URL=http://127.0.0.1:8231 run bash troubleshoot.sh traefik
  [ "$status" -eq 2 ]
  [[ "$output" == *"TRAEFIK_API_USER"* ]]
}

@test "reads every page of a list" {
  start_mock_lapi 8232 "    def do_GET(self):
        path, _, query = self.path.partition('?')
        nxt, body = '1', b'[]'
        if path == '/api/version':
            body = b'{\"Version\": \"3.8.3\"}'
        elif path == '/api/http/routers':
            if 'page=2' in query:
                body = b'[{\"name\": \"second@docker\", \"status\": \"disabled\", \"rule\": \"x\", \"error\": [\"only on page two\"]}]'
            else:
                nxt = '2'
        self.send_response(200); self.send_header('X-Next-Page', nxt); self.end_headers()
        self.wfile.write(body)"
  TRAEFIK_API_URL=http://127.0.0.1:8232 run bash troubleshoot.sh traefik --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e 'any(.findings[]; .message == "only on page two")'
}
