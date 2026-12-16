import Foundation
import NotifdexCore
import SwiftUI

enum WatchPulseTheme {
    static let accent = Color(red: 0.28, green: 0.49, blue: 0.86) // Prussian
    static let celadon = Color(red: 0.25, green: 0.62, blue: 0.54)
    static let sienna = Color(red: 0.82, green: 0.46, blue: 0.28)
    static let vermilion = Color(red: 0.84, green: 0.24, blue: 0.18)
    static let mineral = Color(red: 0.56, green: 0.58, blue: 0.63)

    static let ambient = LinearGradient(
        colors: [accent.opacity(0.32), accent.opacity(0.07), Color.black],
        startPoint: .top,
        endPoint: .bottom
    )
}

// MARK: - Root: Notifdex Pulse + Full iOS Queues

struct WatchPulseRootView: View {
    @ObservedObject var model: WatchAppModel

    var body: some View {
        let snapshot = model.snapshot
        let maxBucket = max(1, snapshot.hourlyBuckets.max() ?? 1)
        let maxAppCount = max(1, snapshot.unreadByApp.map(\.unreadCount).max() ?? 1)

        NavigationStack {
            List {
                // Hero: Total Unread -> All Unread Feed
                NavigationLink {
                    WatchAlertListView(
                        model: model,
                        title: "Unread",
                        emptyMessage: "All caught up — no unread alerts.",
                        alerts: snapshot.unreadAlerts,
                        showAppName: true,
                        isTodayQueue: false
                    )
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("\(snapshot.unreadCount)")
                                    .font(.system(size: 26, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(WatchPulseTheme.accent)
                                Text("Unread")
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            HStack(spacing: 4) {
                                Image(systemName: syncBadgeSymbol)
                                    .font(.system(size: 9))
                                    .foregroundStyle(syncBadgeColor)
                                Text("\(snapshot.todayVisibleCount) visible today")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 3)
                }

                // Last 12 Hours Activity Sparkline
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Last 12 Hours")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Text(model.isSyncing ? "Syncing…" : "Now")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(WatchPulseTheme.accent)
                    }

                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(Array(snapshot.hourlyBuckets.enumerated()), id: \.offset) { idx, val in
                            let h = val == 0 ? 3.0 : max(6.0, (Double(val) / Double(maxBucket)) * 34.0)
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(idx == snapshot.hourlyBuckets.count - 1 ? WatchPulseTheme.accent : Color.white.opacity(0.26))
                                .frame(maxWidth: .infinity)
                                .frame(height: h)
                        }
                    }
                    .frame(height: 36, alignment: .bottom)
                }
                .padding(.vertical, 4)

                // Unread by App (Plain-text app names + proportional Prussian bars)
                if !snapshot.unreadByApp.isEmpty {
                    Section("Unread by App") {
                        ForEach(snapshot.unreadByApp) { bucket in
                            NavigationLink {
                                WatchAppUnreadFeedView(model: model, appName: bucket.app)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(bucket.app)
                                            .font(.system(size: 14, weight: .semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(bucket.unreadCount)")
                                            .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(WatchPulseTheme.accent)
                                    }

                                    GeometryReader { geo in
                                        let fillW = max(8, geo.size.width * CGFloat(bucket.unreadCount) / CGFloat(maxAppCount))
                                        ZStack(alignment: .leading) {
                                            Capsule()
                                                .fill(Color.white.opacity(0.12))
                                            Capsule()
                                                .fill(WatchPulseTheme.accent)
                                                .frame(width: fillW)
                                        }
                                    }
                                    .frame(height: 5)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }

                // Full iOS Views Section (Today, Flagged, Saved, People)
                Section("Views") {
                    NavigationLink {
                        WatchAlertListView(
                            model: model,
                            title: "Today",
                            emptyMessage: "No open follow-ups.",
                            alerts: snapshot.todayAlerts,
                            showAppName: true,
                            isTodayQueue: true
                        )
                    } label: {
                        queueRow(title: "Today", count: snapshot.todayCount, tint: WatchPulseTheme.celadon)
                    }

                    NavigationLink {
                        WatchAlertListView(
                            model: model,
                            title: "Flagged",
                            emptyMessage: "No flagged alerts.",
                            alerts: snapshot.flaggedAlerts,
                            showAppName: true,
                            isTodayQueue: false
                        )
                    } label: {
                        queueRow(title: "Flagged", count: snapshot.flaggedCount, tint: WatchPulseTheme.sienna)
                    }

                    NavigationLink {
                        WatchAlertListView(
                            model: model,
                            title: "Saved",
                            emptyMessage: "No saved alerts.",
                            alerts: snapshot.savedAlerts,
                            showAppName: true,
                            isTodayQueue: false
                        )
                    } label: {
                        queueRow(title: "Saved", count: snapshot.savedCount, tint: WatchPulseTheme.accent)
                    }

                    NavigationLink {
                        WatchAlertListView(
                            model: model,
                            title: "People",
                            emptyMessage: "No recent alerts from linked people.",
                            alerts: snapshot.peopleAlerts,
                            showAppName: true,
                            isTodayQueue: false
                        )
                    } label: {
                        queueRow(title: "People", count: snapshot.peopleAlerts.count, tint: WatchPulseTheme.accent)
                    }
                }

                // Sync action row
                VStack(spacing: 4) {
                    Button {
                        Task {
                            _ = await model.syncNow(reason: "manual")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11))
                            Text(model.isSyncing ? "Syncing iCloud…" : "Refresh Now")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    }

                    Text(model.syncState.footerText())
                        .font(.system(size: 10))
                        .foregroundStyle(model.syncError == nil ? Color.secondary : WatchPulseTheme.sienna)
                        .multilineTextAlignment(.center)
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle("Notifdex")
            .containerBackground(WatchPulseTheme.ambient, for: .navigation)
        }
    }

    private var syncBadgeSymbol: String {
        switch model.syncState.badgeKind {
        case .healthy:
            return "icloud.fill"
        case .warning:
            return "exclamationmark.icloud.fill"
        case .bypassed:
            return "icloud.slash"
        case .neutral:
            return "icloud"
        }
    }

    private var syncBadgeColor: Color {
        switch model.syncState.badgeKind {
        case .healthy:
            return WatchPulseTheme.celadon
        case .warning:
            return WatchPulseTheme.sienna
        case .bypassed, .neutral:
            return WatchPulseTheme.mineral
        }
    }

    private func queueRow(title: String, count: Int, tint: Color) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
            Spacer()
            Text("\(count)")
                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(count > 0 ? tint : .secondary)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Generic Queue List View (Unread, Today, Flagged, Saved, People)

struct WatchAlertListView: View {
    @ObservedObject var model: WatchAppModel
    let title: String
    let emptyMessage: String
    let alerts: [WatchPulseAlert]
    let showAppName: Bool
    let isTodayQueue: Bool

    var body: some View {
        List {
            if alerts.isEmpty {
                Text(emptyMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(alerts) { alert in
                    let live = model.liveAlert(for: alert)
                    NavigationLink {
                        WatchAlertDetailView(model: model, alert: live)
                    } label: {
                        WatchAlertRow(alert: live, showAppName: showAppName)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        if isTodayQueue && live.hasFollowUp {
                            Button {
                                model.completeFollowUp(live)
                            } label: {
                                Label("Done", systemImage: "checkmark.circle.fill")
                            }
                            .tint(WatchPulseTheme.celadon)
                        } else {
                            Button {
                                model.toggleRead(live)
                            } label: {
                                Label(live.isRead ? "Unread" : "Read", systemImage: live.isRead ? "envelope.badge.fill" : "checkmark.circle.fill")
                            }
                            .tint(WatchPulseTheme.accent)
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .containerBackground(WatchPulseTheme.ambient, for: .navigation)
    }
}

// MARK: - Single-App Unread Feed

struct WatchAppUnreadFeedView: View {
    @ObservedObject var model: WatchAppModel
    let appName: String

    var body: some View {
        WatchAlertListView(
            model: model,
            title: appName,
            emptyMessage: "No unread \(appName) alerts.",
            alerts: model.alerts(forApp: appName),
            showAppName: false,
            isTodayQueue: false
        )
    }
}

// MARK: - Typographic Alert Row (Matches macOS MenuBarPopoverView.alertRow)

struct WatchAlertRow: View {
    let alert: WatchPulseAlert
    let showAppName: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if !alert.isRead {
                    Circle()
                        .fill(WatchPulseTheme.accent)
                        .frame(width: 6, height: 6)
                }
                Text(alert.sender)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .privacySensitive()
                Spacer(minLength: 4)
                if alert.isFlagged {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(WatchPulseTheme.sienna)
                }
                Text(RelativeTimeFormat.elapsed(since: Date(timeIntervalSince1970: alert.capturedAt)))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if showAppName || alert.isPerson || alert.hasFollowUp {
                HStack(spacing: 5) {
                    if showAppName {
                        Text(alert.app)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if alert.isPerson {
                        Text("Person")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(WatchPulseTheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(WatchPulseTheme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    if let dueAt = alert.dueAt, !alert.isDone {
                        let isOverdue = dueAt < Date().timeIntervalSince1970
                        Text(Date(timeIntervalSince1970: dueAt).formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(isOverdue ? WatchPulseTheme.vermilion : WatchPulseTheme.celadon)
                    }
                }
            }

            Text(alert.preview)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.74))
                .lineLimit(2)
                .privacySensitive()
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Alert Detail & Full iOS Triage Parity (Instant Feedback + Sheets)

struct WatchAlertDetailView: View {
    @ObservedObject var model: WatchAppModel
    let alert: WatchPulseAlert
    @Environment(\.dismiss) private var dismiss

    @State private var showingFollowUpSheet = false
    @State private var showingHideSheet = false

    static let handoffActivityType = "com.notifdex.view-alert"

    var body: some View {
        let live = model.liveAlert(for: alert)

        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text("\(live.app) · \(RelativeTimeFormat.elapsed(since: Date(timeIntervalSince1970: live.capturedAt)))")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    if live.isPerson {
                        Text("Person")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(WatchPulseTheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(WatchPulseTheme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }

                Text(live.sender)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(WatchPulseTheme.accent)
                    .privacySensitive()

                if !live.title.isEmpty && live.title != live.sender {
                    Text(live.title)
                        .font(.system(size: 15, weight: .semibold))
                        .privacySensitive()
                }

                Text(live.preview)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineSpacing(2)
                    .privacySensitive()

                // Live Follow-Up Due Badge
                if let dueAt = live.dueAt, !live.isDone {
                    let dueDate = Date(timeIntervalSince1970: dueAt)
                    let isOverdue = dueAt < Date().timeIntervalSince1970
                    Label(
                        "Follow-up · \(dueDate.formatted(date: .abbreviated, time: .shortened))",
                        systemImage: "calendar.badge.clock"
                    )
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isOverdue ? WatchPulseTheme.vermilion : WatchPulseTheme.celadon)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background((isOverdue ? WatchPulseTheme.vermilion : WatchPulseTheme.celadon).opacity(0.18), in: Capsule())
                }

                // Inline confirmation toast
                if let toast = model.toastMessage {
                    Text(toast)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(WatchPulseTheme.celadon.opacity(0.32), in: Capsule())
                }

                // Primary Hero Pill: Mark Read / Mark Unread
                Button {
                    model.toggleRead(live)
                } label: {
                    Label(
                        live.isRead ? "Mark Unread" : "Mark Read",
                        systemImage: live.isRead ? "envelope.badge.fill" : "checkmark.circle.fill"
                    )
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(live.isRead ? Color.white.opacity(0.18) : WatchPulseTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)

                // 2x2 Full iOS Triage Grid: Flag, Save, Follow-Up, Hide...
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    circleAction(
                        title: live.isFlagged ? "Flagged" : "Flag",
                        symbol: "flag.fill",
                        tint: WatchPulseTheme.sienna,
                        isActive: live.isFlagged
                    ) {
                        model.toggleFlag(live)
                    }

                    circleAction(
                        title: live.isSaved ? "Saved" : "Save",
                        symbol: live.isSaved ? "bookmark.fill" : "bookmark",
                        tint: WatchPulseTheme.accent,
                        isActive: live.isSaved
                    ) {
                        model.toggleSaved(live)
                    }

                    circleAction(
                        title: live.hasFollowUp ? "Reschedule" : "Follow-Up",
                        symbol: "calendar.badge.clock",
                        tint: WatchPulseTheme.celadon,
                        isActive: live.hasFollowUp
                    ) {
                        showingFollowUpSheet = true
                    }

                    circleAction(
                        title: "Hide…",
                        symbol: "eye.slash.fill",
                        tint: WatchPulseTheme.mineral,
                        isActive: false
                    ) {
                        showingHideSheet = true
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 6)
        }
        .navigationTitle(live.app)
        .containerBackground(WatchPulseTheme.ambient, for: .navigation)
        .sheet(isPresented: $showingFollowUpSheet) {
            WatchFollowUpSheet(model: model, alert: live)
        }
        .sheet(isPresented: $showingHideSheet) {
            WatchHideOptionsSheet(model: model, alert: live) {
                dismiss()
            }
        }
        .userActivity(Self.handoffActivityType) { activity in
            configureHandoffActivity(activity, for: live)
        }
    }

    private func configureHandoffActivity(_ activity: NSUserActivity, for live: WatchPulseAlert) {
        activity.title = "View \(live.app) notification in Notifdex"
        activity.isEligibleForHandoff = true
        activity.userInfo = [
            "alertID": live.id,
            "app": live.app
        ]
    }

    private func circleAction(
        title: String,
        symbol: String,
        tint: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(isActive ? tint : tint.opacity(0.22))
                        .frame(width: 44, height: 44)
                    Image(systemName: symbol)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(isActive ? .white : tint)
                }
                Text(title)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Follow-Up Preset Sheet (Full iOS Parity)

struct WatchFollowUpSheet: View {
    @ObservedObject var model: WatchAppModel
    let alert: WatchPulseAlert
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let now = Date()
        let cal = Calendar.current
        let inOneHour = now.addingTimeInterval(3600)
        let tonight = cal.date(bySettingHour: 18, minute: 0, second: 0, of: now).flatMap { $0 > now ? $0 : nil }
            ?? now.addingTimeInterval(3 * 3600)
        let tomorrowBase = cal.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
        let tomorrow = cal.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrowBase) ?? tomorrowBase
        let nextWeekBase = cal.date(byAdding: .day, value: 7, to: now) ?? now.addingTimeInterval(7 * 86_400)
        let nextWeek = cal.date(bySettingHour: 9, minute: 0, second: 0, of: nextWeekBase) ?? nextWeekBase

        NavigationStack {
            List {
                if alert.hasFollowUp {
                    Button {
                        model.completeFollowUp(alert)
                        dismiss()
                    } label: {
                        Label("Mark Follow-Up Done", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(WatchPulseTheme.celadon)
                    }
                }

                presetButton("In 1 Hour", date: inOneHour, tint: WatchPulseTheme.sienna)
                presetButton("Tonight", date: tonight, tint: WatchPulseTheme.accent)
                presetButton("Tomorrow", date: tomorrow, tint: WatchPulseTheme.celadon)
                presetButton("Next Week", date: nextWeek, tint: WatchPulseTheme.mineral)
            }
            .navigationTitle("Follow-Up")
            .containerBackground(WatchPulseTheme.ambient, for: .navigation)
        }
    }

    private func presetButton(_ title: String, date: Date, tint: Color) -> some View {
        Button {
            model.scheduleFollowUp(alert, dueDate: date, label: title)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - Hide Options Sheet (Full iOS Hide Parity)

struct WatchHideOptionsSheet: View {
    @ObservedObject var model: WatchAppModel
    let alert: WatchPulseAlert
    let onHidden: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let senderLabel = alert.title.isEmpty ? alert.sender : alert.title

        NavigationStack {
            List {
                Button {
                    model.hideSingleAlert(alert)
                    dismiss()
                    onHidden()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide This Alert")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Moves only this notification to Hidden")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    model.hideSenderRule(alert)
                    dismiss()
                    onHidden()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide \"\(senderLabel)\"")
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Text("Create hide rule in \(alert.app)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Button(role: .destructive) {
                    model.hideAppRule(alert)
                    dismiss()
                    onHidden()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide All from \(alert.app)")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Hides future \(alert.app) notifications")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .navigationTitle("Hide")
            .containerBackground(WatchPulseTheme.ambient, for: .navigation)
        }
    }
}
