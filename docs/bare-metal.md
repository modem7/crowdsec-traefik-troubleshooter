# Bare-metal / non-Docker CrowdSec installs

This tool always runs as a container itself (`docker run --rm ...`), but
the CrowdSec it's checking doesn't have to — tiers 0–2 are pure HTTP calls
to LAPI, so a `cscli`/apt-installed CrowdSec works exactly the same as a
Dockerized one; point `CROWDSEC_LAPI_URL` at wherever LAPI actually
listens (a LAN IP/hostname, most likely, since there's no shared
docker-compose network to use a service name on — `check_lapi_url_scope.sh`
flagging that pattern in this case is expected, not a problem). `wizard.sh`
already degrades gracefully too: `detect_crowdsec_compose_file()` only
looks for a *running Docker container* image-matching `crowdsecurity/crowdsec`,
finds nothing on a bare-metal install, and falls straight through to its
normal manual-prompt flow — no separate mode or flag needed.

The only thing that changes is which **host paths** to bind-mount for tier
3, since a package install uses different real paths than a docker-compose
volume layout. Verified against CrowdSec's actual default `config.yaml`
and the firewall bouncer's own packaged config, not assumed:

| Tier 3 check | Docker-compose example (existing) | Bare-metal equivalent |
|---|---|---|
| `check_docker_chain.sh` (firewall bouncer config+log) | `./firewall-bouncer.yaml:/mnt/bouncer/firewall-bouncer.yaml:ro` + `./firewall-bouncer.log:/mnt/bouncer/firewall-bouncer.log:ro` | `/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml:/mnt/bouncer/firewall-bouncer.yaml:ro` + `/var/log/crowdsec-firewall-bouncer.log:/mnt/bouncer/firewall-bouncer.log:ro` |
| `check_acquisition_dupes.sh` | `.../config/acquis.yaml:/mnt/crowdsec/acquis.yaml:ro` | `/etc/crowdsec/acquis.yaml:/mnt/crowdsec/acquis.yaml:ro` (+ `/etc/crowdsec/acquis.d:/mnt/crowdsec/acquis.d:ro` if you use drop-in files there) |
| `check_config_syslog_hint.sh` | `.../config/log:/mnt/crowdsec:ro` (whole directory) | `/var/log/crowdsec.log:/mnt/crowdsec/crowdsec.log:ro` — mount just the one file directly rather than all of `/var/log`, since that's all this check reads anyway |
| `check_compose_hardening.sh` | `./docker-compose.yml:/mnt/compose/docker-compose.yml:ro` | Doesn't apply — there's no compose file to audit on a pure bare-metal install. Just don't mount it; the check reports its usual 🔒 skip block, same as any other unconfigured optional check. |

Both `/etc/crowdsec/...` and `/var/log/...` above assume CrowdSec's default
`log_dir`/config locations from a standard apt/binary install — if you've
customized `common.log_dir` in your own `config.yaml`, use that path
instead. A ready-to-run reference invocation with all of the above wired
up is in
[`examples/docker-run.bare-metal-crowdsec.sh`](../examples/docker-run.bare-metal-crowdsec.sh).

## Running both a bare-metal and a Dockerized instance side by side

A genuinely common setup, not a fringe case: a bare-metal CrowdSec handling
host-level detection (SSH brute-force, syslog, journalctl) alongside a
*separate* Dockerized instance dedicated to Traefik (so its container can
sit on the same docker network as the Traefik bouncer). These are two
fully independent CrowdSec engines, each with its own LAPI, its own
database, its own bouncers — not one deployment split across two places.
Confirm which is which with `cscli version` (bare-metal) vs
`docker exec <container> cscli version` (Dockerized) — the `Platform:`
field in the output says `linux` or `docker` accordingly.

Run this tool **once per instance**, not once total — there's no
combined-view mode, since they're genuinely separate engines with separate
answers to "is this one working." Point `CROWDSEC_LAPI_URL` at whichever
instance you're checking, and use the matching column from the table
above: bare-metal paths for the apt instance, the original docker-compose
paths for the containerized one.

One auto-detection gotcha in this exact setup: `wizard.sh`'s
`detect_crowdsec_compose_file()` looks for a *running Docker container*
image-matching `crowdsecurity/crowdsec` — with both instances present,
it'll always find the Dockerized one (the bare-metal instance has no
container to detect at all), even if you actually want to check the
bare-metal instance this run. Type `skip` (or `none`) when it prompts
"use it to suggest values?" to decline the auto-detected compose file and
enter bare-metal values by hand instead.
