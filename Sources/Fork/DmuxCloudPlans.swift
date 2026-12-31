import AppKit
import CmuxFoundation

/// cmux's paid plans in dmux. dmux doesn't sell them and has no buttons for them,
/// but an account that has one can use cmux Cloud.
enum DmuxCloudPlans {
    /// Whether the app may offer a plan. False in dmux.
    static var areOffered: Bool { !DmuxIdentity.isRunningApp }

    /// Says that the plan is the obstacle, in place of a pricing page.
    @MainActor
    static func showLimitNotice() {
        let alert = NSAlert()
        alert.messageText = String(
            localized: "dmux.cloudPlan.limit.title",
            defaultValue: "Your cmux plan doesn't allow this"
        )
        alert.informativeText = String(
            localized: "dmux.cloudPlan.limit.message",
            defaultValue: "The limit comes from the plan of your cmux account. dmux can't change it."
        )
        alert.runModal()
    }
}
