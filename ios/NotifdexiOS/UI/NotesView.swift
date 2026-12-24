import NotifdexCore
import SwiftUI

/// Compatibility wrapper forwarding to `Features/Notes/NotesScreen` until Phase 4 wires `AppDependencies`.
struct NotesView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var store: NotesStore

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _store = State(initialValue: NotesStore(service: viewModel.service))
    }

    var body: some View {
        NotesScreen(
            store: store,
            onToast: { viewModel.showToast($0) }
        )
    }
}
