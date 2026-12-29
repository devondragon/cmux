import SwiftUI

/// Fork: connects the Connect window's model to its view, its forms and its question.
struct RemoteMacConnectRootView: View {
    @Bindable var model: RemoteMacConnectModel
    let onClose: () -> Void

    var body: some View {
        RemoteMacConnectView(
            rows: model.rows,
            hasLoaded: model.hasLoaded,
            pairingsProblem: model.pairingsProblem,
            notices: model.notices,
            isOpening: model.isOpening,
            openingGroup: model.openingGroup,
            selection: Binding { model.selection } set: { model.select($0) },
            onOpen: { id, host in Task { await model.open(workspaceID: id, on: host) } },
            onOpenGroup: { id, host in Task { await model.openGroup(id, on: host) } },
            onConnect: { model.connectSelection() },
            onDisconnect: { model.disconnectSelection() },
            onEditAddress: { model.startEditingAddress() },
            onRemove: { model.askToRemoveSelection() },
            onPair: { model.startPairing() },
            onDismissNotice: { model.dismissNotice($0) }
        )
        .onExitCommand(perform: onClose)
        .sheet(item: Binding { model.pairing } set: { if $0 == nil { model.endPairing() } }) { _ in
            RemoteMacPairingForm(
                // Empty while the sheet closes, because the model has forgotten the code by then.
                draft: Binding { model.pairing ?? RemoteMacPairingDraft() } set: { draft in
                    if model.pairing != nil { model.pairing = draft }
                },
                onCancel: { model.endPairing() },
                onPair: { model.pair() }
            )
        }
        .sheet(item: $model.addressEdit) { draft in
            RemoteMacAddressForm(
                draft: Binding { model.addressEdit ?? draft } set: { draft in
                    if model.addressEdit != nil { model.addressEdit = draft }
                },
                onCancel: { model.addressEdit = nil },
                onSave: { Task { await model.saveAddress() } }
            )
        }
        .confirmationDialog(
            removalQuestion,
            isPresented: Binding { model.removalCandidate != nil } set: { if !$0 { model.removalCandidate = nil } },
            presenting: model.removalCandidate
        ) { row in
            Button(String(localized: "remoteMac.remove.confirm", defaultValue: "Remove"), role: .destructive) {
                Task { await model.remove(row.id) }
            }
            Button(String(localized: "common.cancel", defaultValue: "Cancel"), role: .cancel) {}
        } message: { _ in
            Text(String(
                localized: "remoteMac.remove.help",
                defaultValue: "Its workspaces close on this Mac and stay open on the other one. To connect again, you have to pair again."
            ))
        }
    }

    private var removalQuestion: String {
        guard let row = model.removalCandidate else { return "" }
        return String(
            localized: "remoteMac.remove.question", defaultValue: "Remove \(row.name) (\(row.address))?"
        )
    }
}
