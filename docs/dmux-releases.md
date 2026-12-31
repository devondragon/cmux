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
3. `publish` makes it public and updates the [Homebrew cask](https://github.com/devondragon/homebrew-tap). Every installed copy now offers the release. If only the cask failed, run `scripts/dmux/release.sh cask 1.2.3`.

The cask comes from `scripts/dmux/cask-template.rb`. Change it there, because `publish` replaces the one in the tap. After a change, run `brew style` and `brew audit --cask --online devondragon/tap/dmux`.

To try the script on a branch, use `build 1.2.3 --from-branch`, and add `--no-notarize` to skip Apple. Neither can be drafted. `publish` refuses a draft whose files differ from the build on this Mac.

If a release is bad, publish a higher version. Sparkle never goes back to an older build, so deleting the release doesn't help anyone who already installed it.

## Set up a Mac for releases

- **Certificate:** the Developer ID Application certificate of dmux's team in the login keychain. `scripts/dmux/signing-identity.sh --team` prints the team ID. Never change the team after a release, because macOS would ask every user for every permission again.
- **Notarization login:** create an app-specific password for the Apple ID that belongs to the team, then run `xcrun notarytool store-credentials dmux --team-id "$(scripts/dmux/signing-identity.sh --team)"`.
- **Update key:** import it with Sparkle's `generate_keys --account dmux -f FILE`. The first `build` puts the tool in `~/Library/Developer/Xcode/DerivedData/dmux-release/sparkle-2.8.1/bin`.
- **Tools:** Xcode, `go`, `gh`, and what [cmux-tui](#cmux-tui) needs.

### Back up the update key

This key signs every update. If it is lost, a new key works only as long as the Developer ID certificate stays the same: Sparkle accepts an update when either the key or the certificate fits. So keep both safe, because either one can sign an update that installed copies accept.

```bash
~/Library/Developer/Xcode/DerivedData/dmux-release/sparkle-2.8.1/bin/generate_keys --account dmux -x dmux-update-key.txt
```

Put the content in a password manager and delete the file. Never commit it.

## The signing team

dmux launches its Computer Use helper, and hands its command-line tool to `sudo`, only if its own team signed them. The team ID is in two places that must agree: `TEAM_ID` in `scripts/dmux/signing-identity.sh` and `DmuxIdentity.teamIdentifier` in CmuxFoundation. `python3 tests/test_dmux_apply_identity.py` compares them.

## cmux-tui

`cmux ssh` runs `cmux-tui` on both ends. The app starts the client, and the client copies the program for the server's system to `~/.local/bin/dmux-tui` there. Both must be built from the same commit. cmux downloads the server programs from its own site, which has none for this fork, so dmux carries them: Linux on x86-64 and on ARM. A Mac with Apple silicon gets the client itself. An Intel Mac isn't supported as a server. The client and both Linux programs add about 34 MB to the disk image.

People use dmux and cmux with the same server, so dmux has its own program and session (`dmux`) there. The app passes both (`DmuxIdentity.serverProgram` and `serverSession`). The build script sets the prefix of the folders that don't depend on the session. Machines of cmux Cloud keep cmux's names.

- **Only dmux's:** `~/.local/bin/dmux-tui`, `~/.local/share/dmux-tui` and `/tmp/dmux-th-UID`.
- **Shared folders, with separate entries for each session:** `~/.local/state/cmux-tui/sessions`, `~/.local/state/cmux/remote/sessions` and the sockets in `cmux-tui-UID`, which is in `$XDG_RUNTIME_DIR` or `/tmp`.
- **Shared files:** the settings `~/.config/cmux/cmux-tui.json`, the log `~/.local/state/cmux-tui/client.log`, the machine ID and its neighbors in `~/.local/state/cmux-tui/sessions`, and pasted images in `/tmp/cmux-image-paste-UID`.
- **Hooks of Claude Code and Codex:** both apps write the same command into the agent's settings, and it runs the script of the terminal that the agent is in. dmux must not change that text, because cmux would put its own back at every connect. In a tmux that was started elsewhere, the command runs `~/.local/share/cmux-tui/bin/cmux-tui-hook`. dmux links its script there if the file is missing, and cmux replaces it.

`scripts/dmux/build-cmux-tui.sh` builds all of the programs, and `release.sh` and `build-and-install.sh` run it. The results are kept in `~/Library/Developer/Xcode/DerivedData/dmux-release/cmux-tui` until a commit changes `cmux-tui`, `ghostty` or the script, or until you install another Zig. A full build takes about 15 minutes. The programs are named after that commit, not after the release, so the program on a server still fits when a release doesn't change it. A new connection then uploads nothing. Restoring a workspace after dmux was restarted always uploads the program again.

It needs Zig (`brew install zig`), [rustup](https://rustup.rs) and this:

```bash
rustup toolchain install 1.95.0 --profile minimal -t aarch64-apple-darwin -t x86_64-unknown-linux-musl -t aarch64-unknown-linux-musl
cargo install --locked cargo-zigbuild@0.20.0
```

`scripts/dmux/build-cmux-tui.sh --check` says what is missing. The Rust version comes from `cmux-tui/rust-toolchain.toml`.

## Local builds

`scripts/dmux/build-and-install.sh` replaces the installed app with a build of your checkout. It takes no updates, so a release never overwrites work that you are trying out. Without a certificate of dmux's team it still works, but Computer Use and `cmux sudo` stay off. Without the tools for [cmux-tui](#cmux-tui) it still works too, but `cmux ssh` doesn't. To go back to releases, install the latest disk image.

## Tags

Release tags look like `dmux-v1.2.3`. A tag that starts with `v` would start cmux's own release workflow, which is still in this repository.
