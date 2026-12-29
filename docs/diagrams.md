# Diagrams

How the troubleshooter works, with the code behind each diagram. References name
files and functions rather than line numbers, so they stay true for longer.

## Which command

![Seven questions, each with the command that answers it and what that command needs.](./diagrams/which-command.svg)

| Claim | Evidence |
|---|---|
| The commands | the `case` in `troubleshoot.sh` and the early returns above it |
| What each needs | `capability_check.sh`, and each check's own `skip()` gate |

## Credential tiers

![The four tiers, from no credential up to read-only host files, with what each unlocks.](./diagrams/credential-tiers.svg)

| Claim | Evidence |
|---|---|
| Tiers come from env vars and files | `capability_check.sh` |
| Auto-detection reaches tier 2 at most | `detected_tier` in `capability_check.sh` |
| Tier 3 runs only for `--tier 3` | `REQUESTED_TIER` in `troubleshoot.sh` |
| Checks per tier | `checks/tier0_no_credential/` to `checks/tier3_mounted/` |
| A locked check explains itself | `skip()` in `lib/common.sh` |

## How one run dispatches

![issues, traefik and blocklist-check run at once; everything else detects capabilities, then runs a setup script, one check or the tier sweep.](./diagrams/run-dispatch.svg)

| Step | Evidence |
|---|---|
| `issues`, `traefik`, `blocklist-check` leave first | the three `if` blocks at the top of `troubleshoot.sh` |
| Exit 1 without `CROWDSEC_LAPI_URL` | `capability_check.sh` |
| `setup`, one check, or the tiers | the two `case` statements in `troubleshoot.sh` |
| Results, or how to add what is missing | each check's gate, `skip()` in `lib/common.sh` |

## What the container connects to

![Outbound requests from the container, and host files read read-only.](./diagrams/what-it-talks-to.svg)

| Connection | Evidence |
|---|---|
| CrowdSec LAPI | `check_lapi_alive.sh`, `check_metrics_liveness.sh`, `check_ip.sh`, the tier-2 tests |
| Traefik | `check_bouncer_type.sh`, `check_direct_access_bypass.sh`, `checks/traefik/diagnose.sh` |
| Host files, read-only | the `/mnt/...` paths in `capability_check.sh` and `FLAGS.md` |
| Your service | `test_live_block.sh`, `test_appsec_probe.sh` |
| Blocklist URL | `check_blocklist.sh` |
| GitHub API | `check_image_freshness.sh` |
| IP echo service | `IP_ECHO_URL` in `test_live_block.sh` |
| No `docker.sock`, no daemon | `DESIGN.md`, `CLAUDE.md` ground rules |
