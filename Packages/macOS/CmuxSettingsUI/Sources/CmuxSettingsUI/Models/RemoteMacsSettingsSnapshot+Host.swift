import Foundation

extension RemoteMacsSettingsSnapshot {
    /// A Mac that this one can connect to.
    public struct Host: Identifiable, Equatable, Sendable {
        /// Identifies the pairing. The page passes it to ``RemoteMacsSettingsActions/removeHost``.
        public let id: String
        /// The name that Mac gave when it paired.
        public let name: String
        /// When it last paired. Tells Macs with the same name apart.
        public let pairedAt: Date
        /// Whether this Mac has an open connection to it.
        public let isConnected: Bool
        /// Whether its pairing is being removed. That can take some seconds when it is away.
        public let isRemoving: Bool

        /// Creates a row.
        ///
        /// - Parameters:
        ///   - id: Identifies the pairing.
        ///   - name: The Mac's name.
        ///   - pairedAt: When it last paired.
        ///   - isConnected: Whether this Mac is connected to it now.
        ///   - isRemoving: Whether its pairing is being removed.
        public init(id: String, name: String, pairedAt: Date, isConnected: Bool = false, isRemoving: Bool = false) {
            self.isRemoving = isRemoving
            self.id = id
            self.name = name
            self.pairedAt = pairedAt
            self.isConnected = isConnected
        }

        /// Says that only this Mac forgot the pairing, because the other one didn't answer.
        public var stillListsThisMacMessage: String {
            String(
                localized: "settings.remoteMacs.host.stillListsThisMac",
                defaultValue: "The pairing was removed on this Mac, but \"\(name)\" couldn't be reached and still lists this Mac as paired. Remove this Mac there, too.",
                bundle: .module
            )
        }

        /// Says that the other Mac may have saved a pairing that this one doesn't have, because its
        /// answer got lost and it can't be asked to forget it.
        public var mayListThisMacMessage: String {
            String(
                localized: "settings.remoteMacs.host.mayListThisMac",
                defaultValue: "\"\(name)\" may list this Mac as paired. If it does, remove this Mac there.",
                bundle: .module
            )
        }
    }
}
