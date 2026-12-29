import CmuxRemoteMac
import Foundation

/// Fork: a new address for a paired host, while the user edits it.
struct RemoteMacAddressDraft: Identifiable, Equatable {
    let id: RemoteMacID
    let name: String
    /// The address in use, which tells hosts with the same name apart.
    let currentAddress: String
    var address: String
    /// Why it couldn't be used, or nil.
    var problem: String?
    var isSaving = false
}
