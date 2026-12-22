#!/usr/bin/env bash
# Print a new registration token for the dev server.
#
# Usage: make_token.sh [uses] [expiry_ms]
#   uses       how many accounts the token can create (default 1)
#   expiry_ms  Unix time in milliseconds at which it stops working (default never)
#
# Synapse refuses an expiry in the past. For an expired token, ask for a few
# seconds from now and wait:
#   token=$(make_token.sh 1 $(($(date +%s%3N) + 2000))); sleep 3
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

uses=${1:-1}
expiry=${2:-null}
[[ $# -le 2 && $uses =~ ^[0-9]+$ && $expiry =~ ^([0-9]+|null)$ ]] ||
  die "usage: make_token.sh [uses] [expiry_ms]"
[[ -r $SECRETS_DIR/admin_token ]] || die "no admin token; run up.sh first"

response=$(curl_auth "$(<"$SECRETS_DIR/admin_token")" --fail-with-body \
  -H 'Content-Type: application/json' \
  --data "{\"uses_allowed\": $uses, \"expiry_time\": $expiry}" \
  "$BASE_URL/_synapse/admin/v1/registration_tokens/new") ||
  die "could not create a token: $response"
python3 -c 'import json, sys; print(json.loads(sys.argv[1])["token"])' "$response"
