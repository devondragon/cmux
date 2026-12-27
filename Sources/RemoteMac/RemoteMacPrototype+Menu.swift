#if DEBUG
import AppKit

extension RemoteMacPrototype {
    /// Debug menu entry: lists the other Mac's workspaces at the pointer and opens the chosen one.
    func showWorkspaceMenu() {
        let menu = NSMenu()
        for workspace in remoteWorkspaces {
            let item = NSMenuItem(title: workspace.name, action: #selector(openFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = workspace.id
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            menu.addItem(withTitle: "Not connected: \(status["phase"] ?? "host")", action: nil, keyEquivalent: "")
        } else {
            menu.addItem(.separator())
            let measure = NSMenuItem(title: "Measure Typing Delay…", action: #selector(measureFromMenu), keyEquivalent: "")
            measure.target = self
            menu.addItem(measure)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func openFromMenu(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        Task {
            do { try await openWorkspace(id: id, focus: true) } catch { show(error.localizedDescription) }
        }
    }

    @objc private func measureFromMenu() {
        Task {
            do {
                let result = try await measureTypingDelay(panelID: nil, count: 50)
                show(result.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
            } catch {
                show(error.localizedDescription)
            }
        }
    }

    private func show(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Remote Mac Prototype"
        alert.informativeText = text
        alert.runModal()
    }
}
#endif
