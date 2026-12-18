#!/usr/bin/env bash
# One-time import of the official cmux app's state into dmux.
#
# Copies, renamed from com.cmuxterm.app to com.devondragon.dmux:
#   - the restorable session (windows, workspaces, groups, tabs, splits, cwds),
#     its previous-session backup and scrollback checkpoints
#   - closed-item history, notification history, the agent journal and messages
#   - browser history
#   - the settings file, ~/.config/cmux/cmux.json to ~/.config/dmux/cmux.json
#   - preferences (UserDefaults), then applies dmux's own choices:
#       * forget upstream's cached remote feature flags and update-check state
#       * keep the in-app browser available, but open links in the system browser
#       * hide the sidebar account button
#       * telemetry off
#
# The official app's Ghostty config is not copied: dmux reads it until dmux saves
# its own, so theme and font changes keep applying to both apps.
#
# Quit both apps first. Existing dmux files are moved to a timestamped backup.
#
# Usage: scripts/dmux/import-from-cmux.sh [--dry-run]
set -euo pipefail

SRC_ID="com.cmuxterm.app"
DST_ID="com.devondragon.dmux"
SUPPORT="$HOME/Library/Application Support/cmux"
SRC_BUNDLE_DIR="$HOME/Library/Application Support/${SRC_ID}"
DST_BUNDLE_DIR="$HOME/Library/Application Support/${DST_ID}"
BACKUP_DIR="$HOME/Library/Application Support/cmux/dmux-import-backup-$(date +%Y%m%d-%H%M%S)"
DRY_RUN=0

case "${1:-}" in
  --dry-run) DRY_RUN=1 ;;
  "") ;;
  -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
  *) echo "error: unknown option $1" >&2; exit 1 ;;
esac

run() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf 'would run:'; printf ' %q' "$@"; printf '\n'
  else
    "$@"
  fi
}

for app_id in "$SRC_ID" "$DST_ID"; do
  running="$(/usr/bin/osascript -e "application id \"${app_id}\" is running" 2>/dev/null || true)"
  if [[ "$running" == "true" ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
      echo "warning: ${app_id} is running; a real import would stop here." >&2
    else
      echo "error: ${app_id} is running. Quit it first so its files are complete." >&2
      exit 1
    fi
  fi
done

backup_then_copy() {
  local src="$1" dst="$2"
  [[ -e "$src" ]] || return 0
  if [[ -e "$dst" ]]; then
    run /bin/mkdir -p "$BACKUP_DIR"
    run /bin/mv -f "$dst" "$BACKUP_DIR/"
  fi
  run /bin/cp -R "$src" "$dst"
  [[ "$DRY_RUN" -eq 1 ]] || echo "copied $(basename "$src") -> $(basename "$dst")"
}

echo "==> Copying app state in ${SUPPORT}"
for pattern in \
  "session-%s.json" \
  "session-%s-previous.json" \
  "session-%s-scrollback" \
  "closed-item-history-%s.json" \
  "notification-feed-history-%s.json" \
  "agent-journal-%s.sqlite3" \
  "agent-journal-%s.sqlite3-wal" \
  "agent-journal-%s.sqlite3-shm" \
  "agent-messages-%s.jsonl"; do
  # shellcheck disable=SC2059 # the patterns are the format strings
  backup_then_copy "${SUPPORT}/$(printf "$pattern" "$SRC_ID")" "${SUPPORT}/$(printf "$pattern" "$DST_ID")"
done

echo "==> Copying browser history"
run /bin/mkdir -p "$DST_BUNDLE_DIR"
backup_then_copy "${SRC_BUNDLE_DIR}/browser_history.json" "${DST_BUNDLE_DIR}/browser_history.json"

echo "==> Copying settings file to ~/.config/dmux"
run /bin/mkdir -p "$HOME/.config/dmux"
backup_then_copy "$HOME/.config/cmux/cmux.json" "$HOME/.config/dmux/cmux.json"
backup_then_copy "$HOME/.config/cmux/settings.json" "$HOME/.config/dmux/settings.json"

echo "==> Importing preferences"
if [[ -n "$(/usr/bin/defaults read "$DST_ID" 2>/dev/null || true)" ]]; then
  run /bin/mkdir -p "$BACKUP_DIR"
  run /usr/bin/defaults export "$DST_ID" "${BACKUP_DIR}/${DST_ID}.plist"
fi
PREFS_TMP="$(/usr/bin/mktemp -t dmux-prefs).plist"
trap '/bin/rm -f "$PREFS_TMP"' EXIT
/usr/bin/defaults export "$SRC_ID" "$PREFS_TMP"
run /usr/bin/defaults import "$DST_ID" "$PREFS_TMP"

# Keys that must not carry over: upstream's cached remote flags would override
# dmux's local flag choices forever, and the update state belongs to the official app.
DROP_KEYS="$(/usr/bin/python3 - "$PREFS_TMP" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    keys = plistlib.load(f).keys()
drop = [k for k in keys
        if k.startswith(("cmux.flags.remote.", "SU"))
        or k in ("cmux.flags.releaseControlDistinctID", "browserDisabledOverride")]
print("\n".join(sorted(drop)))
PY
)"
while IFS= read -r key; do
  [[ -n "$key" ]] || continue
  run /usr/bin/defaults delete "$DST_ID" "$key"
done <<< "$DROP_KEYS"

run /usr/bin/defaults write "$DST_ID" browserOpenTerminalLinksInCmuxBrowser -bool false
run /usr/bin/defaults write "$DST_ID" browserInterceptTerminalOpenCommandInCmuxBrowser -bool false
run /usr/bin/defaults write "$DST_ID" browserOpenSidebarPullRequestLinksInCmuxBrowser -bool false
run /usr/bin/defaults write "$DST_ID" browserOpenSidebarPortLinksInCmuxBrowser -bool false
run /usr/bin/defaults write "$DST_ID" "cmux.flags.override.sidebar-account-button-enabled-release" -bool false
run /usr/bin/defaults write "$DST_ID" sendAnonymousTelemetry -bool false

if [[ -d "$BACKUP_DIR" ]]; then
  echo "Earlier dmux data was moved to: ${BACKUP_DIR}"
fi
echo "Done. Open dmux to see your imported windows and workspaces."
