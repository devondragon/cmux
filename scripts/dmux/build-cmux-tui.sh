#!/usr/bin/env bash
# Build cmux-tui, the program behind `cmux ssh`, and put it in an app.
#
#   scripts/dmux/build-cmux-tui.sh APP      build what isn't cached, then add it to APP
#   scripts/dmux/build-cmux-tui.sh --check  only check that this Mac can do that
#
# cmux-tui runs on both ends of the connection. The app starts the client, and the
# client copies the program for the server's system there. It accepts only a server
# program from the same commit, so both are built here and both ship in the app:
#   Contents/Resources/bin/cmux-tui                   the client
#   Contents/Resources/bin/cmux-tui-ssh/cmux-tui-*    the programs for servers
#   Contents/Resources/bin/cmux-tui-ssh/manifest.json their commit and checksums
# A Mac with Apple silicon gets the client itself. Upstream's apps download the
# server programs from files.cmux.com instead, which has none for this fork.
#
# The results are kept for the last commit that changed cmux-tui, ghostty or this
# script, and for the versions of Rust and Zig. As long as those stay, nothing is
# built, and the programs on servers fit the next release too.
#
# Run it before stripping and signing the app. See docs/dmux-releases.md.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/ghostty-zig-version.sh
source scripts/ghostty-zig-version.sh

CLIENT="aarch64-apple-darwin"
SERVERS=(x86_64-unknown-linux-musl aarch64-unknown-linux-musl)
TARGETS=("$CLIENT" "${SERVERS[@]}")
INPUTS=(cmux-tui ghostty scripts/dmux/build-cmux-tui.sh)
ZIGBUILD_VERSION="0.20.0"
CACHE="${DMUX_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/dmux-release}/cmux-tui"

fail() { echo "error: $*" >&2; exit 1; }
usage() { sed -n '2,20p' "$0"; }

# The commit that both ends compare. It is the last one that changed the inputs, not
# HEAD, so that a release without changes to cmux-tui is compatible with the last one.
source_commit() {
  local commit
  [[ -z "$(git status --porcelain -- "${INPUTS[@]}")" ]] \
    || fail "commit or remove your changes in ${INPUTS[*]} first. Both ends of cmux ssh compare the commit."
  commit="$(git log -1 --format=%H -- "${INPUTS[@]}")"
  [[ -n "$commit" && "$(git ls-tree "$commit" -- "${INPUTS[@]}")" == "$(git ls-tree HEAD -- "${INPUTS[@]}")" ]] \
    || fail "can't tell which commit changed ${INPUTS[*]} last. Is this a shallow clone?"
  echo "$commit"
}

is_built() {
  local target
  for target in "${TARGETS[@]}"; do [[ -f "$BUILT/cmux-tui-$target" ]] || return 1; done
}

check_tools() {
  local installed target missing=()
  [[ -f ghostty/build.zig.zon ]] || fail "ghostty isn't checked out. Run: git submodule update --init ghostty"
  ghostty_require_compatible_zig >/dev/null || exit 1
  command -v rustup >/dev/null || fail "rustup is missing. See https://rustup.rs."
  installed="$(rustup target list --installed --toolchain "$RUST_VERSION" 2>/dev/null || true)"
  for target in "${TARGETS[@]}"; do
    grep -qx "$target" <<<"$installed" || missing+=(-t "$target")
  done
  [[ ${#missing[@]} -eq 0 ]] \
    || fail "Rust $RUST_VERSION is incomplete. Run: rustup toolchain install $RUST_VERSION --profile minimal ${missing[*]}"
  [[ "$(cargo-zigbuild --version 2>/dev/null)" == "cargo-zigbuild $ZIGBUILD_VERSION" ]] \
    || fail "cargo-zigbuild $ZIGBUILD_VERSION is missing. Run: cargo install --locked cargo-zigbuild@$ZIGBUILD_VERSION"
}

build() {
  local target="$1" command=build result="$TARGET_DIR/$1/release/cmux-tui"
  [[ "$target" == *-linux-* ]] && command=zigbuild
  echo "==> Building cmux-tui for $target from ${COMMIT:0:12}. This takes about 5 minutes."
  (
    # Settings of this shell must not get into the programs, and neither may the
    # paths of this Mac, because other people run the releases.
    unset CMUX_GHOSTTY_SRC CMUX_GHOSTTY_VT_ZIG_CPU ZIG RUSTFLAGS
    unset CMUX_TUI_NPM_BOOTSTRAP_VERSION CMUX_TUI_DISTRIBUTION_VERSION
    export CMUX_TUI_BUILD_COMMIT="$COMMIT" CMUX_TUI_GHOSTTY_COMMIT
    CMUX_TUI_GHOSTTY_COMMIT="$(git rev-parse HEAD:ghostty)"
    # On a server, the folders that don't depend on the session are dmux-tui and
    # dmux-th. The app passes the rest: DmuxIdentity.serverProgram and serverSession.
    export CMUX_TUI_FILE_PREFIX=dmux
    # A cargo or rustc from elsewhere can come first on the PATH.
    export RUSTUP_TOOLCHAIN="$RUST_VERSION" RUSTC
    RUSTC="$(rustup which --toolchain "$RUST_VERSION" rustc)"
    export CARGO_TARGET_DIR="$TARGET_DIR" CARGO_PROFILE_RELEASE_STRIP=symbols
    export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"$'\x1f'"--remap-path-prefix=$PWD=/dmux"
    cd cmux-tui || exit 1
    # Its build script watches only some folders of ghostty, so a change in another one
    # would leave the old library in the new programs.
    rustup run "$RUST_VERSION" cargo clean -p ghostty-vt-sys --release --locked --target "$target" \
      || exit 1 # set -e is off in here, because of the || below
    rustup run "$RUST_VERSION" cargo "$command" -p cmux-tui --bin cmux-tui --release --locked --target "$target"
  ) || fail "cmux-tui for $target didn't build"
  LC_ALL=C grep -q "$COMMIT" "$result" || fail "cmux-tui for $target doesn't name its commit"
  mkdir -p "$BUILT"
  /bin/cp "$result" "$BUILT/.cmux-tui-$target"
  /bin/mv -f "$BUILT/.cmux-tui-$target" "$BUILT/cmux-tui-$target"
}

add_to_app() {
  local bin="$1/Contents/Resources/bin" target
  /bin/rm -rf "$bin/cmux-tui-ssh"
  mkdir -p "$bin/cmux-tui-ssh"
  install -m 755 "$BUILT/cmux-tui-$CLIENT" "$bin/cmux-tui"
  for target in "${SERVERS[@]}"; do
    install -m 644 "$BUILT/cmux-tui-$target" "$bin/cmux-tui-ssh/"
  done
  # A program without a checksum here can't be installed on a server. That is on
  # purpose: with one, the client would look for the program on cmux's servers.
  python3 - "$COMMIT" "$BUILT" "$bin" "${TARGETS[@]}" <<'PY'
import hashlib
import json
import subprocess
import sys
from pathlib import Path

commit, built, app_bin, *targets = sys.argv[1:]
names = [f"cmux-tui-{target}" for target in targets]
binaries = {name: hashlib.sha256((Path(built) / name).read_bytes()).hexdigest() for name in names}
manifest = Path(app_bin) / "cmux-tui-ssh" / "manifest.json"
manifest.write_text(json.dumps({"commit": commit, "binaries": binaries}, indent=2) + "\n")

probe = json.loads(subprocess.check_output([Path(app_bin) / "cmux-tui", "remote-probe", "--json"]))
if probe.get("build_identity") != commit:
    sys.exit(f"error: the client says it is from {probe.get('build_identity')}, not {commit}")
if probe.get("npm_bootstrap_version"):
    sys.exit("error: the client would install cmux from npm on servers")
PY
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --check) APP="" ;;
  ""|-*) usage >&2; exit 2 ;;
  *) APP="$1"; [[ -d "$APP/Contents" ]] || fail "$APP isn't an app" ;;
esac

RUST_VERSION="$(sed -n 's/^channel = "\(.*\)"$/\1/p' cmux-tui/rust-toolchain.toml)"
COMMIT="$(source_commit)"
ZIG_VERSION="$(zig version 2>/dev/null || echo none)"
BUILT="$CACHE/$COMMIT-rust$RUST_VERSION-zig$ZIG_VERSION"
TARGET_DIR="$CACHE/target-zig$ZIG_VERSION"

if ! is_built; then
  check_tools
  if [[ -n "$APP" ]]; then
    for target in "${TARGETS[@]}"; do
      [[ -f "$BUILT/cmux-tui-$target" ]] || build "$target"
    done
  fi
fi
if [[ -n "$APP" ]]; then
  add_to_app "$APP"
  # Programs of older commits aren't needed again.
  find "$CACHE" -mindepth 1 -maxdepth 1 -type d ! -path "$TARGET_DIR" ! -path "$BUILT" -exec /bin/rm -rf {} +
  echo "==> Added cmux-tui from ${COMMIT:0:12} to $APP"
fi
