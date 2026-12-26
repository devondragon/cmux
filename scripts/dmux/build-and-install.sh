#!/usr/bin/env bash
# Build dmux, this fork's renamed cmux, as a Release app and install it beside
# the official cmux app.
#
# dmux differs from the official app only in identity, applied after the build
# so the Xcode project stays as upstream ships it:
#   - name "dmux", bundle id com.devondragon.dmux (see DmuxIdentity in
#     CmuxFoundation; the app treats it as an isolated, locally built channel)
#   - its own control socket and cmuxd socket
#   - its own auth URL scheme (dmux://) and app icon (AppIcon-Dmux, drawn by
#     scripts/dmux/generate-icon.py)
#   - no claim on http/https links, so it never competes to be the default browser
#   - no entitlements, like Debug builds: the Release entitlements include
#     keychain-access-groups, which needs a provisioning profile
#   - signed with your Developer ID certificate if you have one, so macOS keeps
#     the permissions you gave dmux across builds (see signing-identity.sh)
#
# Usage: scripts/dmux/build-and-install.sh [--build-only] [--install-dir DIR]
set -euo pipefail

cd "$(dirname "$0")/../.."

APP_NAME="dmux"
BUILT_APP_NAME="cmux"
BUNDLE_ID="com.devondragon.dmux"
AUTH_SCHEME="dmux"
APP_ICON="AppIcon-Dmux"
SOCKET_PATH="/tmp/cmux-staging-dmux.sock"
CMUXD_SOCKET="$HOME/Library/Application Support/cmux/cmuxd-dmux.sock"
DERIVED_DATA="${DMUX_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/dmux-release}"
INSTALL_DIR="${DMUX_INSTALL_DIR:-/Applications}"
CLI_LINK="${DMUX_CLI_LINK:-$HOME/.local/bin/dmux}"
BUILD_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build-only) BUILD_ONLY=1; shift ;;
    --install-dir) INSTALL_DIR="$2"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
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

/usr/bin/python3 - "$STAGED_APP/Contents/Info.plist" <<PY
import plistlib, sys
path = sys.argv[1]
with open(path, "rb") as f:
    info = plistlib.load(f)
info["CFBundleName"] = "${APP_NAME}"
info["CFBundleDisplayName"] = "${APP_NAME}"
info["CFBundleIdentifier"] = "${BUNDLE_ID}"
# Never offer the upstream appcast's updates. The app also gates this by bundle id.
info["SUEnableAutomaticChecks"] = False
info["SUAutomaticallyUpdate"] = False
# Drop the http/https claim so dmux is never a default-browser candidate.
url_types = []
for entry in info.get("CFBundleURLTypes", []):
    schemes = [s for s in entry.get("CFBundleURLSchemes", []) if s not in ("http", "https")]
    if not schemes:
        continue
    entry = dict(entry, CFBundleURLSchemes=schemes)
    name = entry.get("CFBundleURLName", "")
    if name.startswith("com.cmuxterm.app"):
        entry["CFBundleURLName"] = "${BUNDLE_ID}" + name[len("com.cmuxterm.app"):]
    url_types.append(entry)
info["CFBundleURLTypes"] = url_types
env = dict(info.get("LSEnvironment", {}))
env["CMUX_BUNDLE_ID"] = "${BUNDLE_ID}"
env["CMUX_SOCKET_PATH"] = "${SOCKET_PATH}"
env["CMUXD_UNIX_PATH"] = "${CMUXD_SOCKET}"
info["LSEnvironment"] = env
with open(path, "wb") as f:
    plistlib.dump(info, f)
PY

/usr/bin/codesign --force --sign "$SIGN_IDENTITY" --timestamp=none --generate-entitlement-der "$STAGED_APP"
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
