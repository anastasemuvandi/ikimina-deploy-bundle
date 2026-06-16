# Ikimina MIS — offline deploy to 10.10.73.8 (staging, direct-IP, HTTP)

This bundle deploys the **Ikimina MIS** app (Spring Boot backend + Angular SPA +
its own Postgres + a MailHog sink) to a **registry-less, repo-less** Linux server
using a pre-built image tarball. No internet, no git, no build step on the server.

Ikimina is a **client** of the GoR SSO platform: it logs users in via the SSO
wrapper/Keycloak. **The SSO stack (`sso-deploy-bundle`) must already be deployed
and running on this same host (`10.10.73.8`)** before Ikimina will work — Ikimina
reaches it over the host's published ports.

> **Scope:** internal/test staging on `http://10.10.73.8:8180` over **plain HTTP**
> (no TLS). Ships dev/test secrets — **rotate before any production use**.

## What's in this bundle

| File | Purpose |
|---|---|
| `docker-compose.deploy.yml` | Build-free Compose file. Images run as-is; all env inlined except `CLIENT_SECRET` (from `.env`). |
| `ikimina-images.tar` | The 4 images: `ikimina/backend`, `ikimina/frontend`, `postgres:16-alpine`, `mailhog/mailhog`. **Produced by `build_images.sh` on your workstation — see Step 0.** |
| `build_images.sh` | Workstation-side: builds the two Ikimina images (bakes `10.10.73.8` into the frontend) + packs the tar. |
| `environment.prod.10.10.73.8.ts` | The frontend prod env with `10.10.73.8` URLs baked in. `build_images.sh` swaps this in at build time. |
| `update_clients.sh` | Server-side: registers/repoints the `ikimina-portal` Keycloak client to the `10.10.73.8` URLs. |
| `.env` | `CLIENT_SECRET` + Keycloak admin creds (used by compose + `update_clients.sh`). |

## How the URLs are split (read this first)

The SSO platform is split-host, and Ikimina runs in containers, so three classes
of URL point at three different places:

| URL | Points at | Why |
|---|---|---|
| `SSO_ISSUER_URI` | `http://10.10.73.8:8080/...` | **Compared** to the `iss` claim. On this host Keycloak runs with `KC_HOSTNAME=10.10.73.8`, so it stamps `10.10.73.8` — NOT `localhost`. This is the #1 thing that differs from local dev. |
| `SSO_JWK_SET_URI`, `SSO_TOKEN_URI`, `SSO_USERINFO_URI` | `host.docker.internal:8080/:8000` | **Fetched/called server-side** from inside the backend container → reach the SSO stack's host-published ports. |
| `SSO_AUTH_URI`, `FRONTEND_URL`, and the frontend's `ssoLoginUrl`/`ssoLogoutUrl`/`postLogoutRedirectUri` | `http://10.10.73.8:...` | **Browser-facing** — the user's browser must resolve them. |

All of the above are already set correctly in `docker-compose.deploy.yml` and the
baked frontend env. You only touch them if the host IP changes.

**Single-origin on `:8180`.** Everything browser-facing is the SPA host
`http://10.10.73.8:8180`. The backend is **not** published on the host — nginx
(in the frontend container) proxies `/api`, `/oauth2` and `/login/oauth2` to
`backend:8080` over the compose network, forwarding `X-Forwarded-*`. The backend
runs with `SERVER_FORWARD_HEADERS_STRATEGY=framework` (set in the compose) so
Spring builds `redirect_uri` from the public `:8180` host, not `backend:8080`.
That's why the registered redirect is `…:8180/login/oauth2/code/gor`.

---

## Step 0 — build the image tar (on your workstation, ONCE)

Docker must be running and the Ikimina source present (`../CODEBASE/clients/ikimina_mis`).

```bash
cd ikimina-deploy-bundle
bash ./build_images.sh
# -> produces ikimina-images.tar (and leaves the repo's environment.prod.ts untouched)
```

> The frontend's SSO URLs are **baked in at build time** from
> `environment.prod.10.10.73.8.ts`. If `10.10.73.8` ever changes, edit that file
> and re-run `build_images.sh`.

## Prerequisites on the server

- The **SSO stack is up and healthy** (`sso-deploy-bundle`), publishing wrapper
  `:8000` and Keycloak `:8080` on `10.10.73.8`.
- **Architecture: x86_64 / amd64** (the images are `linux/amd64`). `uname -m` → `x86_64`.
- Docker Engine + Compose plugin: `docker compose version`.
- Free TCP ports: **8180** (frontend/nginx) and **8126** (MailHog UI). The
  backend is not published. These don't collide with the SSO stack
  (8000/8080/3001) or RMIS (80/8085).
  Check: `ss -ltnp | grep -E ':(8180|8126)\b'` (should be empty).
- The backend container must be able to reach the host's `:8000`/`:8080` via
  `host.docker.internal` (the Compose file adds `host-gateway` for this).

## Step 1 — copy the bundle to the server

```bash
scp -r ikimina-deploy-bundle <user>@10.10.73.8:~/ikimina-deploy
```

Then on the server:

```bash
cd ~/ikimina-deploy
ls   # docker-compose.deploy.yml, ikimina-images.tar, update_clients.sh, .env
```

## Step 2 — load the images

```bash
docker load -i ikimina-images.tar
docker images | grep -E 'ikimina|postgres|mailhog'
```

> If `docker load` errors specifically on `postgres:16-alpine` / `mailhog`
> (older daemons can refuse multi-arch indexes) and the server can reach Docker
> Hub, just `docker pull` them. The two `ikimina/*` images are single-platform
> and always load offline.

## Step 3 — register the ikimina-portal client

The wrapper validates Ikimina's secret + redirect URIs against Keycloak, so the
client must exist there with the `10.10.73.8` URLs. This script reconciles it
(idempotent — creates if missing, repoints if present):

```bash
set -a; . ./.env; set +a
bash ./update_clients.sh
```

Expected tail:
```
Done. ikimina-portal reconciled:
  redirect      -> http://10.10.73.8:8180/login/oauth2/code/gor
  web origins   -> http://10.10.73.8:8180 , http://10.10.73.8:8180
  post-logout   -> http://10.10.73.8:8180/login
```

> If it can't find the Keycloak container, pass it explicitly:
> `KC_CONTAINER=sso-keycloak-1 bash ./update_clients.sh` (find it via `docker ps`).

## Step 4 — bring up Ikimina

```bash
docker compose -f docker-compose.deploy.yml up -d
docker compose -f docker-compose.deploy.yml ps
```

Boot order: Postgres (healthcheck ~5 s) + MailHog → backend → frontend. Watch the
backend come up (it creates its schema on first boot with `ddl-auto=update`):

```bash
docker compose -f docker-compose.deploy.yml logs -f backend   # wait for "Started ... in N seconds"
```

## Step 5 — smoke test

On the server:

```bash
curl -sSIf http://10.10.73.8:8180/                 | head -n1   # frontend (nginx) 200
curl -sSI  http://10.10.73.8:8180/api/auth/login   | head -n1   # backend via nginx (405/401 is fine — it's alive)
```

Then in a browser on the same network:
- Ikimina SPA: `http://10.10.73.8:8180` → **Sign in with GoR SSO** → Keycloak
  login → back to the Ikimina dashboard.
- Logout from Ikimina → ends the SSO session → lands on `http://10.10.73.8:8180/login`.

**Local email + 2FA login** (no SSO): register/sign in, then read the emailed
6-digit code in the **MailHog UI at `http://10.10.73.8:8126`** (no real mailbox
needed). For real email, point the `MAIL_*` vars in the compose at an SMTP server.

## Day-2

```bash
# logs
docker compose -f docker-compose.deploy.yml logs -f backend
# restart one service
docker compose -f docker-compose.deploy.yml restart backend
# stop / start everything (data persists in the named volume)
docker compose -f docker-compose.deploy.yml down        # keeps the DB volume
docker compose -f docker-compose.deploy.yml up -d
# full reset INCLUDING the Ikimina database
docker compose -f docker-compose.deploy.yml down -v
```

## Troubleshooting

- **Login fails with issuer/`iss` mismatch:** `SSO_ISSUER_URI` must equal what
  Keycloak stamps. On this host that's `http://10.10.73.8:8080/realms/government-internal`
  (because the SSO stack sets `KC_HOSTNAME=10.10.73.8`). If you point Keycloak at a
  different hostname, change `SSO_ISSUER_URI` to match.
- **`redirect_uri` rejected:** you skipped Step 3, or the host IP changed. Re-run
  Step 3 (override `SERVER_IP=<newip>` if the box moved) **and** rebuild the
  frontend image (Step 0) so the baked SPA URLs match.
- **Backend can't reach Keycloak/wrapper (`Connection refused` to `host.docker.internal`):**
  confirm the SSO stack is up and its `:8000`/`:8080` are published on the host
  (`ss -ltnp | grep -E ':(8000|8080)'`), and that the backend container has the
  `host.docker.internal:host-gateway` entry (it's in the Compose file).
  Alternative: point `SSO_JWK_SET_URI`/`SSO_TOKEN_URI`/`SSO_USERINFO_URI` at
  `http://10.10.73.8:...` directly instead of `host.docker.internal`.
- **2FA code never arrives:** with the bundled MailHog there's no real delivery —
  read codes at `http://10.10.73.8:8126`. If you switched to real SMTP, check the
  `MAIL_*` values and that the backend can reach the SMTP host/port.
- **SPA shows the wrong SSO URL / logout doesn't end the session:** the frontend
  URLs are baked into the JS at build time. If the IP changed, rebuild the
  frontend image (Step 0) and re-ship the tar.
- **`400: client_id is required ...` on logout:** the SPA must send `client_id`
  (`ikimina-portal`) on `/oauth2/logout` — it does, via the baked `ssoClientId`.
  If you changed the env, keep that field set.

## Security (must do before production)

This is a **staging/internal** bundle: plain HTTP, dev secrets baked in
(`POSTGRES_PASSWORD=ikimina_pass`, `JWT_SECRET=...change-in-production...`,
`CLIENT_SECRET` in `.env`), and a MailHog sink that captures all mail. Before any
real use: put TLS in front, rotate every secret (and the `ikimina-portal` client
secret in Keycloak via Step 3 with the new value), and switch `MAIL_*` to a real
SMTP server.
