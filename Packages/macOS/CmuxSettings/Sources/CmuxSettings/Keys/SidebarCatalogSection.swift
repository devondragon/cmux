import Foundation

/// Settings under the dotted-id prefix `sidebar.*` — workspace-row
/// metadata visibility and layout.
public struct SidebarCatalogSection: SettingCatalogSection {
    /// Valid notification-preview line limits for settings UI and configuration parsing.
    public static let notificationMessageLineLimitRange = 1...50
    /// Fork: DMX-5. Valid quiet-agent thresholds in minutes; 0 turns the badge off.
    public static let agentQuietMinutesRange = 0...60

    /// Resolves the shipped legacy layout contract together with the newer
    /// branch/directory placement preference.
    public static func stacksBranchAndDirectory(
        vertical: Bool,
        explicit: Bool
    ) -> Bool {
        vertical || explicit
    }

    public let hideAllDetails = DefaultsKey<Bool>(
        id: "sidebar.hideAllDetails",
        defaultValue: false,
        userDefaultsKey: "sidebarHideAllDetails"
    )

    public let wrapWorkspaceTitles = DefaultsKey<Bool>(
        id: "sidebar.wrapWorkspaceTitles",
        defaultValue: false,
        userDefaultsKey: "sidebarWrapWorkspaceTitles"
    )

    public let showWorkspaceDescription = DefaultsKey<Bool>(
        id: "sidebar.showWorkspaceDescription",
        defaultValue: true,
        userDefaultsKey: "sidebarShowWorkspaceDescription"
    )

    public let workspaceDescriptionColorHex = DefaultsKey<String>(
        id: "sidebar.workspaceDescriptionColor",
        defaultValue: "",
        userDefaultsKey: "sidebarWorkspaceDescriptionColorHex"
    )

    /// Bool-backed to match the legacy in-app store. The on-disk key
    /// `sidebarBranchVerticalLayout` is written as a Bool by every
    /// shipped cmux build; using an enum here would silently revert
    /// every user with a saved preference. `true` preserves the legacy
    /// vertical presentation: each panel's branch/directory record gets its
    /// own row, with branch and directory on separate subrows. When this is
    /// `false`, `stackBranchDirectory` can still opt the compact branch layout
    /// into separate branch and directory subrows.
    public let branchVerticalLayout = DefaultsKey<Bool>(
        id: "sidebar.branchVerticalLayout",
        defaultValue: true,
        userDefaultsKey: "sidebarBranchVerticalLayout"
    )

    public let stackBranchDirectory = DefaultsKey<Bool>(
        id: "sidebar.stackBranchDirectory",
        defaultValue: false,
        userDefaultsKey: "sidebarBranchDirectoryStacked"
    )

    public let pathLastSegmentOnly = DefaultsKey<Bool>(
        id: "sidebar.pathLastSegmentOnly",
        defaultValue: false,
        userDefaultsKey: "sidebarPathLastSegmentOnly"
    )

    public let showNotificationMessage = DefaultsKey<Bool>(
        id: "sidebar.showNotificationMessage",
        defaultValue: true,
        userDefaultsKey: "sidebarShowNotificationMessage"
    )

    /// Maximum notification-preview lines shown per workspace, defaulting to 12.
    public let notificationMessageLineLimit = DefaultsKey<Int>(
        id: "sidebar.notificationMessageLineLimit",
        defaultValue: 12,
        userDefaultsKey: "sidebarNotificationMessageLineLimit"
    )

    public let showBranchDirectory = DefaultsKey<Bool>(
        id: "sidebar.showBranchDirectory",
        defaultValue: true,
        userDefaultsKey: "sidebarShowBranchDirectory"
    )

    /// Whether workspace rows show the Cloud machine or device identity icon
    /// independently of the Git branch and working-directory details.
    public let showCloudDeviceIcons = DefaultsKey<Bool>(
        id: "sidebar.showCloudDeviceIcons",
        defaultValue: true,
        userDefaultsKey: "sidebarShowCloudDeviceIcons"
    )

    public let showPullRequests = DefaultsKey<Bool>(
        id: "sidebar.showPullRequests",
        defaultValue: true,
        userDefaultsKey: "sidebarShowPullRequest"
    )

    public let watchGitStatus = DefaultsKey<Bool>(
        id: "sidebar.watchGitStatus",
        defaultValue: true,
        userDefaultsKey: "sidebarWatchGitStatus"
    )

    public let makePullRequestsClickable = DefaultsKey<Bool>(
        id: "sidebar.makePullRequestsClickable",
        defaultValue: true,
        userDefaultsKey: "sidebarMakePullRequestClickable"
    )

    public let openPullRequestLinksInCmuxBrowser = DefaultsKey<Bool>(
        id: "sidebar.openPullRequestLinksInCmuxBrowser",
        defaultValue: true,
        userDefaultsKey: "browserOpenSidebarPullRequestLinksInCmuxBrowser"
    )

    public let openPortLinksInCmuxBrowser = DefaultsKey<Bool>(
        id: "sidebar.openPortLinksInCmuxBrowser",
        defaultValue: true,
        userDefaultsKey: "browserOpenSidebarPortLinksInCmuxBrowser"
    )

    public let showSSH = DefaultsKey<Bool>(
        id: "sidebar.showSSH",
        defaultValue: true,
        userDefaultsKey: "sidebarShowSSH"
    )

    public let showPorts = DefaultsKey<Bool>(
        id: "sidebar.showPorts",
        defaultValue: true,
        userDefaultsKey: "sidebarShowPorts"
    )

    public let showLog = DefaultsKey<Bool>(
        id: "sidebar.showLog",
        defaultValue: true,
        userDefaultsKey: "sidebarShowLog"
    )

    public let showProgress = DefaultsKey<Bool>(
        id: "sidebar.showProgress",
        defaultValue: true,
        userDefaultsKey: "sidebarShowProgress"
    )

    /// Whether sidebar workspace rows append coding-agent usage (model,
    /// context-window fill, optionally an estimated API cost) to the agent
    /// status entry (`sidebar.showAgentUsage`). Sampling reads the agent
    /// transcript off the main actor after hook events.
    // Fork: DMX-4 defaults this to on in dmux.
    public let showAgentUsage = DefaultsKey<Bool>(
        id: "sidebar.showAgentUsage",
        defaultValue: true,
        userDefaultsKey: "sidebarShowAgentUsage"
    )

    // Fork: DMX-4 makes the cost estimate optional.
    /// Whether the agent usage text includes the estimated API list-price
    /// cost (`sidebar.showAgentUsageCost`). Defaults to off.
    public let showAgentUsageCost = DefaultsKey<Bool>(
        id: "sidebar.showAgentUsageCost",
        defaultValue: false,
        userDefaultsKey: "sidebarShowAgentUsageCost"
    )

    // Fork: DMX-17 output tokens at the bottom of the sidebar.
    /// Whether the bottom of the sidebar shows the output tokens Claude
    /// agents produced in the window (`sidebar.showOutputTokens`). Works even
    /// when workspace details are hidden. Defaults to on.
    public let showOutputTokens = DefaultsKey<Bool>(
        id: "sidebar.showOutputTokens",
        defaultValue: true,
        userDefaultsKey: "sidebarShowOutputTokens"
    )

    // Fork: DMX-5 stalled-agent badge.
    /// Minutes a running coding agent may go without any event before its
    /// workspace row shows "Quiet" (`sidebar.agentQuietMinutes`). 0 turns the
    /// badge off. Open tool calls never count as quiet.
    public let agentQuietMinutes = DefaultsKey<Int>(
        id: "sidebar.agentQuietMinutes",
        defaultValue: 5,
        userDefaultsKey: "sidebarAgentQuietMinutes"
    )

    // Fork: DMX-5 stalled-agent badge.
    /// Whether a notification is sent when a workspace's agent turns quiet
    /// (`sidebar.agentQuietNotification`). Defaults to off.
    public let agentQuietNotification = DefaultsKey<Bool>(
        id: "sidebar.agentQuietNotification",
        defaultValue: false,
        userDefaultsKey: "sidebarAgentQuietNotification"
    )

    /// Whether sidebar workspace rows show the loading spinner for running
    /// coding agents and manual `cmux workspace loading` loaders
    /// (`sidebar.showAgentActivity`). Defaults to on.
    public let showAgentActivity = DefaultsKey<Bool>(
        id: "sidebar.showAgentActivity",
        defaultValue: true,
        userDefaultsKey: "sidebarShowAgentActivity"
    )

    /// Which side of the workspace row the loading spinner appears on
    /// (`sidebar.loadingSpinnerPosition`). Defaults to leading (left), sharing
    /// the unread-badge slot.
    public let loadingSpinnerPosition = DefaultsKey<SidebarIndicatorPosition>(
        id: "sidebar.loadingSpinnerPosition",
        defaultValue: .leading,
        userDefaultsKey: "sidebarLoadingSpinnerPosition"
    )

    /// Which side of the workspace row the unread notification badge appears on
    /// (`sidebar.notificationBadgePosition`). Defaults to leading (left).
    public let notificationBadgePosition = DefaultsKey<SidebarIndicatorPosition>(
        id: "sidebar.notificationBadgePosition",
        defaultValue: .leading,
        userDefaultsKey: "sidebarNotificationBadgePosition"
    )

    /// Whether coding-agent status entries reported by agent hooks (for
    /// example Claude Code's "Running") render as a tinted glyph on the
    /// workspace title line instead of their own metadata row
    /// (`sidebar.compactAgentStatus`). Defaults to off; other status entries
    /// keep their rows either way.
    public let compactAgentStatus = DefaultsKey<Bool>(
        id: "sidebar.compactAgentStatus",
        defaultValue: false,
        userDefaultsKey: "sidebarCompactAgentStatus"
    )

    /// `sidebar.compactAgentStatus` glyph overrides: SF Symbol names keyed by
    /// state (`needsInput`, `terminal`, `pullRequestMerged`, ...).
    public let compactStatusIcons = DefaultsKey<[String: String]>(
        id: "sidebar.compactStatusIcons",
        defaultValue: [:],
        userDefaultsKey: "sidebarCompactStatusIcons"
    )

    public let showCustomMetadata = DefaultsKey<Bool>(
        id: "sidebar.showCustomMetadata",
        defaultValue: true,
        userDefaultsKey: "sidebarShowStatusPills"
    )

    public let rightMaxWidth = DefaultsKey<Double>(
        id: "sidebar.rightMaxWidth",
        defaultValue: RightSidebarWidthSettings.noOverrideValue,
        userDefaultsKey: RightSidebarWidthSettings.maxWidthKey
    )

    public let rememberedRightMaxWidth = DefaultsKey<Double>(
        id: "sidebar.rightMaxWidth.remembered",
        defaultValue: RightSidebarWidthSettings.defaultConfiguredMaximumWidth,
        userDefaultsKey: RightSidebarWidthSettings.rememberedMaxWidthKey
    )

    public let activeTabIndicatorStyle = DefaultsKey<String>(
        id: "sidebar.activeTabIndicatorStyle",
        defaultValue: "leftRail",
        userDefaultsKey: "sidebarActiveTabIndicatorStyle"
    )

    public let selectionColorHex = DefaultsKey<String>(
        id: "sidebar.selectionColor",
        defaultValue: "",
        userDefaultsKey: "sidebarSelectionColorHex"
    )

    public let notificationBadgeColorHex = DefaultsKey<String>(
        id: "sidebar.notificationBadgeColor",
        defaultValue: "",
        userDefaultsKey: "sidebarNotificationBadgeColorHex"
    )

    public init() {}
}
