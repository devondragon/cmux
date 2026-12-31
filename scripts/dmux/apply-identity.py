#!/usr/bin/env python3
"""Turn a built cmux.app into dmux by editing its Info.plist.

Local build:  apply-identity.py APP
Release:      apply-identity.py APP --version 1.2.3 --build 20603 --public-key KEY

A local build keeps upstream's feed entries, and the app turns updates off for
every dmux that doesn't have the fork's feed. A release gets its own version, and takes
updates from the fork's feed when they are signed with KEY's private half.
Run it before code signing.
"""

from __future__ import annotations

import argparse
import plistlib
import re
from pathlib import Path

APP_NAME = "dmux"
BUNDLE_ID = "com.devondragon.dmux"
SOCKET_PATH = "/tmp/cmux-staging-dmux.sock"
UPSTREAM_ID = "com.cmuxterm.app"
# The same URL as DmuxUpdates.feedURL in CmuxUpdater, which turns updates on.
FEED_URL = "https://github.com/devondragon/cmux/releases/latest/download/appcast.xml"


def url_types(entries: list[dict]) -> list[dict]:
    """Drop the http/https claim, so dmux is never a default-browser candidate."""
    kept = []
    for entry in entries:
        schemes = [s for s in entry.get("CFBundleURLSchemes", []) if s not in ("http", "https")]
        if not schemes:
            continue
        entry = dict(entry, CFBundleURLSchemes=schemes)
        name = entry.get("CFBundleURLName", "")
        if name.startswith(UPSTREAM_ID):
            entry["CFBundleURLName"] = BUNDLE_ID + name[len(UPSTREAM_ID):]
        kept.append(entry)
    return kept


def apply(info: dict, release: tuple[str, str, str] | None = None) -> dict:
    """Return `info` as dmux. `release` is (version, build number, public key)."""
    info = dict(info)
    info["CFBundleName"] = APP_NAME
    info["CFBundleDisplayName"] = APP_NAME
    info["CFBundleIdentifier"] = BUNDLE_ID
    info["CFBundleURLTypes"] = url_types(info.get("CFBundleURLTypes", []))
    # No path of this Mac may get in here: other people run the releases.
    info["LSEnvironment"] = dict(
        info.get("LSEnvironment", {}),
        CMUX_BUNDLE_ID=BUNDLE_ID,
        CMUX_SOCKET_PATH=SOCKET_PATH,
    )
    # Installing an update always waits for the user, because it ends running agents.
    info["SUAutomaticallyUpdate"] = False
    info["SUEnableAutomaticChecks"] = release is not None
    if release:
        version, build, public_key = release
        info["CFBundleShortVersionString"] = version
        info["CFBundleVersion"] = build
        info["SUFeedURL"] = FEED_URL
        info["SUPublicEDKey"] = public_key
        info["SUScheduledCheckInterval"] = 86400
    return info


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    parser.add_argument("--version")
    parser.add_argument("--build")
    parser.add_argument("--public-key")
    args = parser.parse_args()

    values = (args.version, args.build, args.public_key)
    if any(values) and not all(values):
        parser.error("a release needs --version, --build and --public-key")
    if args.version and not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
        parser.error("--version must look like 1.2.3")
    if args.build and not args.build.isdigit():
        parser.error("--build must be a number")

    path = args.app / "Contents" / "Info.plist"
    info = plistlib.loads(path.read_bytes())
    path.write_bytes(plistlib.dumps(apply(info, values if all(values) else None)))


if __name__ == "__main__":
    main()
