# Sidebar context usage (DMX-4)

## Intent

Devon runs several coding agents at once, one or more per workspace. When
scanning the sidebar he wants to see which agents are close to filling their
context window, so he can compact or restart them before they degrade. Spend
is not the point: he is on a subscription, and the API list-price estimate is
noise for him.

## Current state

`sidebar.showAgentUsage` (off by default) appends usage to each agent status
line, for example `Running · Opus 4.8 · 42% · ~$1.20`:

- `SidebarAgentUsageCoordinator.sidebarUsage(_:)` maps an
  `AgentUsageSnapshot` (model, `contextTokens`, `contextWindow`, estimated
  cost) to `SidebarAgentUsage` (model name, context fraction, cost).
- `SidebarAgentUsageFormatter.summary(for:)` builds the text, and
  `decorate(_:usageByStatusKey:)` appends it to matching status entries.
- A status entry has one color (`SidebarStatusEntry.color`, hex) for the whole
  line. Agent lines already carry a state tint (blue "Running"). On the
  selected workspace row, explicit colors give way to the selection
  foreground.

## Goals

1. Show context fill as tokens and percent: `Opus 4.8 · 420K/1M · 42%`.
2. Make a nearly full context stand out: the agent line turns amber at 70% and
   red at 90%.
3. Hide the cost estimate by default, behind a new setting.
4. Turn agent usage on by default in dmux.

## Non-goals

- Session token totals (input and output across the run). The transcript
  sampler does not keep them, and they don't answer "how full is it".
- A graphical fill bar (approach C).
- Configurable thresholds or colors.
- Changing the official app: this is fork code on `classic`.

## Approaches considered

- A. Turn the setting on by default and keep the percentage. Smallest, but a
  70% agent looks the same as a 20% one at a glance.
- **B. Tokens plus percent, with a warning color. Chosen by Devon.** Stays
  inside the existing text line and formatter, so upstream cherry-picks stay
  easy.
- C. A thin fill bar under each agent line. Easiest to read, but a new sidebar
  view in two renderers and the furthest from upstream.

## Design

### Context text

- `SidebarAgentUsage` gains `contextTokens: Int` and `contextWindow: Int?`.
  `contextFraction` stays as it is, computed the same way.
- The summary is `model · <tokens>/<window> · <percent>` when the window is
  known, and `model · <tokens>` when it is not.
- Token counts use Foundation's compact number notation for the formatter's
  locale (`420K`, `1M`, `1.2M` in English).

### Warning color

- At a context fraction of 0.70 or more the decorated entry's color is amber;
  at 0.90 or more it is red. Below 0.70 the entry keeps the color its reporter
  gave it.
- With several agents in one workspace, each line is colored by its own
  agent's fraction.
- Builder's call (Devon may override): the color applies to the whole line,
  including the state text, because a status entry has one color. Coloring
  only the context part would need attributed text in both sidebar renderers.
  Known effect: on the selected workspace row the warning color does not show,
  because explicit colors yield to the selection highlight. That row is the
  workspace Devon is already looking at.

### Cost setting

- New setting `sidebar.showAgentUsageCost`, default `false`, user-defaults key
  `sidebarShowAgentUsageCost`. It follows the existing `showAgentUsage`
  wiring: `SidebarCatalogSection`, settings-file JSON paths, the schema
  (`web/data/cmux.schema.json`, regenerated with
  `scripts/generate-cmux-config-schema.py`), the Settings toggle under "Show
  Agent Usage in Sidebar" (disabled when usage is off), and the settings
  search index.
- When it is off, the summary omits the cost and the entry keeps its own
  tooltip instead of the cost tooltip.

### Defaults

- `sidebar.showAgentUsage` defaults to `true`. `sidebar.showCustomMetadata`
  already defaults to `true`.
- With `sidebar.compactAgentStatus` on, agent lines fold into a glyph and show
  no usage text. That stays as it is.

### Small fix in the same code

`SidebarAgentUsageFormatter.decorate` rebuilds each entry without its
`workState`, so decorated agent entries lose it. Copy it across.

## Constraints

- Fork rules: mark edits with `// Fork:`, keep them small and local.
- Swift 6.0 compatible.
- New user-facing strings are localized into the 9 macOS locales.
- Tests first: formatter text, thresholds, cost on and off, unknown window,
  `workState` kept, and the settings default and JSON path.

## Left to the builder

Exact amber and red hex values (pick ones that read on both light and dark
sidebars and match existing status tints), and where the setting toggle sits
in the Settings section.
