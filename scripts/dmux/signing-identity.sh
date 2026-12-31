#!/usr/bin/env bash
# Print the code signing identity for dmux builds and app tests.
#
# macOS ties an ad-hoc signature to one exact binary, so every new build asks
# again for Photos, Desktop, Dropbox and so on. With a certificate, macOS
# recognizes the app by its bundle id and team, and an answer lasts.
#
# Prints $DMUX_SIGN_IDENTITY if it is set. Otherwise prints the hash of the
# Developer ID Application certificate of dmux's team. Without one, it prints
# any other Developer ID certificate, or "-" (ad-hoc) if there is none.
#
# Usage: scripts/dmux/signing-identity.sh            for local builds and tests
#        scripts/dmux/signing-identity.sh --release  fails without dmux's team
#        scripts/dmux/signing-identity.sh --team     prints dmux's team ID
set -euo pipefail

# The team that signs dmux. Installed copies depend on it: another team means
# that macOS asks for every permission again. The app has the same ID in
# DmuxIdentity.teamIdentifier (CmuxFoundation), and tests/test_dmux_apply_identity.py
# compares the two.
TEAM_ID="65282Z2WSL"

if [[ "${1:-}" == --team ]]; then
  echo "$TEAM_ID"
  exit 0
fi

# The hash of the first valid Developer ID certificate whose name contains $1.
find_identity() {
  /usr/bin/security find-identity -v -p codesigning \
    | /usr/bin/awk -v name="$1" 'index($0, "\"Developer ID Application: ") && index($0, name) && !found { print $2; found = 1 }'
}

if [[ "${1:-}" == --release ]]; then
  identity="$(find_identity "($TEAM_ID)")"
  if [[ -z "$identity" ]]; then
    echo "error: a release needs the Developer ID Application certificate of team $TEAM_ID" >&2
    exit 1
  fi
  echo "$identity"
  exit 0
fi

if [[ -n "${DMUX_SIGN_IDENTITY:-}" ]]; then
  echo "$DMUX_SIGN_IDENTITY"
  exit 0
fi

identity="$(find_identity "($TEAM_ID)")"
if [[ -z "$identity" ]]; then
  echo "warning: no Developer ID Application certificate of team $TEAM_ID, so Computer Use and cmux sudo stay off in this build" >&2
  identity="$(find_identity "Developer ID")"
fi
if [[ -z "$identity" ]]; then
  echo "warning: no Developer ID Application certificate, so macOS will ask for permissions again after each build" >&2
  identity="-"
fi
echo "$identity"
