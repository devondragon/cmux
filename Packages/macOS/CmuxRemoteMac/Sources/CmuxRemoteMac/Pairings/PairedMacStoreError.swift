/// Why ``PairedMacStore`` couldn't do what was asked.
public enum PairedMacStoreError: Error, Equatable {
    /// The file exists but can't be read or trusted. Nobody may connect, and the file is left as it is.
    case unreadable
    /// The change couldn't be written. A removal still holds until the app quits. This store drops any other change.
    case notSaved
}
