import Foundation

/// What to do about a plan limit of cmux Cloud, for dmux: the same advice as in
/// cmux, without the link to its checkout. Nil for every other error.
func dmuxCloudVMPlanAction(errorCode: String) -> String? {
    switch errorCode {
    case "vm_requires_pro":
        String(localized: "cloud.welcome.note.available", defaultValue: "Cloud is available on cmux Pro and Max.")
    case "vm_memory_requires_plan":
        String(
            localized: "cloud.operation.failure.memoryRequiresPlan",
            defaultValue: "This size is larger than your plan includes. Choose a smaller size, or upgrade the plan."
        )
    case "vm_resource_pool_exceeded":
        String(localized: "cloudVM.error.resourcePool.maxAction", defaultValue: "Pause or delete a VM.")
    default:
        nil
    }
}
