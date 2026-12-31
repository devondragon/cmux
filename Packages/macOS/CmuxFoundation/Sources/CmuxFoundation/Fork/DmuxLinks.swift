public import Foundation

/// The pages of the dmux project, for menus and texts that lead to cmux's
/// pages and inbox in the official app.
public enum DmuxLinks {
    /// The source code.
    public static let repository = URL(string: "https://github.com/devondragon/cmux")!

    /// The repository as `gh` takes it.
    public static let repositoryName = "devondragon/cmux"

    /// How workspace groups work. The file matches dmux only on the fork's branch.
    public static let workspaceGroupsDocs =
        URL(string: "https://github.com/devondragon/cmux/blob/classic/docs/workspace-groups.md")!

    /// Bug reports and feedback.
    public static let issues = URL(string: "https://github.com/devondragon/cmux/issues")!

    /// Downloads and what changed in each release.
    public static let releases = URL(string: "https://github.com/devondragon/cmux/releases")!
}
