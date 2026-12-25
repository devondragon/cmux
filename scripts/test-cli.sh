#!/usr/bin/env bash
# Runs the CLI test suite (cmuxCLITests) locally.
#
# scripts/test-unit.sh cannot run it: its scheme, cmux-unit, does not have that
# target, and xcodebuild takes only one -scheme. The cmux-cli-tests scheme builds
# only the CLI and its tests, so no app is built or launched.
#
# Like CI, the tests get a new, empty home folder and no SSH agent, so they never
# read or write the user's own files. Only variables that start with TEST_RUNNER_
# reach them, without that prefix.
set -euo pipefail

cd "$(dirname "$0")/.."

PROJECT="cmux.xcodeproj"
SCHEME="cmux-cli-tests"
CONFIGURATION="${CMUX_TEST_CONFIGURATION:-Debug}"
DESTINATION="${CMUX_TEST_DESTINATION:-platform=macOS}"

# Default to `test` when no explicit xcodebuild action is provided.
if [ "$#" -eq 0 ]; then
  set -- test
fi

test_home="$(mktemp -d "${TMPDIR:-/tmp}/cmux-cli-tests-home.XXXXXX")"
trap 'rm -rf "$test_home"' EXIT
mkdir "$test_home/.config"

# With an empty CMUX_CLI_PATH the tests use the CLI that was built beside them.
# They never look for an installed app. A path from the caller could name one.
# Isolated discovery stops a test that names no socket from connecting to the
# user's running app, which publishes its socket in /tmp.
env \
  "TEST_RUNNER_HOME=$test_home" \
  "TEST_RUNNER_CFFIXED_USER_HOME=$test_home" \
  "TEST_RUNNER_XDG_CONFIG_HOME=$test_home/.config" \
  "TEST_RUNNER_SSH_AUTH_SOCK=" \
  "TEST_RUNNER_CMUX_CLI_PATH=" \
  "TEST_RUNNER_CMUX_TEST_ISOLATED_SOCKET_DISCOVERY=1" \
  xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "$DESTINATION" \
  "$@"
