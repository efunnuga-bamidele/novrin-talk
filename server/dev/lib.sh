# shellcheck shell=bash
# Names and helpers shared by the dev server scripts. Source it; do not run it.

DEV_DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export SECRETS_DIR=$DEV_DIR/.secrets
export BASE_URL=http://127.0.0.1:8008

export POD=novrin-talk-dev-pod
export POSTGRES=novrin-talk-dev-postgres
export SYNAPSE=novrin-talk-dev-synapse
export POSTGRES_VOLUME=novrin-talk-dev-postgres-data
export SYNAPSE_VOLUME=novrin-talk-dev-synapse-data

# In a distrobox, podman is on the host.
if command -v podman >/dev/null 2>&1; then
  pod_cli=(podman)
else
  pod_cli=(distrobox-host-exec podman)
fi

pm() { "${pod_cli[@]}" "$@"; }

die() {
  echo "${0##*/}: $*" >&2
  exit 1
}

# Curl with a bearer token, passed on stdin so it is not in the process list.
# Usage: curl_auth TOKEN [curl arguments]
curl_auth() {
  local token=$1
  shift
  printf 'Authorization: Bearer %s\n' "$token" | curl -sS --max-time 30 -H @- "$@"
}
