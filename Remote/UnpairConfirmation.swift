import RigClient
import SwiftUI

extension View {
    /// Asks before removing a Mac, which can't be undone from the phone: it forgets that pairing and its answers not
    /// yet confirmed. An alert, not a confirmation dialog: iOS 26 draws a dialog without its Cancel.
    func unpairConfirmation(
        _ session: RemoteSession?, isPresented: Binding<Bool>, _ kind: UnpairWording.Kind
    ) -> some View {
        modifier(UnpairConfirmation(session: session, isPresented: isPresented, kind: kind))
    }
}

private struct UnpairConfirmation: ViewModifier {
    @Environment(PairedMacs.self) private var macs
    var session: RemoteSession?
    @Binding var isPresented: Bool
    var kind: UnpairWording.Kind

    func body(content: Content) -> some View {
        let words = UnpairWording(kind, mac: session?.macName ?? "", unsent: session?.unsentAnswers ?? 0)
        return content.alert(words.title, isPresented: $isPresented) {
            Button("Cancel", role: .cancel) {}
            Button(words.confirm, role: .destructive) { if let session { macs.remove(session) } }
        } message: {
            Text(words.message)
        }
    }
}
