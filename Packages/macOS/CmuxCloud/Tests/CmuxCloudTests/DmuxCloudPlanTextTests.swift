import CmuxCloud
import Testing

/// dmux explains a plan limit of cmux Cloud, and never links to cmux's checkout.
@Suite struct DmuxCloudPlanTextTests {
    @Test(arguments: ["vm_requires_pro", "vm_memory_requires_plan", "vm_resource_pool_exceeded"])
    func planLimitsHaveNoLinkInDmux(errorCode: String) {
        for plan in ["pro", "max"] {
            let response = ["upgradePlanId": plan]
            let text = defaultCloudVMAction(status: 402, errorCode: errorCode, response: response, isDmux: true)
            #expect(!text.isEmpty)
            #expect(!text.contains("://"))
        }
        let upstream = defaultCloudVMAction(
            status: 402, errorCode: errorCode, response: ["upgradePlanId": "max"], isDmux: false
        )
        #expect(upstream.contains("://"))
    }

    /// The service can send its own advice, with a link.
    @Test func adviceOfTheServiceAboutPlansIsReplacedInDmux() {
        let body = #"{"error":"vm_requires_pro","action":"Upgrade at https://cmux.com/pricing"}"#
        #expect(!formattedCloudVMHTTPError(status: 402, body: body, isDmux: true).contains("://"))
        #expect(formattedCloudVMHTTPError(status: 402, body: body, isDmux: false).contains("https://cmux.com/pricing"))
    }
}
