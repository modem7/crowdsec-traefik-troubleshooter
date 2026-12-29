# CrowdSec + Traefik starter

A small stack for one Docker host: Traefik, CrowdSec, the
[CrowdSec bouncer plugin](https://github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin)
and a `whoami` test service. CI starts it and checks that a banned address is refused.

## What does what

| Service | Job |
|---|---|
| `traefik` | Receives requests. Its bouncer plugin refuses banned addresses. |
| `crowdsec` | Reads Traefik's access log and decides which addresses to ban. |
| `socket-proxy` | Gives Traefik a read-only view of Docker, instead of the Docker socket. |
| `whoami` | Something to protect. It shows the request it received. |

## Start it

Needs Docker with a current Compose plugin, and port 80 free.

1. In this folder, copy `.env.example` to `.env`.
2. Put a long random string in `BOUNCER_KEY`. `openssl rand -hex 32` makes one.
3. Start the stack:

```bash
docker compose up -d --wait
```

4. Request the test service:

```bash
curl -i -H "Host: whoami.localhost" http://localhost/
```

The `X-Real-Ip` line is the address CrowdSec sees for you.

## Prove that a ban blocks

Use the address from the `X-Real-Ip` line.

```bash
docker compose exec crowdsec cscli decisions add --ip 172.18.0.1
```

Within 15 seconds the same `curl` shows `403 Forbidden`. Remove the ban:

```bash
docker compose exec crowdsec cscli decisions delete --ip 172.18.0.1
```

## Before you put it on the internet

- Remove the `whoami` service. Anyone who sends its host name reaches it, and it
  can be asked to return any amount of data.
- Rotate the access log: nothing here does, so it grows until the disk is full.
  To empty it now:
  `docker compose exec traefik sh -c ': > /var/log/traefik/access.log'`
- CrowdSec shares attack signals with its central service and receives the
  community blocklist. To turn that off, set `DISABLE_ONLINE_API=true` in `.env`.

## Change the bouncer key

CrowdSec keeps the first key it was given, so a new one in `.env` alone makes
every request answer `403`. Edit `.env`, then:

```bash
docker compose exec crowdsec cscli bouncers delete traefik
```

```bash
docker compose up -d --force-recreate --wait
```

## Your LAN is not banned automatically

CrowdSec's default whitelist stops private addresses (such as `192.168.x.x`) from
triggering scenarios. A ban you add by hand, as above, still blocks them. To see
a scenario fire, send the traffic from a public address.

## Add your own service

Join it to the `crowdsec-starter-proxy` network and give it these labels:

```yaml
labels:
  traefik.enable: "true"
  traefik.http.routers.myapp.rule: Host(`app.example.com`)
  traefik.http.routers.myapp.entrypoints: web
```

The bouncer is set on the entrypoint, so the new service is covered without
another label. With HTTPS, use `websecure` as the entrypoint.

## HTTPS and AppSec

Each is an extra file. List the files you use in `.env`, so that every later
`docker compose` command includes them:

```bash
COMPOSE_FILE=compose.yml:compose.https.yml:compose.appsec.yml
```

Then start the stack again with `docker compose up -d --wait`.

- **HTTPS** (`compose.https.yml`): set `WHOAMI_HOST` to a name that points at this
  host, set `ACME_EMAIL`, and open ports 80 and 443. CI checks that bans apply over
  HTTPS. It cannot check that Let's Encrypt issues a certificate for your name;
  `docker compose logs traefik` shows that.
- **AppSec** (`compose.appsec.yml`): a web application firewall that inspects
  requests, not only the client address.

## Behind another proxy or a CDN

Traefik then sees the proxy's address, and a ban on the visitor does nothing. Tell
Traefik and the bouncer to trust that proxy: see `forwardedheaders.trustedips` in
Traefik and `forwardedheaderstrustedips` in the plugin. Never turn on
`forwardedheaders.insecure`.

## Check it

The [troubleshooter](../../README.md) can inspect this stack. It needs Traefik's
API, so add `compose.api.yml` while you check:

```bash
docker compose -f compose.yml -f compose.api.yml up -d --wait
```

```bash
docker run --rm --network crowdsec-starter-crowdsec \
  -e CROWDSEC_LAPI_URL=http://crowdsec:8080 -e TRAEFIK_API_URL=http://traefik:8080 \
  -e CROWDSEC_LAPI_KEY="$(grep '^BOUNCER_KEY=' .env | cut -d= -f2-)" \
  modem7/crowdsec-traefik-troubleshooter --tier 1
```

If a route or certificate is not working, this asks Traefik why:

```bash
docker run --rm --network crowdsec-starter-crowdsec -e TRAEFIK_API_URL=http://traefik:8080 \
  modem7/crowdsec-traefik-troubleshooter traefik whoami.localhost
```

Then run `docker compose up -d --wait` to turn the API off again. If you added
HTTPS or AppSec, put their `-f` files in the first command too.

## Stop it

```bash
docker compose down
```

Add `-v` to delete the data as well.
