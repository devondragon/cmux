import AppKit

/// Copies a pairing code so that clipboard managers don't keep it.
struct RemoteMacsCodePasteboard {
    /// Clipboard managers skip an item with this type. See nspasteboard.org.
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    let pasteboard: NSPasteboard

    func copy(_ code: RemoteMacsPairingCode) {
        let item = NSPasteboardItem()
        item.setString(code.text, forType: .string)
        item.setString("", forType: Self.concealed)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }
}
