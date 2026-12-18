# Markdown viewer app override (DMX-1)

## Intent

Devon reads rendered markdown in Marked 3, not in dmux's built-in viewer. The
markdown viewer should open the current file in the user's chosen markdown app
with one click, and the app should be a setting so anyone can pick their own.

## What exists

The markdown panel header already has an "open externally" button
(`FileExternalOpenMenu`, `Sources/Panels/FilePreviewPanel.swift`). Clicking it
opens the file in the macOS default app for the file type; its dropdown lists
the other apps that can open the file. Its icon (`square.and.arrow.up`) reads as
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
- When set and the app is installed, the button's one click opens markdown
  files in that app, its tooltip reads "Open in <App name>", and that app is
  listed first in the dropdown. When the app is not installed, the button falls
  back to the macOS default.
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
