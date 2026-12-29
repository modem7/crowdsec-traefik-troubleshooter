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
curl -H "Host: whoami.localhost" http://localhost/
```

The `X-Real-Ip` line is the address CrowdSec sees for you.

## Prove that a ban blocks

Use the address from the `X-Real-Ip` line.

```bash
docker compose exec crowdsec cscli decisions add --ip 172.18.0.1
```

Within 15 seconds the request answers `403 Forbidden`. Remove the ban:

```bash
docker compose exec crowdsec cscli decisions delete --ip 172.18.0.1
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

## HTTPS

Set `WHOAMI_HOST` to a name that points at this host, set `ACME_EMAIL`, open ports
80 and 443, then:

```bash
docker compose -f compose.yml -f compose.https.yml up -d --wait
```

CI checks that bans apply over HTTPS. It cannot check that Let's Encrypt issues a
certificate for your name; `docker compose logs traefik` shows that.

## AppSec (web application firewall)

```bash
docker compose -f compose.yml -f compose.appsec.yml up -d --wait
```

Use both `-f` options together with `compose.https.yml` if you want both.

## Behind another proxy or a CDN

Traefik then sees the proxy's address, and a ban on the visitor does nothing. Tell
Traefik and the bouncer to trust that proxy: see `forwardedheaders.trustedips` in
Traefik and `forwardedheaderstrustedips` in the plugin. Never turn on
`forwardedheaders.insecure`.

## Check it

The [troubleshooter](../../README.md) can inspect this stack:

```bash
docker run --rm --network crowdsec-starter-crowdsec \
  -e CROWDSEC_LAPI_URL=http://crowdsec:8080 -e TRAEFIK_API_URL=http://traefik:8080 \
  -e CROWDSEC_LAPI_KEY="$(grep '^BOUNCER_KEY=' .env | cut -d= -f2-)" \
  modem7/crowdsec-traefik-troubleshooter --tier 1
```

## Stop it

```bash
docker compose down
```

Add `-v` to delete the data as well.
