import SwiftUI

/// Thin compatibility wrapper forwarding to `Features/Inbox/InboxScreen.swift` until Stack 4
/// removes `AppViewModel` from `RootTabView`.
struct InboxView: View {
    @ObservedObject var viewModel: AppViewModel
    var scrollToTopToken: Int = 0
    let onOpenCapture: () -> Void

    @State private var store: InboxStore

    init(
        viewModel: AppViewModel,
        scrollToTopToken: Int = 0,
        onOpenCapture: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.scrollToTopToken = scrollToTopToken
        self.onOpenCapture = onOpenCapture
        _store = State(
            initialValue: InboxStore(
                service: viewModel.service,
                defaults: viewModel.isScreenshotDemo ? nil : .standard,
                onToast: { [weak viewModel] message, undo in
                    viewModel?.showToast(message, undoAction: undo)
                }
            )
        )
    }

    var body: some View {
        InboxScreen(
            store: store,
            viewModel: viewModel,
            scrollToTopToken: scrollToTopToken,
            onOpenCapture: onOpenCapture
        )
    }
}
