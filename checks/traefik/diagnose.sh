#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Alex Lane (modem7)

# diagnose.sh: why is Traefik not serving something? Routing, certificates and
# middleware, from Traefik's API and from real TLS connections. Read-only, and
# needs nothing from CrowdSec.
#
# Exit: 0 nothing broken, 1 at least one CRIT, 2 bad usage or no API.

set -uo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/common.sh"
require_jq

usage="Usage: troubleshoot.sh traefik [--json] [host...]"
json=false
hosts=()
for arg in "$@"; do
  case "$arg" in
    --json) json=true ;;
    -*) echo "$usage"; exit 2 ;;
    *)
      [[ "$arg" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Not a host name: $arg"; echo "$usage"; exit 2; }
      hosts+=("${arg,,}")
      ;;
  esac
done

# Sent on stdin, so the password is not in the process list.
auth=""
[[ -z "${TRAEFIK_API_USER:-}" ]] ||
  auth="Authorization: Basic $(printf '%s:%s' "$TRAEFIK_API_USER" "${TRAEFIK_API_PASSWORD:-}" | base64 | tr -d '\n')"

work="$(mktemp -d)" || exit 2
trap 'rm -rf "$work"' EXIT SIGTERM SIGINT
# A signal must also end the script; the EXIT trap then removes the files.
trap 'exit 143' SIGTERM SIGINT
findings="$work/findings"
: >"$findings"
crits=0

report() { # level subject message
  local subject message
  [[ "$1" == crit ]] && crits=$((crits + 1))
  # Names, rules and errors come from whoever can label a container.
  { IFS= read -r subject; IFS= read -r message; } < <(jq -rn --arg s "$2" --arg m "$3" \
    "$JQ_PRINTABLE"' ($s | clean), ($m | clean)')
  jq -cn --arg level "$1" --arg subject "$subject" --arg message "$message" \
    '{level: $level, subject: $subject, message: $message}' >>"$findings"
  [[ "$json" == true ]] || "$1" "$subject: $message"
}

api_get() { # path -> body in $work/body, headers in $work/headers, prints the status
  curl -s -o "$work/body" -D "$work/headers" -w '%{http_code}' \
    --connect-timeout 5 --max-time 20 -H @- "$api$1" 2>/dev/null <<<"$auth"
}

# Lists are paged. On the last page X-Next-Page goes back to 1.
api_list() { # path file
  local page=1 next
  : >"$work/pages"
  while :; do
    [[ "$(api_get "$1?per_page=100&page=$page")" == 200 ]] || return 1
    jq -c '.[]' "$work/body" >>"$work/pages" 2>/dev/null || return 1
    next="$(sed -n 's/^[Xx]-[Nn]ext-[Pp]age: *\([0-9]*\).*/\1/p' "$work/headers")"
    [[ -n "$next" ]] && ((next > page)) || break
    page="$next"
  done
  jq -s . "$work/pages" >"$2"
}

stop() { # message
  report crit "Traefik API" "$1"
  [[ "$json" == true ]] && jq -s '{findings: .}' "$findings"
  exit 2
}

if [[ -z "${TRAEFIK_API_URL:-}" ]]; then
  stop "TRAEFIK_API_URL is not set. Example: -e TRAEFIK_API_URL=http://traefik:8080 (Traefik needs its API enabled)"
fi
api="${TRAEFIK_API_URL%/}"
# Refused, and never printed: it would show up in findings and process lists.
# Any @ at all: a password with / or ? in it would pass a narrower check.
[[ "$api" != *@* ]] ||
  stop "Take the user and password out of TRAEFIK_API_URL and set TRAEFIK_API_USER and TRAEFIK_API_PASSWORD."
authority="${api#*://}"

# Where to make TLS and HTTP connections: the API's host unless told otherwise.
address="${TRAEFIK_ADDRESS:-}"
if [[ -z "$address" ]]; then
  address="${authority%%/*}"
  if [[ "$address" == \[* ]]; then
    address="${address%%]*}]"
  else
    address="${address%:*}"
  fi
elif [[ "$address" == *:* && "$address" != \[* ]]; then
  address="[$address]" # a bare IPv6 address
fi

code="$(api_get /api/version)"
case "$code" in
  200) ;;
  401 | 403) stop "$api answered $code. Set TRAEFIK_API_USER and TRAEFIK_API_PASSWORD, or check what limits access to the API." ;;
  404) stop "$api/api/version answered 404. Is this the API's address, and is the API enabled (--api=true)?" ;;
  000 | "") stop "Could not connect to $api. Is this container on a network that reaches Traefik?" ;;
  *) stop "$api/api/version answered $code." ;;
esac
version="$(jq -r '.Version // "unknown"' "$work/body" 2>/dev/null)"
report ok "Traefik API" "reachable, Traefik $version"

api_list /api/entrypoints "$work/entrypoints" &&
  api_list /api/http/routers "$work/routers" &&
  api_list /api/http/services "$work/services" &&
  api_list /api/http/middlewares "$work/middlewares" ||
  stop "Could not read the lists from $api."

# ---- what Traefik itself says is wrong ----
problems=0
for kind in router service middleware; do
  while IFS=$'\t' read -r level name message; do
    report "$level" "$kind $name" "$message"
    problems=$((problems + 1))
  done < <(jq -r '.[] | select(.status != "enabled" or ((.error // []) | length) > 0)
    | [(if .status == "warning" then "warn" else "crit" end), .name,
       (((.error // []) | join("; ")) as $e | if $e == "" then "status is \(.status)" else $e end)]
    | @tsv' "$work/${kind}s")
done
((problems > 0)) || report ok "Configuration" "Traefik reports no errors in $(jq length "$work/routers") HTTP routers"

# ---- servers behind each service ----
while IFS=$'\t' read -r level name message; do
  report "$level" "service $name" "$message"
done < <(jq -r '.[] | select(.loadBalancer.healthCheck != null and .serverStatus != null)
  | [.serverStatus | to_entries[] | select(.value != "UP") | .key] as $down
  | select($down | length > 0)
  | [(if ($down | length) == (.serverStatus | length) then "crit" else "warn" end), .name,
     "health check fails for \($down | join(", "))"]
  | @tsv' "$work/services")
unchecked="$(jq '[.[] | select(.loadBalancer != null and .loadBalancer.healthCheck == null)] | length' "$work/services")"
((unchecked == 0)) || report info "Servers" \
  "$unchecked service(s) have no health check, so Traefik cannot say whether their servers are up"

# ---- entry points nothing uses ----
while read -r name; do
  report info "entry point $name" "no HTTP router uses it (expected if it only serves TCP, metrics or ping)"
done < <(jq -rn --slurpfile e "$work/entrypoints" --slurpfile r "$work/routers" \
  '([$r[0][] | (.using // .entryPoints // [])[]] | unique) as $used
   | $e[0][].name | select(. as $n | $used | index($n) | not)')

# ---- host names and their certificates ----
# host, TLS entry point port (empty without TLS), router
jq -r --slurpfile e "$work/entrypoints" '
  ($e[0] | map({key: .name, value: (.address | capture(":(?<p>[0-9]+)(/[a-z]+)?$").p)}) | from_entries) as $port
  | .[] | select(.status == "enabled" and .provider != "internal") | . as $r
  # Drop negated groups, then negated matchers. Matcher names ignore case.
  | [.rule | gsub("!\\s*(?<g>\\((?:[^()`]|`[^`]*`|\\g<g>)*\\))"; "") | scan("(!?)(?i:host)\\(([^)]*)\\)") | select(.[0] == "") | .[1] | scan("[`\"]([^`\"]+)[`\"]") | .[0]]
  | .[] as $host
  | ($r.using // $r.entryPoints // [])[] as $ep
  | [($host | ascii_downcase), ($port[$ep] // ""), (if $r.tls then "tls" else "plain" end), $r.name]
  | @tsv' "$work/routers" | sort -u >"$work/hosts"

wanted() { # host: true when no hosts were named, or this one was
  ((${#hosts[@]} == 0)) && return 0
  local h
  for h in "${hosts[@]}"; do [[ "$h" == "$1" ]] && return 0; done
  return 1
}

check_certificate() { # host port
  local host="$1" port="$2" pem="$work/cert.pem" who="certificate $1:$2"
  # s_client fails when Traefik wants a client certificate, after sending its own.
  timeout 10 openssl s_client -connect "$address:$port" -servername "$host" </dev/null >"$work/tls" 2>/dev/null
  if ! openssl x509 -in "$work/tls" >"$pem" 2>/dev/null; then
    report warn "$who" "no certificate from $address:$port. Either Traefik is not there (set TRAEFIK_ADDRESS) or it refuses this name (sniStrict with no certificate for it)."
    return
  fi
  local subject name_check
  subject="$(openssl x509 -in "$pem" -noout -subject)"
  # Its exit status differs between OpenSSL versions, so read what it says.
  name_check="$(openssl x509 -in "$pem" -noout -checkhost "$host")"
  if [[ "$subject" == *"TRAEFIK DEFAULT CERT"* ]]; then
    report crit "$who" "Traefik serves its default certificate: no certificate for this name was issued or loaded"
  elif [[ "$name_check" == *"does NOT match"* ]]; then
    report crit "$who" "the certificate is for another name"
  elif ! openssl x509 -in "$pem" -noout -checkend 0 >/dev/null; then
    report crit "$who" "expired: $(openssl x509 -in "$pem" -noout -enddate | cut -d= -f2)"
  elif ! openssl x509 -in "$pem" -noout -checkend $((14 * 86400)) >/dev/null; then
    report warn "$who" "expires within 14 days: $(openssl x509 -in "$pem" -noout -enddate | cut -d= -f2)"
  else
    report ok "$who" "valid until $(openssl x509 -in "$pem" -noout -enddate | cut -d= -f2)"
  fi
}

while IFS=$'\t' read -r host port; do
  wanted "$host" && check_certificate "$host" "$port"
done < <(awk -F'\t' '$3 == "tls" && $2 != "" {print $1 "\t" $2}' "$work/hosts" | sort -u)

request() { # host port tls|plain
  local host="$1" port="$2" scheme=http status who
  [[ "$3" == tls ]] && scheme=https
  who="request $scheme://$host:$port/"
  # -k on purpose: no credentials are sent, only the status is read, and the
  # certificate is checked above. A bad one must not hide what is behind it.
  status="$(curl -skS -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 20 \
    --connect-to "$host:$port:$address:$port" "$scheme://$host:$port/" 2>"$work/curl")"
  if [[ "$status" == 000 ]] && grep -qiE "certificate required|bad certificate" "$work/curl"; then
    report info "$who" "Traefik asks for a client certificate, so the app was not reached"
    return
  fi
  case "$status" in
    2?? | 3??) report ok "$who" "answered $status" ;;
    401) report info "$who" "answered 401: it asks for a login" ;;
    403) report warn "$who" "answered 403: a middleware or the app refused it (a CrowdSec ban looks like this)" ;;
    404) report warn "$who" "answered 404: the app has nothing at /, or the router's rule needs a path" ;;
    502) report crit "$who" "answered 502: Traefik cannot reach the app (wrong port, or not on a shared network)" ;;
    503) report crit "$who" "answered 503: no healthy server behind the service" ;;
    504) report crit "$who" "answered 504: the app did not answer in time" ;;
    000 | "") report crit "$who" "no answer from $address:$port" ;;
    *) report warn "$who" "answered $status" ;;
  esac
}

# ---- a real request to each named host ----
for host in "${hosts[@]}"; do
  lines="$(awk -F'\t' -v h="$host" '$1 == h && $2 != "" {print $2 "\t" $3}' "$work/hosts" | sort -u)"
  if [[ -z "$lines" ]]; then
    report crit "host $host" "no working HTTP router has Host(\`$host\`). A container Traefik ignored, a disabled router above, or a HostRegexp rule (not checked) can explain it."
    continue
  fi
  while IFS=$'\t' read -r port kind; do
    request "$host" "$port" "$kind"
  done <<<"$lines"
done

[[ "$json" == true ]] && jq -s '{findings: .}' "$findings"
((crits == 0))
