import NotifdexCore
import SafariServices
import SwiftUI
import UIKit

struct TabSelectionCoordinator: Equatable {
    var selectedTab: RootTabView.Tab = .forYou
    var forYouScrollToTopToken: Int = 0
    var inboxScrollToTopToken: Int = 0
    var todayScrollToTopToken: Int = 0

    mutating func select(_ tab: RootTabView.Tab) {
        if tab == selectedTab {
            switch tab {
            case .forYou:
                forYouScrollToTopToken += 1
            case .inbox:
                inboxScrollToTopToken += 1
            case .today:
                todayScrollToTopToken += 1
            case .people:
                break
            }
        }
        selectedTab = tab
    }
}

enum SetupHubSection: String, CaseIterable, Identifiable {
    case capture = "Capture"
    case privacy = "Privacy"
    case sync = "Sync & Status"
    var id: String { rawValue }
}

struct RootTabView: View {
    @Bindable var dependencies: AppDependencies
    @AppStorage("notifdex.ios.hasSeenWelcome") private var hasSeenWelcome = false
    @State private var tabCoordinator: TabSelectionCoordinator
    @State private var activeUtilityDestination: GlobalUtilityDestination?
    @State private var showingWelcome = false

    init(
        dependencies: AppDependencies,
        initialTab: Tab = .forYou,
        initialUtilityDestination: GlobalUtilityDestination? = nil
    ) {
        self.dependencies = dependencies
        _tabCoordinator = State(initialValue: TabSelectionCoordinator(selectedTab: initialTab))
        _activeUtilityDestination = State(initialValue: initialUtilityDestination)
    }

    enum Tab: Hashable, CaseIterable {
        case forYou
        case inbox
        case today
        case people
    }

    private var tabSelection: Binding<Tab> {
        Binding(
            get: { tabCoordinator.selectedTab },
            set: { tabCoordinator.select($0) }
        )
    }

    private var forYouWaitingCount: Int {
        ForYouQueueEngine.partition(dependencies.inboxStore.items).waitingCount
    }

    private var captureSetupIncomplete: Bool {
        GlobalUtilityMenuLayout.isCaptureSetupIncomplete(
            capturedCount: dependencies.settingsStore.stats.totalCount,
            isSyncPaired: dependencies.settingsStore.isSyncPaired,
            inboxItemCount: dependencies.inboxStore.items.count,
            isScreenshotDemo: dependencies.isScreenshotDemo
        )
    }

    private var peopleAlertActions: PersonProfileAlertActions {
        PersonProfileAlertActions(
            canOpenAlertApp: { dependencies.canOpenAlertApp($0) },
            openAlertApp: { dependencies.openAlertApp($0) },
            toggleRead: { dependencies.inboxStore.toggleRead($0) },
            toggleFlag: { dependencies.inboxStore.toggleFlag($0) },
            toggleSaved: { dependencies.inboxStore.toggleSaved($0) },
            makeAlertDetailSheet: { item in
                AnyView(AlertDetailSheet(item: item, dependencies: dependencies))
            }
        )
    }

    var body: some View {
        TabView(selection: tabSelection) {
            ForYouScreen(
                store: dependencies.inboxStore,
                dependencies: dependencies,
                scrollToTopToken: tabCoordinator.forYouScrollToTopToken,
                captureSetupIncomplete: captureSetupIncomplete,
                onOpenUtility: { activeUtilityDestination = $0 },
                onOpenInbox: { tabCoordinator.select(.inbox) }
            )
            .tabItem {
                Label("For You", systemImage: "sparkles")
            }
            .badge(forYouWaitingCount)
            .tag(Tab.forYou)

            InboxScreen(
                store: dependencies.inboxStore,
                dependencies: dependencies,
                scrollToTopToken: tabCoordinator.inboxScrollToTopToken,
                onOpenCapture: { activeUtilityDestination = .captureSetup },
                captureSetupIncomplete: captureSetupIncomplete,
                onOpenUtility: { activeUtilityDestination = $0 }
            )
            .tabItem {
                Label("Inbox", systemImage: "tray.full.fill")
            }
            .tag(Tab.inbox)

            TodayScreen(
                store: dependencies.todayStore,
                dependencies: dependencies,
                scrollToTopToken: tabCoordinator.todayScrollToTopToken,
                captureSetupIncomplete: captureSetupIncomplete,
                onOpenUtility: { activeUtilityDestination = $0 }
            )
            .tabItem {
                Label("Today", systemImage: "calendar.badge.clock")
            }
            .badge(dependencies.todayStore.allFollowUpsCount)
            .tag(Tab.today)

            PeopleDirectoryScreen(
                store: dependencies.peopleStore,
                alertActions: peopleAlertActions,
                archiveRepository: dependencies.archiveRepository,
                replyCoordinator: dependencies.replyCoordinator,
                onToast: { dependencies.showToast($0) },
                captureSetupIncomplete: captureSetupIncomplete,
                onOpenUtility: { activeUtilityDestination = $0 }
            )
            .tabItem {
                Label("People", systemImage: "person.2.fill")
            }
            .tag(Tab.people)
        }
        .tint(NotifdexTheme.prussian)
        .onChange(of: tabCoordinator.selectedTab) { _, activeTab in
            syncActiveStores(for: activeTab)
        }
        .overlay(alignment: .bottom) {
            if let toast = dependencies.toastMessage {
                HStack(spacing: 10) {
                    Button {
                        dependencies.dismissToast()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(NotifdexTheme.celadon)
                            Text(toast)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)

                    if dependencies.toastUndoAction != nil {
                        Button("Undo") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dependencies.performToastUndo()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NotifdexTheme.prussian)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                .padding(.horizontal, 20)
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.28), value: dependencies.toastMessage)
        .onAppear {
            syncActiveStores(for: tabCoordinator.selectedTab)
            evaluateWelcomeSheetIfNeeded()
        }
        .onChange(of: dependencies.inboxStore.hasCompletedInitialLoad) { _, completed in
            if completed {
                evaluateWelcomeSheetIfNeeded()
            }
        }
        .sheet(item: $activeUtilityDestination) { destination in
            GlobalUtilitySheetView(
                destination: $activeUtilityDestination,
                activeDestination: destination,
                dependencies: dependencies,
                onShowWelcome: { showingWelcome = true }
            )
        }
        .sheet(isPresented: $showingWelcome, onDismiss: { hasSeenWelcome = true }) {
            WelcomeOnboardingSheet(
                onInstallShortcut: {
                    hasSeenWelcome = true
                    showingWelcome = false
                    activeUtilityDestination = .captureSetup
                    dependencies.openShortcutInstallLink(afterSheetDismissal: true)
                },
                onSetupCapture: {
                    hasSeenWelcome = true
                    showingWelcome = false
                    activeUtilityDestination = .captureSetup
                },
                onTrySamples: {
                    hasSeenWelcome = true
                    showingWelcome = false
                    tabCoordinator.select(.forYou)
                    dependencies.loadSampleAlerts()
                },
                onWatchWalkthrough: {
                    hasSeenWelcome = true
                    showingWelcome = false
                    activeUtilityDestination = .captureSetup
                    dependencies.openSetupWalkthrough(afterSheetDismissal: true)
                },
                onDismiss: {
                    hasSeenWelcome = true
                    showingWelcome = false
                }
            )
        }
        .sheet(item: $dependencies.safariSheetItem) { item in
            InAppSafariSheet(url: item.url)
                .ignoresSafeArea()
        }
        .sheet(
            item: Binding(
                get: { dependencies.settingsStore.pendingPrivacyPlan },
                set: { dependencies.settingsStore.pendingPrivacyPlan = $0 }
            )
        ) { presentation in
            PrivacyChangePlanSheetContent(
                presentation: presentation,
                onConfirm: { Task { await dependencies.settingsStore.confirmPendingPrivacyPlan() } },
                onCancel: { dependencies.settingsStore.cancelPendingPrivacyPlan() }
            )
        }
    }

    private func evaluateWelcomeSheetIfNeeded() {
        guard !dependencies.isScreenshotDemo,
              !hasSeenWelcome,
              dependencies.inboxStore.hasCompletedInitialLoad,
              dependencies.inboxStore.errorMessage == nil,
              dependencies.inboxStore.items.isEmpty else {
            return
        }
        showingWelcome = true
    }

    private func syncActiveStores(for tab: Tab) {
        dependencies.inboxStore.setActive(tab == .forYou || tab == .inbox)
        dependencies.todayStore.setActive(tab == .today)
        if tab == .people {
            dependencies.peopleStore.observedApps = Array(dependencies.inboxStore.coreAppCounts.keys).sorted()
        }
        dependencies.peopleStore.setActive(tab == .people)
    }
}

private struct GlobalUtilitySheetView: View {
    @Binding var destination: GlobalUtilityDestination?
    let activeDestination: GlobalUtilityDestination
    let dependencies: AppDependencies
    let onShowWelcome: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            switch activeDestination {
            case .notes:
                NotesScreen(
                    store: dependencies.notesStore,
                    onToast: { dependencies.showToast($0) },
                    onDismiss: { dismiss() }
                )
                .task { dependencies.notesStore.setActive(true) }
                .onDisappear { dependencies.notesStore.setActive(false) }

            case .captureSetup:
                NavigationStack {
                    CaptureSetupScreen(
                        store: dependencies.settingsStore,
                        embedded: true,
                        onInstallShortcut: { dependencies.openShortcutInstallLink(afterSheetDismissal: $0) },
                        onWatchWalkthrough: { dependencies.openSetupWalkthrough(afterSheetDismissal: $0) },
                        onOpenShortcuts: { dependencies.openShortcutsAutomations() }
                    )
                    .navigationTitle("Capture Setup")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    }
                }
                .task { dependencies.settingsStore.setActive(true) }
                .onDisappear { dependencies.settingsStore.setActive(false) }

            case .privacy:
                NavigationStack {
                    PrivacyControlScreen(
                        store: dependencies.settingsStore,
                        embedded: true,
                        onOpenCapture: { destination = .captureSetup },
                        onOpenSync: { destination = .settings },
                        onSyncNow: { dependencies.syncNowWithCloudKit() }
                    )
                    .navigationTitle("Privacy")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    }
                }
                .task { dependencies.settingsStore.setActive(true) }
                .onDisappear { dependencies.settingsStore.setActive(false) }

            case .storage:
                NavigationStack {
                    StorageManagementScreen(store: dependencies.settingsStore)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                        }
                }
                .task { dependencies.settingsStore.setActive(true) }
                .onDisappear { dependencies.settingsStore.setActive(false) }

            case .settings:
                NavigationStack {
                    SettingsScreen(
                        store: dependencies.settingsStore,
                        embedded: true,
                        archiveRepository: dependencies.archiveRepository,
                        replyCoordinator: dependencies.replyCoordinator,
                        onToast: { dependencies.showToast($0) },
                        onShowWelcome: {
                            dismiss()
                            onShowWelcome()
                        },
                        onOpenPrivacy: { destination = .privacy },
                        onSyncNow: { dependencies.syncNowWithCloudKit() },
                        onFullResync: { dependencies.syncNowWithCloudKit(fullResync: true) },
                        onLoadSamples: {
                            dismiss()
                            dependencies.loadSampleAlerts()
                        },
                        onRequestEnableSync: { dependencies.settingsStore.requestEnableCloudKitSync() },
                        onRequestSetAutoSync: { dependencies.settingsStore.requestSetAutoSyncEnabled($0) },
                        communitySection: {
                            Section {
                                ForEach(NotifdexCommunityLinks.all) { item in
                                    Link(destination: item.url) {
                                        SettingsCommunityLinkRow(item: item)
                                    }
                                }
                            } header: {
                                Text("Community & Support")
                            } footer: {
                                Text("Optional external channels for questions, bug reports, and product updates.")
                            }
                        }
                    )
                    .navigationTitle("Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    }
                }
                .task { dependencies.settingsStore.setActive(true) }
                .onDisappear { dependencies.settingsStore.setActive(false) }
            }
        }
    }
}

private struct WelcomeOnboardingSheet: View {
    let onInstallShortcut: () -> Void
    let onSetupCapture: () -> Void
    let onTrySamples: () -> Void
    let onWatchWalkthrough: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: "tray.full.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(NotifdexTheme.prussian)
                        Text("Welcome to Notifdex")
                            .font(.title.bold())
                        Text("A local-first notification inbox, follow-up list, and relationship notebook for your iPhone, iPad, and Mac.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        OnboardingFeatureRow(
                            icon: "lock.shield.fill",
                            tint: NotifdexTheme.prussian,
                            title: "Private & Local by Default",
                            detail: "Alerts, People, Today follow-ups, and Notes stay in on-device SQLite—no account logins and no Notifdex servers."
                        )
                        OnboardingFeatureRow(
                            icon: "bolt.badge.automatic.fill",
                            tint: NotifdexTheme.celadon,
                            title: "1-Tap Capture via Apple Shortcuts",
                            detail: "Requires iOS 27 / iPadOS 27 or later. Add Notifdex's pre-wired Notification shortcut, set Automation: ON and Notify: OFF, pick your apps, and enable Allow Running When Locked."
                        )
                        OnboardingFeatureRow(
                            icon: "icloud.fill",
                            tint: NotifdexTheme.sienna,
                            title: "Optional Private iCloud Sync",
                            detail: "Pair with Notifdex for macOS through your own Apple iCloud Private Database. Hidden Mac alerts stay strictly local."
                        )
                    }

                    VStack(spacing: 8) {
                        Button(action: onInstallShortcut) {
                            Label("Add Notifdex Shortcut", systemImage: "plus.app.fill")
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        Button(action: onWatchWalkthrough) {
                            Label("Watch 1-min Setup Video", systemImage: "play.rectangle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Button(action: onSetupCapture) {
                            Label("Set Up Shortcuts & iCloud Sync", systemImage: "bolt.badge.automatic.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Button(action: onTrySamples) {
                            Label("Try Sample Alerts", systemImage: "sparkles")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Button("Explore on My Own", action: onDismiss)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onDismiss)
                }
            }
        }
    }
}

private struct InAppSafariSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

private struct OnboardingFeatureRow: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 28, alignment: .center)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
