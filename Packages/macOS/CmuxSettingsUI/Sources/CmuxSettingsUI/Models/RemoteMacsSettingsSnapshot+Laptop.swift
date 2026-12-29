import Foundation

extension RemoteMacsSettingsSnapshot {
    /// A Mac that can connect to this one.
    public struct Laptop: Identifiable, Equatable, Sendable {
        /// Identifies the pairing. The page passes it to ``RemoteMacsSettingsActions/removeLaptop``.
        public let id: String
        /// The name that Mac gave when it paired.
        public let name: String
        /// When it last paired. Tells Macs with the same name apart.
        public let pairedAt: Date
        /// Whether it has an open connection to this Mac.
        public let isConnected: Bool

        /// Creates a row.
        ///
        /// - Parameters:
        ///   - id: Identifies the pairing.
        ///   - name: The Mac's name.
        ///   - pairedAt: When it last paired.
        ///   - isConnected: Whether it is connected now.
        public init(id: String, name: String, pairedAt: Date, isConnected: Bool = false) {
            self.id = id
            self.name = name
            self.pairedAt = pairedAt
            self.isConnected = isConnected
        }

        /// Warns that the removal lasts only until the app quits, because it couldn't be saved.
        public var removalNotSavedMessage: String {
            String(
                localized: "settings.remoteMacs.laptop.removalNotSaved",
                defaultValue: "\(name) was removed, but the change couldn't be saved. It will be able to connect again after dmux restarts.",
                bundle: .module
            )
        }
    }
}
