/// Fork: why nothing opened, when no error of a workspace or of the connection says it.
enum RemoteMacGroupError: Error, Equatable {
    /// The user closed the workspace, its group or its window while it was opening. They know why it isn't there.
    case closedHere
    /// Every workspace with a terminal is open here already, in another window or in another group.
    case openElsewhere
}
