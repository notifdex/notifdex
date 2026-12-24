import NotifdexCore
import SwiftUI

/// Compatibility wrapper forwarding `IOSAppleContactsSyncSheet` and `IOSMergePersonSheet`
/// to `Features/People/AppleContactsSyncViews` until Stack 4 wires `AppDependencies`.
struct IOSAppleContactsSyncSheet: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var store: PeopleStore

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        let peopleStore = PeopleStore(
            service: viewModel.service,
            defaults: viewModel.isScreenshotDemo ? nil : .standard,
            isSyncPaired: viewModel.isSyncPaired,
            observedApps: Array(viewModel.coreAppCounts.keys)
        )
        peopleStore.people = viewModel.people
        peopleStore.identitiesByPerson = viewModel.identitiesByPerson
        peopleStore.frequentUnlinkedSenders = viewModel.frequentUnlinkedSenders
        peopleStore.appleContactsSyncStatus = viewModel.appleContactsSyncStatus
        _store = State(initialValue: peopleStore)
    }

    var body: some View {
        AppleContactsSyncSheetView(store: store)
    }
}

struct IOSMergePersonSheet: View {
    let sourcePerson: PersonRecord
    @ObservedObject var viewModel: AppViewModel
    var onMerged: (String) -> Void
    @State private var store: PeopleStore

    init(
        sourcePerson: PersonRecord,
        viewModel: AppViewModel,
        onMerged: @escaping (String) -> Void
    ) {
        self.sourcePerson = sourcePerson
        self.viewModel = viewModel
        self.onMerged = onMerged
        let peopleStore = PeopleStore(
            service: viewModel.service,
            defaults: viewModel.isScreenshotDemo ? nil : .standard,
            isSyncPaired: viewModel.isSyncPaired,
            observedApps: Array(viewModel.coreAppCounts.keys)
        )
        peopleStore.people = viewModel.people
        _store = State(initialValue: peopleStore)
    }

    var body: some View {
        MergePersonSheetView(
            sourcePerson: sourcePerson,
            store: store,
            onMerged: onMerged
        )
    }
}
