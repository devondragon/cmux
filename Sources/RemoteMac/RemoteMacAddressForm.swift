import SwiftUI

/// Fork: changes where to reach a paired host.
struct RemoteMacAddressForm: View {
    @Binding var draft: RemoteMacAddressDraft
    let onCancel: () -> Void
    let onSave: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: String(
                localized: "remoteMac.address.title", defaultValue: "Address of \(draft.name) (\(draft.currentAddress))"
            ))
            .font(.headline)
            .lineLimit(2)
            Text(String(
                localized: "remoteMac.address.help",
                defaultValue: "You don't have to pair again. The Mac at the new address still has to prove that it is the one you paired with."
            ))
            .fixedSize(horizontal: false, vertical: true)
            TextField(
                String(localized: "remoteMac.form.address", defaultValue: "Address"),
                text: $draft.address, prompt: Text(verbatim: "studio.local")
            )
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .disabled(draft.isSaving)
            .focused($isFocused)
            if let problem = draft.problem { RemoteMacConnectWarning(text: problem) }
            HStack(spacing: 8) {
                Spacer()
                Button(String(localized: "common.cancel", defaultValue: "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "remoteMac.address.save", defaultValue: "Save"), action: onSave)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.isSaving)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { isFocused = true }
    }
}
