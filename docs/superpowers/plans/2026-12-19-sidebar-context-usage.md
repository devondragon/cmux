# Sidebar Context Usage Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Agent status lines in the dmux sidebar show context fill as `420K/1M · 42%`, turn amber at 70% and red at 90%, hide the API cost estimate unless `sidebar.showAgentUsageCost` is on, and agent usage is on by default.

**Architecture:** `SidebarAgentUsage` (CmuxSidebar package) gains optional token counts filled by `SidebarAgentUsageCoordinator.sidebarUsage(_:)`. `SidebarAgentUsageFormatter` builds the text, picks the warning color and omits cost unless told to show it. A new catalog setting flows through `SidebarWorkspaceDetailSettings` to the formatter in `SidebarWorkspaceSnapshotFactory`, and gets a Settings toggle.

**Tech Stack:** Swift 6.0-compatible app and SwiftPM packages, Swift Testing, String Catalogs.

**Spec:** `docs/superpowers/specs/2026-12-19-sidebar-context-usage-design.md`

## Global Constraints

- Base: branch `dmx-4-sidebar-context-usage` off `classic`. Mark edits to upstream files with `// Fork:` comments; keep them small.
- Thresholds: amber `#FF9500` at fraction `>= 0.70`, red `#FF3B30` at `>= 0.90`. Below 0.70 the entry keeps its reporter's color.
- Setting: `sidebar.showAgentUsageCost`, default `false`, user-defaults key `sidebarShowAgentUsageCost`.
- `sidebar.showAgentUsage` default becomes `true`.
- Token text uses `Int.formatted(.number.notation(.compactName).locale(locale))` (en_US: `420K`, `1M`, `1.2M`, `12K`).
- New Settings UI strings go in the CmuxSettingsUI package catalog and use `bundle: .module` (see `MarkdownViewerAppText.catalogBundle`), localized into en, de, fr, ar, es, zh-Hant, zh-Hans, ko, ja with `./scripts/localize-changes --base origin/classic`.
- Do not edit `web/messages/*` (BSL directory); new schema entries use `description` without `descriptionKey`.
- App tests: `CMUX_DEV_BACKEND_MODE=local ./scripts/test-unit.sh -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/cmux-dmux-tests" test -only-testing:cmuxTests/SidebarAgentUsageTests` (first build about 25 minutes).
- No `Co-Authored-By` or attribution lines in commits.

## Review Focus

1. Window unknown but tokens known (Codex models without a window): text is `model · 420K`, no percent, no color change.
2. Exactly 0.70 and 0.90 fractions: amber and red start at those values, not above them.
3. Cost off but the entry already had a reporter tooltip: the tooltip stays the reporter's, not the cost text.
4. Turning `showAgentUsageCost` on or off while dmux runs refreshes open rows without a new agent event (the setting must be part of the Equatable `SidebarWorkspaceDetailSettings`).
5. Settings file round trip: `"sidebar": {"showAgentUsageCost": true}` in `~/.config/dmux/cmux.json` sets the default and the schema check accepts it.

---

### Task 1: Context tokens, warning color and optional cost in the formatter

**Files:**
- Modify: `Packages/macOS/CmuxSidebar/Sources/CmuxSidebar/Status/SidebarAgentUsage.swift`
- Modify: `Sources/Sidebar/SidebarAgentUsageFormatter.swift`
- Modify: `Sources/Sidebar/SidebarAgentUsageCoordinator.swift` (`sidebarUsage(_:)`)
- Test: `cmuxTests/SidebarAgentUsageTests.swift`

**Interfaces:**
- Produces: `SidebarAgentUsage.init(modelName: String, contextFraction: Double?, estimatedCostUSD: Double?, costIsLowerBound: Bool = false, contextTokens: Int? = nil, contextWindow: Int? = nil)` with stored `contextTokens: Int?`, `contextWindow: Int?`. Existing callers keep compiling.
- Produces: `SidebarAgentUsageFormatter.init(locale: Locale = .current, showsCost: Bool = false)`; `static let warningColorHex = "#FF9500"`, `static let criticalColorHex = "#FF3B30"`; `static func colorHex(forContextFraction: Double?) -> String?`.

- [ ] **Step 1: Write the failing tests** (update the two existing formatter tests to pass `showsCost: true` where they expect cost)

```swift
private static let tokenUsage = SidebarAgentUsage(
    modelName: "Opus 4.8", contextFraction: 0.42, estimatedCostUSD: 1.2,
    contextTokens: 420_000, contextWindow: 1_000_000)

@Test func summaryShowsTokensOfWindowAndPercentWithoutCostByDefault() {
    let f = SidebarAgentUsageFormatter(locale: Locale(identifier: "en_US"))
    #expect(f.summary(for: Self.tokenUsage) == "Opus 4.8 · 420K/1M · 42%")
}

@Test func summaryShowsCostWhenEnabled() {
    let f = SidebarAgentUsageFormatter(locale: Locale(identifier: "en_US"), showsCost: true)
    #expect(f.summary(for: Self.tokenUsage) == "Opus 4.8 · 420K/1M · 42% · ~$1.20")
}

@Test func summaryShowsOnlyTokensWhenWindowIsUnknown() {
    let f = SidebarAgentUsageFormatter(locale: Locale(identifier: "en_US"))
    let u = SidebarAgentUsage(modelName: "gpt-6-astra", contextFraction: nil, estimatedCostUSD: nil, contextTokens: 12_345)
    #expect(f.summary(for: u) == "gpt-6-astra · 12K")
}

@Test func warningColorStartsAtSeventyAndNinetyPercent() {
    #expect(SidebarAgentUsageFormatter.colorHex(forContextFraction: nil) == nil)
    #expect(SidebarAgentUsageFormatter.colorHex(forContextFraction: 0.69) == nil)
    #expect(SidebarAgentUsageFormatter.colorHex(forContextFraction: 0.70) == "#FF9500")
    #expect(SidebarAgentUsageFormatter.colorHex(forContextFraction: 0.89) == "#FF9500")
    #expect(SidebarAgentUsageFormatter.colorHex(forContextFraction: 0.90) == "#FF3B30")
}

@Test func decorationColorsEachAgentLineByItsOwnFillAndKeepsWorkState() {
    let f = SidebarAgentUsageFormatter(locale: Locale(identifier: "en_US"))
    let claude = SidebarStatusEntry(key: "claude_code", value: "Running", color: "#4C8DFF", helpText: "reporter tip", workState: .running)
    let codex = SidebarStatusEntry(key: "codex", value: "Running", color: "#4C8DFF")
    let low = SidebarAgentUsage(modelName: "Opus 4.8", contextFraction: 0.2, estimatedCostUSD: 1.2, contextTokens: 200_000, contextWindow: 1_000_000)
    let high = SidebarAgentUsage(modelName: "gpt-5-codex", contextFraction: 0.93, estimatedCostUSD: nil, contextTokens: 372_000, contextWindow: 400_000)
    let out = f.decorate([claude, codex], usageByStatusKey: ["claude_code": low, "codex": high])
    #expect(out[0].color == "#4C8DFF")
    #expect(out[0].workState == .running)
    #expect(out[0].helpText == "reporter tip")   // cost hidden, so no cost tooltip
    #expect(out[1].color == "#FF3B30")
}
```

- [ ] **Step 2: Run to verify they fail**

Run: the app test command from Global Constraints.
Expected: compile failure (no `contextTokens`, `showsCost`, `colorHex`), which counts as red.

- [ ] **Step 3: Implement**

`SidebarAgentUsage`: add the two optional stored properties and init parameters. Formatter: store `showsCost`; summary parts are model, then tokens (`"\(tokens)/\(window)"` when both are known, `"\(tokens)"` when only tokens are known), then percent when `contextFraction` is known, then cost only when `showsCost`. `decorate` sets `color: Self.colorHex(forContextFraction: usage.contextFraction) ?? entry.color`, `helpText: showsCost && usage.estimatedCostUSD != nil ? Self.costHelpText : entry.helpText`, and passes `workState: entry.workState`. Coordinator `sidebarUsage(_:)` passes `contextTokens: snapshot.contextTokens, contextWindow: snapshot.contextWindow`. Update the type doc comments.

- [ ] **Step 4: Run to verify they pass**

Run: the app test command. Expected: all `SidebarAgentUsageTests` pass. Also `swift test --package-path Packages/macOS/CmuxSidebar` passes.

- [ ] **Step 5: Commit** `Show context tokens and a fill warning color in agent usage (DMX-4)`

### Task 2: `showAgentUsageCost` setting and usage on by default

**Files:**
- Modify: `Packages/macOS/CmuxSettings/Sources/CmuxSettings/Keys/SidebarCatalogSection.swift`
- Modify: `Sources/CmuxSettingsJSONPathSupport.swift` (key, default, `jsonKey` entry, next to `showAgentUsage`)
- Modify: `Sources/CmuxSettingsFileStore+SupportedPaths.swift`, `Sources/KeyboardShortcutSettingsFileStore+Template.swift`
- Modify: `Sources/SidebarWorkspaceDetailSettings.swift`, `Sources/SidebarWorkspaceSnapshotFactory.swift`
- Modify: `web/data/cmux.schema.json`, then regenerate `Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/ConfigValidation/CmuxConfigSchema.generated.swift` with `python3 scripts/generate-cmux-config-schema.py`
- Modify: `skills/cmux-settings/references/all-keys.md`
- Test: `cmuxTests/SidebarAgentUsageTests.swift`

**Interfaces:**
- Consumes: `SidebarAgentUsageFormatter.init(locale:showsCost:)` from Task 1.
- Produces: `SidebarCatalogSection.showAgentUsageCost: DefaultsKey<Bool>`; `SidebarWorkspaceDetailSettings.showAgentUsageCost: Bool`; `SidebarWorkspaceDetailDefaults.showAgentUsageCostKey`.

- [ ] **Step 1: Write the failing tests** (replace `settingIsOffByDefaultAndHiddenByHideAllDetails`)

```swift
@Test func usageIsOnByDefaultAndHiddenByHideAllDetails() {
    let defaults = UserDefaults(suiteName: "SidebarAgentUsageTests.\(UUID().uuidString)")!
    #expect(SidebarTabItemSettingsSnapshot(defaults: defaults).visibleAuxiliaryDetails.showsAgentUsage)
    defaults.set(true, forKey: SidebarCatalogSection().hideAllDetails.userDefaultsKey)
    #expect(!SidebarTabItemSettingsSnapshot(defaults: defaults).visibleAuxiliaryDetails.showsAgentUsage)
}

@Test func costIsHiddenByDefaultAndFollowsItsSetting() {
    let defaults = UserDefaults(suiteName: "SidebarAgentUsageTests.\(UUID().uuidString)")!
    #expect(!SidebarWorkspaceDetailSettings(defaults: defaults).showAgentUsageCost)
    defaults.set(true, forKey: "sidebarShowAgentUsageCost")
    #expect(SidebarWorkspaceDetailSettings(defaults: defaults).showAgentUsageCost)
    #expect(SidebarWorkspaceDetailDefaults.showAgentUsageCostKey == "sidebarShowAgentUsageCost")
}
```

- [ ] **Step 2: Run to verify they fail.** Run: the app test command. Expected: compile failure on `showAgentUsageCost`.

- [ ] **Step 3: Implement.** Add the catalog key after `showAgentUsage` (doc comment: whether the agent usage text includes the API list-price estimate). Flip `showAgentUsage` to `true` and update its doc comment. Mirror every `showAgentUsage` wiring line listed above for the new key. Schema entry: `"showAgentUsageCost": {"type": "boolean", "default": false, "description": "Add the estimated API list-price cost to agent usage. It is an estimate, not your subscription bill."}`; change `showAgentUsage` default to `true` in the schema and in `all-keys.md`. In the factory, build the formatter as `SidebarAgentUsageFormatter(showsCost: settings.details.showAgentUsageCost)`.

- [ ] **Step 4: Run to verify.** Run: the app test command; `python3 scripts/generate-cmux-config-schema.py --check`; `swift test --package-path Packages/macOS/CmuxSettings`; `swift test --package-path Packages/macOS/CmuxFoundation`. Expected: all pass.

- [ ] **Step 5: Commit** `Add sidebar.showAgentUsageCost and show agent usage by default (DMX-4)`

### Task 3: Settings toggle, search entry and localization

**Files:**
- Modify: `Packages/macOS/CmuxSettingsUI/Sources/CmuxSettingsUI/Sections/SidebarSection.swift` (state for the new key)
- Modify: `Packages/macOS/CmuxSettingsUI/Sources/CmuxSettingsUI/Sections/SidebarSection+AgentUsage.swift`
- Modify: `Packages/macOS/CmuxSettingsUI/Sources/CmuxSettingsUI/Navigation/CuratedSettingEntry+AgentUsage.swift`
- Modify: `Sources/SettingsSearchIndex.swift`, `Sources/SettingsSearchAliases.swift`
- Modify: `Packages/macOS/CmuxSettingsUI/Sources/CmuxSettingsUI/Resources/Localizable.xcstrings`
- Test: `Packages/macOS/CmuxSettingsUI/Tests/CmuxSettingsUITests/SettingsRowAnchorResolutionTests.swift`

**Interfaces:**
- Consumes: `SidebarCatalogSection.showAgentUsageCost` from Task 2.

- [ ] **Step 1: Write the failing test.** Add `"sidebar.showAgentUsageCost"` to `rowConfigPaths` in `SettingsRowAnchorResolutionTests`.

- [ ] **Step 2: Run to verify it fails.** Run: `swift test --package-path Packages/macOS/CmuxSettingsUI --filter SettingsRowAnchorResolutionTests`. Expected: FAIL, no row anchors that path.

- [ ] **Step 3: Implement.** In `agentUsageRow`, add a second `SettingsCardRow` after the usage row, `configurationReview: .json("sidebar.showAgentUsageCost")`, title key `settings.app.showAgentUsageCost` "Show Estimated Cost", subtitle key `settings.app.showAgentUsageCost.subtitle` "Add an API list-price cost estimate for Claude Code. It is not your subscription bill.", disabled when usage is off or the usage row is disabled. Give the usage row a new subtitle key `settings.app.showAgentUsage.contextSubtitle` "Append the model and how full the context window is to Claude Code and Codex status entries. The line turns amber at 70% and red at 90%." The three new strings use `bundle: .module`. Add a curated entry `show-agent-usage-cost` with path `sidebar.showAgentUsageCost`, and point the existing entry's detail text at the new subtitle key. Add matching app search index and alias entries. Run `./scripts/localize-changes --base origin/classic` and fill all 9 locales.

- [ ] **Step 4: Run to verify.** Run: `swift test --package-path Packages/macOS/CmuxSettingsUI`; `python3 scripts/verify-local.py --affected origin/classic`. Expected: all pass.

- [ ] **Step 5: Commit** `Add the Show Estimated Cost toggle to sidebar settings (DMX-4)`

### Task 4: Live check in dmux

- [ ] **Step 1:** Ask Devon to quit dmux, then run `scripts/dmux/build-and-install.sh`.
- [ ] **Step 2:** With a Claude Code session in a dmux workspace, confirm the line reads `Running · <model> · <tokens>/<window> · <percent>` without cost, and that turning on Show Estimated Cost adds `~$…` without a new agent event.
- [ ] **Step 3:** Open PR into `classic` with `Closes DMX-4 (#7)` and a Changelog line.
