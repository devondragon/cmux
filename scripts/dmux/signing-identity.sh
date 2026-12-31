#!/usr/bin/env bash
# Print the code signing identity for dmux builds and app tests.
#
# macOS ties an ad-hoc signature to one exact binary, so every new build asks
# again for Photos, Desktop, Dropbox and so on. With a certificate, macOS
# recognizes the app by its bundle id and team, and an answer lasts.
#
# Prints the hash of the Developer ID Application certificate of dmux's team (see
# team-id.sh). If there is none, prints the first other Developer ID Application
# certificate, or "-" (ad-hoc). Such a build works, but its Computer Use and
# `cmux sudo` stay off, because dmux trusts only its own team.
#
# --release   fail instead, because a release needs the certificate of dmux's team
#
# $DMUX_SIGN_IDENTITY (a hash or a full certificate name) overrides the choice.
#
# Usage: scripts/dmux/signing-identity.sh [--release]
set -euo pipefail

release=0
case "${1:-}" in
  "") ;;
  --release) release=1 ;;
  *) echo "error: unknown option $1" >&2; exit 2 ;;
esac

if [[ -n "${DMUX_SIGN_IDENTITY:-}" && "$release" -eq 0 ]]; then
  echo "$DMUX_SIGN_IDENTITY"
  exit 0
fi

team="$("$(dirname "$0")/team-id.sh")"
# Lines like: 1) HASH "Developer ID Application: NAME (TEAM)"
certificates="$("${DMUX_SECURITY_TOOL:-/usr/bin/security}" find-identity -v -p codesigning \
  | /usr/bin/grep '"Developer ID Application: ' || true)"
ours="$(/usr/bin/grep -F "($team)\"" <<<"$certificates" || true)"

if [[ "$release" -eq 1 ]]; then
  if [[ -n "${DMUX_SIGN_IDENTITY:-}" ]]; then
    if /usr/bin/awk -v wanted="$DMUX_SIGN_IDENTITY" '
        { name = $0; sub(/^[^"]*"/, "", name); sub(/"$/, "", name) }
        $2 == wanted || name == wanted { found = 1 }
        END { exit !found }' <<<"$ours"; then
      echo "$DMUX_SIGN_IDENTITY"
      exit 0
    fi
    echo "error: DMUX_SIGN_IDENTITY isn't a Developer ID Application certificate of team $team" >&2
    exit 1
  fi
  if [[ -z "$ours" ]]; then
    echo "error: a release needs a Developer ID Application certificate of team $team (see scripts/dmux/team-id.sh)" >&2
    exit 1
  fi
fi

identity="$(/usr/bin/awk 'NF && !found { print $2; found = 1 }' <<<"${ours:-$certificates}")"
if [[ -z "$identity" ]]; then
  echo "warning: no Developer ID Application certificate, so macOS will ask for permissions again after each build, and Computer Use and cmux sudo stay off" >&2
  identity="-"
elif [[ -z "$ours" ]]; then
  echo "warning: no Developer ID Application certificate of team $team, so Computer Use and cmux sudo stay off in this build" >&2
fi
echo "$identity"
