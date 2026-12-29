import CmuxFoundation
import SwiftUI

/// This Mac's addresses, best first, each with a note that says when to use it.
struct RemoteMacsAddressList: View {
    let addresses: [RemoteMacsAddress]

    var body: some View {
        // A full Tailscale name can be too long to leave room for the notes.
        ViewThatFits(in: .horizontal) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(addresses) { address in
                    GridRow {
                        text(address)
                        note(address)
                    }
                }
            }
            // It is used only where it fits. A squeezed grid would wrap a port or a note.
            .fixedSize()
            VStack(alignment: .leading, spacing: 7) {
                ForEach(addresses) { address in
                    VStack(alignment: .leading, spacing: 1) {
                        text(address)
                        note(address)
                    }
                }
            }
        }
    }

    /// On its own, so that a selection has no note in it.
    private func text(_ address: RemoteMacsAddress) -> some View {
        Text(address.text)
            .cmuxFont(size: 13)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(address.spoken)
    }

    @ViewBuilder
    private func note(_ address: RemoteMacsAddress) -> some View {
        if let note = address.note {
            Text(note)
                .cmuxFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
    }
}
