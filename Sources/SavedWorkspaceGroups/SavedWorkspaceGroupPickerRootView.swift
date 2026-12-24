import SwiftUI

/// Connects the picker's model to its view.
struct SavedWorkspaceGroupPickerRootView: View {
    @Bindable var model: SavedWorkspaceGroupPickerModel
    let onCancel: () -> Void
    /// Resolved when Current Window is chosen, because that window can close first.
    let currentWindow: () -> SavedWorkspaceGroupDestination

    var body: some View {
        SavedWorkspaceGroupPickerView(
            rows: model.rows,
            hasLoaded: model.hasLoaded,
            loadError: model.loadError,
            selection: $model.selection,
            expandedGroups: $model.expandedGroups,
            canOpen: model.canOpen,
            canDelete: model.canDelete,
            onDelete: { Task { await model.deleteSelection() } },
            onCancel: onCancel,
            onOpenInCurrentWindow: { Task { await model.open(in: currentWindow()) } },
            onOpenInNewWindow: { Task { await model.open(in: .newWindow) } }
        )
        .task {
            // The dates say "today" and "yesterday".
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged).map({ _ in () }) {
                await model.reload()
            }
        }
    }
}
