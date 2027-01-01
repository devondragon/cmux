<h1 align="center"><img src="./Assets.xcassets/AppIcon-Dmux.appiconset/128.png" alt="" width="96" /><br />dmux</h1>

dmux is a macOS terminal for working with coding agents such as Claude Code and Codex. It has vertical tabs, split panes, notifications and a built-in browser, and it draws its terminals with Ghostty's engine.

> **dmux is an independent, modified version of [cmux](https://github.com/manaflow-ai/cmux).** cmux is Copyright (c) 2024-present Manaflow, Inc. and licensed under GPL-3.0-or-later. dmux has modified it since December 18, 2026, and the [commit history](https://github.com/devondragon/cmux/commits/classic) dates every change. dmux isn't affiliated with or endorsed by Manaflow, and it has nothing to do with the other project named dmux, by StandardAgents. Please report problems with dmux [here](https://github.com/devondragon/cmux/issues), not to cmux.

## What dmux is for

dmux continues the 0.x line of cmux. It starts from cmux 0.65.2.2 and doesn't follow cmux 2.0. Selected fixes from cmux are added when they fit.

It is a separate app with its own name, icon, settings, session and control socket, so you can run it beside cmux.

## What dmux adds

**Workspace groups**

- Save a group, close it, and reopen it days later with its workspaces, splits, tabs and agent conversations. Agents come back asleep, and each one resumes when you first look at its tab.
- A saved group stays saved while it is open, and its copy follows your changes.
- Sort a group's workspaces by name, once or always.

See [workspace groups](docs/workspace-groups.md) for details, including what can't be saved.

**Agents in the sidebar**

- See how full an agent's context window is. The line turns amber at 70% and red at 90%.
- A running Claude Code or Codex agent that produces nothing for 5 minutes is marked as quiet. You can change the time or turn this off.
- The bottom of the sidebar shows how many output tokens the window's Claude agents have produced, and how fast.
- An estimate of the cost at API list prices is available, but off by default.

**Two Macs**

- Pair two Macs with a one-time code and work in the live workspaces of one from the other, over the local network or Tailscale. Neither Mac needs an account for this.
- dmux finds your other Macs for pairing, on the local network and in your Tailscale account.
- Open a whole workspace group from the other Mac at once.
- The host can stay awake for remote connections while it is on power.

This is off by default. Turn it on under **Settings > Remote Macs** on the Mac that you want to reach, then choose **File > Connect to Remote dmux Host…** on the other one. A paired Mac can run commands on the host, so pair only Macs that you trust.

**Other changes**

- Choose the app that opens Markdown files.
- Anonymous usage and crash reports to cmux's developers are off by default.
- dmux doesn't offer cmux's paid plans. If your cmux account has one, you can manage or cancel it under **Settings > Account**.

## Install

You need a Mac with Apple silicon and macOS 14 or later.

With [Homebrew](https://brew.sh):

```bash
brew install --cask devondragon/tap/dmux
```

Or download `dmux-macos-arm64.dmg` from the [latest release](https://github.com/devondragon/cmux/releases/latest), open it and drag dmux to your Applications folder.

Both ways install the same app, and dmux updates itself afterward. If you already have dmux from the download, `brew install --cask --adopt devondragon/tap/dmux` lets Homebrew take it over.

dmux reads your Ghostty configuration, including themes, fonts and colors. Its own settings are in `~/.config/dmux/cmux.json`.

The command-line tool is still called `cmux`. It is ready to use in every dmux terminal: run `cmux --help` for all commands and `cmux shortcuts` for the keyboard shortcuts.

### Restoring agent sessions

After a restart, dmux restores windows, workspaces, splits, working directories and scrollback. Claude Code conversations can resume by themselves. For other agents, install the hooks once:

```bash
cmux hooks setup
```

### Computer Use

Agents can operate other Mac apps if you ask them to. dmux includes its own helper for this, named **cmux Computer Use**, and macOS asks you to allow Accessibility and Screen Recording for it. If you also use cmux, its helper has the same name but separate permissions. See [Computer Use](docs/computer-use.md).

## Updates

dmux looks for a new release when it starts and once a day. You can also choose **Check for Updates** in the menu. It installs an update only when you say so, because the restart ends running agents. The [releases page](https://github.com/devondragon/cmux/releases) says what changed.

## Documentation

dmux has no documentation site of its own. [cmux's documentation](https://cmux.com/docs/getting-started) mostly applies, but it describes the current cmux, so some features there don't exist in dmux. The [docs](docs) folder of this repository matches dmux.

cmux Cloud, cmux accounts and the cmux iPhone app are services and products of Manaflow. dmux works without them.

## Build it yourself

Install the tools listed under [Prerequisites](CONTRIBUTING.md#prerequisites), then run:

```bash
git clone --recursive https://github.com/devondragon/cmux.git
cd cmux
./scripts/setup.sh
scripts/dmux/build-and-install.sh
```

This installs `/Applications/dmux.app` and links `~/.local/bin/dmux` to its command-line tool. Quit dmux before you build again.

- A local build never updates itself.
- Computer Use and `cmux sudo` work only in a build that is signed by dmux's own team, so they stay off in yours. To use them, put your team ID in `scripts/dmux/signing-identity.sh` and in [`DmuxIdentity.swift`](Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/Fork/DmuxIdentity.swift).
- `cmux ssh` works only if your Mac can build `cmux-tui`. [Releasing dmux](docs/dmux-releases.md#cmux-tui) lists the tools for it. The first build of it takes about 15 minutes, and later ones reuse it.
- `scripts/dmux/import-from-cmux.sh` copies the session, history and settings of an installed cmux into dmux. Try it with `--dry-run` first.

Work happens on the `classic` branch. The `main` branch mirrors cmux. [CLAUDE.md](CLAUDE.md) has the rules for changes, and [Releasing dmux](docs/dmux-releases.md) describes how a release is made.

## License

dmux is licensed under the [GNU General Public License, version 3 or later](LICENSE), like the parts of cmux that it is made from. It comes without any warranty.

Some directories of this repository contain cmux's server software, which isn't part of the app and has another license, the Business Source License 1.1: `web/`, `workers/ci-artifacts/`, `workers/iroh-v2/`, `workers/presence/`, `services/iroh-relay-minter/` and `cmux-tui/relays/cloudflare-do/`.

[THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) lists the licenses of the other software in dmux.
