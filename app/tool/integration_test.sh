#!/usr/bin/env bash
# Run the integration tests on Linux against the dev server, which must be up
# (server/dev/up.sh).
#
# Usage: integration_test.sh [test file or flutter test arguments]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
[[ $# -gt 0 ]] || set -- integration_test

# No session bus, so no test can reach the keyring of whoever runs this.
export DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent
TALK_MAKE_TOKEN=$(realpath ../server/dev/make_token.sh)
export TALK_MAKE_TOKEN

xvfb-run -a "${FLUTTER:-flutter}" test -d linux \
  --dart-define=TALK_TEST_SERVER=http://127.0.0.1:8008 "$@"
