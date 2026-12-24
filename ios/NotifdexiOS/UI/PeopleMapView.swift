import NotifdexCore
import SwiftUI

/// Compatibility wrapper forwarding `PeopleMapView` to `Features/People/PeopleMapScreen`
/// while preserving `workspacePalette` and zoom helpers for callers until Stack 4.
struct PeopleMapView: View {
    @ObservedObject var viewModel: AppViewModel
    let onOpenProfile: (String) -> Void
    @State private var store: PeopleStore

    static let minZoom: CGFloat = PeopleMapScreen.minZoom
    static let maxZoom: CGFloat = PeopleMapScreen.maxZoom
    static let workspacePalette: [Color] = PeopleMapScreen.workspacePalette

    static func clampedZoom(_ value: CGFloat) -> CGFloat {
        PeopleMapScreen.clampedZoom(value)
    }

    init(viewModel: AppViewModel, onOpenProfile: @escaping (String) -> Void) {
        self.viewModel = viewModel
        self.onOpenProfile = onOpenProfile
        let peopleStore = PeopleStore(
            service: viewModel.service,
            defaults: viewModel.isScreenshotDemo ? nil : .standard,
            isSyncPaired: viewModel.isSyncPaired,
            observedApps: Array(viewModel.coreAppCounts.keys)
        )
        peopleStore.displayMode = .map
        _store = State(initialValue: peopleStore)
    }

    var body: some View {
        PeopleMapScreen(store: store, onOpenProfile: onOpenProfile)
            .task {
                await store.activate()
            }
            .onDisappear {
                store.deactivate()
            }
    }
}
