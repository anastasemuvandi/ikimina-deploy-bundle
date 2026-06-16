#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# update_clients.sh — register / repoint the `ikimina-portal` OAuth client to the
# 10.10.73.8 URLs, in the already-running SSO stack's Keycloak.
#
# Why this exists:
#   Ikimina authenticates against the GoR SSO wrapper, which validates client
#   secret + redirect URIs by querying Keycloak directly. So ikimina-portal needs
#   no wrapper-side config — it only has to EXIST in the `government-internal`
#   realm with the right secret and the 10.10.73.8 redirect URIs. The realm
#   import only carries localhost URIs (and may not define ikimina-portal at all),
#   so we reconcile it here.
#
# Idempotent: the client is created if absent; redirect URIs / web origins /
# post-logout URIs / secret are SET (not appended), so re-running after a URL or
# secret change converges cleanly.
#
# Run this ON THE SERVER, AFTER the SSO stack is up and Keycloak is healthy:
#   set -a; . ./.env; set +a
#   bash ./update_clients.sh
#
# If the host moves, override SERVER_IP (or the *_BASE_URL vars):
#   SERVER_IP=10.10.73.9 bash ./update_clients.sh
# ---------------------------------------------------------------------------
set -euo pipefail

# --- config (overridable via env) ------------------------------------------
REALM=${KEYCLOAK_REALM:-government-internal}
KC_USER=${KEYCLOAK_ADMIN:-admin}
KC_PASS=${KEYCLOAK_ADMIN_PASSWORD:?KEYCLOAK_ADMIN_PASSWORD must be set (see .env)}
KCADM_SERVER=${KCADM_SERVER:-http://localhost:8080}   # localhost = inside the keycloak container

SERVER_IP=${SERVER_IP:-10.10.73.8}
# Callback base — Spring's convention is
#   http://<host>:<port>/login/oauth2/code/<registrationId>  (registrationId=gor)
# Single-origin: everything is reached via the SPA host :8180 (nginx proxies the
# SSO endpoints to the backend). Must match the redirect_uri Spring actually sends.
BACKEND_BASE_URL=${BACKEND_BASE_URL:-http://$SERVER_IP:8180}
# SPA (nginx) host — served on :8180; the post-logout landing page is /login.
FRONTEND_BASE_URL=${FRONTEND_BASE_URL:-http://$SERVER_IP:8180}

# Client secret — MUST match what the Ikimina backend is configured with (.env).
CLIENT_SECRET=${CLIENT_SECRET:?CLIENT_SECRET must be set (see .env)}

# Locate the running SSO Keycloak container (sso-deploy-bundle compose project).
KC_CONTAINER=${KC_CONTAINER:-$(docker ps --filter name=keycloak --format '{{.Names}}' | head -n1)}
[ -n "$KC_CONTAINER" ] || { echo "ERROR: no running container matched name 'keycloak'. Is the SSO stack up? Override with KC_CONTAINER=<name>."; exit 1; }
echo "Using Keycloak container: $KC_CONTAINER"

# --- helpers ---------------------------------------------------------------
kc() { docker exec -i "$KC_CONTAINER" /opt/keycloak/bin/kcadm.sh "$@"; }

client_uuid() {
  kc get clients -r "$REALM" -q clientId="$1" --fields id --format csv --noquotes \
    2>/dev/null | tr -d '\r' | head -n1
}

# --- run -------------------------------------------------------------------
echo "Reconciling 'ikimina-portal' in realm '$REALM' via $KCADM_SERVER ..."
kc config credentials --server "$KCADM_SERVER" \
  --realm master --user "$KC_USER" --password "$KC_PASS"

REDIRECTS="[\"$BACKEND_BASE_URL/login/oauth2/code/gor\",\"$BACKEND_BASE_URL/*\"]"
ORIGINS="[\"$FRONTEND_BASE_URL\",\"$BACKEND_BASE_URL\"]"
# Keycloak stores post-logout URIs as a '##'-separated attribute list.
POSTLOGOUT="$FRONTEND_BASE_URL/login##$FRONTEND_BASE_URL/*"

uuid="$(client_uuid ikimina-portal)"
if [ -z "$uuid" ]; then
  echo "  + creating client 'ikimina-portal'"
  kc create clients -r "$REALM" \
    -s clientId=ikimina-portal \
    -s enabled=true \
    -s protocol=openid-connect \
    -s publicClient=false \
    -s standardFlowEnabled=true \
    -s directAccessGrantsEnabled=false \
    -s secret="$CLIENT_SECRET" \
    -s "redirectUris=$REDIRECTS" \
    -s "webOrigins=$ORIGINS" \
    -s "attributes.\"post.logout.redirect.uris\"=$POSTLOGOUT" >/dev/null
else
  echo "  ~ updating client 'ikimina-portal' ($uuid)"
  kc update "clients/$uuid" -r "$REALM" \
    -s "redirectUris=$REDIRECTS" \
    -s "webOrigins=$ORIGINS" \
    -s "attributes.\"post.logout.redirect.uris\"=$POSTLOGOUT" \
    -s secret="$CLIENT_SECRET" >/dev/null
fi

echo "Done. ikimina-portal reconciled:"
echo "  redirect      -> $BACKEND_BASE_URL/login/oauth2/code/gor"
echo "  web origins   -> $FRONTEND_BASE_URL , $BACKEND_BASE_URL"
echo "  post-logout   -> $FRONTEND_BASE_URL/login"
