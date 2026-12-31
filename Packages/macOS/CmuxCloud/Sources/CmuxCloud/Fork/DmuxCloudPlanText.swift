import Foundation

/// How dmux words the limits of a cmux Cloud plan: what the limit is, without an
/// offer to upgrade, because dmux has no way to do that.
public enum DmuxCloudPlanText {
    /// The access of a free plan to a machine has ended.
    public static var freeAccessExpired: String {
        String(localized: "dmux.cloudPlan.freeAccess.expired", defaultValue: "Free cloud access expired")
    }

    /// Explains the time limit of a free plan.
    public static var freeAccessHelp: String {
        String(
            localized: "dmux.cloudPlan.freeAccess.help",
            defaultValue: "Free plans keep a machine reachable only for a limited time after it is created."
        )
    }

    /// The plan has no machines of this size.
    public static var sizeTooLarge: String {
        String(
            localized: "dmux.cloudPlan.size",
            defaultValue: "This size is larger than your plan includes. Choose a smaller size."
        )
    }

    private static var requiresPro: String {
        String(localized: "cloud.welcome.note.available", defaultValue: "Cloud is available on cmux Pro and Max.")
    }

    /// The service's advice without its offers of a plan. Nil if the service gave
    /// none, or if the client's own advice for `errorCode` fits.
    static func advice(from serverAction: String?, errorCode: String) -> String? {
        guard let serverAction, isOffer(serverAction) else { return serverAction }
        let rest = serverAction.components(separatedBy: "\n").filter { !isOffer($0) }
        if !rest.isEmpty { return rest.joined(separator: "\n") }
        if errorCode == "vm_active_limit_exceeded" {
            // The same code says that every slot is taken, or that the plan has none.
            return serverAction.contains("cmux vm rm") ? nil : requiresPro
        }
        return advice(errorCode: errorCode) ?? String(
            localized: "dmux.cloudPlan.limit.message",
            defaultValue: "The limit comes from the plan of your cmux account. dmux can't change it."
        )
    }

    /// The client's advice for a plan limit, or nil for every other error.
    static func advice(errorCode: String) -> String? {
        switch errorCode {
        case "vm_requires_pro":
            requiresPro
        case "vm_access_requires_pro":
            String(
                localized: "dmux.cloudPlan.access",
                defaultValue: "Reconnecting needs cmux Pro. The machine and its files are kept. To delete it, run `cmux vm rm <id>`."
            )
        case "vm_memory_requires_plan":
            sizeTooLarge
        case "vm_resource_pool_exceeded":
            String(localized: "cloudVM.error.resourcePool.maxAction", defaultValue: "Pause or delete a VM.")
        default:
            nil
        }
    }

    /// Whether `text` sends the reader to cmux's pricing or checkout.
    private static func isOffer(_ text: String) -> Bool {
        text.range(
            of: #"https?://\S*(pricing|billing|checkout)|cmux billing"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }
}
