import AppKit
import UniformTypeIdentifiers

/// Fork (DMX-1): one app offered by the Markdown Viewer App picker.
struct MarkdownViewerAppChoice: Hashable, Identifiable, Sendable {
    let bundleIdentifier: String
    let displayName: String
    /// `false` for a saved app that is no longer installed.
    var isInstalled = true

    var id: String { bundleIdentifier }
}

/// Fork (DMX-1): the apps the Markdown Viewer App picker offers, after its
/// "System default" entry.
enum MarkdownViewerAppChoices {
    /// Installed apps that can open markdown files, deduplicated by bundle
    /// identifier, sorted by name, without the running app itself.
    static func installedChoices(
        from apps: [MarkdownViewerAppChoice],
        excludingBundleIdentifier excluded: String?
    ) -> [MarkdownViewerAppChoice] {
        var seen: Set<String> = []
        return apps
            .filter { $0.bundleIdentifier != excluded && seen.insert($0.bundleIdentifier).inserted }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// The picker's app entries: the installed apps, plus the saved app when it
    /// is set but not installed, so the current value stays visible.
    static func pickerChoices(installed: [MarkdownViewerAppChoice], saved: String) -> [MarkdownViewerAppChoice] {
        let saved = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saved.isEmpty, !installed.contains(where: { $0.bundleIdentifier == saved }) else {
            return installed
        }
        return installed + [MarkdownViewerAppChoice(bundleIdentifier: saved, displayName: saved, isInstalled: false)]
    }

    /// The installed markdown apps on this Mac.
    @MainActor
    static func liveInstalledChoices(workspace: NSWorkspace = .shared) -> [MarkdownViewerAppChoice] {
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        let apps = workspace.urlsForApplications(toOpen: markdownType).compactMap { url -> MarkdownViewerAppChoice? in
            guard let bundle = Bundle(url: url), let bundleIdentifier = bundle.bundleIdentifier else { return nil }
            let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            return MarkdownViewerAppChoice(bundleIdentifier: bundleIdentifier, displayName: name)
        }
        return installedChoices(from: apps, excludingBundleIdentifier: Bundle.main.bundleIdentifier)
    }
}
