#!/usr/bin/env bash
# Check that the running dev server creates accounts only with a valid invite
# token, and print what Synapse answers when it refuses. Exits non-zero on the
# first check that fails.
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

run=smoke_$(date +%s)_$RANDOM
password=$(openssl rand -hex 16)
attempts=0

# Sets STATUS and BODY. Usage: request METHOD PATH [JSON [ACCESS_TOKEN]]
request() {
  local args=(-X "$1" -w '\n%{http_code}') out
  [[ -z ${3-} ]] || args+=(-H 'Content-Type: application/json' --data-binary "$3")
  if [[ -n ${4-} ]]; then
    out=$(curl_auth "$4" "${args[@]}" "$BASE_URL$2") || die "FAIL: no answer from $BASE_URL$2"
  else
    out=$(curl -sS --max-time 30 "${args[@]}" "$BASE_URL$2") || die "FAIL: no answer from $BASE_URL$2"
  fi
  STATUS=${out##*$'\n'}
  BODY=${out%$'\n'*}
}

# Usage: expect STATUS PYTHON_EXPRESSION DESCRIPTION
# The expression sees the parsed response body as d.
expect() {
  if [[ $STATUS == "$1" ]] &&
    python3 -c 'import json, sys; d = json.loads(sys.argv[1]); sys.exit(not eval(sys.argv[2]))' "$BODY" "$2"; then
    echo "ok: $3"
  else
    # A successful registration answers with an access token; do not print it.
    die "FAIL: $3: HTTP $STATUS $(sed -E 's/("access_token":")[^"]*/\1REDACTED/' <<<"$BODY")"
  fi
}

register() { request POST /_matrix/client/v3/register "$1"; }

# Start a registration under a fresh username. Sets USERNAME, ACCOUNT and SESSION.
new_session() {
  attempts=$((attempts + 1))
  USERNAME=${run}_$attempts
  ACCOUNT="\"username\": \"$USERNAME\", \"password\": \"$password\""
  register "{$ACCOUNT}"
  SESSION=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1]).get("session", ""))' "$BODY")
}

use_token() {
  register "{$ACCOUNT, \"auth\": {\"type\": \"m.login.registration_token\", \"token\": \"$1\", \"session\": \"$SESSION\"}}"
}

finish() {
  register "{$ACCOUNT, \"auth\": {\"type\": \"m.login.dummy\", \"session\": \"$SESSION\"}}"
}

refused='d["errcode"] == "M_UNAUTHORIZED" and d["completed"] == []'
expect_refused() {
  expect 401 "$refused" "$1 is refused"
  echo "  response [$1]: $STATUS $BODY"
}

new_session
expect 401 'd["flows"] and all("m.login.registration_token" in f["stages"] for f in d["flows"])' \
  "every way to register asks for a token"
echo "  response [first request]: $STATUS $BODY"
finish
expect 401 'd["completed"] == ["m.login.dummy"]' "registering without a token is refused"
echo "  response [no token]: $STATUS $BODY"

new_session
register "{$ACCOUNT, \"auth\": {\"type\": \"m.login.registration_token\", \"session\": \"$SESSION\"}}"
expect 401 'd["errcode"] == "M_MISSING_PARAM" and d["completed"] == []' "a token stage without a token is refused"
echo "  response [missing token]: $STATUS $BODY"

new_session
use_token "not-a-real-token"
expect_refused "unknown token"

token=$("$DEV_DIR/make_token.sh" 1)
new_session
use_token "$token"
expect 401 'd["completed"] == ["m.login.registration_token"]' "a fresh token is accepted"
finish
expect 200 "d['user_id'] == '@$USERNAME:localhost'" "registration with a token succeeds"
access_token=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["access_token"])' "$BODY")

new_session
use_token "$token"
expect_refused "used token"

token=$("$DEV_DIR/make_token.sh" 1 $(($(date +%s%3N) + 2000)))
sleep 3
new_session
use_token "$token"
expect_refused "expired token"

# Settings the app and calls depend on.
request GET /_matrix/client/v1/media/config "" "$access_token"
expect 200 'd["m.upload.size"] == 100 * 1024 * 1024' "uploads are limited to 100M"
request GET /_matrix/client/v3/capabilities "" "$access_token"
expect 200 'd["capabilities"]["org.matrix.msc4140.delayed_events"]["max_delay_ms"] == 24 * 3600 * 1000' \
  "delayed events (MSC4140) are allowed up to 24h"
request GET /_matrix/federation/v1/version
expect 404 'True' "federation is not served"

echo "PASS"
