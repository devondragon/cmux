import CmuxRemoteMac
import Foundation

/// Fork: a result that the user has to read, such as a host that still lists this Mac.
struct RemoteMacNotice: Identifiable, Equatable {
    /// The Mac that it is about.
    enum Subject: Equatable {
        /// A Mac that can connect to this one.
        case laptop(RemoteMacID)
        /// A Mac that this one can connect to.
        case host(RemoteMacID)
    }

    let id = UUID()
    let subject: Subject
    let text: String

    init(about subject: Subject, text: String) {
        self.subject = subject
        self.text = text
    }
}
