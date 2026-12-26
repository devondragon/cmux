#!/usr/bin/env bash
# Print the code signing identity for local dmux builds and app tests.
#
# macOS ties an ad-hoc signature to one exact binary, so every new build asks
# again for Photos, Desktop, Dropbox and so on. With a certificate, macOS
# recognizes the app by its bundle id and team, and an answer lasts.
#
# Prints $DMUX_SIGN_IDENTITY if it is set. Otherwise prints the hash of the
# first valid Developer ID Application certificate in the keychain, or "-"
# (ad-hoc) if there is none.
#
# Usage: scripts/dmux/signing-identity.sh
set -euo pipefail

if [[ -n "${DMUX_SIGN_IDENTITY:-}" ]]; then
  echo "$DMUX_SIGN_IDENTITY"
  exit 0
fi

identity="$(/usr/bin/security find-identity -v -p codesigning \
  | /usr/bin/awk '/"Developer ID Application: / && !found { print $2; found = 1 }')"
if [[ -z "$identity" ]]; then
  echo "warning: no Developer ID Application certificate, so macOS will ask for permissions again after each build" >&2
  identity="-"
fi
echo "$identity"
