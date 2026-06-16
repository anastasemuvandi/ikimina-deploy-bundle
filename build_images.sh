#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# build_images.sh — build the Ikimina images and pack them into ikimina-images.tar.
#
# Run this ON YOUR WORKSTATION (where Docker + the Ikimina source live), NOT on
# the server. It produces a single registry-less tarball you copy to 10.10.73.8
# and `docker load`, exactly like sso-deploy-bundle/gor-sso-images.tar.
#
# What it does:
#   1. Backend  -> localhost/ikimina/backend:latest  (env-driven at runtime, no IP baked)
#   2. Frontend -> localhost/ikimina/frontend:latest  (server IP BAKED IN at build time:
#      it swaps environment.prod.10.10.73.8.ts in for the repo's environment.prod.ts,
#      builds, then restores the original — the repo is left untouched.)
#   3. Pulls postgres:16-alpine + mailhog/mailhog so the server needs no registry.
#   4. docker save all four -> ikimina-images.tar
#
# Usage (from this bundle directory):
#   bash ./build_images.sh
#   # override the source location if your checkout is elsewhere:
#   IKIMINA_SRC=/path/to/clients/ikimina_mis bash ./build_images.sh
# ---------------------------------------------------------------------------
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IKIMINA_SRC="${IKIMINA_SRC:-$HERE/../CODEBASE/clients/ikimina_mis}"
OUT="${OUT:-$HERE/ikimina-images.tar}"
PROD_ENV_SRC="$HERE/environment.prod.10.10.73.8.ts"
PROD_ENV_DST="$IKIMINA_SRC/frontend/src/environments/environment.prod.ts"

[ -d "$IKIMINA_SRC" ]   || { echo "ERROR: Ikimina source not found at '$IKIMINA_SRC' (set IKIMINA_SRC=...)"; exit 1; }
[ -f "$PROD_ENV_SRC" ]  || { echo "ERROR: missing $PROD_ENV_SRC"; exit 1; }
[ -f "$PROD_ENV_DST" ]  || { echo "ERROR: repo frontend env not found at '$PROD_ENV_DST'"; exit 1; }

echo "Ikimina source : $IKIMINA_SRC"
echo "Output tar     : $OUT"
echo

# Build-time host networking so Maven/npm can reach their registries — the
# default Docker Desktop build network has no DNS on this setup (same reason the
# dev docker-compose.yml sets `network: host` on these builds). Override with
# BUILD_NETWORK= (empty) if your daemon doesn't need it.
BUILD_NETWORK="${BUILD_NETWORK:-host}"
NET_ARG=(); [ -n "$BUILD_NETWORK" ] && NET_ARG=(--network "$BUILD_NETWORK")

# --- 1. backend (no IP baked; SSO_* are injected at runtime by compose) -----
# SKIP_BACKEND=1 reuses the existing image (e.g. when only the frontend changed,
# or when the build host has no network to resolve Maven deps).
if [ "${SKIP_BACKEND:-}" = "1" ]; then
  echo "==> SKIP_BACKEND=1: reusing existing localhost/ikimina/backend:latest"
  docker image inspect localhost/ikimina/backend:latest >/dev/null 2>&1 \
    || { echo "ERROR: backend image not present locally; can't skip its build"; exit 1; }
else
  echo "==> Building localhost/ikimina/backend:latest"
  docker build "${NET_ARG[@]}" -t localhost/ikimina/backend:latest "$IKIMINA_SRC/backend"
fi

# --- 2. frontend (bake the 10.10.73.8 prod env, build, restore) -------------
BACKUP="$(mktemp)"
cp "$PROD_ENV_DST" "$BACKUP"
restore_env() { cp "$BACKUP" "$PROD_ENV_DST"; rm -f "$BACKUP"; echo "   (restored original environment.prod.ts)"; }
trap restore_env EXIT

echo "==> Baking server env into environment.prod.ts and building localhost/ikimina/frontend:latest"
cp "$PROD_ENV_SRC" "$PROD_ENV_DST"
docker build "${NET_ARG[@]}" -t localhost/ikimina/frontend:latest "$IKIMINA_SRC/frontend"
restore_env
trap - EXIT

# --- 3. stock images (so the server needs no registry) ----------------------
# Only pull if absent — lets the build proceed offline when they're cached.
echo "==> Ensuring postgres:16-alpine and mailhog/mailhog are present"
for img in postgres:16-alpine mailhog/mailhog:latest; do
  docker image inspect "$img" >/dev/null 2>&1 || docker pull "$img"
done

# --- 4. pack ----------------------------------------------------------------
echo "==> Saving images to $OUT"
docker save -o "$OUT" \
  localhost/ikimina/backend:latest \
  localhost/ikimina/frontend:latest \
  postgres:16-alpine \
  mailhog/mailhog:latest

echo
echo "Done. Bundle the folder and ship it:"
echo "  $OUT"
ls -lh "$OUT" 2>/dev/null || true
