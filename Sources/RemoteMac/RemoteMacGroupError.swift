/// Fork: why Open Group opened nothing, when no error of a workspace says it.
enum RemoteMacGroupError: Error, Equatable {
    /// Every workspace with a terminal is open here already, in another window or in another group.
    case openElsewhere
}
