import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI
import UIKit

/// Inline reply composer `Section` for iOS `AlertDetailSheet` (#347, #351, #352).
///
/// Adapts automatically to `ReplyRoutePlan`: native official API send (optimistic + idempotent retry
/// + Copy & Open fallback) vs. deep-link handoff (clipboard + unconfirmed journal + fallback URL),
/// plus 1-tap on-device "Draft Reply" chips and optional quick-call buttons.
struct ReplyComposerSection: View {
    private let taskKey: String
    private let observationID: Int64?
    private let appID: String
    private let conversation: ArchiveConversation?
    private let personID: String?
    private let personHandles: [ContactChannelHandle]
    private let threadWebURL: URL?
    private let senderHandle: String
    private let draftContext: ReplyDraftContext
    private let replyCoordinator: ArchiveReplyCoordinator?
    private let preloadedRoutePlan: ReplyRoutePlan?
    private let onGenerateDrafts: (@Sendable (ReplyDraftContext) async throws -> ReplyDraftResult)?
    private let onSendNativeReply: (@Sendable (NativeReplyDraft, String) async throws -> NativeReplySendOutcome)?
    private let onRetryNativeReply: (@Sendable (String, String, String, String) async throws -> NativeReplySendOutcome)?
    private let onRecordHandoffReply: (@Sendable (String) async throws -> Void)?
    private let onOpenURL: (@MainActor (URL, URL?) -> Void)?
    private let onReplySent: (@MainActor (String) -> Void)?
    private let onToast: ((String) -> Void)?

    @State private var resolvedRoutePlan: ReplyRoutePlan?
    @State private var draftText = ""
    @State private var draftOptions: [ReplyDraftOption] = []
    @State private var draftGeneratorKind: ReplyDraftGeneratorKind?
    @State private var isGeneratingDrafts = false
    @State private var isSending = false
    @State private var failedOutboxEntry: ReplyOutboxEntry?
    @State private var inlineErrorCode: ConnectorErrorCode?
    @State private var statusBanner: String?

    init(
        observationID: Int64,
        appID: String,
        conversation: ArchiveConversation? = nil,
        personID: String? = nil,
        personHandles: [ContactChannelHandle] = [],
        draftContext: ReplyDraftContext,
        replyCoordinator: ArchiveReplyCoordinator,
        threadWebURL: URL? = nil,
        senderHandle: String = "self",
        onReplySent: (@MainActor (String) -> Void)? = nil,
        onToast: ((String) -> Void)? = nil
    ) {
        self.taskKey = "\(observationID)::\(conversation?.conversationID ?? appID)"
        self.observationID = observationID
        self.appID = appID; self.conversation = conversation; self.personID = personID
        self.personHandles = personHandles; self.threadWebURL = threadWebURL
        self.senderHandle = senderHandle; self.draftContext = draftContext
        self.replyCoordinator = replyCoordinator; self.preloadedRoutePlan = nil
        self.onGenerateDrafts = nil; self.onSendNativeReply = nil; self.onRetryNativeReply = nil
        self.onRecordHandoffReply = nil; self.onOpenURL = nil
        self.onReplySent = onReplySent; self.onToast = onToast
    }

    init(
        routePlan: ReplyRoutePlan,
        appID: String,
        conversation: ArchiveConversation? = nil,
        draftContext: ReplyDraftContext,
        pendingOutboxEntry: ReplyOutboxEntry? = nil,
        onGenerateDrafts: (@Sendable (ReplyDraftContext) async throws -> ReplyDraftResult)? = nil,
        onSendNativeReply: (@Sendable (NativeReplyDraft, String) async throws -> NativeReplySendOutcome)? = nil,
        onRetryNativeReply: (@Sendable (String, String, String, String) async throws -> NativeReplySendOutcome)? = nil,
        onRecordHandoffReply: (@Sendable (String) async throws -> Void)? = nil,
        onOpenURL: (@MainActor (URL, URL?) -> Void)? = nil,
        onReplySent: (@MainActor (String) -> Void)? = nil,
        onToast: ((String) -> Void)? = nil
    ) {
        self.taskKey = conversation?.conversationID ?? appID
        self.observationID = nil
        self.appID = appID; self.conversation = conversation; self.personID = nil
        self.personHandles = []; self.threadWebURL = nil; self.senderHandle = "self"
        self.draftContext = draftContext; self.replyCoordinator = nil
        self.preloadedRoutePlan = routePlan; self.onGenerateDrafts = onGenerateDrafts
        self.onSendNativeReply = onSendNativeReply; self.onRetryNativeReply = onRetryNativeReply
        self.onRecordHandoffReply = onRecordHandoffReply; self.onOpenURL = onOpenURL
        self.onReplySent = onReplySent; self.onToast = onToast
        _failedOutboxEntry = State(initialValue: pendingOutboxEntry)
        _inlineErrorCode = State(initialValue: pendingOutboxEntry?.lastErrorCode)
    }

    private var activePlan: ReplyRoutePlan? { preloadedRoutePlan ?? resolvedRoutePlan }
    private var trimmedDraft: String { draftText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var callQuickActions: [QuickActionTarget] {
        (activePlan?.quickActions ?? []).filter { $0.kind == .call || $0.kind == .audioCall || $0.kind == .videoCall }
    }

    var body: some View {
        Group {
            if let plan = activePlan, plan.canReplyNatively || plan.handoffTarget != nil || !plan.quickActions.isEmpty {
                Section {
                    draftEditorRow
                    if !draftOptions.isEmpty { draftChipsRow }
                    primaryActionRow(for: plan)
                    if let errorCode = inlineErrorCode { errorBannerRow(errorCode: errorCode, plan: plan) }
                    if let statusBanner {
                        Label(statusBanner, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(NotifdexTheme.celadon)
                    }
                    if !callQuickActions.isEmpty { quickCallStrip }
                } header: {
                    HStack(spacing: 6) {
                        Text("Reply")
                        Spacer()
                        if plan.canReplyNatively {
                            Text("Direct API")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                    }
                } footer: {
                    switch plan.ctaTier {
                    case .directAPI:
                        Text("Drafts are generated on-device and never sent automatically. Replies post via your connected account.")
                    case .copyAndOpenChat:
                        Text("Drafts are generated on-device. Copy & Open copies your draft to the clipboard and opens the conversation without embedding text in URLs.")
                    case .copyDraft:
                        Text("Drafts are generated on-device. Copy draft places your reply on the clipboard without embedding text in URLs.")
                    }
                }
            }
        }
        .task(id: taskKey) {
            await loadPlanAndOutbox()
            guard preloadedRoutePlan == nil, let replyCoordinator else { return }
            for await _ in replyCoordinator.changeBus.events(matching: .archive) {
                if Task.isCancelled { break }
                await loadPlanAndOutbox()
            }
        }
    }

    private var draftEditorRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Write a reply…", text: $draftText, axis: .vertical)
                .lineLimit(3...6)
                .font(.callout)
                .disabled(isSending)

            HStack(spacing: 8) {
                Button { Task { await generateDrafts() } } label: {
                    if isGeneratingDrafts {
                        HStack(spacing: 5) { ProgressView().controlSize(.mini); Text("Drafting…") }
                    } else {
                        Label("Draft Reply", systemImage: "sparkles")
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isGeneratingDrafts || isSending)

                if !draftText.isEmpty {
                    Button("Clear") { draftText = ""; statusBanner = nil }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                        .disabled(isSending)
                }

                Spacer(minLength: 4)
                if let kind = draftGeneratorKind {
                    Text(kind == .appleFoundationModels ? "Apple Intelligence" : "On-device draft")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var draftChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(draftOptions) { option in
                    let selected = draftText == option.body
                    Button { draftText = option.body; statusBanner = nil } label: {
                        Text(option.label)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(selected ? NotifdexTheme.prussian.opacity(0.20) : Color(.secondarySystemFill)))
                            .foregroundStyle(selected ? NotifdexTheme.prussian : .primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSending)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func primaryActionRow(for plan: ReplyRoutePlan) -> some View {
        switch plan.ctaTier {
        case .directAPI:
            if case .nativeAPI(let providerID, let accountID, let providerThreadID) = plan.mode,
               plan.canReplyNatively {
                HStack(spacing: 10) {
                    Button {
                        Task { await sendNative(providerID: providerID, accountID: accountID, providerThreadID: providerThreadID) }
                    } label: {
                        HStack(spacing: 6) {
                            if isSending { ProgressView().controlSize(.small); Text("Sending…") }
                            else { Image(systemName: "paperplane.fill"); Text(plan.primaryActionLabel) }
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(NotifdexTheme.prussian)
                    .disabled(trimmedDraft.isEmpty || isSending)

                    if let secondaryLabel = plan.secondaryOpenLabel,
                       let secondaryURL = plan.secondaryOpenURL {
                        Button {
                            openTargetURL(primary: secondaryURL, fallback: plan.secondaryOpenFallbackURL)
                        } label: {
                            Text(secondaryLabel)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isSending)
                    }
                }
            }
        case .copyAndOpenChat:
            if let target = plan.handoffTarget {
                Button { performHandoff(target: target) } label: {
                    Label(plan.primaryActionLabel, systemImage: "arrow.up.forward.app")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(NotifdexTheme.color(for: appID))
            }
        case .copyDraft:
            HStack(spacing: 10) {
                Button {
                    copyDraftToClipboardAndJournal(providerID: plan.handoffTarget?.providerID ?? appID)
                } label: {
                    Label(plan.primaryActionLabel, systemImage: "doc.on.clipboard")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(NotifdexTheme.color(for: appID))
                .disabled(trimmedDraft.isEmpty)

                if let secondaryLabel = plan.secondaryOpenLabel,
                   let secondaryURL = plan.secondaryOpenURL {
                    Button {
                        openTargetURL(primary: secondaryURL, fallback: plan.secondaryOpenFallbackURL)
                    } label: {
                        Text(secondaryLabel)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func copyDraftToClipboardAndJournal(providerID: String) {
        let body = trimmedDraft
        guard !body.isEmpty else { return }
        UIPasteboard.general.string = body
        let targetAppID = appID.isEmpty ? providerID : appID
        let convID = conversation?.conversationID ?? "handoff::\(taskKey)"
        let acctID = conversation?.accountID; let threadID = conversation?.providerThreadID
        let subj = conversation?.subject ?? draftContext.conversationSubject ?? ""; let handle = senderHandle
        let obsID = observationID
        let participants = ArchiveRepository.handoffParticipants(
            conversationID: convID,
            appID: targetAppID,
            personHandles: personHandles,
            displayName: draftContext.senderDisplayName ?? ""
        )
        if let onRecordHandoffReply {
            Task { try? await onRecordHandoffReply(body) }
        } else if let replyCoordinator {
            Task {
                _ = try? await replyCoordinator.recordHandoffReply(
                    conversationID: convID, accountID: acctID, appID: targetAppID,
                    providerThreadID: threadID, subject: subj, senderHandle: handle,
                    bodyPlain: body, observationID: obsID, participants: participants
                )
            }
        }
        statusBanner = "Draft copied — paste to send in \(ReplyErrorPresentation.providerDisplayName(for: providerID))"
        onToast?("Draft copied to clipboard.")
    }

    private func errorBannerRow(errorCode: ConnectorErrorCode, plan: ReplyRoutePlan) -> some View {
        let nativeTuple: (String, String, String)? = {
            if case .nativeAPI(let pID, let aID, let tID) = plan.mode { return (pID, aID, tID) }
            return nil
        }()
        let providerName = ReplyErrorPresentation.providerDisplayName(for: nativeTuple?.0 ?? appID)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(NotifdexTheme.vermilion)
                    .padding(.top, 1)
                Text(ReplyErrorPresentation.userMessage(for: errorCode, providerDisplayName: providerName))
                    .font(.caption)
                    .foregroundStyle(NotifdexTheme.vermilion)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if let failedEntry = failedOutboxEntry, let (pID, aID, tID) = nativeTuple {
                    Button {
                        Task { await retryFailed(entry: failedEntry, providerID: pID, accountID: aID, providerThreadID: tID) }
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isSending)
                }
                if let handoffTarget = plan.handoffTarget {
                    Button { performHandoff(target: handoffTarget) } label: {
                        Label("Copy & Open in \(providerName)", systemImage: "arrow.up.forward.app")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var quickCallStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(callQuickActions) { action in
                    let icon = action.kind == .videoCall ? "video.fill" : (action.kind == .audioCall ? "phone.arrow.up.right.fill" : "phone.fill")
                    Button { openTargetURL(primary: action.primaryURL, fallback: action.fallbackURL) } label: {
                        Label(action.label, systemImage: icon).font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(NotifdexTheme.celadon)
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Actions

    private func loadPlanAndOutbox() async {
        if preloadedRoutePlan == nil, let replyCoordinator {
            let plan = try? await replyCoordinator.resolveReplyRoutePlan(
                appID: appID, conversation: conversation, personHandles: personHandles, threadWebURL: threadWebURL
            )
            if !Task.isCancelled { resolvedRoutePlan = plan }
        }
        if let conversation, let replyCoordinator {
            let entries = (try? await replyCoordinator.pendingOutboxEntries(conversationID: conversation.conversationID)) ?? []
            if !Task.isCancelled, let latestFailed = entries.last(where: { $0.lastErrorCode != nil }) {
                failedOutboxEntry = latestFailed
                inlineErrorCode = latestFailed.lastErrorCode
            }
        }
    }

    private func generateDrafts() async {
        isGeneratingDrafts = true
        defer { isGeneratingDrafts = false }
        do {
            let result: ReplyDraftResult
            if let onGenerateDrafts {
                result = try await onGenerateDrafts(draftContext)
            } else if let replyCoordinator {
                result = try await replyCoordinator.generateStyledReplyDrafts(
                    baseContext: draftContext,
                    conversationID: conversation?.conversationID,
                    observationID: observationID,
                    personID: personID
                )
            } else {
                let engine = ReplyDraftEngine.makeOnDeviceGroundedEngine(); let ctx = draftContext
                result = try await Task.detached(priority: .userInitiated) { try await engine.generateDrafts(context: ctx) }.value
            }
            if !Task.isCancelled {
                draftOptions = result.options
                draftGeneratorKind = result.generatorKind
            }
        } catch {
            if !Task.isCancelled { onToast?("Could not generate on-device drafts right now.") }
        }
    }

    private func sendNative(providerID: String, accountID: String, providerThreadID: String) async {
        let body = trimmedDraft
        guard !body.isEmpty else { return }
        let draft = NativeReplyDraft(
            accountID: accountID,
            conversationID: conversation?.conversationID ?? "native::\(providerID)::\(providerThreadID)",
            providerThreadID: providerThreadID,
            bodyPlain: body
        )
        await runNativeAction(providerID: providerID) {
            if let onSendNativeReply { return try await onSendNativeReply(draft, providerID) }
            if let replyCoordinator { return try await replyCoordinator.sendNativeReply(draft: draft, providerID: providerID, senderHandle: senderHandle) }
            throw ConnectorError(code: .unsupportedCapability)
        }
    }

    private func retryFailed(entry: ReplyOutboxEntry, providerID: String, accountID: String, providerThreadID: String) async {
        await runNativeAction(providerID: providerID) {
            if let onRetryNativeReply {
                return try await onRetryNativeReply(entry.clientIdempotencyKey, accountID, providerID, providerThreadID)
            }
            if let replyCoordinator {
                return try await replyCoordinator.retryFailedReply(
                    clientIdempotencyKey: entry.clientIdempotencyKey,
                    accountID: accountID, providerID: providerID, providerThreadID: providerThreadID
                )
            }
            throw ConnectorError(code: .unsupportedCapability)
        }
    }

    private func runNativeAction(providerID: String, work: () async throws -> NativeReplySendOutcome) async {
        isSending = true; inlineErrorCode = nil; statusBanner = nil
        defer { isSending = false }
        let providerName = ReplyErrorPresentation.providerDisplayName(for: providerID)
        do {
            switch try await work() {
            case .sent:
                draftText = ""; draftOptions = []; failedOutboxEntry = nil; inlineErrorCode = nil
                statusBanner = "Sent via \(providerName)"
                onReplySent?("Sent via \(providerName)")
                onToast?("Sent via \(providerName)")
            case .failed(let entry, let errorCode):
                failedOutboxEntry = entry; inlineErrorCode = errorCode
            }
        } catch {
            inlineErrorCode = ArchiveReplyCoordinator.classifyErrorCode(error)
        }
    }

    private func performHandoff(target: HandoffReplyTarget) {
        let body = trimmedDraft
        if !body.isEmpty {
            UIPasteboard.general.string = body
            let targetAppID = appID.isEmpty ? target.providerID : appID
            let convID = conversation?.conversationID ?? "handoff::\(taskKey)"
            let acctID = conversation?.accountID; let threadID = conversation?.providerThreadID
            let subj = conversation?.subject ?? draftContext.conversationSubject ?? ""; let handle = senderHandle
            let obsID = observationID
            let participants = ArchiveRepository.handoffParticipants(
                conversationID: convID,
                appID: targetAppID,
                personHandles: personHandles,
                displayName: draftContext.senderDisplayName ?? ""
            )
            if let onRecordHandoffReply {
                Task { try? await onRecordHandoffReply(body) }
            } else if let replyCoordinator {
                Task {
                    _ = try? await replyCoordinator.recordHandoffReply(
                        conversationID: convID, accountID: acctID, appID: targetAppID,
                        providerThreadID: threadID, subject: subj, senderHandle: handle,
                        bodyPlain: body, observationID: obsID, participants: participants
                    )
                }
            }
            statusBanner = "Draft copied — paste to send in \(ReplyErrorPresentation.providerDisplayName(for: target.providerID))"
            onToast?("Draft copied to clipboard.")
        }
        openTargetURL(primary: target.destinationURL, fallback: target.fallbackURL)
    }

    private func openTargetURL(primary: URL, fallback: URL?) {
        if let onOpenURL { onOpenURL(primary, fallback); return }
        IOSDeepLinkLauncher.open(primary: primary, fallback: fallback) { opened in
            if !opened { onToast?("Could not open app destination on this device.") }
        }
    }
}
