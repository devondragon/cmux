import SwiftUI

/// Fork: a problem in the Connect window or one of its forms.
struct RemoteMacConnectWarning: View {
    let text: String
    /// Whether VoiceOver reads it when it appears.
    var isAnnounced = true

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: text, initial: true) { _, text in
            guard isAnnounced else { return }
            var announcement = AttributedString(text)
            announcement.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(announcement).post()
        }
    }
}
