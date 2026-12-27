import SwiftUI

/// What went wrong with removals, until the user dismisses it.
struct RemoteMacsRemovalMessages: View {
    @Binding var messages: [String]

    var body: some View {
        if !messages.isEmpty {
            HStack(spacing: 0) {
                VStack(spacing: 6) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { RemoteMacsWarning(text: $0.element) }
                }
                Button(String(localized: "settings.remoteMacs.message.dismiss", defaultValue: "OK", bundle: .module)) {
                    messages = []
                }
                .controlSize(.small)
                .padding(.trailing, 14)
            }
            .padding(.vertical, 9)
            SettingsCardDivider()
        }
    }
}
