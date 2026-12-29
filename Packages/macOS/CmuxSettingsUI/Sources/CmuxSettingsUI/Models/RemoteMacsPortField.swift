import Foundation

/// The rules for the text in the port field.
struct RemoteMacsPortField {
    /// Ports below 1024 need administrator rights.
    static let allowedPorts = 1024...65535

    let text: String

    /// The port in the field, or nil when it can't be used.
    var port: Int? {
        let digits = text.trimmingCharacters(in: .whitespaces)
        // `Int` also accepts a sign.
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let port = Int(digits) else { return nil }
        return Self.allowedPorts.contains(port) ? port : nil
    }

    /// What to correct, or nil when the port can be used.
    var message: String? {
        guard port == nil else { return nil }
        let lowest = String(Self.allowedPorts.lowerBound)
        let highest = String(Self.allowedPorts.upperBound)
        return String(
            localized: "settings.remoteMacs.port.invalid",
            defaultValue: "Enter a port from \(lowest) to \(highest).",
            bundle: .module
        )
    }

    /// Whether the field holds a usable port other than the current one.
    func canApply(over current: Int) -> Bool {
        port.map { $0 != current } ?? false
    }
}
