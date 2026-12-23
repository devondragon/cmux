import Foundation

/// The response timeout that `CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC` sets.
struct CLIResponseTimeout {
    /// `nil` when the variable is missing, empty, not a finite number or not positive.
    let seconds: TimeInterval?

    init(environment: [String: String]) {
        seconds = environment["CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC"]
            .flatMap(Double.init)
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
}
