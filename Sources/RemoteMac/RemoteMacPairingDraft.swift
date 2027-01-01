import CmuxRemoteMac
import Foundation

/// Fork: what the user chose and typed to pair with a host.
///
/// Whoever has the code can pair, so printing or dumping a draft doesn't show it.
struct RemoteMacPairingDraft: Identifiable, Equatable {
    /// Which Mac to pair with.
    enum Choice: Hashable {
        /// The user hasn't chosen, so the best of the Macs that were found is selected.
        case automatic
        case found(RemoteMacID)
        /// The one at the typed address.
        case address
    }

    let id = UUID()
    /// The Macs that were found so far.
    private(set) var findings = RemoteMacFindings()
    /// Whether more Macs may be found.
    var isSearching = true
    var choice = Choice.automatic
    /// The address as typed, for a Mac that wasn't found.
    var address = ""
    /// The code as typed. It is emptied as soon as pairing ends.
    ///
    /// Typing it chooses the Mac that is selected then, because it is that Mac's code. A code that was there
    /// before any Mac was found says nothing about which one it is for.
    var code = "" {
        didSet {
            if choice == .automatic, hasText(code), let selectedHost { choice = .found(selectedHost.id) }
        }
    }
    /// Why it didn't work, or nil.
    var problem: String?
    var isPairing = false

    /// The Mac to pair with, or nil when it is the one at the typed address.
    ///
    /// Without a choice, this is a Mac that shows a code now, or else the first one. Whoever has typed an
    /// address keeps it.
    var selectedHost: RemoteMacFoundHost? {
        switch choice {
        case .automatic: hasText(address) ? nil : findings.hosts.first(where: \.showsCode) ?? findings.hosts.first
        case .found(let id): findings.hosts.first { $0.id == id }
        case .address: nil
        }
    }

    /// Shows what was found. Whoever has begun to type an address keeps the field for it, even while it is empty
    /// again.
    mutating func show(_ new: RemoteMacFindings) {
        if choice == .automatic, hasText(address) { choice = .address }
        findings = new
    }

    var canPair: Bool {
        !isPairing && hasText(code) && (selectedHost != nil || hasText(address))
    }

    private func hasText(_ text: String) -> Bool { text.contains { !$0.isWhitespace } }
}

extension RemoteMacPairingDraft: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "RemoteMacPairingDraft(hidden)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}
