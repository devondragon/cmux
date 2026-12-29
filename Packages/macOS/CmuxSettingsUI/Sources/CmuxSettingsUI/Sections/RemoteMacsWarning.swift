import CmuxFoundation
import SwiftUI

/// A problem that the user should know about, inside a ``SettingsCard``.
struct RemoteMacsWarning: View {
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .cmuxFont(.caption)
        .textSelection(.enabled)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
