#!/usr/bin/env bash
# Print the Apple developer team that signs dmux. DmuxIdentity.teamIdentifier in
# CmuxFoundation is the only place that has it.
#
# Usage: scripts/dmux/team-id.sh
set -euo pipefail

file="$(dirname "$0")/../../Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/Fork/DmuxIdentity.swift"
team="$(/usr/bin/sed -n 's/.*static let teamIdentifier = "\([A-Z0-9]*\)".*/\1/p' "$file")"
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo "error: no team ID in $file" >&2; exit 1; }
echo "$team"
