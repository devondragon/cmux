import Foundation

/// Fork: a result that the user has to read, such as a host that still lists this Mac.
struct RemoteMacNotice: Identifiable, Equatable {
    /// The kind of Mac that it is about.
    enum Subject {
        /// A Mac that can connect to this one.
        case laptop
        /// A Mac that this one can connect to.
        case host
    }

    let id = UUID()
    let subject: Subject
    let text: String

    init(about subject: Subject, text: String) {
        self.subject = subject
        self.text = text
    }
}
