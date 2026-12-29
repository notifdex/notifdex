#if os(macOS)
import AppKit
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import NotifdexMac
import SwiftUI

enum ForYouSortOrder: String, CaseIterable, Identifiable {
    case priority = "Priority"
    case recent = "Most recent"

    var id: Self { self }
}

/// Pure, deterministic classifier and ranker for the macOS `For You` stream.
enum ForYouFeedClassifier {
    private static let directMessagingApps: Set<String> = [
        "messages", "imessage", "sms", "whatsapp", "slack", "discord",
        "telegram", "signal", "wechat", "mail", "gmail", "outlook",
        "spark", "github", "linear", "linkedin", "x", "twitter", "instagram"
    ]

    private static let automatedNoiseTokens: [String] = [
        "noreply", "no-reply", "do-not-reply", "donotreply",
        "verification code", "one-time password", "security code", "login code",
        "2fa code", "receipt for", "order confirmed", "has shipped",
        "out for delivery", "unsubscribe", "weekly digest", "daily digest",
        "workflow run", "build passed", "deployment succeeded"
    ]

    static func isAutomatedNoise(_ entry: InboxEntry) -> Bool {
        if entry.isFlagged || entry.dueAt != nil { return false }
        if let personID = entry.personID, !personID.isEmpty { return false }
        let combined = [entry.title, entry.subtitle, entry.body]
            .joined(separator: " ")
            .lowercased()
        return automatedNoiseTokens.contains { combined.contains($0) }
    }

    static func priorityScore(for entry: InboxEntry, now: Date = .now) -> Double {
        var score: Double = 0
        if entry.isFlagged { score += 40 }
        if entry.dueAt != nil { score += 30 }
        if let personID = entry.personID, !personID.isEmpty { score += 25 }
        if directMessagingApps.contains(entry.app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            score += 15
        }
        let ageHours = max(0, now.timeIntervalSince1970 - entry.capturedAt) / 3600.0
        score += max(0, 20.0 - (ageHours / 2.0))
        return score
    }

    static func partitionAndRank(
        _ entries: [InboxEntry],
        appFilter: String? = nil,
        sortOrder: ForYouSortOrder = .priority,
        now: Date = .now
    ) -> (actionable: [InboxEntry], noise: [InboxEntry], totalWaiting: Int) {
        let allActionable = entries.filter { !isAutomatedNoise($0) }
        let noise = entries.filter { isAutomatedNoise($0) }
        let filtered: [InboxEntry]
        if let appFilter, !appFilter.isEmpty {
            filtered = allActionable.filter { $0.app == appFilter }
        } else {
            filtered = allActionable
        }
        let sorted = filtered.sorted { lhs, rhs in
            switch sortOrder {
            case .priority:
                let lhsScore = priorityScore(for: lhs, now: now)
                let rhsScore = priorityScore(for: rhs, now: now)
                if lhsScore != rhsScore { return lhsScore > rhsScore }
                if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt > rhs.capturedAt }
                return lhs.id > rhs.id
            case .recent:
                if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt > rhs.capturedAt }
                return lhs.id > rhs.id
            }
        }
        return (sorted, noise, allActionable.count)
    }

    static func countActionable(_ entries: [InboxEntry]) -> Int {
        entries.reduce(into: 0) { count, entry in
            if !isAutomatedNoise(entry) { count += 1 }
        }
    }
}

struct ForYouCardContext: Sendable {
    let routePlan: ReplyRoutePlan
    let thread: ArchiveThread?
    let draftContext: ReplyDraftContext
    let provenance: DraftContextProvenance
    let draftOptions: [ReplyDraftOption]
    let draftGeneratorKind: ReplyDraftGeneratorKind
    let pendingFailedOutboxEntry: ReplyOutboxEntry?

    var confirmedArchiveMessages: [ArchiveMessage] {
        guard let thread else { return [] }
        return thread.messages.filter {
            $0.direction != .outboundHandoffUnconfirmed && (
                $0.sourceTier == .officialAPI
                    || $0.sourceTier == .localBridge
                    || $0.sourceTier == .userExport
            )
        }
    }

    var hasArchiveContext: Bool {
        !confirmedArchiveMessages.isEmpty
    }
}

/// Observable controller for `ForYouWorkspaceView` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class ForYouWorkspaceModel: ObservableObject {
    @Published private(set) var entries: [InboxEntry] = []
    @Published private(set) var isLoadingFeed = false
    @Published var sortOrder: ForYouSortOrder = .priority
    @Published var appFilter: String?
    @Published private(set) var cardContexts: [Int64: ForYouCardContext] = [:]
    @Published private(set) var loadingCardIDs: Set<Int64> = []
    @Published var expandedArchiveIDs: Set<Int64> = []
    @Published var editingCardID: Int64?
    @Published var selectedDraftIndexByID: [Int64: Int] = [:]
    @Published var customDraftTextByID: [Int64: String] = [:]
    @Published private(set) var sendingCardIDs: Set<Int64> = []
    @Published var inlineErrorByID: [Int64: String] = [:]
    @Published var statusBanner: String?
    @Published private(set) var dismissedIDs: Set<Int64> = []

    private var loadGeneration = 0

    var visibleEntries: [InboxEntry] {
        entries.filter { !dismissedIDs.contains($0.id) }
    }

    var availableApps: [String] {
        let allActionable = visibleEntries.filter { !ForYouFeedClassifier.isAutomatedNoise($0) }
        return Array(Set(allActionable.map(\.app))).sorted()
    }

    var partitioned: (actionable: [InboxEntry], noise: [InboxEntry], totalWaiting: Int) {
        ForYouFeedClassifier.partitionAndRank(
            visibleEntries,
            appFilter: appFilter,
            sortOrder: sortOrder
        )
    }

    func loadFeed(worker: CaptureWorker, workflowModel: WorkflowModel) {
        loadGeneration += 1
        let requestID = loadGeneration
        isLoadingFeed = true
        let query = InboxQuery(
            scope: .inbox(app: nil, saved: false),
            search: "",
            limit: 100,
            readFilter: .unread,
            order: .newestFirst
        )
        worker.withStore({ store in
            try store.collapsedInbox(query).map(\.primary)
        }, completion: { [weak self] result in
            guard let self, self.loadGeneration == requestID else { return }
            self.isLoadingFeed = false
            switch result {
            case .success(let fetched):
                self.entries = fetched
                let liveIDs = Set(fetched.map(\.id))
                self.dismissedIDs = self.dismissedIDs.intersection(liveIDs)
                if let activeFilter = self.appFilter,
                   !fetched.contains(where: { $0.app == activeFilter }) {
                    self.appFilter = nil
                }
                let waitingCount = ForYouFeedClassifier.countActionable(self.visibleEntries)
                workflowModel.updateForYouWaitingCount(waitingCount)
            case .failure:
                break
            }
        })
    }

    func ensureCardLoaded(
        alert: InboxEntry,
        appModel: AppModel,
        workflowModel: WorkflowModel
    ) async {
        let alertID = alert.id
        if cardContexts[alertID] != nil || loadingCardIDs.contains(alertID) { return }
        loadingCardIDs.insert(alertID)
        defer { loadingCardIDs.remove(alertID) }

        let handles: [ContactChannelHandle] = {
            guard let personID = alert.personID,
                  let ids = workflowModel.allIdentities[personID] else { return [] }
            return ids.map { ContactChannelHandle(platform: $0.platform, identifier: $0.identifier) }
        }()

        let thread = try? await appModel.loadArchiveThread(forObservationID: alertID)
        let conversation = thread?.conversation
        let plan = await appModel.resolveReplyRoutePlan(
            appID: alert.app,
            conversation: conversation,
            personHandles: handles
        )
        let pendingFailed: ReplyOutboxEntry?
        if let convID = conversation?.conversationID {
            pendingFailed = await appModel.loadPendingFailedOutboxEntry(conversationID: convID)
        } else {
            pendingFailed = nil
        }
        let personNotes: String?
        if let personID = alert.personID, !personID.isEmpty {
            personNotes = await appModel.loadPersonNotesSummaryReadOnly(personID: personID)
        } else {
            personNotes = nil
        }

        let fallbackSubject = alert.subtitle.isEmpty ? alert.title : alert.subtitle
        let fallbackContext = ReplyDraftContext(
            appID: alert.app,
            conversationSubject: conversation?.subject ?? (fallbackSubject.isEmpty ? nil : fallbackSubject),
            recentMessages: thread?.messages ?? [],
            notificationTitle: alert.title.isEmpty ? nil : alert.title,
            notificationBody: alert.body.isEmpty
                ? (alert.subtitle.isEmpty ? nil : alert.subtitle)
                : alert.body,
            senderDisplayName: alert.personName.isEmpty
                ? (alert.title.isEmpty ? nil : alert.title)
                : alert.personName,
            personNotes: personNotes
        )

        let request = DraftAssemblyRequest(
            appID: alert.app,
            conversationID: conversation?.conversationID,
            observationID: alertID,
            personID: alert.personID,
            conversationSubject: fallbackContext.conversationSubject,
            notificationTitle: fallbackContext.notificationTitle,
            notificationBody: fallbackContext.notificationBody,
            senderDisplayName: fallbackContext.senderDisplayName,
            senderHandle: fallbackContext.senderHandle,
            personNotes: personNotes
        )

        let assembledContext: ReplyDraftContext
        let draftResult: ReplyDraftResult
        if let bundle = try? await appModel.generateGroundedReplyDraftsWithContext(
            request: request,
            fallbackContext: fallbackContext
        ) {
            assembledContext = bundle.context
            draftResult = bundle.result
        } else {
            assembledContext = fallbackContext
            let fallbackEngine = ReplyDraftEngine.makeOnDeviceGroundedEngine()
            draftResult = (try? await Task.detached(priority: .userInitiated) {
                try await fallbackEngine.generateDrafts(context: fallbackContext)
            }.value) ?? ReplyDraftResult(options: [], generatorKind: .localDeterministic, usedStyleScope: .none)
        }

        guard !Task.isCancelled else { return }
        cardContexts[alertID] = ForYouCardContext(
            routePlan: plan,
            thread: thread,
            draftContext: assembledContext,
            provenance: assembledContext.provenance,
            draftOptions: draftResult.options,
            draftGeneratorKind: draftResult.generatorKind,
            pendingFailedOutboxEntry: pendingFailed
        )
    }

    func replyText(for alertID: Int64) -> String {
        if let custom = customDraftTextByID[alertID] {
            return custom
        }
        guard let context = cardContexts[alertID], !context.draftOptions.isEmpty else {
            return ""
        }
        let idx = min(selectedDraftIndexByID[alertID] ?? 0, context.draftOptions.count - 1)
        return context.draftOptions[idx].body
    }

    func selectDraftOption(_ index: Int, for alertID: Int64) {
        selectedDraftIndexByID[alertID] = index
        customDraftTextByID.removeValue(forKey: alertID)
        inlineErrorByID.removeValue(forKey: alertID)
    }

    func toggleEditing(for alertID: Int64) {
        if editingCardID == alertID {
            editingCardID = nil
        } else {
            if customDraftTextByID[alertID] == nil {
                customDraftTextByID[alertID] = replyText(for: alertID)
            }
            editingCardID = alertID
        }
    }

    func toggleArchiveExpanded(for alertID: Int64) {
        if expandedArchiveIDs.contains(alertID) {
            expandedArchiveIDs.remove(alertID)
        } else {
            expandedArchiveIDs.insert(alertID)
        }
    }

    func draftBinding(for alertID: Int64) -> Binding<String> {
        Binding(
            get: { [weak self] in
                self?.replyText(for: alertID) ?? ""
            },
            set: { [weak self] newValue in
                self?.customDraftTextByID[alertID] = newValue
            }
        )
    }

    func performPrimaryAction(
        for alert: InboxEntry,
        appModel: AppModel,
        workflowModel: WorkflowModel
    ) async {
        guard let card = cardContexts[alert.id] else { return }
        let body = replyText(for: alert.id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
            toggleEditing(for: alert.id)
            return
        }
        inlineErrorByID.removeValue(forKey: alert.id)

        switch card.routePlan.ctaTier {
        case .directAPI:
            guard case .nativeAPI(let providerID, let accountID, let providerThreadID) = card.routePlan.mode else {
                return
            }
            sendingCardIDs.insert(alert.id)
            defer { sendingCardIDs.remove(alert.id) }
            let draft = NativeReplyDraft(
                accountID: accountID,
                conversationID: card.thread?.conversation.conversationID ?? "native::\(providerID)::\(providerThreadID)",
                providerThreadID: providerThreadID,
                bodyPlain: body
            )
            do {
                let outcome = try await appModel.sendNativeReply(draft: draft, providerID: providerID)
                switch outcome {
                case .sent:
                    completeAndDismiss(alert: alert, workflowModel: workflowModel, notice: "Reply sent")
                case .failed(_, let errorCode):
                    inlineErrorByID[alert.id] = Self.errorMessage(for: errorCode, appName: alert.app)
                }
            } catch {
                inlineErrorByID[alert.id] = "Could not send reply to \(alert.app). Copy the draft or retry."
            }

        case .copyAndOpenChat:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body, forType: .string)
            await recordHandoff(alert: alert, card: card, body: body, appModel: appModel, workflowModel: workflowModel)
            if let target = card.routePlan.handoffTarget {
                _ = openURLWithFallback(primary: target.destinationURL, fallback: target.fallbackURL)
            }
            completeAndDismiss(
                alert: alert,
                workflowModel: workflowModel,
                notice: "Copied draft — paste to send in \(alert.app)"
            )

        case .copyDraft:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body, forType: .string)
            await recordHandoff(alert: alert, card: card, body: body, appModel: appModel, workflowModel: workflowModel)
            completeAndDismiss(
                alert: alert,
                workflowModel: workflowModel,
                notice: "Copied draft to clipboard"
            )
        }
    }

    func performSecondaryOpen(for alert: InboxEntry, plan: ReplyRoutePlan) {
        if let secondaryURL = plan.secondaryOpenURL {
            _ = openURLWithFallback(primary: secondaryURL, fallback: plan.secondaryOpenFallbackURL)
            return
        }
        if let bundleID = InboxDestination.bundleIdentifier(for: alert.app),
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        if let nativeURL = InboxDestination.nativeURL(for: alert.app),
           NSWorkspace.shared.open(nativeURL) {
            return
        }
        if let webURL = InboxDestination.webURL(for: alert.app) {
            NSWorkspace.shared.open(webURL)
        }
    }

    func secondaryOpenLabel(for alert: InboxEntry, plan: ReplyRoutePlan) -> String? {
        if let label = plan.secondaryOpenLabel {
            return label
        }
        if plan.ctaTier == .copyDraft, InboxDestination.canOpen(alert.app) {
            return "Open \(alert.app)"
        }
        return nil
    }

    func skip(alert: InboxEntry, workflowModel: WorkflowModel) {
        completeAndDismiss(alert: alert, workflowModel: workflowModel, notice: nil)
    }

    func snoozeLater(alert: InboxEntry, workflowModel: WorkflowModel) {
        if editingCardID == alert.id { editingCardID = nil }
        dismissedIDs.insert(alert.id)
        workflowModel.scheduleFollowUps([alert.id], preset: .today)
        workflowModel.setRead([alert.id], read: true)
        workflowModel.updateForYouWaitingCount(ForYouFeedClassifier.countActionable(visibleEntries))
        statusBanner = "Scheduled for Today"
    }

    func mute(alert: InboxEntry, workflowModel: WorkflowModel) {
        if editingCardID == alert.id { editingCardID = nil }
        dismissedIDs.insert(alert.id)
        workflowModel.hideAlerts([alert.id])
        workflowModel.updateForYouWaitingCount(ForYouFeedClassifier.countActionable(visibleEntries))
    }

    private func completeAndDismiss(alert: InboxEntry, workflowModel: WorkflowModel, notice: String?) {
        if editingCardID == alert.id { editingCardID = nil }
        dismissedIDs.insert(alert.id)
        workflowModel.setRead([alert.id], read: true)
        workflowModel.updateForYouWaitingCount(ForYouFeedClassifier.countActionable(visibleEntries))
        if let notice { statusBanner = notice }
    }

    private func recordHandoff(
        alert: InboxEntry,
        card: ForYouCardContext,
        body: String,
        appModel: AppModel,
        workflowModel: WorkflowModel
    ) async {
        let convID = card.thread?.conversation.conversationID ?? "handoff::obs::\(alert.id)"
        let fallbackSubject = alert.subtitle.isEmpty ? alert.title : alert.subtitle
        let handles: [ContactChannelHandle] = {
            guard let personID = alert.personID,
                  let ids = workflowModel.allIdentities[personID] else { return [] }
            return ids.map { ContactChannelHandle(platform: $0.platform, identifier: $0.identifier) }
        }()
        let participants = handles.compactMap { handle -> ArchiveParticipant? in
            let normalized = ArchiveHandleNormalizer.normalize(handle.identifier)
            guard !normalized.isEmpty else { return nil }
            return ArchiveParticipant(
                conversationID: convID,
                normalizedHandle: normalized,
                displayName: alert.personName
            )
        }
        _ = try? await appModel.recordHandoffReply(
            conversationID: convID,
            accountID: card.thread?.conversation.accountID,
            appID: alert.app,
            providerThreadID: card.thread?.conversation.providerThreadID,
            subject: card.thread?.conversation.subject ?? fallbackSubject,
            senderHandle: "self",
            bodyPlain: body,
            observationID: alert.id,
            participants: participants
        )
    }

    @discardableResult
    private func openURLWithFallback(primary: URL, fallback: URL?) -> Bool {
        if NSWorkspace.shared.open(primary) { return true }
        if let fallback, fallback != primary { return NSWorkspace.shared.open(fallback) }
        return false
    }

    private static func errorMessage(for code: ConnectorErrorCode, appName: String) -> String {
        switch code {
        case .forbidden:
            return "\(appName) denied reply permission. Your token may lack write scope."
        case .unauthorized, .tokenMissing, .tokenExpired:
            return "\(appName) rejected the credential. Reconnect in Settings."
        case .rateLimited, .deviceAuthSlowDown:
            return "\(appName) rate limit reached. Try again shortly."
        case .networkUnavailable, .timeout:
            return "Could not reach \(appName). Check your connection."
        default:
            return "Could not send reply via \(appName)."
        }
    }
}

/// Calm, centered Variant D `For You` vertical thread stream for macOS.
///
/// Strictly avoids `@State` macros per `test_macos_build_contract.py`.
@MainActor
struct ForYouWorkspaceView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var workflowModel: WorkflowModel
    @StateObject private var stream = ForYouWorkspaceModel()
    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    let worker: CaptureWorker
    let ready: Bool
    let total: Int
    let onOpenInbox: () -> Void
    let onOpenAlertInInbox: (Int64) -> Void

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        let partition = stream.partitioned
        ScrollView {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 16) {
                    headerView(waitingCount: partition.totalWaiting)

                    if let banner = stream.statusBanner {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.caption)
                            Text(banner)
                                .font(.callout)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Button {
                                stream.statusBanner = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss status banner")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .notifdexSurface(.card)
                    }

                    if partition.actionable.isEmpty && !stream.isLoadingFeed {
                        emptyStateCard
                    } else {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(partition.actionable) { entry in
                                ForYouThreadCard(
                                    alert: entry,
                                    stream: stream,
                                    appModel: appModel,
                                    workflowModel: workflowModel,
                                    tokens: tokens,
                                    onOpenInInbox: { onOpenAlertInInbox(entry.id) }
                                )
                            }
                        }
                    }

                    quietNoiseFooter(noiseCount: partition.noise.count)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.vertical, 6)
                .padding(.bottom, 24)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if ready { stream.loadFeed(worker: worker, workflowModel: workflowModel) }
        }
        .onChange(of: ready) { _, isReady in
            if isReady { stream.loadFeed(worker: worker, workflowModel: workflowModel) }
        }
        .onChange(of: total) { _, _ in
            if ready { stream.loadFeed(worker: worker, workflowModel: workflowModel) }
        }
        .onChange(of: appModel.syncDataRevision) { _, _ in
            if ready { stream.loadFeed(worker: worker, workflowModel: workflowModel) }
        }
    }

    private func headerView(waitingCount: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("For You")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.primary)
                HStack(spacing: 4) {
                    Text(
                        waitingCount == 0
                            ? "All caught up · 0 waiting on you"
                            : "\(waitingCount) waiting on you"
                    )
                    if let activeApp = stream.appFilter {
                        Text("· \(activeApp)")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Menu {
                Section("Sort") {
                    ForEach(ForYouSortOrder.allCases) { order in
                        Button {
                            stream.sortOrder = order
                        } label: {
                            if stream.sortOrder == order {
                                Label(order.rawValue, systemImage: "checkmark")
                            } else {
                                Text(order.rawValue)
                            }
                        }
                    }
                }
                if !stream.availableApps.isEmpty {
                    Section("Filter by App") {
                        Button {
                            stream.appFilter = nil
                        } label: {
                            if stream.appFilter == nil {
                                Label("All apps", systemImage: "checkmark")
                            } else {
                                Text("All apps")
                            }
                        }
                        ForEach(stream.availableApps, id: \.self) { appName in
                            Button {
                                stream.appFilter = appName
                            } label: {
                                if stream.appFilter == appName {
                                    Label(appName, systemImage: "checkmark")
                                } else {
                                    Text(appName)
                                }
                            }
                        }
                    }
                }
            } label: {
                Label("Options", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button {
                stream.loadFeed(worker: worker, workflowModel: workflowModel)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(5)
            }
            .buttonStyle(.plain)
            .help("Refresh For You")
            .accessibilityLabel("Refresh For You")
        }
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(tokens.accent)
            Text("You’re all caught up")
                .font(.headline)
                .foregroundStyle(.primary)
            Text("Every message waiting on a reply has been handled.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open Inbox") {
                onOpenInbox()
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .controlSize(.small)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
        .notifdexSurface(.card)
    }

    private func quietNoiseFooter(noiseCount: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(
                noiseCount > 0
                    ? "\(noiseCount) lower-priority or automated \(noiseCount == 1 ? "alert" : "alerts") kept quiet in Inbox"
                    : "View all alerts, read history, and filters in Inbox"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button {
                onOpenInbox()
            } label: {
                HStack(spacing: 4) {
                    Text("Open Inbox")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .medium))
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(tokens.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.subtleFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tokens.hairline, lineWidth: 0.5)
        )
    }
}

@MainActor
private struct ForYouThreadCard: View {
    let alert: InboxEntry
    @ObservedObject var stream: ForYouWorkspaceModel
    @ObservedObject var appModel: AppModel
    @ObservedObject var workflowModel: WorkflowModel
    let tokens: ThemeTokens
    let onOpenInInbox: () -> Void

    private var cardContext: ForYouCardContext? {
        stream.cardContexts[alert.id]
    }

    private var isLoadingCard: Bool {
        stream.loadingCardIDs.contains(alert.id) || cardContext == nil
    }

    private var isEditing: Bool {
        stream.editingCardID == alert.id
    }

    private var isSending: Bool {
        stream.sendingCardIDs.contains(alert.id)
    }

    private var isArchiveExpanded: Bool {
        stream.expandedArchiveIDs.contains(alert.id)
    }

    private var senderDisplayName: String {
        let person = alert.personName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !person.isEmpty { return person }
        let title = alert.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? alert.app : title
    }

    private var messagePreview: String {
        let body = alert.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { return body }
        let subtitle = alert.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subtitle.isEmpty { return subtitle }
        return alert.title
    }

    private var initials: String {
        let parts = senderDisplayName
            .split(whereSeparator: { $0.isWhitespace })
            .prefix(2)
            .compactMap { $0.first.map(String.init) }
        let joined = parts.joined().uppercased()
        return joined.isEmpty ? "?" : joined
    }

    private var compactRelativeTime: String {
        let elapsed = max(0, Date().timeIntervalSince1970 - alert.capturedAt)
        if elapsed < 60 { return "now" }
        if elapsed < 3600 { return "\(Int(elapsed / 60))m" }
        if elapsed < 86_400 { return "\(Int(elapsed / 3600))h" }
        return "\(Int(elapsed / 86_400))d"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            threadRail

            VStack(alignment: .leading, spacing: 10) {
                metaRow
                incomingMessage
                if let cardContext, cardContext.hasArchiveContext {
                    archiveDisclosure(for: cardContext)
                }
                draftBubble
                actionRow
                if let errorText = stream.inlineErrorByID[alert.id] {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .notifdexSurface(.card)
        .task(id: "\(alert.id)::\(alert.personID ?? "")") {
            await stream.ensureCardLoaded(
                alert: alert,
                appModel: appModel,
                workflowModel: workflowModel
            )
        }
    }

    private var threadRail: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                avatarCircle
                Circle()
                    .fill(tokens.accent)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1))
                    .offset(x: 1, y: -1)
            }

            Rectangle()
                .fill(tokens.hairlineStrong)
                .frame(width: 1.5)
                .frame(minHeight: 28, maxHeight: .infinity)

            Text("You")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(tokens.subtleFill))
                .overlay(Circle().strokeBorder(tokens.hairline, lineWidth: 0.75))
        }
        .frame(width: 34)
    }

    @ViewBuilder
    private var avatarCircle: some View {
        if let personID = alert.personID,
           let data = workflowModel.appleContactAvatars[personID],
           let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 32, height: 32)
                .clipShape(Circle())
        } else {
            Text(initials)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(tokens.accent.opacity(0.14)))
                .overlay(Circle().strokeBorder(tokens.accent.opacity(0.28), lineWidth: 0.75))
        }
    }

    private var metaRow: some View {
        HStack(spacing: 5) {
            Text(senderDisplayName)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("·")
                .foregroundStyle(.tertiary)
            Text(alert.app)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(tokens.accent)
                .lineLimit(1)
            Text("·")
                .foregroundStyle(.tertiary)
            Text(compactRelativeTime)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if alert.isFlagged {
                Image(systemName: "flag.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
        }
    }

    private var incomingMessage: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !alert.subtitle.isEmpty && alert.subtitle != messagePreview && alert.subtitle != senderDisplayName {
                Text(alert.subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(messagePreview)
                .font(.system(size: 13.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func archiveDisclosure(for context: ForYouCardContext) -> some View {
        let messages = context.confirmedArchiveMessages
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                stream.toggleArchiveExpanded(for: alert.id)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isArchiveExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Archive context (\(messages.count))")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if isArchiveExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(messages.suffix(4)) { message in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(message.direction == .outbound ? "You" : senderDisplayName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(message.direction == .outbound ? tokens.accent : .primary)
                                Spacer(minLength: 4)
                                Text(message.sentAt, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(message.bodyPlain)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tokens.subtleFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tokens.hairline, lineWidth: 0.5)
                )
            }
        }
    }

    private var draftBubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10.5))
                    .foregroundStyle(tokens.accent)
                Text(
                    isLoadingCard
                        ? "Drafting on-device…"
                        : (cardContext?.provenance.caption ?? "From alert only")
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

                Spacer(minLength: 6)

                if let cardContext, cardContext.draftOptions.count > 1, !isEditing {
                    HStack(spacing: 4) {
                        ForEach(Array(cardContext.draftOptions.enumerated()), id: \.element.id) { index, option in
                            let selected = (stream.selectedDraftIndexByID[alert.id] ?? 0) == index
                                && stream.customDraftTextByID[alert.id] == nil
                            Button {
                                stream.selectDraftOption(index, for: alert.id)
                            } label: {
                                Text(option.label)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        Capsule().fill(selected ? tokens.accent.opacity(0.16) : Color.clear)
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(selected ? tokens.accent.opacity(0.4) : tokens.hairline, lineWidth: 0.5)
                                    )
                                    .foregroundStyle(selected ? tokens.accent : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if isLoadingCard {
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(tokens.hairlineStrong.opacity(0.45))
                        .frame(height: 10)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(tokens.hairlineStrong.opacity(0.32))
                        .frame(maxWidth: 240, minHeight: 10, maxHeight: 10)
                }
                .padding(.vertical, 2)
            } else if isEditing {
                TextEditor(text: stream.draftBinding(for: alert.id))
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(minHeight: 68, maxHeight: 120)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor).opacity(0.55))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(tokens.accent.opacity(0.5), lineWidth: 0.75)
                    )
            } else {
                let text = stream.replyText(for: alert.id)
                Text(text.isEmpty ? "Write a quick reply…" : text)
                    .font(.callout)
                    .foregroundStyle(text.isEmpty ? .tertiary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tokens.subtleFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isEditing ? tokens.accent.opacity(0.45) : tokens.hairline, lineWidth: 0.75)
        )
    }

    private var actionRow: some View {
        let plan = cardContext?.routePlan
        let primaryLabel = plan?.primaryActionLabel ?? "Copy draft"
        let isDirect = plan?.ctaTier == .directAPI
        let secondaryOpen = plan.flatMap { stream.secondaryOpenLabel(for: alert, plan: $0) }
        let draftEmpty = stream.replyText(for: alert.id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 8) {
            Button {
                Task {
                    await stream.performPrimaryAction(
                        for: alert,
                        appModel: appModel,
                        workflowModel: workflowModel
                    )
                }
            } label: {
                HStack(spacing: 5) {
                    if isSending {
                        ProgressView().controlSize(.mini)
                        Text("Sending…")
                    } else {
                        Image(systemName: isDirect ? "paperplane.fill" : "doc.on.clipboard")
                        Text(primaryLabel)
                    }
                }
                .font(.caption.weight(.semibold))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            .controlSize(.small)
            .disabled(isLoadingCard || isSending || draftEmpty)

            if let secondaryOpen, let plan {
                Button {
                    stream.performSecondaryOpen(for: alert, plan: plan)
                } label: {
                    Label(secondaryOpen, systemImage: "arrow.up.forward.app")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .controlSize(.small)
                .disabled(isSending)
            }

            Button {
                stream.toggleEditing(for: alert.id)
            } label: {
                Label(isEditing ? "Done" : "Edit", systemImage: isEditing ? "checkmark" : "pencil")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .controlSize(.small)
            .disabled(isLoadingCard || isSending)

            Button {
                stream.skip(alert: alert, workflowModel: workflowModel)
            } label: {
                Label("Skip", systemImage: "forward.end")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)

            Button {
                stream.snoozeLater(alert: alert, workflowModel: workflowModel)
            } label: {
                Label("Later", systemImage: "clock")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)

            Spacer(minLength: 4)

            Menu {
                Button {
                    onOpenInInbox()
                } label: {
                    Label("Open in Inbox", systemImage: "tray")
                }
                Divider()
                Button(role: .destructive) {
                    stream.mute(alert: alert, workflowModel: workflowModel)
                } label: {
                    Label("Mute / Hide", systemImage: "eye.slash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(5)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("More actions")
        }
    }
}
#endif
