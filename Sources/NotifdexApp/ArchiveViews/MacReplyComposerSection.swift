#if os(macOS)
import AppKit
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI

/// Structured outcome for a macOS native reply attempt (#347).
enum MacNativeReplyOutcome: Equatable, Sendable {
    case sent(message: ArchiveMessage, receipt: NativeReplyReceipt)
    case failed(outboxEntry: ReplyOutboxEntry, errorCode: ConnectorErrorCode)
}

/// Observable controller for `MacReplyComposerSection` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class MacReplyComposerState: ObservableObject {
    @Published var draftText = ""
    @Published var draftOptions: [ReplyDraftOption] = []
    @Published var draftGeneratorKind: ReplyDraftGeneratorKind?
    @Published var isGeneratingDrafts = false
    @Published var isSending = false
    @Published var failedOutboxEntry: ReplyOutboxEntry?
    @Published var inlineErrorCode: ConnectorErrorCode?
    @Published var statusNotice: String?

    init(pendingFailedOutboxEntry: ReplyOutboxEntry? = nil) {
        self.failedOutboxEntry = pendingFailedOutboxEntry
        self.inlineErrorCode = pendingFailedOutboxEntry?.lastErrorCode
    }

    func reset(pendingFailedOutboxEntry: ReplyOutboxEntry?) {
        draftText = ""; draftOptions = []; draftGeneratorKind = nil
        isGeneratingDrafts = false; isSending = false
        failedOutboxEntry = pendingFailedOutboxEntry
        inlineErrorCode = pendingFailedOutboxEntry?.lastErrorCode
        statusNotice = nil
    }
}

/// Inline reply composer card for the macOS Inbox detail pane (#347, #351, #352).
///
/// Adapts automatically to `ReplyRoutePlan`: native API send (optimistic + idempotent retry + Copy & Open
/// fallback) vs. deep-link handoff (`NSPasteboard.general` + `NSWorkspace.shared.open` + unconfirmed journal),
/// plus 1-tap on-device "Draft Reply" chips and quick-call/open action buttons.
@MainActor
struct MacReplyComposerSection: View {
    private let contextID: String
    private let appID: String
    private let routePlan: ReplyRoutePlan
    private let conversation: ArchiveConversation?
    private let draftContext: ReplyDraftContext
    private let pendingFailedOutboxEntry: ReplyOutboxEntry?
    private let onGenerateDrafts: (@Sendable (ReplyDraftContext) async throws -> ReplyDraftResult)?
    private let onSendNativeReply: (@Sendable (NativeReplyDraft, String) async throws -> MacNativeReplyOutcome)?
    private let onRetryNativeReply: (@Sendable (String, String, String, String) async throws -> MacNativeReplyOutcome)?
    private let onRecordHandoffReply: (@Sendable (String) async throws -> Void)?
    private let onOpenURL: (@MainActor (URL, URL?) -> Bool)?
    private let onReplyCompleted: (@MainActor (String) -> Void)?

    @StateObject private var uiState: MacReplyComposerState
    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    init(
        contextID: String,
        appID: String,
        routePlan: ReplyRoutePlan,
        conversation: ArchiveConversation? = nil,
        draftContext: ReplyDraftContext,
        pendingFailedOutboxEntry: ReplyOutboxEntry? = nil,
        onGenerateDrafts: (@Sendable (ReplyDraftContext) async throws -> ReplyDraftResult)? = nil,
        onSendNativeReply: (@Sendable (NativeReplyDraft, String) async throws -> MacNativeReplyOutcome)? = nil,
        onRetryNativeReply: (@Sendable (String, String, String, String) async throws -> MacNativeReplyOutcome)? = nil,
        onRecordHandoffReply: (@Sendable (String) async throws -> Void)? = nil,
        onOpenURL: (@MainActor (URL, URL?) -> Bool)? = nil,
        onReplyCompleted: (@MainActor (String) -> Void)? = nil
    ) {
        self.contextID = contextID; self.appID = appID; self.routePlan = routePlan
        self.conversation = conversation; self.draftContext = draftContext
        self.pendingFailedOutboxEntry = pendingFailedOutboxEntry
        self.onGenerateDrafts = onGenerateDrafts; self.onSendNativeReply = onSendNativeReply
        self.onRetryNativeReply = onRetryNativeReply; self.onRecordHandoffReply = onRecordHandoffReply
        self.onOpenURL = onOpenURL; self.onReplyCompleted = onReplyCompleted
        _uiState = StateObject(wrappedValue: MacReplyComposerState(pendingFailedOutboxEntry: pendingFailedOutboxEntry))
    }

    private var tokens: ThemeTokens { ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark) }
    private var trimmedDraft: String { uiState.draftText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasActionableSurface: Bool {
        routePlan.canReplyNatively
            || routePlan.handoffTarget != nil
            || !routePlan.quickActions.isEmpty
            || routePlan.ctaTier == .copyDraft
    }

    var body: some View {
        Group {
            if hasActionableSurface {
                VStack(alignment: .leading, spacing: 10) {
                    headerRow
                    editorCard
                    if !uiState.draftOptions.isEmpty { draftChipsRow }
                    primaryActionsRow
                    if let errorCode = uiState.inlineErrorCode { errorBanner(for: errorCode) }
                    if let notice = uiState.statusNotice {
                        Label(notice, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    if !routePlan.quickActions.isEmpty { quickActionsBar }
                }
                .padding(12)
                .notifdexSurface(.card)
            }
        }
        .onChange(of: contextID) { _, _ in uiState.reset(pendingFailedOutboxEntry: pendingFailedOutboxEntry) }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Label("Reply", systemImage: "arrowshape.turn.up.left")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            if routePlan.canReplyNatively {
                Text("Direct API")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(Capsule().fill(tokens.accent.opacity(0.14)))
                    .foregroundStyle(tokens.accent)
            }
            Spacer(minLength: 8)
            Button { Task { await generateDrafts() } } label: {
                HStack(spacing: 4) {
                    if uiState.isGeneratingDrafts { ProgressView().controlSize(.mini); Text("Drafting…") }
                    else { Image(systemName: "sparkles"); Text("Draft Reply") }
                }
                .font(.caption.weight(.semibold))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .controlSize(.small)
            .disabled(uiState.isGeneratingDrafts || uiState.isSending)
        }
    }

    private var editorCard: some View {
        ZStack(alignment: .topLeading) {
            if uiState.draftText.isEmpty {
                Text("Write a reply or generate an on-device draft…")
                    .font(.callout).foregroundStyle(.tertiary)
                    .padding(.horizontal, 8).padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $uiState.draftText)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(minHeight: 70, maxHeight: 120)
                .disabled(uiState.isSending)
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.subtleFill))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.75))
    }

    private var draftChipsRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(uiState.draftOptions) { option in
                        let selected = uiState.draftText == option.body
                        Button { uiState.draftText = option.body; uiState.statusNotice = nil } label: {
                            Text(option.label)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Capsule().fill(selected ? tokens.accent.opacity(0.18) : tokens.subtleFill))
                                .overlay(Capsule().strokeBorder(selected ? tokens.accent.opacity(0.45) : tokens.hairline, lineWidth: 0.5))
                                .foregroundStyle(selected ? tokens.accent : .primary)
                        }
                        .buttonStyle(.plain)
                        .disabled(uiState.isSending)
                    }
                }
            }
            if let kind = uiState.draftGeneratorKind {
                Text(kind == .appleFoundationModels ? "Apple Intelligence · On-device" : "On-device draft")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var primaryActionsRow: some View {
        HStack(spacing: 8) {
            switch routePlan.ctaTier {
            case .directAPI:
                if case .nativeAPI(let providerID, let accountID, let providerThreadID) = routePlan.mode {
                    Button {
                        Task { await sendNative(providerID: providerID, accountID: accountID, providerThreadID: providerThreadID) }
                    } label: {
                        HStack(spacing: 5) {
                            if uiState.isSending { ProgressView().controlSize(.mini); Text("Sending…") }
                            else { Image(systemName: "paperplane.fill"); Text(routePlan.primaryActionLabel) }
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .controlSize(.small)
                    .disabled(trimmedDraft.isEmpty || uiState.isSending)
                }

                if let secondaryLabel = routePlan.secondaryOpenLabel,
                   let secondaryURL = routePlan.secondaryOpenURL {
                    Button {
                        _ = openURLWithFallback(primary: secondaryURL, fallback: routePlan.secondaryOpenFallbackURL)
                    } label: {
                        Label(secondaryLabel, systemImage: "arrow.up.forward.app")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .controlSize(.small)
                    .disabled(uiState.isSending)
                }

            case .copyAndOpenChat:
                if let target = routePlan.handoffTarget {
                    Button { performHandoff(target: target) } label: {
                        Label(routePlan.primaryActionLabel, systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .controlSize(.small)
                }

            case .copyDraft:
                Button { performCopyOnly() } label: {
                    Label(routePlan.primaryActionLabel, systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .controlSize(.small)
                .disabled(trimmedDraft.isEmpty)

                if let secondaryLabel = routePlan.secondaryOpenLabel,
                   let secondaryURL = routePlan.secondaryOpenURL {
                    Button {
                        _ = openURLWithFallback(primary: secondaryURL, fallback: routePlan.secondaryOpenFallbackURL)
                    } label: {
                        Label(secondaryLabel, systemImage: "arrow.up.forward.app")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .controlSize(.small)
                }
            }

            Spacer(minLength: 4)
            if !uiState.draftText.isEmpty {
                Button("Clear") { uiState.draftText = ""; uiState.statusNotice = nil }
                    .buttonStyle(.plain)
                    .font(.caption).foregroundStyle(.secondary)
                    .disabled(uiState.isSending)
            }
        }
    }

    private func errorBanner(for errorCode: ConnectorErrorCode) -> some View {
        let nativeTuple: (String, String, String)? = {
            if case .nativeAPI(let pID, let aID, let tID) = routePlan.mode { return (pID, aID, tID) }
            return nil
        }()
        let providerName = macProviderDisplayName(for: nativeTuple?.0 ?? appID)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption)
                Text(macNonPIIErrorMessage(for: errorCode, providerName: providerName))
                    .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if let entry = uiState.failedOutboxEntry, let (pID, aID, tID) = nativeTuple {
                    Button { Task { await retryFailed(entry: entry, providerID: pID, accountID: aID, providerThreadID: tID) } } label: {
                        Label("Retry", systemImage: "arrow.clockwise").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular)).controlSize(.small).disabled(uiState.isSending)
                }
                if let secondaryLabel = routePlan.secondaryOpenLabel,
                   let secondaryURL = routePlan.secondaryOpenURL {
                    Button {
                        _ = openURLWithFallback(primary: secondaryURL, fallback: routePlan.secondaryOpenFallbackURL)
                    } label: {
                        Label(secondaryLabel, systemImage: "arrow.up.forward.app").font(.caption.weight(.medium))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle)).controlSize(.small)
                }
            }
        }
    }

    private var quickActionsBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(tokens.hairline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(routePlan.quickActions) { action in
                        Button { _ = openURLWithFallback(primary: action.primaryURL, fallback: action.fallbackURL) } label: {
                            Label(action.label, systemImage: quickActionSymbol(for: action))
                                .font(.caption2.weight(.medium))
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .controlSize(.mini)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func generateDrafts() async {
        uiState.isGeneratingDrafts = true
        defer { uiState.isGeneratingDrafts = false }
        let context = draftContext
        do {
            let result: ReplyDraftResult
            if let onGenerateDrafts {
                result = try await onGenerateDrafts(context)
            } else {
                let engine = ReplyDraftEngine.makeOnDeviceGroundedEngine()
                result = try await Task.detached(priority: .userInitiated) { try await engine.generateDrafts(context: context) }.value
            }
            if !Task.isCancelled {
                uiState.draftOptions = result.options
                uiState.draftGeneratorKind = result.generatorKind
            }
        } catch {
            if !Task.isCancelled { uiState.statusNotice = nil; uiState.inlineErrorCode = .unknown }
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
            guard let onSendNativeReply else { throw ConnectorError(code: .unsupportedCapability) }
            return try await onSendNativeReply(draft, providerID)
        }
    }

    private func retryFailed(entry: ReplyOutboxEntry, providerID: String, accountID: String, providerThreadID: String) async {
        await runNativeAction(providerID: providerID) {
            guard let onRetryNativeReply else { throw ConnectorError(code: .unsupportedCapability) }
            return try await onRetryNativeReply(entry.clientIdempotencyKey, accountID, providerID, providerThreadID)
        }
    }

    private func runNativeAction(providerID: String, work: () async throws -> MacNativeReplyOutcome) async {
        uiState.isSending = true; uiState.inlineErrorCode = nil; uiState.statusNotice = nil
        defer { uiState.isSending = false }
        let providerName = macProviderDisplayName(for: providerID)
        do {
            switch try await work() {
            case .sent:
                uiState.draftText = ""; uiState.draftOptions = []
                uiState.failedOutboxEntry = nil; uiState.inlineErrorCode = nil
                uiState.statusNotice = "Sent via \(providerName)"
                onReplyCompleted?("Sent via \(providerName)")
            case .failed(let entry, let errorCode):
                uiState.failedOutboxEntry = entry; uiState.inlineErrorCode = errorCode
            }
        } catch {
            uiState.inlineErrorCode = classifyError(error)
        }
    }

    private func performCopyOnly() {
        let body = trimmedDraft
        guard !body.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(body, forType: .string)
        let notice = "Copied draft to clipboard"
        uiState.statusNotice = notice
        if let onRecordHandoffReply {
            let completed = onReplyCompleted
            Task { @MainActor in
                try? await onRecordHandoffReply(body)
                completed?(notice)
            }
        } else {
            onReplyCompleted?(notice)
        }
    }

    private func performHandoff(target: HandoffReplyTarget) {
        let body = trimmedDraft
        if !body.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body, forType: .string)
            let notice = "Copied draft — paste to send in \(macProviderDisplayName(for: target.providerID))"
            uiState.statusNotice = notice
            if let onRecordHandoffReply {
                let completed = onReplyCompleted
                Task { @MainActor in
                    try? await onRecordHandoffReply(body)
                    completed?(notice)
                }
            } else {
                onReplyCompleted?(notice)
            }
        }
        _ = openURLWithFallback(primary: target.destinationURL, fallback: target.fallbackURL)
    }

    @discardableResult
    private func openURLWithFallback(primary: URL, fallback: URL?) -> Bool {
        if let onOpenURL { return onOpenURL(primary, fallback) }
        if NSWorkspace.shared.open(primary) { return true }
        if let fallback, fallback != primary { return NSWorkspace.shared.open(fallback) }
        return false
    }

    private func macProviderDisplayName(for providerID: String) -> String {
        switch providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "github": return "GitHub"
        case "whatsapp": return "WhatsApp"
        case "linkedin": return "LinkedIn"
        case "instagram": return "Instagram"
        case "wechat", "weixin": return "WeChat"
        case "x", "twitter": return "X"
        case "messages", "imessage", "sms": return "Messages"
        case "mail", "email", "gmail": return "Mail"
        case "slack": return "Slack"
        case "linear": return "Linear"
        default:
            let t = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "App" : t.capitalized
        }
    }

    private func macNonPIIErrorMessage(for code: ConnectorErrorCode, providerName: String) -> String {
        switch code {
        case .forbidden: return "\(providerName) denied reply permission (HTTP 403). Your token may lack write scope — use Copy & Open in \(providerName)."
        case .unauthorized, .tokenMissing, .tokenExpired: return "\(providerName) rejected the credential. Reconnect your account in Settings or use Copy & Open."
        case .rateLimited, .deviceAuthSlowDown: return "\(providerName) rate limit reached. Wait a moment and click Retry."
        case .networkUnavailable, .timeout: return "Could not reach \(providerName). Check your connection and click Retry."
        case .serverError, .invalidResponse: return "\(providerName) returned an unexpected response. Click Retry or use Copy & Open."
        case .storageError: return "Local archive storage could not be updated. Click Retry."
        case .unsupportedCapability: return "Native replies are not enabled for \(providerName). Use Copy & Open instead."
        case .cancelled: return "Reply sending was cancelled. Click Retry when ready."
        case .deviceAuthPending, .deviceAuthExpired, .deviceAuthDenied, .unknown: return "Could not send reply via \(providerName). Click Retry or use Copy & Open."
        }
    }

    private func quickActionSymbol(for action: QuickActionTarget) -> String {
        switch action.channel {
        case .phone: return "phone.fill"
        case .facetimeAudio: return "phone.arrow.up.right.fill"
        case .facetimeVideo: return "video.fill"
        case .messages: return "message.fill"
        case .mail: return "envelope.fill"
        case .whatsapp: return "phone.bubble.fill"
        case .linkedin: return "briefcase.fill"
        case .instagram: return "camera.fill"
        case .x: return "at"
        case .wechat: return "bubble.left.and.bubble.right.fill"
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .slack: return "number"
        case .linear: return "square.stack.3d.up.fill"
        }
    }

    private func classifyError(_ error: Error) -> ConnectorErrorCode {
        if let e = error as? ConnectorError { return e.code }
        if error is ArchiveDatabaseError { return .storageError }
        return error is CancellationError ? .cancelled : .unknown
    }
}
#endif
