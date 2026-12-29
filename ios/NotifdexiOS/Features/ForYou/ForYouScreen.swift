import NotifdexCore
import SwiftUI
import UIKit

struct ForYouScreen: View {
    private static let topAnchorID = "for-you-top-anchor"

    @Bindable var store: InboxStore
    let dependencies: AppDependencies
    var scrollToTopToken: Int = 0
    let captureSetupIncomplete: Bool
    let onOpenUtility: (GlobalUtilityDestination) -> Void
    let onOpenInbox: () -> Void

    @AppStorage("notifdex.ios.forYou.dismissedCaptureBanner") private var dismissedCaptureBanner = false
    @State private var inspectedItem: HybridInboxItem?

    private var partition: ForYouQueuePartition {
        ForYouQueueEngine.partition(store.items)
    }

    private var waitingSubtitle: String {
        switch partition.waitingCount {
        case 0:
            return "All caught up"
        case 1:
            return "1 waiting on you"
        default:
            return "\(partition.waitingCount) waiting on you"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        headerSection
                            .id(Self.topAnchorID)

                        if captureSetupIncomplete && !dismissedCaptureBanner {
                            captureStatusBanner
                        }

                        if partition.waitingItems.isEmpty {
                            emptyOrLoadingSection
                        } else {
                            ForEach(partition.waitingItems) { item in
                                ForYouThreadCard(
                                    item: item,
                                    dependencies: dependencies,
                                    onInspect: { inspectedItem = item },
                                    onSkip: { skipItem(item) },
                                    onAddToToday: { addToToday(item) },
                                    onHide: { hideItem(item) },
                                    onOpenInInbox: onOpenInbox
                                )
                            }
                        }

                        if !store.items.isEmpty || partition.quietCount > 0 {
                            quietFooterRow
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .background(Color(.systemGroupedBackground))
                .refreshable {
                    await store.reloadAsync()
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    withAnimation(.snappy(duration: 0.24)) {
                        proxy.scrollTo(Self.topAnchorID, anchor: .top)
                    }
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if dependencies.settingsStore.settings.paused {
                    ToolbarItem(placement: .topBarLeading) {
                        Label("Paused", systemImage: "pause.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.sienna)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            store.reload()
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }

                        GlobalUtilityMenuSections(
                            captureSetupIncomplete: captureSetupIncomplete,
                            onSelect: onOpenUtility
                        )
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("For You options")
                    }
                }
            }
            .sheet(item: $inspectedItem) { item in
                AlertDetailSheet(item: item, dependencies: dependencies)
            }
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("For You")
                .font(.largeTitle.bold())
                .foregroundStyle(.primary)
            Text(waitingSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private var captureStatusBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bolt.badge.automatic.fill")
                .font(.title3)
                .foregroundStyle(NotifdexTheme.sienna)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("Finish setting up capture")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Connect the iOS Shortcuts automation or iCloud Sync so incoming messages appear here automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button("Set Up Capture") {
                        onOpenUtility(.captureSetup)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(NotifdexTheme.prussian)
                    .controlSize(.small)

                    Button("Try Samples") {
                        dependencies.loadSampleAlerts()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    dismissedCaptureBanner = true
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss capture setup banner")
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(NotifdexTheme.sienna.opacity(0.28), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var emptyOrLoadingSection: some View {
        switch InitialLoadEmptyState.resolve(
            hasCompletedInitialLoad: store.hasCompletedInitialLoad,
            errorMessage: store.errorMessage
        ) {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text("Loading your threads…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 56)

        case .error(let message):
            ContentUnavailableView {
                Label("Couldn't Load Threads", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") {
                    store.reload()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.vertical, 24)

        case .empty:
            ContentUnavailableView {
                Label("Nothing Waiting on You", systemImage: "checkmark.circle")
            } description: {
                if store.items.isEmpty {
                    Text("Incoming messages that need a reply will show up here with an on-device draft ready to review.")
                } else {
                    Text("You're caught up on active threads. Automated and already-read alerts remain available in Inbox.")
                }
            } actions: {
                if store.items.isEmpty {
                    VStack(spacing: 10) {
                        Button("Set Up Capture") {
                            onOpenUtility(.captureSetup)
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Try Sample Alerts") {
                            dependencies.loadSampleAlerts()
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    Button("Open Inbox", action: onOpenInbox)
                        .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 24)
        }
    }

    private var quietFooterRow: some View {
        Button(action: onOpenInbox) {
            HStack(spacing: 10) {
                Image(systemName: "tray.full")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        partition.quietCount > 0
                            ? "\(partition.quietCount) quiet or automated \(partition.quietCount == 1 ? "alert" : "alerts")"
                            : "View full Inbox"
                    )
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    Text("Open Inbox to browse all captured notifications")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    // MARK: - Actions

    private func skipItem(_ item: HybridInboxItem) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        store.setRead([item.primary.id], read: true)
    }

    private func addToToday(_ item: HybridInboxItem) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let dueDate = Calendar.current.date(byAdding: .hour, value: 4, to: Date()) ?? Date()
        store.scheduleFollowUp(item.primary, dueDate: dueDate)
    }

    private func hideItem(_ item: HybridInboxItem) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        store.hideAlert(item.primary)
    }
}
