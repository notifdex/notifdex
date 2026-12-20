#if os(macOS)
import AppKit
import NotifdexCore
import SwiftUI

enum MenuBarPopoverTab: String, CaseIterable, Identifiable {
    case feed = "Feed"
    case pulse = "Pulse"

    var id: Self { self }
}

enum MenuBarFeedFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unread = "Unread"
    case people = "People"

    var id: Self { self }
}

@MainActor
final class MenuBarPopoverUIState: ObservableObject {
    @Published var activeTab: MenuBarPopoverTab = .feed
    @Published var feedFilter: MenuBarFeedFilter = .all
    @Published var hoveredAlertID: Int64?
}

@MainActor
struct MenuBarPopoverView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var appearance: AppearanceSettings
    @ObservedObject var uiState: MenuBarPopoverUIState
    let onShowMoreMenu: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var dark: Bool { colorScheme == .dark }
    private var tokens: ThemeTokens { ThemeTokens(theme: appearance.colorTheme, dark: dark) }
    private var maskPreviews: Bool { appearance.menuBarHidePreviews }
    private var visibility: MenuBarHealthVisibility { model.menuBarHealthVisibility }
    private var canMarkAllRead: Bool {
        model.state.ready && model.menuBarCounts.unread > 0 && !model.menuBarBusy
    }
    private var markAllReadHelpText: String {
        guard model.menuBarCounts.unread > 0 else {
            return "No unread notifications"
        }
        if maskPreviews {
            return "Mark All Read"
        }
        return "Mark All Read (\(model.menuBarCounts.unread) unread)"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(tokens.hairline)
            scopeStrip
            Divider().overlay(tokens.hairline)
            if let banner = degradedBannerInfo {
                degradedBanner(banner)
            }
            if let update = model.visibleAvailableUpdate {
                updateAvailableBanner(update)
            }
            if uiState.activeTab == .feed {
                feedSection
            } else {
                pulseSection
            }
            Divider().overlay(tokens.hairline)
            footerBar
        }
        .frame(width: 356)
        .background(dark ? Color(nsColor: .windowBackgroundColor).opacity(0.65) : Color(nsColor: .windowBackgroundColor).opacity(0.75))
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(nsImage: AppIconCatalog.menuBarImage(style: appearance.menuBarIconStyle))
                    .renderingMode(appearance.menuBarIconStyle == .monochrome ? .template : .original)
                    .resizable()
                    .frame(width: 15, height: 15)
                Text("Notifdex")
                    .font(.system(size: 12.5, weight: .semibold))
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                ForEach(MenuBarPopoverTab.allCases) { tab in
                    let active = uiState.activeTab == tab
                    Button {
                        uiState.activeTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.primary : Color.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background {
                                if active {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(dark ? Color.white.opacity(0.14) : Color.white.opacity(0.9))
                                        .shadow(color: Color.black.opacity(dark ? 0.2 : 0.08), radius: 1, y: 0.5)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(dark ? Color.white.opacity(0.07) : Color.black.opacity(0.055))
            )

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button {
                    model.markAllMenuBarRead()
                } label: {
                    Image(systemName: "envelope.open")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(canMarkAllRead ? tokens.accent : Color.secondary.opacity(0.45))
                        .frame(width: 24, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(dark ? Color.white.opacity(0.07) : Color.black.opacity(0.055))
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canMarkAllRead)
                .accessibilityLabel("Mark All Read")
                .help(markAllReadHelpText)

                Button {
                    model.openFromMenuBar(.inbox(unreadOnly: false, app: nil))
                } label: {
                    HStack(spacing: 3) {
                        Text("Open")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(tokens.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(tokens.accent.opacity(0.16))
                    )
                }
                .buttonStyle(.plain)
                .help("Open App Center (⌘O)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Scope Strip

    private var scopeStrip: some View {
        let counts = model.menuBarCounts
        return HStack(spacing: 8) {
            scopePill(
                count: counts.unread,
                label: "Unread",
                highlight: counts.unread > 0
            ) {
                model.openFromMenuBar(.inbox(unreadOnly: true, app: nil))
            }
            scopePill(
                count: counts.today,
                label: "Today",
                highlight: false
            ) {
                model.openFromMenuBar(.today)
            }
            scopePill(
                count: counts.flagged,
                label: "Flagged",
                highlight: false
            ) {
                model.openFromMenuBar(.flagged)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func scopePill(count: Int, label: String, highlight: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("\(count)")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(highlight ? tokens.accent : Color.primary)
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(dark ? Color.white.opacity(0.06) : Color.black.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(tokens.hairline, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Degraded Health Banner

    private struct DegradedBannerInfo {
        let title: String
        let subtitle: String
        let buttonTitle: String
        let color: Color
        let action: () -> Void
    }

    private var degradedBannerInfo: DegradedBannerInfo? {
        if model.state.ready && !model.state.permissionGranted {
            return DegradedBannerInfo(
                title: "Accessibility permission needed",
                subtitle: "Grant access in System Settings to resume indexing.",
                buttonTitle: "Grant…",
                color: .red,
                action: { model.permission() }
            )
        }
        if model.state.settings?.paused == true {
            return DegradedBannerInfo(
                title: "Notification collection is paused",
                subtitle: "New macOS & iPhone alerts won't be indexed until resumed.",
                buttonTitle: "Resume",
                color: .orange,
                action: { model.pauseBinding.wrappedValue = false }
            )
        }
        if let syncError = model.syncError, !syncError.isEmpty {
            return DegradedBannerInfo(
                title: "iCloud Sync needs attention",
                subtitle: syncError,
                buttonTitle: "Retry",
                color: .orange,
                action: { model.syncNowWithCloudKit() }
            )
        }
        return nil
    }

    private func degradedBanner(_ banner: DegradedBannerInfo) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(banner.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Text(banner.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(banner.buttonTitle, action: banner.action)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(banner.color)
                )
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(banner.color.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(banner.color.opacity(0.32), lineWidth: 0.5)
        )
        .padding(.horizontal, 12)
        .padding(.top, 9)
    }

    // MARK: - Update Available Banner (Issue #368)

    private func updateAvailableBanner(_ release: UpdateRelease) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("Update available (\(release.tagName))")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    model.dismissAvailableUpdate()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss update \(release.tagName)")
                .help("Dismiss this release")
            }

            HStack(spacing: 6) {
                Button {
                    model.copyBrewUpgradeCommand()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.updateBrewCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(model.updateBrewCopied ? "Copied brew command" : "Copy brew upgrade")
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(tokens.accent)
                    )
                }
                .buttonStyle(.plain)
                .help(UpdateChecker.brewUpgradeCommand)

                Button {
                    model.openLatestReleasePage()
                } label: {
                    HStack(spacing: 3) {
                        Text("Release notes")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .help("Open \(release.htmlURL.absoluteString)")

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.accent.opacity(dark ? 0.16 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tokens.accent.opacity(0.32), lineWidth: 0.5)
        )
        .padding(.horizontal, 12)
        .padding(.top, 9)
    }

    // MARK: - Feed Tab

    private var filteredAlerts: [MenuBarAlertItem] {
        let items = model.menuBarSnapshot.recentAlerts
        switch uiState.feedFilter {
        case .all:
            return Array(items.prefix(6))
        case .unread:
            return Array(items.filter { !$0.isRead }.prefix(6))
        case .people:
            return Array(items.filter { $0.personID != nil }.prefix(6))
        }
    }

    private var feedSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("RECENT")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                if maskPreviews {
                    Button {
                        appearance.menuBarHidePreviews = false
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8.5))
                            Text("Private")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(tokens.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(tokens.accent.opacity(0.15))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Previews are hidden. Click to show previews.")
                }

                Spacer()

                HStack(spacing: 2) {
                    ForEach(MenuBarFeedFilter.allCases) { filter in
                        let active = uiState.feedFilter == filter
                        Button {
                            uiState.feedFilter = filter
                        } label: {
                            Text(filter.rawValue)
                                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? tokens.accent : Color.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background {
                                    if active {
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(tokens.accent.opacity(0.15))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 5)

            if filteredAlerts.isEmpty {
                Text(emptyFeedMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredAlerts.enumerated()), id: \.element.id) { index, item in
                        alertRow(item)
                        if index < filteredAlerts.count - 1 {
                            Divider()
                                .overlay(tokens.hairline.opacity(0.6))
                                .padding(.leading, 24)
                        }
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }

    private var emptyFeedMessage: String {
        switch uiState.feedFilter {
        case .all: return "No recent visible notifications."
        case .unread: return "All caught up — no unread alerts."
        case .people: return "No recent alerts from linked people."
        }
    }

    private func alertRow(_ item: MenuBarAlertItem) -> some View {
        let hovered = uiState.hoveredAlertID == item.id
        return HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(item.isRead ? Color.clear : tokens.accent)
                .frame(width: 6, height: 6)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.displaySender(maskPreviews: maskPreviews))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if !maskPreviews {
                        Text("· \(item.app)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !maskPreviews && item.personID != nil {
                        Text("Person")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(tokens.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(tokens.accent.opacity(0.15))
                            )
                    }
                    Spacer(minLength: 4)
                    Text(relativeTime(item.capturedAt))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(item.displayPreview(maskPreviews: maskPreviews))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .italic(maskPreviews)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                model.openFromMenuBar(.alert(item.id))
            }

            if hovered {
                HStack(spacing: 4) {
                    Button {
                        model.toggleMenuBarAlertRead(item)
                    } label: {
                        Image(systemName: item.isRead ? "envelope.badge" : "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(dark ? Color.white.opacity(0.11) : Color.black.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(item.isRead ? "Mark Unread" : "Mark Read")

                    Button {
                        model.toggleMenuBarAlertFlag(item)
                    } label: {
                        Image(systemName: item.isFlagged ? "flag.fill" : "flag")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(item.isFlagged ? Color.orange : Color.primary)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(dark ? Color.white.opacity(0.11) : Color.black.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(item.isFlagged ? "Remove Flag" : "Flag")
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(hovered ? (dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)) : Color.clear)
        .onHover { inside in
            if inside {
                uiState.hoveredAlertID = item.id
            } else if uiState.hoveredAlertID == item.id {
                uiState.hoveredAlertID = nil
            }
        }
    }

    // MARK: - Pulse Tab

    private var pulseSection: some View {
        let snapshot = model.menuBarSnapshot
        let maxBucket = max(1, snapshot.hourlyBuckets.max() ?? 1)
        let maxApp = max(1, snapshot.topAppsToday.map(\.count).max() ?? 1)

        return VStack(alignment: .leading, spacing: 12) {
            // 12-hour activity chart
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Last 12 Hours")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Text("\(snapshot.todayVisibleCount) visible today")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(snapshot.hourlyBuckets.enumerated()), id: \.offset) { idx, value in
                        let height = value == 0 ? 3.0 : max(5.0, (Double(value) / Double(maxBucket)) * 38.0)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(idx == snapshot.hourlyBuckets.count - 1
                                  ? tokens.accent
                                  : (dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)))
                            .frame(maxWidth: .infinity)
                            .frame(height: height)
                    }
                }
                .frame(height: 40, alignment: .bottom)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(tokens.hairline, lineWidth: 0.5)
            )

            // Top Apps Today
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("TOP APPS TODAY")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Post-Hide-Rule")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                if snapshot.topAppsToday.isEmpty {
                    Text("No visible notifications captured today.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(snapshot.topAppsToday) { appVol in
                        HStack(spacing: 8) {
                            Text(appVol.app)
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(width: 72, alignment: .leading)
                                .lineLimit(1)

                            GeometryReader { geo in
                                let width = max(6, geo.size.width * CGFloat(appVol.count) / CGFloat(maxApp))
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08))
                                    Capsule()
                                        .fill(tokens.accent)
                                        .frame(width: width)
                                }
                            }
                            .frame(height: 6)

                            Text("\(appVol.count)")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .trailing)

                            Button("Open") {
                                model.openFromMenuBar(.inbox(unreadOnly: false, app: appVol.app))
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(dark ? Color.white.opacity(0.1) : Color.black.opacity(0.06))
                            )
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Progressive-Disclosure Health Card
            healthCard
        }
        .padding(12)
    }

    private var healthCard: some View {
        let rows = activeHealthRows
        return Group {
            if rows.count == 1, let only = rows.first {
                healthRowView(only)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(rows) { row in
                        healthRowView(row)
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tokens.hairline, lineWidth: 0.5)
        )
    }

    private struct HealthRow: Identifiable {
        let id: String
        let label: String
        let value: String
        let dotColor: Color
    }

    private var activeHealthRows: [HealthRow] {
        var rows: [HealthRow] = []

        // 1. Capture (always shown)
        let captureDot: Color
        let captureValue: String
        if model.state.ready && !model.state.permissionGranted {
            captureDot = .red
            captureValue = "Needs Access"
        } else if model.state.settings?.paused == true {
            captureDot = .orange
            captureValue = "Paused"
        } else if let saved = model.state.lastSavedAt {
            captureDot = .green
            captureValue = "Active · \(relativeTime(saved.timeIntervalSince1970))"
        } else {
            captureDot = .green
            captureValue = "Active"
        }
        rows.append(HealthRow(id: "capture", label: "Capture", value: captureValue, dotColor: captureDot))

        // 2. iCloud Sync (only if paired, synced before, or errored)
        if visibility.showICloudSync {
            let syncDot: Color = model.syncError != nil ? .orange : .green
            let syncValue: String
            if model.syncError != nil {
                syncValue = "Error"
            } else if model.syncBusy {
                syncValue = "Syncing…"
            } else if let last = model.lastSyncedAt {
                syncValue = "Synced · \(relativeTime(last.timeIntervalSince1970))"
            } else {
                syncValue = "Paired"
            }
            rows.append(HealthRow(id: "icloud", label: "iCloud", value: syncValue, dotColor: syncDot))
        }

        // 3. iPhone Forwarding (only if observed or iCloud paired)
        if visibility.showIPhoneForwarding {
            let degraded = model.forwardingHealth?.status == .degraded
            rows.append(HealthRow(
                id: "iphone",
                label: "iPhone",
                value: degraded ? "Check settings" : "Forwarding OK",
                dotColor: degraded ? .orange : .green
            ))
        }

        // 4. MCP Agent (only when enabled)
        if visibility.showMCPAgent {
            rows.append(HealthRow(id: "mcp", label: "MCP Agent", value: "Active", dotColor: .green))
        }

        return rows
    }

    private func healthRowView(_ row: HealthRow) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(row.dotColor)
                .frame(width: 6, height: 6)
            Text("\(row.label):")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(row.value)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(footerDotColor)
                    .frame(width: 7, height: 7)
                Text(footerStatusText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                Button {
                    model.pauseBinding.wrappedValue.toggle()
                } label: {
                    Image(systemName: model.state.settings?.paused == true ? "play.fill" : "pause.fill")
                        .font(.system(size: 10.5))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.state.ready || model.saving)
                .help(model.state.settings?.paused == true ? "Resume Collection" : "Pause Collection")

                if visibility.showICloudSync {
                    Button {
                        model.syncNowWithCloudKit()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5))
                            .frame(width: 24, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.syncBusy)
                    .help("Sync iCloud Now")
                }

                Button(action: onShowMoreMenu) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("More Options")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(dark ? Color.black.opacity(0.18) : Color.black.opacity(0.025))
    }

    private var footerDotColor: Color {
        switch model.menuBarHealthSeverity {
        case .healthy: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private var footerStatusText: String {
        if model.state.ready && !model.state.permissionGranted {
            return "Accessibility required"
        }
        if model.state.settings?.paused == true {
            return "Collection paused"
        }
        if model.syncError != nil {
            return "iCloud Sync paused"
        }
        if visibility.showICloudSync, let last = model.lastSyncedAt {
            return "Collecting · Synced \(relativeTime(last.timeIntervalSince1970))"
        }
        return "Collecting"
    }

    private func relativeTime(_ timestamp: Double) -> String {
        let delta = max(0, Int(Date().timeIntervalSince1970 - timestamp))
        if delta < 60 { return "now" }
        if delta < 3600 { return "\(delta / 60)m" }
        if delta < 86_400 { return "\(delta / 3600)h" }
        return "\(delta / 86_400)d"
    }
}
#endif
