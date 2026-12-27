import SwiftUI

/// What went wrong with removals, until the user dismisses it.
struct RemoteMacsRemovalMessages: View {
    let notices: [RemoteMacsSettingsSnapshot.Notice]
    let dismiss: (UUID) -> Void

    var body: some View {
        if !notices.isEmpty {
            HStack(spacing: 0) {
                VStack(spacing: 6) {
                    ForEach(notices) { RemoteMacsWarning(text: $0.text) }
                }
                Button(String(localized: "settings.remoteMacs.message.dismiss", defaultValue: "OK", bundle: .module)) {
                    for notice in notices { dismiss(notice.id) }
                }
                .controlSize(.small)
                .padding(.trailing, 14)
            }
            .padding(.vertical, 9)
            SettingsCardDivider()
        }
    }
}
