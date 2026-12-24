import NotifdexCore
import SwiftUI

/// Compatibility wrapper forwarding `PeopleView` to `Features/People/PeopleDirectoryScreen`
/// and `Features/People/PersonProfileView` until Stack 4 wires `AppDependencies`.
///
/// Forwarded surfaces (Phase 3B, #403):
/// - Directory (`PeopleDirectoryScreen`): `peopleEmptyOnboardingSection`, "Sync Apple Contacts",
///   replaces `viewModel.peopleDirectorySections` and `viewModel.quickAddFrequentSender(_:)`.
/// - Profile (`PersonProfileView`): `profileHeroSection`, "Synced from Apple Contacts",
///   "Unlink from Apple Contacts", "Merge with another person…".
struct PeopleView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var store: PeopleStore

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _store = State(initialValue: PeopleStore(
            service: viewModel.service,
            defaults: viewModel.isScreenshotDemo ? nil : .standard,
            isSyncPaired: viewModel.isSyncPaired,
            observedApps: Array(viewModel.coreAppCounts.keys)
        ))
    }

    var body: some View {
        PeopleDirectoryScreen(
            store: store,
            alertActions: PersonProfileAlertActions(
                canOpenAlertApp: { app in viewModel.canOpenAlertApp(app) },
                openAlertApp: { app in viewModel.openAlertApp(app) },
                toggleRead: { entry in viewModel.toggleRead(entry) },
                toggleFlag: { entry in viewModel.toggleFlag(entry) },
                toggleSaved: { entry in viewModel.toggleSaved(entry) },
                makeAlertDetailSheet: { item in
                    AnyView(HybridNotificationDetailSheet(item: item, viewModel: viewModel))
                }
            )
        )
        .onChange(of: viewModel.isSyncPaired) { _, paired in
            store.isSyncPaired = paired
        }
        .onChange(of: viewModel.coreAppCounts) { _, counts in
            store.observedApps = Array(counts.keys)
        }
        .onChange(of: store.toastMessage) { _, message in
            if let message {
                viewModel.showToast(message)
                store.toastMessage = nil
            }
        }
    }
}

struct PersonWorkspacesSheet: View {
    let personID: String
    let personName: String
    @ObservedObject var viewModel: AppViewModel
    @State private var store: PeopleStore

    init(personID: String, personName: String, viewModel: AppViewModel) {
        self.personID = personID
        self.personName = personName
        self.viewModel = viewModel
        let peopleStore = PeopleStore(
            service: viewModel.service,
            defaults: viewModel.isScreenshotDemo ? nil : .standard,
            isSyncPaired: viewModel.isSyncPaired,
            observedApps: Array(viewModel.coreAppCounts.keys)
        )
        peopleStore.workspaces = viewModel.workspaces
        peopleStore.workspaceIDsByPerson = viewModel.workspaceIDsByPerson
        _store = State(initialValue: peopleStore)
    }

    var body: some View {
        PersonWorkspacesSheetView(
            personID: personID,
            personName: personName,
            store: store
        )
    }
}

struct NewPersonSheet: View {
    @ObservedObject var viewModel: AppViewModel
    var linkingEntry: InboxEntry? = nil
    var initialWorkspaceIDs: Set<String> = []
    var onCreated: (() -> Void)? = nil
    @State private var store: PeopleStore

    init(
        viewModel: AppViewModel,
        linkingEntry: InboxEntry? = nil,
        initialWorkspaceIDs: Set<String> = [],
        onCreated: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.linkingEntry = linkingEntry
        self.initialWorkspaceIDs = initialWorkspaceIDs
        self.onCreated = onCreated
        let peopleStore = PeopleStore(
            service: viewModel.service,
            defaults: viewModel.isScreenshotDemo ? nil : .standard,
            isSyncPaired: viewModel.isSyncPaired,
            observedApps: Array(viewModel.coreAppCounts.keys)
        )
        peopleStore.workspaces = viewModel.workspaces
        _store = State(initialValue: peopleStore)
    }

    var body: some View {
        NewPersonSheetView(
            store: store,
            linkingEntry: linkingEntry,
            initialWorkspaceIDs: initialWorkspaceIDs,
            onCreated: onCreated
        )
    }
}
