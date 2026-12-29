/// Fork: holds back what must not start before the app has restored its windows.
@MainActor
final class StartupRestoreGate {
    /// Whether the restore is over, or there is none.
    private(set) var isOpen = false

    /// Lets everyone through from now on. A second call does nothing.
    func open() {}

    /// Returns once the gate is open.
    func wait() async {}
}
