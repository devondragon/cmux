import CmuxCloud
import Foundation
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

    /// Answers of the service with an offer in their advice, and what dmux keeps of it.
    @Test(arguments: [
        ("vm_access_requires_pro", "Upgrade to Pro at https://cmux.com/pricing to reconnect vm-1, or delete it with `cmux vm rm vm-1`.", "cmux vm rm"),
        ("vm_active_limit_exceeded", "Upgrade to cmux Pro at https://cmux.com/pricing for more active machines, or free a slot with `cmux vm rm <id>`.", "cmux vm rm"),
        ("vm_active_limit_exceeded", "Subscribe to cmux Pro at https://cmux.com/pricing to get access to Cloud VMs.", "cmux Pro"),
        ("vm_active_limit_exceeded", "cmux vm pause <id>\ncmux billing checkout --plan pro", "cmux vm pause <id>"),
        ("vm_memory_requires_plan", "cmux billing checkout --plan pro\ncmux vm new --size 8g\nhttps://cmux.com/api/billing/checkout?plan=pro", "cmux vm new --size 8g"),
        ("vm_hours_limit_reached", "cmux billing checkout --plan pro", "plan"),
        ("vm_some_new_limit", "See http://localhost:3000/pricing.", "plan"),
    ])
    func offersAreLeftOutOfTheAdvice(errorCode: String, action: String, kept: String) throws {
        let body = try #require(String(
            data: JSONSerialization.data(withJSONObject: ["error": errorCode, "message": "No.", "action": action]),
            encoding: .utf8
        ))
        let text = formattedCloudVMHTTPError(status: 402, body: body, isDmux: true)
        #expect(!text.contains("://"))
        #expect(!text.contains("cmux billing"))
        #expect(!text.contains("contact support"))
        #expect(try #require(text.components(separatedBy: "What to do:").last).contains(kept))
        #expect(formattedCloudVMHTTPError(status: 402, body: body, isDmux: false).contains(action.components(separatedBy: "\n")[0]))
    }

    @Test func otherAdviceStays() {
        let body = #"{"error":"vm_not_found","action":"Read https://cmux.com/docs/cloud first."}"#
        #expect(formattedCloudVMHTTPError(status: 404, body: body, isDmux: true).contains("https://cmux.com/docs/cloud"))
    }

    /// The service can send its own advice, with a link.
    @Test func adviceOfTheServiceAboutPlansIsReplacedInDmux() {
        let body = #"{"error":"vm_requires_pro","action":"Upgrade at https://cmux.com/pricing"}"#
        #expect(!formattedCloudVMHTTPError(status: 402, body: body, isDmux: true).contains("://"))
        #expect(formattedCloudVMHTTPError(status: 402, body: body, isDmux: false).contains("https://cmux.com/pricing"))
    }
}
