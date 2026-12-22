#!/usr/bin/env bash
# Start the dev Synapse and Postgres at http://127.0.0.1:8008 (server name
# "localhost") and wait until they answer. Safe to run again.
#
# Creates the admin user "admin". Its password is TALK_DEV_ADMIN_PW if set, and
# generated otherwise; either way it is kept in .secrets/admin.env.
#
# Running containers are left as they are: after changing this file or
# synapse/homeserver.yaml, run down.sh first.
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SYNAPSE_IMAGE=docker.io/matrixdotorg/synapse:v1.167.1@sha256:7349ce7195d8154b9aa1ba683cbae695d94b8eae172819bd3b372b94f2eb0550
POSTGRES_IMAGE=docker.io/library/postgres:16.16@sha256:ecbbbb0453093dc78b6b392958709fe7a7c631c1e860f0123ef4938c2c5246ea
TIMEOUT=120

# Secrets: generated once, readable only by this user, never printed.
umask 077
mkdir -p "$SECRETS_DIR/synapse"

# Write stdin to a file in one step, so an interrupted run leaves no half file.
write() { cat >"$1.tmp" && mv "$1.tmp" "$1"; }

if [[ ! -f $SECRETS_DIR/synapse/secrets.yaml ]]; then
  macaroon=$(openssl rand -hex 32)
  registration=$(openssl rand -hex 32)
  form=$(openssl rand -hex 32)
  signing=$(openssl rand -base64 32 | tr -d '=')
  write "$SECRETS_DIR/synapse/secrets.yaml" <<YAML
macaroon_secret_key: "$macaroon"
registration_shared_secret: "$registration"
form_secret: "$form"
signing_key: "ed25519 a_dev $signing"
YAML
fi
if [[ ! -f $SECRETS_DIR/postgres.env ]]; then
  db_password=$(openssl rand -hex 24)
  printf 'POSTGRES_PASSWORD=%s\nPGPASSWORD=%s\n' "$db_password" "$db_password" |
    write "$SECRETS_DIR/postgres.env"
fi
if [[ ! -f $SECRETS_DIR/admin.env ]]; then
  printf 'TALK_DEV_ADMIN_PW=%s\n' "${TALK_DEV_ADMIN_PW:-$(openssl rand -hex 24)}" |
    write "$SECRETS_DIR/admin.env"
fi
admin_password=${TALK_DEV_ADMIN_PW:-$(sed -n 's/^TALK_DEV_ADMIN_PW=//p' "$SECRETS_DIR/admin.env")}

# Wait until a command succeeds; give up early if the container has stopped.
# Usage: wait_for CONTAINER COMMAND...
wait_for() {
  local name=$1 deadline=$((SECONDS + TIMEOUT))
  shift
  until "$@" >/dev/null 2>&1; do
    if ((SECONDS >= deadline)) || [[ $(pm inspect -f '{{.State.Running}}' "$name") != true ]]; then
      echo "up.sh: $name did not become ready (limit ${TIMEOUT}s). Its last log lines:" >&2
      pm logs --tail 30 "$name" >&2 || true
      die "$name is not ready. To start again from empty: down.sh --wipe"
    fi
    sleep 1
  done
}

# Containers of one pod share 127.0.0.1. Anything added here that must be
# reachable from outside the pod is published on the pod, on 127.0.0.1.
pm pod exists "$POD" ||
  pm pod create --name "$POD" --infra-name novrin-talk-dev-infra -p 127.0.0.1:8008:8008 >/dev/null
pm pod start "$POD" >/dev/null

# Usage: ensure_container NAME [run arguments] IMAGE [command]
ensure_container() {
  local name=$1
  shift
  if pm container exists "$name"; then
    pm start "$name" >/dev/null
  else
    pm run -d --pod "$POD" --name "$name" "$@" >/dev/null
  fi
}

ensure_container "$POSTGRES" \
  --env-file "$SECRETS_DIR/postgres.env" \
  -e POSTGRES_USER=synapse -e POSTGRES_DB=synapse \
  -e 'POSTGRES_INITDB_ARGS=--encoding=UTF8 --locale=C' \
  -v "$POSTGRES_VOLUME:/var/lib/postgresql/data" \
  "$POSTGRES_IMAGE"
# Over TCP: the temporary server used during first-time setup is socket only.
wait_for "$POSTGRES" pm exec "$POSTGRES" pg_isready -h 127.0.0.1 -U synapse -d synapse

# UID 0 in a rootless container is the invoking user, who owns the secrets.
ensure_container "$SYNAPSE" \
  --env-file "$SECRETS_DIR/postgres.env" \
  -e UID=0 -e GID=0 \
  -v "$DEV_DIR/synapse:/config:ro,z" \
  -v "$SECRETS_DIR/synapse:/secrets:ro,z" \
  -v "$SYNAPSE_VOLUME:/data" \
  "$SYNAPSE_IMAGE" \
  run --config-path /config/homeserver.yaml --config-path /secrets/secrets.yaml
wait_for "$SYNAPSE" curl -fsS --max-time 5 "$BASE_URL/health"

# The admin user and an access token for make_token.sh.
if ! { [[ -f $SECRETS_DIR/admin_token ]] &&
  curl_auth "$(<"$SECRETS_DIR/admin_token")" -f -o /dev/null "$BASE_URL/_synapse/admin/v1/registration_tokens" 2>/dev/null; }; then
  printf %s "$admin_password" |
    pm exec -i "$SYNAPSE" register_new_matrix_user -c /secrets/secrets.yaml \
      -u admin --password-file /dev/stdin --admin --exists-ok http://localhost:8008 >/dev/null
  login=$(ADMIN_PW=$admin_password python3 -c 'import json, os
print(json.dumps({"type": "m.login.password", "password": os.environ["ADMIN_PW"],
                  "identifier": {"type": "m.id.user", "user": "admin"}}))' |
    curl -sS --fail-with-body --max-time 30 -H 'Content-Type: application/json' --data-binary @- \
      "$BASE_URL/_matrix/client/v3/login") ||
    die "admin login failed: $login. If the password changed: down.sh --wipe"
  python3 -c 'import json, sys; print(json.load(sys.stdin)["access_token"])' <<<"$login" |
    write "$SECRETS_DIR/admin_token"
fi

echo "Dev Synapse is ready at $BASE_URL"
