/// Something to do at one point inside the code under test, chosen after that code was set up.
actor Hook {
    private var action: (@Sendable () async -> Void)?

    func set(_ action: @escaping @Sendable () async -> Void) { self.action = action }

    func run() async { await action?() }
}
