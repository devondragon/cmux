/// Fork: the size of another Mac's terminal, when it is one that a window can have.
///
/// The other Mac sends these numbers, and a mirror takes memory for every cell. This is the only
/// limit on them, so every size that a mirror uses has to be made here.
struct DeviceTerminalGrid: Equatable, Sendable {
    /// A full-screen window on a 6K display (6016 by 3384 pixels) has 1504 columns and 423 rows of
    /// cells that are only 4 by 8 pixels. With the display on its side, it has 846 and 752.
    /// `TerminalSizingPolicy.maximumFixedSize` is smaller, because it limits only what someone may ask for.
    static let maximumColumns = 2_000
    static let maximumRows = 1_000

    let columns: Int
    let rows: Int

    /// - Returns: Nil when a number is missing or out of range.
    init?(columns: Int?, rows: Int?) {
        guard let columns, let rows,
              (1...Self.maximumColumns).contains(columns), (1...Self.maximumRows).contains(rows) else { return nil }
        self.columns = columns
        self.rows = rows
    }
}
