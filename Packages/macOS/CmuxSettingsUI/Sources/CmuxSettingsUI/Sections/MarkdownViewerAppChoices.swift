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
    /// identifier, sorted by name, without the running app itself or any cmux
    /// app (the open button refuses those, matching
    /// `FileExternalOpenApplicationResolver.shouldIncludeLiveApplication`).
    static func installedChoices(
        from apps: [MarkdownViewerAppChoice],
        excludingBundleIdentifier excluded: String?
    ) -> [MarkdownViewerAppChoice] {
        var seen: Set<String> = []
        return apps
            .filter { app in
                let lowered = app.bundleIdentifier.lowercased()
                return app.bundleIdentifier != excluded
                    && !lowered.hasPrefix("com.cmuxterm.")
                    && !lowered.hasPrefix("dev.cmux.")
                    && seen.insert(app.bundleIdentifier).inserted
            }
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

    /// The installed markdown apps on this Mac. Safe off the main thread.
    nonisolated static func liveInstalledChoices(workspace: NSWorkspace = .shared) -> [MarkdownViewerAppChoice] {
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

/// Fork (DMX-1): the Markdown Viewer App picker's text. The keys live in this
/// package's catalog, so every lookup uses ``catalogBundle``; the main bundle
/// does not carry them.
enum MarkdownViewerAppText {
    /// The bundle holding this package's string catalog.
    static var catalogBundle: Bundle { .module }

    static var title: String {
        String(localized: "settings.app.markdownExternalViewerApp", defaultValue: "Markdown Viewer App", bundle: catalogBundle)
    }

    static var subtitle: String {
        String(
            localized: "settings.app.markdownExternalViewerApp.subtitle",
            defaultValue: "App that opens markdown files from the open button and the file explorer. System default follows macOS.",
            bundle: catalogBundle
        )
    }

    static var systemDefault: String {
        String(localized: "settings.app.markdownExternalViewerApp.systemDefault", defaultValue: "System default", bundle: catalogBundle)
    }

    static func notInstalled(_ name: String) -> String {
        String(
            format: String(localized: "settings.app.markdownExternalViewerApp.notInstalled", defaultValue: "%@ (not installed)", bundle: catalogBundle),
            name
        )
    }
}
