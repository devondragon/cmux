# Markdown Viewer App Override Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `markdown.externalViewerApp` setting picks the app the panel header's "open externally" button opens for markdown files (DMX-1).

**Architecture:** New string setting in the markdown settings catalog, wired to `cmux.json` like `markdown.fontFamily`. `FileExternalOpenApplicationResolver` gains a `preferredApplicationURL` closure that, when it returns an app, replaces the macOS default as the button's primary app. The button's icon changes from the Share symbol. A picker in Settings lists installed markdown apps.

**Tech Stack:** Swift 6.0-compatible app code, SwiftUI settings UI, Swift Testing (packages), XCTest (`cmuxTests`).

**Spec:** `docs/superpowers/specs/2026-12-18-markdown-viewer-app-design.md`

## Global Constraints

- Setting id and UserDefaults key: `markdown.externalViewerApp`; type String; default `""` (empty = macOS default app).
- Value is an app bundle identifier, trimmed of whitespace. Devon's value: `com.brettterpstra.marked` (Marked 3).
- Applies only to markdown paths as defined by `FileRouteSettingsStore.isMarkdownPath` (md, markdown, mkd, mdx).
- New icon: SF Symbol `arrow.up.forward.app`, replacing `square.and.arrow.up` in `FileExternalOpenMenu` (all three uses in `Sources/Panels/FilePreviewPanel.swift`).
- New user-facing strings get all 9 locales in their catalog: ar, de, en, es, fr, ja, ko, zh-Hans, zh-Hant.
- Mark fork-only edits to upstream files with a `// Fork:` comment. App-linked code stays Swift 6.0 compatible.

## Review Focus

- Configured app not installed: the button opens the macOS default app, with no error. (Task 2 test.)
- Configured app is filtered out (dmux or cmux itself): falls back to the macOS default. (Task 2 test.)
- Non-markdown file in the file preview panel with the setting set: behavior unchanged. (Task 2 helper test.)
- Value with surrounding whitespace or an empty string: whitespace is trimmed; empty means no override. (Task 2 helper test.)
- Setting given in `cmux.json` with a non-string value: logged as invalid, setting unchanged. (Task 1, follows the `fontFamily` parser path.)

---

### Task 1: The `markdown.externalViewerApp` setting

**Files:**
- Modify: `Packages/macOS/CmuxSettings/Sources/CmuxSettings/Keys/MarkdownCatalogSection.swift`
- Modify: `web/data/cmux.schema.json` (markdown properties), then regenerate `Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/ConfigValidation/CmuxConfigSchema.generated.swift` with `python3 scripts/generate-cmux-config-schema.py`
- Modify: `Sources/CmuxSettingsJSONPathSupport.swift`, `Sources/CmuxSettingsFileStore+SupportedPaths.swift` (add the path next to each `markdown.fontFamily`)
- Modify: `Sources/KeyboardShortcutSettingsFileStore+SectionParsers.swift` (parse `externalViewerApp` next to `fontFamily`, trimmed string into `managedUserDefaults["markdown.externalViewerApp"]`, `logInvalid` for non-strings)
- Test: `Packages/macOS/CmuxSettings/Tests/CmuxSettingsTests/MarkdownExternalViewerAppSettingTests.swift`

**Interfaces:**
- Produces: `MarkdownCatalogSection().externalViewerApp: DefaultsKey<String>` (id and key `markdown.externalViewerApp`, default `""`).

- [ ] **Step 1: Write the failing test** `externalViewerAppDefaultsToEmpty`: fresh `UserDefaults(suiteName:)`, `#expect(MarkdownCatalogSection().externalViewerApp.value(in: defaults) == "")`; and `externalViewerAppRoundTrips`: set `"com.brettterpstra.marked"`, read it back.
- [ ] **Step 2: Run** `swift test --package-path Packages/macOS/CmuxSettings --filter MarkdownExternalViewerAppSettingTests`. Expected: compile failure (no `externalViewerApp`).
- [ ] **Step 3: Add the key** with a doc comment, then the schema entry (`type: string`, `default: ""`, description and `descriptionKey: schemaDescriptions.markdown.externalViewerApp`, matching `fontFamily`'s shape), regenerate, and wire the two path lists and the parser.
- [ ] **Step 4: Run** the full CmuxSettings suite: `swift test --package-path Packages/macOS/CmuxSettings`. Expected: all pass, including the catalog-vs-schema consistency test. Run `python3 scripts/generate-cmux-config-schema.py --check`. Expected: exit 0.
- [ ] **Step 5: Commit** "Add the markdown.externalViewerApp setting (DMX-1)".

### Task 2: Resolver prefers the configured app

**Files:**
- Modify: `Sources/Panels/FilePreviewPanel.swift` (`FileExternalOpenApplicationResolver`, `FileExternalOpenAction.openDefault`)
- Test: `cmuxTests/WindowAndDragTests.swift` (next to `testExternalOpenApplicationResolverOrdersDefaultAppFirstAndDeduplicates`)

**Interfaces:**
- Consumes: `MarkdownCatalogSection().externalViewerApp` (Task 1).
- Produces:
  - `var preferredApplicationURL: @Sendable (URL) -> URL? = { _ in nil }` on `FileExternalOpenApplicationResolver` (default keeps existing call sites compiling).
  - `static func preferredApplicationBundleIdentifier(forPath path: String, configured: String) -> String?`: trimmed `configured` when non-empty and `FileRouteSettingsStore.isMarkdownPath(path)`, else `nil`.
  - `.live` sets `preferredApplicationURL` from that helper with the value read from `UserDefaults.standard`, resolved by `NSWorkspace.shared.urlForApplication(withBundleIdentifier:)`.

- [ ] **Step 1: Write the failing tests:**
  - `testExternalOpenResolverMakesConfiguredAppPrimary`: default QuickTime, preferred Marked; expect names `["Marked", "QuickTime Player", ...]` and `isDefault` `[true, false, ...]`.
  - `testExternalOpenResolverFallsBackWhenConfiguredAppMissing`: `preferredApplicationURL` returns `nil`; expect the existing default-first order.
  - `testExternalOpenResolverFallsBackWhenConfiguredAppIsFiltered`: preferred is the filtered app; expect the macOS default as primary.
  - `testPreferredBundleIdentifierOnlyAppliesToMarkdown`: `("/a/b.md", " com.x ")` gives `"com.x"`; `("/a/b.pdf", "com.x")` gives `nil`; `("/a/b.md", "  ")` gives `nil`.
- [ ] **Step 2: Run** `./scripts/test-unit.sh -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/cmux-dmux-tests" test -only-testing:cmuxTests/WindowAndDragTests`. Expected: compile failure on the new member.
- [ ] **Step 3: Implement.** In `applications(for:)`, the primary candidate is `preferredApplicationURL(fileURL)` when it passes `shouldIncludeApplication`, otherwise `defaultApplicationURL(fileURL)` as today; `openDefault` uses the same rule.
- [ ] **Step 4: Run** the same command. Expected: all `WindowAndDragTests` pass.
- [ ] **Step 5: Commit** "Open markdown files in the configured viewer app (DMX-1)".

### Task 3: Button icon

**Files:**
- Modify: `Sources/Panels/FilePreviewPanel.swift` (the three `square.and.arrow.up` uses)

- [ ] **Step 1: Replace** the symbol with `arrow.up.forward.app` in all three places, with a `// Fork:` note on the first.
- [ ] **Step 2: Build** with the Task 2 test command. Expected: builds and the suite still passes. No automated test: the icon is visual; it is checked in Task 5.
- [ ] **Step 3: Commit** "Use an open-in-app icon for the external open button".

### Task 4: Settings picker

**Files:**
- Modify: `Packages/macOS/CmuxSettingsUI/Sources/CmuxSettingsUI/Sections/AppSection.swift` (state model next to `markdownFontFamily`, add it to the `startSettingsObservation` list, a `SettingsCardRow` after "Markdown Viewer Font" with `configurationReview: .json("markdown.externalViewerApp")`)
- Modify: `Packages/macOS/CmuxSettingsUI/Sources/CmuxSettingsUI/Navigation/CuratedSettingEntry+Default.swift` (search entry, synonyms include "marked typora obsidian markdown viewer open")
- Modify: `Packages/macOS/CmuxSettingsUI/Sources/CmuxSettingsUI/Resources/Localizable.xcstrings`

**Interfaces:**
- Consumes: `catalog.markdown.externalViewerApp` (Task 1).

- [ ] **Step 1: Add the row.** A `Picker` with "System default" (tag `""`) followed by installed apps that can open markdown (`NSWorkspace.shared.urlsForApplications(toOpen:)` on a markdown content type), each tagged with its bundle id and shown by display name. A saved id that is not installed stays listed as "<id> (not installed)". Accessibility id `SettingsMarkdownExternalViewerAppPicker`. Strings: `settings.app.markdownExternalViewerApp` "Markdown Viewer App", `.subtitle` "App the open button uses for markdown files. System default follows macOS.", `.systemDefault` "System default", `.notInstalled` "%@ (not installed)", all 9 locales.
- [ ] **Step 2: Run** `python3 scripts/verify-local.py --affected origin/classic`. Expected: all selected checks pass (localization included). Then build with the Task 2 test command. Expected: builds.
- [ ] **Step 3: Commit** "Add a Markdown Viewer App picker to Settings (DMX-1)".

### Task 5: Install and check by hand

- [ ] **Step 1:** Quit dmux (Devon), run `scripts/dmux/build-and-install.sh`, then `defaults write com.devondragon.dmux markdown.externalViewerApp com.brettterpstra.marked` (or set it in Settings).
- [ ] **Step 2:** Open a markdown file in dmux. Expected: tooltip "Open in Marked", one click opens Marked 3, the dropdown still lists the other apps, the new icon shows. Open a PDF in the file preview: opens in the macOS default as before.
- [ ] **Step 3:** Open the PR referencing DMX-1 with the red/green receipts from Tasks 1 and 2 and the manual check.
