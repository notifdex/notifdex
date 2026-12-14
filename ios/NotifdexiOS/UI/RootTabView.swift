import SafariServices
import SwiftUI
import UIKit

struct TabSelectionCoordinator: Equatable {
    var selectedTab: RootTabView.Tab = .inbox
    var inboxScrollToTopToken: Int = 0

    mutating func select(_ tab: RootTabView.Tab) {
        if tab == selectedTab, tab == .inbox {
            inboxScrollToTopToken += 1
        }
        selectedTab = tab
    }
}

enum SetupHubSection: String, CaseIterable, Identifiable {
    case capture = "Capture"
    case sync = "Sync & Status"
    var id: String { rawValue }
}

struct RootTabView: View {
    @ObservedObject var viewModel: AppViewModel
    @AppStorage("notifdex.ios.hasSeenWelcome") private var hasSeenWelcome = false
    @State private var tabCoordinator: TabSelectionCoordinator
    @State private var showingWelcome = false
    private let initialSetupSection: SetupHubSection

    init(
        viewModel: AppViewModel,
        initialTab: Tab = .inbox,
        initialSetupSection: SetupHubSection = .capture
    ) {
        self.viewModel = viewModel
        _tabCoordinator = State(initialValue: TabSelectionCoordinator(selectedTab: initialTab))
        self.initialSetupSection = initialSetupSection
    }

    enum Tab: Hashable {
        case inbox
        case today
        case people
        case notes
        case setup
    }

    private var tabSelection: Binding<Tab> {
        Binding(
            get: { tabCoordinator.selectedTab },
            set: { tabCoordinator.select($0) }
        )
    }

    var body: some View {
        TabView(selection: tabSelection) {
            InboxView(
                viewModel: viewModel,
                scrollToTopToken: tabCoordinator.inboxScrollToTopToken,
                onOpenCapture: { tabCoordinator.select(.setup) }
            )
                .tabItem {
                    Label("Inbox", systemImage: "tray.full.fill")
                }
                .tag(Tab.inbox)

            TodayView(viewModel: viewModel)
                .tabItem {
                    Label("Today", systemImage: "calendar.badge.clock")
                }
                .badge(viewModel.followUps.count)
                .tag(Tab.today)

            PeopleView(viewModel: viewModel)
                .tabItem {
                    Label("People", systemImage: "person.2.fill")
                }
                .tag(Tab.people)

            NotesView(viewModel: viewModel)
                .tabItem {
                    Label("Notes", systemImage: "note.text")
                }
                .tag(Tab.notes)

            SetupHubView(
                viewModel: viewModel,
                initialSection: initialSetupSection,
                onShowWelcome: { showingWelcome = true }
            )
                .tabItem {
                    Label("Setup", systemImage: "bolt.badge.automatic.fill")
                }
                .tag(Tab.setup)
        }
        .tint(NotifdexTheme.prussian)
        .overlay(alignment: .bottom) {
            if let toast = viewModel.toastMessage {
                HStack(spacing: 10) {
                    Button {
                        viewModel.dismissToast()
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

                    if viewModel.toastUndoAction != nil {
                        Button("Undo") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.performToastUndo()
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
        .animation(.snappy(duration: 0.28), value: viewModel.toastMessage)
        .onAppear {
            if !viewModel.isScreenshotDemo && !hasSeenWelcome && viewModel.stats.totalCount == 0 {
                showingWelcome = true
            }
        }
        .sheet(isPresented: $showingWelcome, onDismiss: { hasSeenWelcome = true }) {
            WelcomeOnboardingSheet(
                onInstallShortcut: {
                    hasSeenWelcome = true
                    showingWelcome = false
                    tabCoordinator.select(.setup)
                    viewModel.openShortcutInstallLink(afterSheetDismissal: true)
                },
                onSetupCapture: {
                    hasSeenWelcome = true
                    showingWelcome = false
                    tabCoordinator.select(.setup)
                },
                onTrySamples: {
                    hasSeenWelcome = true
                    showingWelcome = false
                    tabCoordinator.select(.inbox)
                    viewModel.loadSampleAlerts()
                },
                onWatchWalkthrough: {
                    hasSeenWelcome = true
                    showingWelcome = false
                    tabCoordinator.select(.setup)
                    viewModel.openSetupWalkthrough(afterSheetDismissal: true)
                },
                onDismiss: {
                    hasSeenWelcome = true
                    showingWelcome = false
                }
            )
        }
        .sheet(item: $viewModel.safariSheetItem) { item in
            InAppSafariSheet(url: item.url)
                .ignoresSafeArea()
        }
    }
}

private struct SetupHubView: View {
    @ObservedObject var viewModel: AppViewModel
    let onShowWelcome: () -> Void
    @State private var section: SetupHubSection
    @Namespace private var sectionIndicatorNamespace

    init(
        viewModel: AppViewModel,
        initialSection: SetupHubSection = .capture,
        onShowWelcome: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.onShowWelcome = onShowWelcome
        _section = State(initialValue: initialSection)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    ForEach(SetupHubSection.allCases) { item in
                        let isSelected = section == item
                        Button {
                            guard section != item else { return }
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                section = item
                            }
                        } label: {
                            Text(item.rawValue)
                                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(Color(.systemBackground).opacity(0.88))
                                            .overlay(
                                                Capsule()
                                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                            )
                                            .shadow(color: .black.opacity(0.10), radius: 4, y: 1.5)
                                            .matchedGeometryEffect(id: "setup-section-pill", in: sectionIndicatorNamespace)
                                    }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(3)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if section == .capture {
                    CaptureSetupView(viewModel: viewModel, embedded: true)
                } else {
                    SettingsView(viewModel: viewModel, embedded: true, onShowWelcome: onShowWelcome)
                }
            }
            .navigationTitle(section == .capture ? "Capture" : "Sync & Status")
            .navigationBarTitleDisplayMode(.inline)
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
