// ui-lab: source Sources/SavedWorkspaceGroups/SavedWorkspaceGroupPickerRow.swift
// ui-lab: source Sources/SavedWorkspaceGroups/SavedWorkspaceGroupPickerRowView.swift
// ui-lab: source Sources/SavedWorkspaceGroups/SavedWorkspaceGroupPickerWorkspaceView.swift
// ui-lab: source Sources/SavedWorkspaceGroups/SavedWorkspaceGroupPickerView.swift
//
// The Open Saved Workspace Group window: groups and a file that can't be read,
// open groups, collapsed and expanded, 128 workspaces, long names at the
// smallest width, long dates, the empty state, and a folder that can't be read.
// There is no string catalog here, so counts and buttons are English in every render.

import AppKit
import SwiftUI

UILab.main {
    func workspaces(_ lines: [(String, Int)]) -> [SavedWorkspaceGroupPickerRow.WorkspaceLine] {
        lines.enumerated().map { .init(id: $0, name: $1.0, tabCount: $1.1) }
    }
    let newest = UUID()
    let second = UUID()
    let unreadable = UUID()
    let sideProjects = workspaces([("Website", 1), ("Notes", 2), ("Synth", 5), ("Terminal", 0)])
    func groups(_ dates: [String]) -> [SavedWorkspaceGroupPickerRow] {
        [
            SavedWorkspaceGroupPickerRow(
                id: newest, name: "Tribe",
                workspaces: workspaces([("API", 5), ("Docs", 1), ("Release checklist", 12)]),
                closedText: dates[0], isOpen: false
            ),
            SavedWorkspaceGroupPickerRow(
                id: second, name: "Side projects", workspaces: sideProjects, closedText: dates[1], isOpen: false
            ),
            SavedWorkspaceGroupPickerRow(
                id: unreadable, name: nil, workspaces: nil, closedText: dates[2], isOpen: false
            ),
            SavedWorkspaceGroupPickerRow(
                id: UUID(), name: "Research", workspaces: workspaces([("Papers", 3)]), closedText: dates[3],
                isOpen: false
            ),
        ]
    }
    let english = groups([
        "Closed today at 8:45 PM", "Closed Wednesday at 10:48 AM",
        "Closed September 28 at 10:48 AM", "Closed Dec 12, 2025 at 8:45 PM",
    ])
    let german = groups([
        "Heute um 20:45 geschlossen", "Am Donnerstag um 10:48 AM geschlossen",
        "Am 28. September um 10:48 AM geschlossen", "Am 30. Sept. 2025 um 10:48 AM geschlossen",
    ])
    let long = [
        SavedWorkspaceGroupPickerRow(
            id: newest, name: "A group with a very long name that can't fit in one line of the list",
            workspaces: workspaces([
                ("A workspace with a very long name that can't fit in one line of the list either", 512),
                ("Donaudampfschifffahrtsgesellschaftskapitänsmütze", 1),
            ]),
            closedText: "Am 28. September um 10:48 AM geschlossen", isOpen: false
        ),
    ] + german.dropFirst()
    let many = [
        SavedWorkspaceGroupPickerRow(
            id: newest, name: "Everything", workspaces: workspaces((1...128).map { ("Workspace \($0)", $0) }),
            closedText: "Closed yesterday at 8:45 PM", isOpen: false
        ),
    ] + english.dropFirst()
    let open = Array(english.prefix(2)) + [("dmux", 6), ("Research", 1)].map { name, count in
        SavedWorkspaceGroupPickerRow(
            id: UUID(), name: name, workspaces: workspaces((1...count).map { ("Workspace \($0)", $0) }),
            closedText: "Closed yesterday at 8:45 PM", isOpen: true
        )
    }
    let states: [(
        name: String, rows: [SavedWorkspaceGroupPickerRow], error: String?,
        selection: Set<UUID>, expanded: Set<UUID>, width: CGFloat
    )] = [
        ("list", english, nil, [newest], [], 760),
        ("open", open, nil, [newest], [], 760),
        ("expanded", english, nil, [second], [newest, second], 760),
        ("unreadable-selected", english, nil, [unreadable], [], 760),
        ("german", german, nil, [newest], [newest], 760),
        ("long", long, nil, [newest], [newest], 700),
        ("many", many, nil, [newest], [newest], 760),
        ("empty", [], nil, [], [], 760),
        ("error", [], """
        The saved groups can't be shown

        The folder that holds them couldn't be read. This error didn't change any saved group. Close this window and open it again to retry.

        You don't have permission to view it.
        """, [], [], 760),
    ]
    var windows: [NSWindow] = []
    for state in states {
        let bounds = NSRect(x: 0, y: 0, width: state.width, height: 340)
        UILab.render(name: "saved-group-picker-\(state.name)") { scheme in
            let picker = SavedWorkspaceGroupPickerView(
                rows: state.rows, hasLoaded: true, loadError: state.error,
                selection: .constant(state.selection), expandedGroups: .constant(state.expanded),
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
