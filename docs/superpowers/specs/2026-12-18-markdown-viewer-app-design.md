# Markdown viewer app override (DMX-1)

## Intent

Devon reads rendered markdown in Marked 3, not in dmux's built-in viewer. The
markdown viewer should open the current file in the user's chosen markdown app
with one click, and the app should be a setting so anyone can pick their own.

## What exists

The markdown panel header already has an "open externally" button
(`FileExternalOpenMenu`, `Sources/Panels/FilePreviewPanel.swift`). Clicking it
pops up a menu: "Open in <macOS default app>" first, then the other apps that
can open the file and Finder. (Corrected after review: an earlier draft said a
click opened the default app directly.) Its icon (`square.and.arrow.up`) reads as
Share, so its purpose is easy to miss.

## Approaches

1. **Chosen: add an override to the existing button.** A setting picks the app
   the button opens for markdown files; the dropdown is unchanged. One button,
   small change, and Finder's own default for `.md` stays untouched.
2. A separate "Open in Viewer" button next to it. Rejected: two buttons that
   both open the file in another app.

## Design

- New setting `markdown.externalViewerApp`: an app bundle identifier, empty by
  default. Empty means the macOS default app (today's behavior).
- When set and the app is installed, one click on the button opens markdown
  files in that app directly (decided by Devon after review), its tooltip reads
  "Open in <App name>", and right-click shows the full menu with that app
  first. When the app is not installed or not set, the button behaves as
  today: a click shows the menu with the macOS default first.
- Other file types keep today's click-for-menu behavior.
- The setting also applies where dmux opens markdown files in the default app
  outside the header button (file explorer double-click with the default-app
  action, and the explorer's "Open in" item).
- Applies to markdown files wherever the button appears (the markdown panel
  and the file preview panel). Other file types are unaffected.
- Settings window: a picker listing "System default" and the installed apps
  that can open markdown files. Also settable in `cmux.json` and with
  `dmux config set markdown.externalViewerApp com.brettterpstra.marked`.
- Devon's dmux gets `com.brettterpstra.marked` (Marked 3) after this ships.

## Calls made without asking (correct if wrong)

- Change the button's icon from the Share symbol to one that reads as "open in
  app" (SF Symbol `arrow.up.forward.app`), since the Share icon hid its purpose.
- Store the app by bundle identifier, not path, so it survives app updates and
  moves.
- New user-facing strings go in `Resources/Localizable.xcstrings` per the
  localization skill.

## Non-goals

- No per-file-type override beyond markdown.
- No change to the built-in viewer or to which files open in dmux.
