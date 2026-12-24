import SwiftUI

/// The saved workspace group list and its buttons.
///
/// It takes plain values, so `scripts/ui-lab` can render it without the app.
struct SavedWorkspaceGroupPickerView: View {
    let rows: [SavedWorkspaceGroupPickerRow]
    let hasLoaded: Bool
    let loadError: String?
    @Binding var selection: Set<UUID>
    let canOpen: Bool
    let canDelete: Bool
    let onDelete: () -> Void
    let onCancel: () -> Void
    let onOpenInCurrentWindow: () -> Void
    let onOpenInNewWindow: () -> Void

    @FocusState private var isListFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                Button(
                    String(localized: "savedWorkspaceGroups.picker.delete", defaultValue: "Delete…"),
                    action: onDelete
                )
                .disabled(!canDelete)
                Spacer(minLength: 16)
                Button(String(localized: "common.cancel", defaultValue: "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(
                    String(localized: "savedWorkspaceGroups.picker.currentWindow", defaultValue: "Current Window"),
                    action: onOpenInCurrentWindow
                )
                .disabled(!canOpen)
                Button(
                    String(localized: "savedWorkspaceGroups.picker.newWindow", defaultValue: "New Window"),
                    action: onOpenInNewWindow
                )
                .keyboardShortcut(.defaultAction)
                .disabled(!canOpen)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
        }
        .frame(minWidth: 600, minHeight: 300)
    }

    @ViewBuilder
    private var content: some View {
        if let loadError {
            message(loadError)
        } else if !rows.isEmpty {
            List(rows, selection: $selection) { row in
                SavedWorkspaceGroupPickerRowView(row: row)
            }
            .contextMenu(forSelectionType: UUID.self) { _ in
            } primaryAction: { ids in
                selection = ids
                onOpenInNewWindow()
            }
            .focused($isListFocused)
            .onAppear { isListFocused = true }
        } else if hasLoaded {
            message(String(
                localized: "savedWorkspaceGroups.picker.empty",
                defaultValue: "No saved groups. To save one, right-click a group in the sidebar and choose Close and Save Group."
            ))
        } else {
            Color.clear
        }
    }

    private func message(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 380)
                .padding(24)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
    }
}
