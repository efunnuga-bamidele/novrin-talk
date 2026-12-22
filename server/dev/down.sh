#!/usr/bin/env bash
# Stop the dev server and remove its pod and containers.
#
# Usage: down.sh [--wipe]
#   --wipe  also delete its data volumes and generated secrets
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[[ $# -eq 0 || ($# -eq 1 && $1 == --wipe) ]] || die "usage: down.sh [--wipe]"

if pm pod exists "$POD"; then
  pm pod rm -f "$POD" >/dev/null
fi

if [[ ${1-} == --wipe ]]; then
  for volume in "$POSTGRES_VOLUME" "$SYNAPSE_VOLUME"; do
    if pm volume exists "$volume"; then
      pm volume rm "$volume" >/dev/null
    fi
  done
  # Only the files up.sh writes, by name.
  for file in admin.env admin_token postgres.env synapse/secrets.yaml; do
    rm -f "$SECRETS_DIR/$file" "$SECRETS_DIR/$file.tmp"
  done
  for dir in "$SECRETS_DIR/synapse" "$SECRETS_DIR"; do
    [[ ! -d $dir ]] || rmdir "$dir"
  done
fi
