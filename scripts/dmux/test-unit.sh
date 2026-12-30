#!/usr/bin/env bash
# Run scripts/test-unit.sh with the app signed by the identity from
# signing-identity.sh, so macOS remembers its answers about the test app.
#
# Usage: scripts/dmux/test-unit.sh [the arguments of scripts/test-unit.sh]
# Test windows are invisible; TEST_RUNNER_CMUX_SHOW_TEST_WINDOWS=1 before the command shows them.
set -euo pipefail

cd "$(dirname "$0")/../.."

if [[ $# -eq 0 ]]; then
  set -- test
fi

identity="$(scripts/dmux/signing-identity.sh)"
exec scripts/test-unit.sh CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" "$@"
