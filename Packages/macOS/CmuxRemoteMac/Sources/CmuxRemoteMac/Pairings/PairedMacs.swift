/// Every pairing this Mac has, in both directions.
public struct PairedMacs: Codable, Equatable, Sendable {
    /// The Macs that may connect to this one.
    public var laptops: [PairedLaptop]
    /// The Macs that this one may connect to.
    public var hosts: [PairedHost]

    /// Makes a list of pairings.
    ///
    /// - Parameters:
    ///   - laptops: The Macs that may connect to this one. None by default.
    ///   - hosts: The Macs that this one may connect to. None by default.
    public init(laptops: [PairedLaptop] = [], hosts: [PairedHost] = []) {
        self.laptops = laptops
        self.hosts = hosts
    }
}
