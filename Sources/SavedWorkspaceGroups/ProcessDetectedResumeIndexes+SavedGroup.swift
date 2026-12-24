extension ProcessDetectedResumeIndexes {
    /// Whether the search for agents finished in time. If not, the indexes hold
    /// what was known before, which can be about an earlier session.
    var isFromFreshSearch: Bool { surfaceResumeBindingIndex.isAvailable }
}
