# 0002: Terminate TLS on host Nginx, not inside the compose stack

## Status

Accepted.

## Context

The application API is a FastAPI container that must be reachable over HTTPS, must answer the
ACME HTTP-01 challenge for Let's Encrypt, and must not expose `/metrics` publicly. There are three
obvious places to put the TLS/edge layer:

1. An **in-compose reverse proxy** (for example a `nginx` or `caddy` service in
   `deploy/compose.yml`).
2. **Uvicorn directly** with TLS (certificate/key passed to the app container).
3. **Host Nginx** installed on the instance by cloud-init and configured by the deploy scripts.

The instance is a single `t3.micro` with a 1 GB memory budget shared by the API, Postgres,
Prometheus, Grafana and node-exporter. The compose stack already spends most of that budget
(704m of memory limits; see `docs/known-limitations.md`), and the ACME webroot must be shared with
whatever process serves port 80 during the HTTP-01 challenge.

## Decision

TLS is terminated on **host Nginx**, outside the compose stack:

- cloud-init installs `nginx` but leaves it stopped and removes the stock default site.
- `deploy/scripts/deploy.sh` renders the HTTP or HTTPS template from `deploy/nginx/` (selected by
  whether a certificate already exists), installs the `kasuwa-limits.conf` rate-limit zone, runs
  `nginx -t`, and enables/reloads nginx.
- `deploy/scripts/setup-https.sh` runs `certbot certonly --webroot -w /var/www/certbot` against the
  HTTP template, then switches to the HTTPS template and runs `certbot renew --dry-run`.
- The API and Grafana containers publish only loopback ports (`127.0.0.1:8000`,
  `127.0.0.1:3000`); Prometheus and Postgres publish no port at all. Nginx proxies to
  `127.0.0.1:8000`.

The host Nginx layer is configured by scripts checked out at the same commit as the compose file,
so a deploy and its Nginx config always match. Rollback checks out the previous commit before
running `deploy.sh`, so the previous Nginx config is reinstalled too.

## Consequences

- **One public entry point** with the rate limit and security headers applied in one place.
- **`/metrics` is `deny all`** at the edge and is never reachable from the internet even though the
  API serves it on loopback.
- **No additional container** in the compose stack, so the 1 GB memory budget is not spent on a
  second HTTP process.
- **A host process outside Docker** must be managed (nginx + certbot), which is exactly the kind of
  host state the deploy scripts already own (`/opt/kasuwa/.env`, systemd units).
- TLS and HTTP-to-HTTPS redirect do not exist until `setup-https.sh` has run once; before then the
  instance serves the HTTP template. This is a deliberate step in the ephemeral-production flow
  (`docs/decisions/0004-ephemeral-prod.md`).

## Alternatives considered

- **In-compose proxy**: isolates the edge in the same lifecycle as the containers, but adds a
  service and its memory, complicates the ACME webroot sharing, and would either need port 80/443
  published from compose or a second host hop. Rejected for the single-instance budget.
- **Uvicorn TLS**: puts certificates and key files inside the container and duplicates TLS config
  in Python; the ACME challenge and rate limiting still need a web server. Rejected.
