#!/usr/bin/env bash
# Build dmux, this fork's renamed cmux, as a Release app and install it beside
# the official cmux app.
#
# dmux differs from the official app only in identity, applied after the build
# so the Xcode project stays as upstream ships it:
#   - name "dmux", bundle id com.devondragon.dmux (see DmuxIdentity in
#     CmuxFoundation; the app treats it as an isolated, locally built channel)
#   - its own control socket
#   - no updates (scripts/dmux/release.sh makes the builds that have them)
#   - its own auth URL scheme (dmux://) and app icon (AppIcon-Dmux, drawn by
#     scripts/dmux/generate-icon.py)
#   - no claim on http/https links, so it never competes to be the default browser
#   - no entitlements, like Debug builds: the Release entitlements include
#     keychain-access-groups, which needs a provisioning profile
#   - its own Computer Use helper identity (com.devondragon.dmux.cua)
#   - its own build of cmux-tui, which cmux ssh needs (see build-cmux-tui.sh)
#   - signed with your Developer ID certificate if you have one, so macOS keeps
#     the permissions you gave dmux across builds (see signing-identity.sh)
#
# Usage: scripts/dmux/build-and-install.sh [--build-only] [--install-dir DIR]
set -euo pipefail

cd "$(dirname "$0")/../.."

APP_NAME="dmux"
BUILT_APP_NAME="cmux"
AUTH_SCHEME="dmux"
APP_ICON="AppIcon-Dmux"
DERIVED_DATA="${DMUX_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/dmux-release}"
INSTALL_DIR="${DMUX_INSTALL_DIR:-/Applications}"
CLI_LINK="${DMUX_CLI_LINK:-$HOME/.local/bin/dmux}"
BUILD_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build-only) BUILD_ONLY=1; shift ;;
    --install-dir) INSTALL_DIR="$2"; shift 2 ;;
    -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
    *) echo "error: unknown option $1" >&2; exit 1 ;;
  esac
done

SIGN_IDENTITY="$(scripts/dmux/signing-identity.sh)"

echo "==> Building ${APP_NAME} (Release) into ${DERIVED_DATA}"
xcodebuild \
  -project cmux.xcodeproj \
  -scheme cmux \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" \
  ASSETCATALOG_COMPILER_APPICON_NAME="$APP_ICON" \
  CMUX_AUTH_CALLBACK_SCHEME="$AUTH_SCHEME" \
  CODE_SIGN_ENTITLEMENTS="" \
  build

BUILT_APP="${DERIVED_DATA}/Build/Products/Release/${BUILT_APP_NAME}.app"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "error: ${BUILT_APP} not found after the build" >&2
  exit 1
fi

STAGED_APP="${DERIVED_DATA}/Build/Products/Release/${APP_NAME}.app"
echo "==> Applying dmux identity to ${STAGED_APP}"
/bin/rm -rf "$STAGED_APP"
/bin/cp -R "$BUILT_APP" "$STAGED_APP"

scripts/dmux/apply-identity.py "$STAGED_APP"

# cmux ssh needs cmux-tui. Only a change to cmux-tui or ghostty builds it again.
SIGNED_CODE=("Contents/Library/cmux Computer Use.app" "Contents/Resources/bin/cmux")
if scripts/dmux/build-cmux-tui.sh --check; then
  scripts/dmux/build-cmux-tui.sh "$STAGED_APP"
  SIGNED_CODE+=("Contents/Resources/bin/cmux-tui")
else
  echo "warning: cmux ssh won't work in this build, because this Mac can't build cmux-tui (see above)" >&2
fi

# dmux launches its Computer Use helper, and hands its command-line tool to sudo, only
# if the fork's team signed them. With another or no certificate, both stay off.
for code in "${SIGNED_CODE[@]}"; do
  /usr/bin/codesign --force --options runtime --timestamp=none --entitlements cmux-helper.entitlements \
    --sign "$SIGN_IDENTITY" "$STAGED_APP/$code"
done
/usr/bin/codesign --force --sign "$SIGN_IDENTITY" --timestamp=none --generate-entitlement-der "$STAGED_APP"
/usr/bin/codesign --verify --strict "$STAGED_APP/Contents/Library/cmux Computer Use.app"
/usr/bin/codesign --verify "$STAGED_APP"
echo "==> Built ${STAGED_APP}"

if [[ "$BUILD_ONLY" -eq 1 ]]; then
  exit 0
fi

INSTALLED_APP="${INSTALL_DIR}/${APP_NAME}.app"
if /usr/bin/pgrep -f "${INSTALLED_APP}/Contents/MacOS/" >/dev/null 2>&1; then
  echo "error: ${APP_NAME} is running from ${INSTALLED_APP}. Quit it, then rerun." >&2
  exit 1
fi
echo "==> Installing ${INSTALLED_APP}"
/bin/rm -rf "$INSTALLED_APP"
/bin/cp -R "$STAGED_APP" "$INSTALLED_APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALLED_APP"

/bin/mkdir -p "$(dirname "$CLI_LINK")"
/bin/ln -sfn "${INSTALLED_APP}/Contents/Resources/bin/cmux" "$CLI_LINK"
echo "==> Linked ${CLI_LINK} -> ${INSTALLED_APP}/Contents/Resources/bin/cmux"
echo "Done. Open ${APP_NAME} from ${INSTALL_DIR}, or run: open -a ${APP_NAME}"
