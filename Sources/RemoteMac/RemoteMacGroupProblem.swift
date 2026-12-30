import CmuxSurfaceCatalogModel
import Foundation

/// Fork: why a host's group, or a part of it, didn't open, in words for the user.
struct RemoteMacGroupProblem {
    /// How many workspaces are named. The rest is only counted, so that the notice stays readable.
    private static let mostNames = 5
    /// The longest name in a sentence. The list above has all of it.
    private static let longestName = 40

    let text: String

    /// Names the workspaces that didn't open.
    ///
    /// - Parameters:
    ///   - failed: Their names, cleaned for display. There is at least one.
    ///   - group: The group's name, cleaned for display.
    ///   - windowLimit: How many workspaces a window can hold, if that is why some didn't open.
    init(failed: [String], of group: String, windowLimit: Int? = nil) {
        let named = Self.name(failed, of: group)
        guard let windowLimit else {
            text = named
            return
        }
        let limit = windowLimit.formatted()
        text = named + "\n" + String(
            localized: "remoteMac.connect.openGroup.failed.windowFull",
            defaultValue: "The window can't hold any more workspaces. The limit is \(limit)."
        )
    }

    private static func name(_ failed: [String], of group: String) -> String {
        let group = Self.shorten(group)
        let names = failed.prefix(Self.mostNames).map(Self.shorten)
        guard failed.count > 1 else {
            return String(
                localized: "remoteMac.connect.openGroup.failed.one",
                defaultValue: "\(names.first ?? "") of \(group) couldn't be opened."
            )
        }
        let unnamed = failed.count - names.count
        let more = unnamed == 0 ? [] : [String(
            localized: "remoteMac.connect.openGroup.failed.more", defaultValue: "\(unnamed) more"
        )]
        // The narrow form has only commas in English, and what the language uses elsewhere.
        let list = (names + more).formatted(.list(type: .and, width: .narrow))
        return String(
            localized: "remoteMac.connect.openGroup.failed.other",
            defaultValue: "\(failed.count) workspaces of \(group) couldn't be opened: \(list)."
        )
    }

    /// Explains why nothing of the group opened, or returns nil when the reason isn't the group.
    init?(_ error: any Error, group: String) {
        let group = Self.shorten(group)
        switch error {
        case RemoteMacGroupError.openElsewhere:
            text = String(
                localized: "remoteMac.connect.openGroup.openElsewhere",
                defaultValue: "The workspaces of \(group) are already open in other windows or groups. Close them there, then open \(group) again."
            )
        case SurfaceCatalogError.nothingToOpen:
            text = String(
                localized: "remoteMac.connect.openGroup.noTerminals",
                defaultValue: "No workspace of \(group) has a terminal, so there is nothing to open."
            )
        case SavedWorkspaceGroupError.tooManyWorkspaces(let limit):
            let limit = limit.formatted()
            text = String(
                localized: "remoteMac.connect.openGroup.windowFull",
                defaultValue: "The window can't hold any more workspaces. The limit is \(limit). Close some of them, then open \(group) again."
            )
        case SavedWorkspaceGroupError.alreadyInProgress:
            text = SavedWorkspaceGroupMessage.inProgressText
        default:
            return nil
        }
    }

    private static func shorten(_ name: String) -> String {
        name.count > longestName ? name.prefix(longestName - 1) + "…" : name
    }
}
