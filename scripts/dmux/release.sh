#!/usr/bin/env bash
# Make and publish a dmux release: a notarized disk image for Apple silicon and
# the appcast that tells installed copies about it.
#
#   scripts/dmux/release.sh build VERSION [--from-branch] [--no-notarize]
#   scripts/dmux/release.sh draft VERSION --notes FILE
#   scripts/dmux/release.sh publish VERSION
#   scripts/dmux/release.sh cask VERSION
#
# build    makes everything on this Mac and uploads only to Apple's notary
#          service. --from-branch allows a commit that isn't on classic, and
#          --no-notarize skips Apple. Neither result can be drafted.
# draft    uploads the result to a draft release that only you can see
# publish  makes the draft public and updates the Homebrew cask. Installed copies
#          offer the release within a day.
# cask     only updates the cask, for when that failed in publish
#
# See docs/dmux-releases.md for the one-time setup.
set -euo pipefail

cd "$(dirname "$0")/../.."

REPO="devondragon/cmux"
TAP_REPO="devondragon/homebrew-tap"
FEED_URL="https://github.com/$REPO/releases/latest/download/appcast.xml"
# The public half of the update key. The private half, which signs updates, is in
# the login keychain.
PUBLIC_KEY="nD4gUG8eBwCyf7SA/bJiDSXh2Son3tIrw1yllK8jHEE="
KEY_ACCOUNT="dmux"
NOTARY_PROFILE="${DMUX_NOTARY_PROFILE:-dmux}"
ENTITLEMENTS="dmux.entitlements"
DERIVED_DATA="${DMUX_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/dmux-release}"
RELEASES="$DERIVED_DATA/releases"
SPARKLE_VERSION="2.8.1"
SPARKLE_SHA256="5cddb7695674ef7704268f38eccaee80e3accbf19e61c1689efff5b6116d85be"

fail() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
usage() { sed -n '2,17p' "$0"; }
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }

# Sparkle's own signing tools, checked against a fixed checksum.
sparkle_tools() {
  local dir="$DERIVED_DATA/sparkle-$SPARKLE_VERSION" archive
  if [[ ! -x "$dir/bin/generate_appcast" ]]; then
    mkdir -p "$dir"
    archive="$dir/sparkle.tar.xz"
    curl -fsSL --retry 3 -o "$archive" \
      "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" \
      || fail "can't download Sparkle's tools"
    echo "$SPARKLE_SHA256  $archive" | shasum -a 256 -c - >/dev/null || fail "wrong checksum for Sparkle's tools"
    tar -xf "$archive" -C "$dir" ./bin || fail "can't unpack Sparkle's tools"
  fi
  echo "$dir/bin"
}

# The build number of the published release, or 0 before the first one.
published_build() {
  local body code
  body="$(mktemp)"
  code="$(curl -sSL --retry 3 -o "$body" -w '%{http_code}' "$FEED_URL")" || fail "can't read $FEED_URL"
  case "$code" in
    200) sed -n 's#.*<sparkle:version>\([0-9]*\)</sparkle:version>.*#\1#p' "$body" | sort -n | tail -1 ;;
    404) echo 0 ;;
    *) fail "reading $FEED_URL gave HTTP $code" ;;
  esac
  /bin/rm -f "$body"
}

notarize() {
  local file="$1" result id status
  step "Notarizing $(basename "$file"). Apple usually needs a few minutes"
  result="$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)" \
    || fail "notarytool failed: $result"
  id="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["id"])' "$result")"
  status="$(/usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1])["status"])' "$result")"
  if [[ "$status" != Accepted ]]; then
    xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    fail "Apple answered $status for $(basename "$file")"
  fi
}

build_release() {
  local from_branch=0 notarized=1
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --from-branch) from_branch=1 ;;
      --no-notarize) notarized=0 ;;
      *) fail "unknown option $1" ;;
    esac
    shift
  done

  local tool commit build published identity tools
  for tool in xcodebuild go gh python3; do command -v "$tool" >/dev/null || fail "$tool is missing"; done
  [[ -z "$(git status --porcelain)" ]] || fail "commit or remove your changes first"
  scripts/dmux/build-cmux-tui.sh --check
  commit="$(git rev-parse HEAD)"
  git fetch -q origin classic
  if [[ "$from_branch" -eq 0 ]]; then
    [[ "$commit" == "$(git rev-parse origin/classic)" ]] || fail "HEAD isn't origin/classic. Use --from-branch for a test build."
  fi
  [[ -z "$(git ls-remote --tags origin "refs/tags/$TAG")" ]] || fail "$TAG is already released"
  identity="$(scripts/dmux/signing-identity.sh --release)"
  if [[ "$notarized" -eq 1 ]]; then
    xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
      || fail "no working notarization login named $NOTARY_PROFILE. See docs/dmux-releases.md."
  fi
  tools="$(sparkle_tools)"
  [[ "$("$tools/generate_keys" --account "$KEY_ACCOUNT" -p)" == "$PUBLIC_KEY" ]] \
    || fail "the update key in the keychain isn't the one that installed copies accept"

  # Sparkle compares build numbers, so each release needs a higher one.
  build="$(git rev-list --count HEAD)"
  published="$(published_build)"
  [[ "$build" -gt "${published:-0}" ]] || fail "build $build isn't higher than the published build $published"

  step "Building dmux $VERSION ($build) from $(git rev-parse --short HEAD)"
  xcodebuild -project cmux.xcodeproj -scheme cmux -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$DERIVED_DATA" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    ASSETCATALOG_COMPILER_APPICON_NAME=AppIcon-Dmux CMUX_AUTH_CALLBACK_SCHEME=dmux \
    CODE_SIGN_ENTITLEMENTS="" build >"$DERIVED_DATA/release-build.log" 2>&1 \
    || { tail -40 "$DERIVED_DATA/release-build.log" >&2; fail "the build failed. Log: $DERIVED_DATA/release-build.log"; }

  /bin/rm -rf "$OUT"
  mkdir -p "$OUT/image" "$OUT/assets"
  /usr/bin/ditto "$DERIVED_DATA/Build/Products/Release/cmux.app" "$APP"
  scripts/dmux/apply-identity.py "$APP" --version "$VERSION" --build "$build" --public-key "$PUBLIC_KEY"

  step "Adding the helpers that cmux ssh installs on other machines"
  scripts/build_remote_daemon_release_assets.sh --version "$VERSION" --release-tag "$TAG" \
    --repo "$REPO" --output-dir "$OUT/assets"
  python3 scripts/verify_remote_daemon_release.py --manifest "$OUT/assets/cmuxd-remote-manifest.json" \
    --assets-dir "$OUT/assets" --app "$APP" --embed

  step "Adding cmux-tui, which cmux ssh runs on both ends"
  scripts/dmux/build-cmux-tui.sh "$APP"

  step "Signing"
  scripts/strip-release-bundle.sh "$APP" >/dev/null
  scripts/thin-app-bundle.sh "$APP" arm64
  scripts/sign-cmux-bundle.sh "$APP" "$ENTITLEMENTS" "$identity"
  # dmux refuses its own helpers if they have another signature than this.
  local signed_by
  signed_by="anchor apple generic and certificate leaf[subject.OU] = \"$(scripts/dmux/signing-identity.sh --team)\""
  /usr/bin/codesign --verify --strict -R="$signed_by and identifier \"com.devondragon.dmux.cua\"" \
    "$APP/Contents/Library/cmux Computer Use.app" || fail "dmux wouldn't accept its Computer Use helper"
  /usr/bin/codesign --verify --strict -R="$signed_by" "$APP/Contents/Resources/bin/cmux" \
    || fail "cmux sudo wouldn't accept its own command-line tool"
  "$APP/Contents/Resources/bin/cmux-tui" remote-probe --json >/dev/null || fail "the signed cmux-tui doesn't start"
  scripts/verify-app-bundle-licenses.sh "$APP"
  python3 scripts/verify_remote_daemon_release.py --manifest "$OUT/assets/cmuxd-remote-manifest.json" \
    --assets-dir "$OUT/assets" --app "$APP" --verify-cli

  if [[ "$notarized" -eq 1 ]]; then
    # The app runs a copy of this helper outside the bundle, so it needs its own ticket.
    # Stapling changes it, and the app around it has to be signed again.
    local helper="$APP/Contents/Library/cmux Computer Use.app"
    /usr/bin/ditto -c -k --keepParent "$helper" "$OUT/helper.zip"
    notarize "$OUT/helper.zip"
    xcrun stapler staple -q "$helper"
    CMUX_SIGN_MODE=main-only scripts/sign-cmux-bundle.sh "$APP" "$ENTITLEMENTS" "$identity" >/dev/null
    /usr/bin/ditto -c -k --keepParent "$APP" "$OUT/app.zip"
    notarize "$OUT/app.zip"
    xcrun stapler staple -q "$APP"
    /bin/rm -f "$OUT/helper.zip" "$OUT/app.zip"
  fi

  step "Making the disk image"
  /bin/ln -s /Applications "$OUT/image/Applications"
  hdiutil create -quiet -volname dmux -srcfolder "$OUT/image" -fs HFS+ -format ULMO "$DMG"
  /usr/bin/codesign --sign "$identity" --timestamp "$DMG"
  if [[ "$notarized" -eq 1 ]]; then
    notarize "$DMG"
    xcrun stapler staple -q "$DMG"
    /usr/sbin/spctl --assess --type execute "$APP" || fail "Gatekeeper refuses the app"
    /usr/sbin/spctl --assess --type open --context context:primary-signature "$DMG" || fail "Gatekeeper refuses the disk image"
  fi

  step "Making the appcast"
  mkdir "$OUT/feed"
  /bin/ln "$DMG" "$OUT/feed/"
  "$tools/generate_appcast" --account "$KEY_ACCOUNT" --maximum-deltas 0 \
    --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" \
    --full-release-notes-url "https://github.com/$REPO/releases" \
    --link "https://github.com/$REPO" -o "$OUT/assets/appcast.xml" "$OUT/feed"
  # generate_appcast leaves the signature out without failing if a key doesn't fit.
  local signature
  signature="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' "$OUT/assets/appcast.xml")"
  [[ -n "$signature" ]] || fail "the appcast has no signature"
  "$tools/sign_update" --account "$KEY_ACCOUNT" --verify "$DMG" "$signature" || fail "the signature in the appcast doesn't fit"
  grep -q "<sparkle:version>$build</sparkle:version>" "$OUT/assets/appcast.xml" || fail "the appcast names another build"

  if [[ "$notarized" -eq 1 && "$from_branch" -eq 0 ]]; then
    echo "$commit" >"$OUT/ready"
  fi
  step "Done: $DMG ($(/usr/bin/du -h "$DMG" | cut -f1 | tr -d ' '))"
}

draft_release() {
  [[ "${1:-}" == --notes && -f "${2:-}" ]] || fail "draft needs --notes FILE"
  [[ -f "$OUT/ready" ]] || fail "first run: scripts/dmux/release.sh build $VERSION"
  # An upload that fails halfway leaves its draft behind.
  if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    fail "there is already a release $TAG. If it's an old draft, delete it with: gh release delete $TAG --repo $REPO"
  fi
  gh release create "$TAG" --repo "$REPO" --draft --target "$(cat "$OUT/ready")" \
    --title "dmux $VERSION" --notes-file "$2" \
    "$DMG" "$OUT/assets/appcast.xml" "$OUT"/assets/cmuxd-remote-*
}

publish_release() {
  [[ -f "$OUT/ready" ]] || fail "there is no finished build of $VERSION on this Mac"
  local local_files draft_files
  [[ "$(gh release view "$TAG" --repo "$REPO" --json isDraft --jq .isDraft)" == true ]] || fail "$TAG isn't a draft"
  [[ "$(gh release view "$TAG" --repo "$REPO" --json targetCommitish --jq .targetCommitish)" == "$(cat "$OUT/ready")" ]] \
    || fail "the draft is for another commit than the build on this Mac"
  draft_files="$(gh release view "$TAG" --repo "$REPO" --json assets --jq '.assets[] | .digest + " " + .name' | LC_ALL=C sort)"
  local_files="$(shasum -a 256 "$DMG" "$OUT"/assets/* | sed -E 's#^([0-9a-f]+)  .*/#sha256:\1 #' | LC_ALL=C sort)"
  [[ "$draft_files" == "$local_files" ]] || fail "the draft's files differ from the build on this Mac. Delete the draft and make it again."
  gh release edit "$TAG" --repo "$REPO" --draft=false --latest
  step "Waiting until the update feed shows $VERSION"
  local _
  for _ in {1..12}; do
    if curl -fsSL "$FEED_URL" 2>/dev/null | cmp -s - "$OUT/assets/appcast.xml"; then
      step "dmux $VERSION is out"
      cask_release
      return
    fi
    sleep 5
  done
  fail "the release is public, but $FEED_URL doesn't show it yet. Check it again in a few minutes."
}

# Put the published release into the Homebrew cask.
cask_release() {
  [[ -f "$OUT/ready" ]] || fail "there is no finished build of $VERSION on this Mac"
  [[ "$(gh api "repos/$REPO/releases/latest" --jq .tag_name)" == "$TAG" ]] || fail "$TAG isn't the latest release"
  local sha tap
  sha="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
  tap="$(mktemp -d)"
  gh repo clone "$TAP_REPO" "$tap" -- --quiet --depth 1 || fail "can't clone $TAP_REPO"
  mkdir -p "$tap/Casks"
  sed -e "s/VERSION/$VERSION/" -e "s/SHA256/$sha/" scripts/dmux/cask-template.rb >"$tap/Casks/dmux.rb"
  git -C "$tap" add Casks/dmux.rb
  if git -C "$tap" diff --cached --quiet; then
    step "The Homebrew cask already has $VERSION"
  else
    git -C "$tap" commit --quiet -m "dmux $VERSION"
    git -C "$tap" push --quiet || fail "can't push the cask. Try again with: scripts/dmux/release.sh cask $VERSION"
    step "The Homebrew cask has $VERSION"
  fi
  /bin/rm -rf "$tap"
}

COMMAND="${1:-}"
VERSION="${2:-}"
case "$COMMAND" in
  -h|--help) usage; exit 0 ;;
  build|draft|publish|cask) ;;
  *) usage >&2; exit 2 ;;
esac
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "the version must look like 1.2.3"
shift 2
# A tag that starts with "v" would start upstream's release workflow.
TAG="dmux-v$VERSION"
OUT="$RELEASES/$VERSION"
APP="$OUT/image/dmux.app"
DMG="$OUT/dmux-macos-arm64.dmg"
"${COMMAND}_release" "$@"
