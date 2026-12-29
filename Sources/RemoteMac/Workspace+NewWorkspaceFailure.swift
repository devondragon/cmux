import CmuxSurfaceCatalogModel
import Foundation

extension Workspace {
    /// Fork: says in this workspace why New Workspace made none in a followed group, or didn't open it.
    ///
    /// - Parameter hostID: The group's host, as in its record.
    func showNewWorkspaceFailure(_ error: RemoteMacGroupWorkspaceError, hostID: String) {
        let requestID = cloudPaneCreationFailureStore.beginRequest()
        cloudPaneCreationFailureStore.present(
            machine: .device(SurfaceDeviceInstanceID(deviceID: hostID, tag: "")), error: error, requestID: requestID,
            title: error.madeNothing
                ? String(localized: "applescript.error.failedToCreateWorkspace", defaultValue: "Failed to create workspace.")
                : String(localized: "menu.file.newWorkspace", defaultValue: "New Workspace"),
            recoveryText: "", detail: error.errorDescription, sourcePanelID: focusedPanelId,
            isAboutWorkspace: true
        )
    }
}
