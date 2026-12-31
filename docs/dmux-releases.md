# Releasing dmux

A release is one notarized disk image for Apple silicon on [GitHub Releases](https://github.com/devondragon/cmux/releases). Installed copies look for a new one when they start, once a day, and when you choose **Check for Updates**. They install it only when the user says so, because the restart ends running agents.

## Make a release

Run this on a clean checkout of `classic`:

```bash
scripts/dmux/release.sh build 1.2.3
scripts/dmux/release.sh draft 1.2.3 --notes notes.md
scripts/dmux/release.sh publish 1.2.3
```

1. `build` makes, signs and notarizes everything. The result is in `~/Library/Developer/Xcode/DerivedData/dmux-release/releases/1.2.3`. Install the disk image from there and try it.
2. `draft` uploads it to a draft that only you can see. Read the notes there once more.
3. `publish` makes it public. Every installed copy now offers it.

To try the script on a branch, use `build 1.2.3 --from-branch`, and add `--no-notarize` to skip Apple. Neither can be drafted. `publish` refuses a draft whose files differ from the build on this Mac.

If a release is bad, publish a higher version. Sparkle never goes back to an older build, so deleting the release doesn't help anyone who already installed it.

## Set up a Mac for releases

- **Certificate:** the Developer ID Application certificate of dmux's team in the login keychain. `scripts/dmux/signing-identity.sh --team` prints the team ID. Never change the team after a release, because macOS would ask every user for every permission again.
- **Notarization login:** create an app-specific password for the Apple ID that belongs to the team, then run `xcrun notarytool store-credentials dmux --team-id "$(scripts/dmux/signing-identity.sh --team)"`.
- **Update key:** import it with Sparkle's `generate_keys --account dmux -f FILE`. The first `build` puts the tool in `~/Library/Developer/Xcode/DerivedData/dmux-release/sparkle-2.8.1/bin`.
- **Tools:** Xcode, `go` and `gh`.

### Back up the update key

This key signs every update. If it is lost, a new key works only as long as the Developer ID certificate stays the same: Sparkle accepts an update when either the key or the certificate fits. So keep both safe, because either one can sign an update that installed copies accept.

```bash
~/Library/Developer/Xcode/DerivedData/dmux-release/sparkle-2.8.1/bin/generate_keys --account dmux -x dmux-update-key.txt
```

Put the content in a password manager and delete the file. Never commit it.

## The signing team

dmux launches its Computer Use helper, and hands its command-line tool to `sudo`, only if its own team signed them. The team ID is in two places that must agree: `TEAM_ID` in `scripts/dmux/signing-identity.sh` and `DmuxIdentity.teamIdentifier` in CmuxFoundation. `python3 tests/test_dmux_apply_identity.py` compares them.

## Local builds

`scripts/dmux/build-and-install.sh` replaces the installed app with a build of your checkout. It takes no updates, so a release never overwrites work that you are trying out. Without a certificate of dmux's team it still works, but Computer Use and `cmux sudo` stay off. To go back to releases, install the latest disk image.

## Tags

Release tags look like `dmux-v1.2.3`. A tag that starts with `v` would start cmux's own release workflow, which is still in this repository.
