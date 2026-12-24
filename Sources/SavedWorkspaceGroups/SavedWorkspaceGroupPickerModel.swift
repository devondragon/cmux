import AppKit
import CmuxWorkspaces
import Observation

/// The list, selection and actions of the saved workspace group picker.
@MainActor
@Observable
final class SavedWorkspaceGroupPickerModel {
    /// The saved groups that are closed, newest first, and then the open ones, newest first.
    private(set) var rows: [SavedWorkspaceGroupPickerRow] = []
    private(set) var hasLoaded = false
    /// Why there is no list, when the folder could not be read.
    private(set) var loadError: String?
    /// Whether groups are being opened or deleted.
    private(set) var isBusy = false
    var selection: Set<UUID> = []
    /// The groups whose workspaces are listed.
    var expandedGroups: Set<UUID> = []

    /// The window that hosts this model's dialogs.
    @ObservationIgnored weak var window: NSWindow?
    /// Runs once groups have opened, before anything is said about the result.
    @ObservationIgnored var onOpened: () -> Void = {}

    @ObservationIgnored private let controller: SavedWorkspaceGroupController
    @ObservationIgnored private let prompts: any SavedWorkspaceGroupPrompting
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: () -> Calendar
    @ObservationIgnored private let locale: () -> Locale
    /// The version of each saved copy that ``rows`` describes.
    @ObservationIgnored private var revisions: [UUID: SavedWorkspaceGroupRevision] = [:]
    /// Counts reloads, so a slow one cannot replace the result of a later one.
    @ObservationIgnored private var reloadCount = 0

    init(
        controller: SavedWorkspaceGroupController,
        prompts: any SavedWorkspaceGroupPrompting,
        now: @escaping () -> Date = { Date() },
        calendar: @escaping () -> Calendar = { .current },
        locale: @escaping () -> Locale = { .current }
    ) {
        self.controller = controller
        self.prompts = prompts
        self.now = now
        self.calendar = calendar
        self.locale = locale
    }

    var canOpen: Bool {
        let selected = selectedRows
        return !isBusy && !selected.isEmpty && selected.allSatisfy(\.isReadable)
    }

    var canDelete: Bool { !isBusy && !selectedRows.isEmpty }

    /// Reads the saved groups again. The newest readable group that is closed is
    /// selected, or the newest open one if there is none, unless something that
    /// still exists already is.
    func reload() async {
        reloadCount += 1
        let reload = reloadCount
        do {
            let listings = try await controller.listings()
            guard reload == reloadCount else { return }
            // Read each time, because any of them can change while the picker is open.
            let (now, calendar, locale) = (now(), calendar(), locale())
            let openIds = controller.openGroupIds()
            let listed = listings.map {
                SavedWorkspaceGroupPickerRow(
                    listing: $0, isOpen: openIds.contains($0.id), now: now, calendar: calendar, locale: locale
                )
            }
            rows = listed.filter { !$0.isOpen } + listed.filter(\.isOpen)
            revisions = listings.reduce(into: [:]) { $0[$1.id] = $1.revision }
            expandedGroups.formIntersection(rows.map(\.id))
            loadError = nil
        } catch {
            guard reload == reloadCount else { return }
            let message = SavedWorkspaceGroupMessage(listError: error)
            rows = []
            revisions = [:]
            loadError = "\(message.title)\n\n\(message.text)"
        }
        hasLoaded = true
        selection.formIntersection(rows.map(\.id))
        // Closed groups come first.
        if selection.isEmpty, let newest = rows.first(where: \.isReadable) {
            selection = [newest.id]
        }
    }

    /// Opens the selected groups in list order.
    func open(in destination: SavedWorkspaceGroupDestination) async {
        guard canOpen else { return }
        let requested = selectedRows
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await controller.open(
                ids: requested.map(\.id), destination: destination, activate: true
            )
            onOpened()
            if let message = SavedWorkspaceGroupMessage(
                openResult: result, requested: requested.map { (id: $0.id, name: $0.name ?? "") }
            ) {
                // The picker is gone, so this goes on the window that came forward.
                await prompts.show(message, in: nil)
            }
        } catch {
            await prompts.show(SavedWorkspaceGroupMessage(openError: error), in: window)
            await reload()
        }
    }

    /// Asks, then deletes the selected groups' copies for good. Asks again about
    /// a group that is closed and was saved again after it was listed, because
    /// its copy is a different one and can be the only place with its workspaces.
    func deleteSelection() async {
        guard canDelete else { return }
        isBusy = true
        defer { isBusy = false }
        var remaining = selectedRows
        while !remaining.isEmpty {
            // Read before asking: these are the versions the dialog is about.
            let revisions = revisions
            guard await prompts.confirmDelete(remaining, in: window) else { return }
            var changedIds: Set<UUID> = []
            var firstError: (any Error)?
            for row in remaining {
                do {
                    try await controller.delete(id: row.id, revision: revisions[row.id])
                } catch SavedWorkspaceGroupError.storage(.notFound) {
                    // Something else deleted or opened it.
                } catch SavedWorkspaceGroupError.storage(.changed) {
                    changedIds.insert(row.id)
                } catch {
                    firstError = firstError ?? error
                }
            }
            await reload()
            if let firstError {
                await prompts.show(SavedWorkspaceGroupMessage(deleteError: firstError), in: window)
            }
            remaining = rows.filter { changedIds.contains($0.id) }
        }
    }

    private var selectedRows: [SavedWorkspaceGroupPickerRow] {
        rows.filter { selection.contains($0.id) }
    }
}
