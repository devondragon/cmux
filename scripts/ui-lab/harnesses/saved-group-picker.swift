// ui-lab: source Sources/SavedWorkspaceGroups/SavedWorkspaceGroupPickerRow.swift
// ui-lab: source Sources/SavedWorkspaceGroups/SavedWorkspaceGroupPickerRowView.swift
// ui-lab: source Sources/SavedWorkspaceGroups/SavedWorkspaceGroupPickerView.swift
//
// The Open Saved Workspace Group window: three groups and a file that can't be
// read, at the smallest width and with long text, the empty state, and a folder
// that can't be read. Text is English; there is no string catalog here.

import AppKit
import SwiftUI

UILab.main {
    let newest = UUID()
    let unreadable = UUID()
    let groups = [
        SavedWorkspaceGroupPickerRow(id: newest, name: "Tribe", workspaceCount: 13, closedText: "Closed Friday"),
        SavedWorkspaceGroupPickerRow(id: UUID(), name: "Side projects", workspaceCount: 4, closedText: "Closed December 2"),
        SavedWorkspaceGroupPickerRow(id: UUID(), name: "Research", workspaceCount: 6, closedText: "Closed September 28"),
        SavedWorkspaceGroupPickerRow(id: unreadable, name: nil, workspaceCount: nil, closedText: "Closed November 12"),
    ]
    let long = [
        SavedWorkspaceGroupPickerRow(
            id: newest, name: "A group with a very long name that can't fit in one line of the list",
            workspaceCount: 128, closedText: "Am 28. September geschlossen"
        ),
    ] + groups.dropFirst()
    let states: [(name: String, rows: [SavedWorkspaceGroupPickerRow], error: String?, selection: Set<UUID>, width: CGFloat)] = [
        ("list", groups, nil, [newest], 660),
        ("unreadable-selected", groups, nil, [unreadable], 660),
        ("long", long, nil, [newest], 600),
        ("empty", [], nil, [], 660),
        ("error", [], """
        The saved groups can't be shown

        The folder that holds them couldn't be read. This error didn't change any saved group. Close this window and open it again to retry.

        You don't have permission to view it.
        """, [], 660),
    ]
    var windows: [NSWindow] = []
    for state in states {
        let bounds = NSRect(x: 0, y: 0, width: state.width, height: 340)
        UILab.render(name: "saved-group-picker-\(state.name)") { scheme in
            let picker = SavedWorkspaceGroupPickerView(
                rows: state.rows, hasLoaded: true, loadError: state.error,
                selection: .constant(state.selection),
                canOpen: !state.selection.isEmpty && !state.selection.contains(unreadable),
                canDelete: !state.selection.isEmpty,
                onDelete: {}, onCancel: {}, onOpenInCurrentWindow: {}, onOpenInNewWindow: {}
            )
            let canvas = UILab.Canvas(frame: bounds)
            canvas.fill = .windowBackgroundColor
            let hosting = NSHostingView(rootView: picker)
            hosting.frame = bounds
            canvas.addSubview(hosting)
            // A SwiftUI list only creates its rows in a window, a run loop turn
            // later. This one is off screen.
            let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = canvas
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            windows.append(window)
            return canvas
        }
    }
}
