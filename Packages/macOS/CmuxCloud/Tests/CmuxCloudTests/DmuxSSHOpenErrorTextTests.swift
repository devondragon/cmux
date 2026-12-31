import CmuxCloud
import CmuxSurfaceCatalogModel
import Foundation
import Testing

/// A failing `cmux ssh` names its own problem, never a Cloud VM.
@Suite struct DmuxSSHOpenErrorTextTests {
    @Test func aMissingClientIsNamed() throws {
        let text = try #require(DmuxSSHOpenErrorText.text(for: CloudMachineLink.LinkError.clientMissing))
        #expect(text.contains("cmux-tui"))
        #expect(!text.contains("Cloud"))
        #expect(!text.contains("cmux vm"))
    }

    @Test(arguments: [
        (CloudDiagnosticFailure.response as Error, "response"),
        (CancellationError() as Error, "cancelled"),
        (CloudMachineLink.LinkError.requestTimedOut as Error, "timeout"),
        (CocoaError(.fileNoSuchFile) as Error, CocoaError(.fileNoSuchFile).localizedDescription),
    ])
    func otherFailuresKeepTheirCause(error: Error, cause: String) throws {
        let text = try #require(DmuxSSHOpenErrorText.text(for: error))
        #expect(text.contains("SSH"))
        #expect(text.contains(cause))
        #expect(!text.contains("Cloud"))
        #expect(!text.contains("cmux vm"))
    }

    @Test func aTimeoutIsNotAboutAVM() {
        #expect(DmuxSSHOpenErrorText.timedOut(seconds: 190).contains("SSH"))
        #expect(DmuxSSHOpenErrorText.timedOut(seconds: 190).contains("190"))
    }

    @Test func diagnosticsOfTheRouteStay() {
        let refused = SSHTuiPreflightError.sshFailed("ssh: connect to host example.invalid port 22: Connection refused\n")
        #expect(DmuxSSHOpenErrorText.text(for: refused)?.contains("Connection refused") == true)
        let exited = CloudMachineLink.LinkError.exited(status: 1, output: "remote bootstrap timed out")
        #expect(DmuxSSHOpenErrorText.text(for: exited)?.contains("remote bootstrap timed out") == true)
    }

    /// The socket wrapper reports these with their own text and error code.
    @Test func errorsWithTheirOwnReportAreLeftAlone() {
        #expect(DmuxSSHOpenErrorText.text(for: SurfaceCatalogError.unsupported("host is required")) == nil)
    }
}
