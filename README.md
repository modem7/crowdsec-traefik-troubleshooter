# crowdsec-traefik-troubleshooter

[![CI](https://github.com/modem7/crowdsec-traefik-troubleshooter/actions/workflows/ci.yml/badge.svg)](https://github.com/modem7/crowdsec-traefik-troubleshooter/actions/workflows/ci.yml)
[![status-badge](https://woodpecker.modem7.com/api/badges/3/status.svg)](https://woodpecker.modem7.com/repos/3)
[![Last Commit](https://img.shields.io/github/last-commit/modem7/crowdsec-traefik-troubleshooter)](https://github.com/modem7/crowdsec-traefik-troubleshooter/commits/master)
[![Docker Pulls](https://img.shields.io/docker/pulls/modem7/crowdsec-traefik-troubleshooter)](https://hub.docker.com/r/modem7/crowdsec-traefik-troubleshooter)
[![Docker Image Size](https://img.shields.io/docker/image-size/modem7/crowdsec-traefik-troubleshooter)](https://hub.docker.com/r/modem7/crowdsec-traefik-troubleshooter)
[![Setup manual](https://gitmanual.com/modem7/crowdsec-traefik-troubleshooter/badge.svg)](https://gitmanual.com/modem7/crowdsec-traefik-troubleshooter)

Find out why CrowdSec or Traefik is not doing what you expect. It is a small,
unprivileged Docker container that runs once, prints what it found and exits.
It needs no daemon, no `docker.sock`, no host networking and no capabilities.

> New to CrowdSec with Traefik? Start with the [starter stack](examples/starter/README.md).
>
> Formerly `crowdsec-troubleshooter`. The old image names still get every update.
> Images built before the rename can no longer tell you they are out of date: pull again.

Prefer step-by-step instructions for your system? [GitManual](https://gitmanual.com/modem7/crowdsec-traefik-troubleshooter)
builds them from this repo. It is a third-party site and generates them
automatically: where it differs from this README, follow this README.

## Which command do I run?

| Your question | Command | Needs |
|---|---|---|
| Is my setup healthy? | [no command](#quick-start) | `CROWDSEC_LAPI_URL` |
| Why is this IP blocked? | [`check-ip`](#is-this-ip-banned-check-ip) | LAPI URL and a bouncer key |
| Why is Traefik not serving this? | [`traefik`](#traefik-diagnosis-traefik) | `TRAEFIK_API_URL` |
| Is the blocklist my firewall reads right? | [`blocklist-check`](#is-the-firewall-blocklist-right-blocklist-check) | the list URL |
| Does a ban really block? | [`live-test`](#does-blocking-work-live-test-and-appsec-test) | LAPI URL and a machine credential |
| Is AppSec inspecting requests? | [`appsec-test`](#does-blocking-work-live-test-and-appsec-test) | LAPI URL and a machine credential |
| Is this a known bug? | [`issues`](#known-issues-issues) | nothing |

## Quick start

```bash
docker run --rm -e CROWDSEC_LAPI_URL=http://crowdsec:8080 modem7/crowdsec-traefik-troubleshooter
```

Run it on a Docker network that reaches CrowdSec (`--network your-network`).

That runs the tier-0 checks with **no credential of any kind**: LAPI liveness,
log-parsing activity, which Traefik bouncer you have, a check of the LAPI URL
itself, whether the image is out of date and a `cscli hub update`/`upgrade`
reminder. When a check cannot run, it prints what it needs, why, and how to add it.

Rather not type `-e` flags? Use the [wizard](#guided-setup-wizardsh).

### Windows, macOS and Linux

The image is a Linux container, so Docker Desktop runs it on Windows and macOS
too. This line also works in PowerShell:

```powershell
docker run --rm -e CROWDSEC_LAPI_URL=http://crowdsec:8080 modem7/crowdsec-traefik-troubleshooter
```

## Commands

The examples shorten values to `...`. [`FLAGS.md`](./FLAGS.md) lists every
variable, mount and flag.

### Is this IP banned? `check-ip`

```bash
# One address: ban status and reason
docker run --rm -e CROWDSEC_LAPI_URL=... -e CROWDSEC_LAPI_KEY=... \
  modem7/crowdsec-traefik-troubleshooter check-ip 198.51.100.23

# Several addresses, as JSON for a script (exit 3 if any is banned)
docker run --rm -e CROWDSEC_LAPI_URL=... -e CROWDSEC_LAPI_KEY=... \
  modem7/crowdsec-traefik-troubleshooter check-ip --json 198.51.100.23 2001:db8::1
```

A [machine credential](#the-tier-model) adds why the address was banned.

### Traefik diagnosis: `traefik`

Why is Traefik not serving something? It needs only Traefik's API, nothing from
CrowdSec, and changes nothing. Run it on a network that reaches Traefik:

```bash
docker run --rm --network your-traefik-network \
  -e TRAEFIK_API_URL=http://traefik:8080 \
  modem7/crowdsec-traefik-troubleshooter traefik app.example.com
```

It reports the errors Traefik has for routers, services and middleware, failed
health checks, entry points no HTTP router uses, and the certificate Traefik really
serves for each TLS host (default, wrong name, expired or expiring). Naming
hosts limits the certificate checks to them, and requests `/` on each entry point
that serves them, saying what the status means.

| Setting | For |
|---|---|
| `TRAEFIK_API_USER`, `TRAEFIK_API_PASSWORD` | an API behind basic auth |
| `TRAEFIK_ADDRESS` | host to connect to (no port), if not the API's |
| `--json` | findings as JSON |

Exit codes: `0` nothing broken, `1` something is, `2` usage error, or
the API could not be read.

It does not check TCP or UDP routers, `HostRegexp` rules, whether a certificate
chain is trusted (a Let's Encrypt staging certificate passes), or whether a
service without a health check is up.

### Is the firewall blocklist right? `blocklist-check`

```bash
# A bouncer key adds a comparison with CrowdSec
docker run --rm modem7/crowdsec-traefik-troubleshooter blocklist-check http://blocklist-mirror:41412/security/blocklist
```

### Does blocking work? `live-test` and `appsec-test`

`live-test` adds a real test ban, checks that it blocks, then removes it.
`appsec-test` checks that AppSec (the WAF) inspects requests to the target.

Both need a machine credential, which is a login and password that can change
bans. [`setup/register_machine.sh`](./setup/register_machine.sh) creates it.
The file is read inside the container, so mount it:

```bash
docker run --rm -e CROWDSEC_LAPI_URL=... \
  -e CROWDSEC_MACHINE_CREDENTIALS_FILE=/creds/machine.json \
  -v /path/on/host/machine.json:/creds/machine.json:ro \
  modem7/crowdsec-traefik-troubleshooter live-test --target-url https://your-service.example.com
```

```bash
docker run --rm -e CROWDSEC_LAPI_URL=... \
  -e CROWDSEC_MACHINE_CREDENTIALS_FILE=/creds/machine.json \
  -v /path/on/host/machine.json:/creds/machine.json:ro \
  modem7/crowdsec-traefik-troubleshooter appsec-test --target-url https://your-service.example.com
```

### Known issues: `issues`

A list of common CrowdSec and Traefik problems that no check can detect. It is
built into the image, so it needs no credential and no network.

```bash
docker run --rm modem7/crowdsec-traefik-troubleshooter issues                    # list all entries
docker run --rm modem7/crowdsec-traefik-troubleshooter issues search bridge      # search title/symptom/fix text
docker run --rm modem7/crowdsec-traefik-troubleshooter issues traefik-plugin-tls-mtls-confusion  # full detail + link
```

[About the list](./docs/known-issues.md): sources, coverage and how it is updated.

## The tier model

The more you give the tool, the more it can check. Tier 0 is enough to start.

![The four tiers. Tier 0 needs only the LAPI URL, tier 1 adds a bouncer key, tier 2 a machine credential, tier 3 read-only host files. traefik, blocklist-check and issues do not need a tier.](./docs/diagrams/credential-tiers.svg)

| Tier | Unlocks with | What it adds |
|---|---|---|
| 0 | Nothing beyond `CROWDSEC_LAPI_URL` | LAPI liveness, log-parsing activity, bouncer-type fingerprint (legacy or modern plugin), LAPI-URL scope heuristic, `cscli hub update`/`upgrade` cron advisory, image freshness, optional auth-bypass comparison |
| 1 | A dedicated **read-only bouncer key** | Ban-count stats (automatic), `check-ip` — the block checker; with `CROWDSEC_LAPI_URL`, the comparison in `blocklist-check` |
| 2 | A **machine credential** (read-write) | Live block/unban test, AppSec probe, and for `check-ip` the service, client, requests, time window, past bans and allowlist status |
| 3 | **Read-only host file mounts** | `DOCKER-USER` chain evidence, duplicate-acquisition detection, syslog hinting, compose-file hardening audit, and for `check-ip` clients challenged but not banned (Traefik access log; `check-ip` needs no `--tier 3` for this) |

Nothing needs `docker.sock`, `--privileged`, `NET_ADMIN`/`NET_RAW`, or host
networking, at any tier. See [`DESIGN.md`](./DESIGN.md) for the reasoning
behind every one of these boundaries — most of them exist because an earlier
draft of this tool assumed more access than it turned out to actually need.

For the full list of every `-e` var, `-v` mount, and CLI flag this tool
reads — what each one unlocks, what's required alongside it, and the exact
`docker run` invocation for each tier — see
[`FLAGS.md`](./FLAGS.md).

## What it connects to

CrowdSec bans live in its Local API (LAPI). The Traefik bouncer and the
Cloudflare Worker bouncer only poll LAPI and apply what it says, so "why is this
not blocked" is a LAPI question, and the tool is built around that.

![The container makes outbound requests to CrowdSec LAPI, Traefik, your service, a blocklist, GitHub and an IP echo service, and reads host files mounted read-only.](./docs/diagrams/what-it-talks-to.svg)

[`docs/diagrams.md`](./docs/diagrams.md) also shows how one run is dispatched.

There is no daemon mode, on purpose: schedule `docker run --rm` if you want
monitoring. [Why](./DESIGN.md#why-no-daemon-mode).

## Guided setup: `wizard.sh`

Typing out `CROWDSEC_LAPI_URL`/`CROWDSEC_LAPI_KEY`/`CROWDSEC_MACHINE_CREDENTIALS_FILE`
by hand every run gets old fast, especially with the `-v` mount the last
one needs. `wizard.sh` (Linux only — runs on the host, not inside the
container) prompts for whatever a given action actually needs, remembers
what you enter in `./.crowdsec-troubleshooter.env` for next time, and
launches the real `docker run` for you.

No clone needed — run it straight from the repo:

```bash
curl -fsSL https://raw.githubusercontent.com/modem7/crowdsec-traefik-troubleshooter/master/wizard.sh | bash -s -- wellness
```

`-s --` matters: without it, `bash` tries to open a file literally named
`wellness` instead of passing it as an argument to the piped script. Every
prompt reads from `/dev/tty` explicitly rather than the script's own
stdin (which the pipe above is using to deliver the script itself) — this
is what makes prompting actually work over a pipe instead of every answer
silently coming back empty.

Or clone the repo and run it locally, same commands either way:

```bash
./wizard.sh                                        # interactive menu
./wizard.sh --compose ./docker-compose.yml wellness # auto-suggest from your compose file
./wizard.sh check-ip 198.51.100.23
./wizard.sh live-test https://your-service.example.com
```

Every value it resolves follows the same priority: a shell env var you've
already exported wins, then a previously-saved value, then a
`docker-compose.yml`-derived suggestion (best-effort — it looks for
`crowdsecurity/crowdsec`, `*traefik-crowdsec-bouncer`, and
`crowdsecurity/cloudflare-worker-bouncer` images and reads their `ports:`/
`networks:`/`environment:` blocks), then blank. Nothing is silently
overwritten — every prompt shows its default and Enter keeps it. The saved
file is `chmod 600`'d; treat it like any other credentials file and
`.gitignore` it if this directory is a git repo.

## Ready-to-use configs

[`examples/`](./examples/) has copy-pasteable starting points instead of
building a `docker run` invocation by hand:

- [`docker-compose.troubleshooter-addon.yml`](./examples/docker-compose.troubleshooter-addon.yml) —
  add as a service to whichever compose stack you're already running;
  every optional `-e`/`-v` is present but commented out.
- [`docker-compose.scenario-a-traefik-plugin.yml`](./examples/docker-compose.scenario-a-traefik-plugin.yml) —
  a full CrowdSec + Traefik plugin bouncer stack, including a securely
  exposed (internal-network-only) Traefik API so `check_bouncer_type.sh`
  can actually confirm the plugin bouncer is registered.
- [`docker-run.bare-metal-crowdsec.sh`](./examples/docker-run.bare-metal-crowdsec.sh) —
  the [bare-metal](./docs/bare-metal.md) case, as a runnable script with
  the real host paths already wired up.

## Bare-metal / non-Docker CrowdSec installs

CrowdSec does not have to run in Docker. Tiers 0 to 2 only call LAPI over HTTP,
so point `CROWDSEC_LAPI_URL` at wherever it listens. Only the tier-3 host paths
differ. See [bare-metal installs](./docs/bare-metal.md), which also covers
running a bare-metal and a Dockerized CrowdSec side by side.

## Images

Published to both registries on every successful build — pick whichever fits your setup:

```bash
docker pull modem7/crowdsec-traefik-troubleshooter:latest        # Docker Hub — via Woodpecker
docker pull ghcr.io/modem7/crowdsec-traefik-troubleshooter:latest # GHCR — via GitHub Actions
```

Docker Hub builds on every push to `master` that touches the image's actual
source (`Dockerfile`, `lib/`, `checks/`, `setup/`, `versioncheck/`,
`capability_check.sh`, `troubleshoot.sh`) — see `.woodpecker.yml`. GHCR
publishes only after the `CI` GitHub Actions workflow has actually succeeded
for that commit — see `.github/workflows/publish-ghcr.yml` — so an image
can't land on GHCR without every lint/test/build check passing first. Both
are multi-arch (`linux/amd64` + `linux/arm64`).

## More documentation

- [`FLAGS.md`](./FLAGS.md): every variable, mount and flag
- [`DESIGN.md`](./DESIGN.md): why it is built this way
- [`CONTRIBUTING.md`](./CONTRIBUTING.md): testing, CI and open questions
- [`docs/diagrams.md`](./docs/diagrams.md): diagrams, with the code behind them

## License

[AGPL-3.0-or-later](LICENSE), with attribution terms in [NOTICE](NOTICE). Versions released before the change remain available under MIT.
