#if os(macOS)
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI

/// Observable loader state for `MacAlertReplySection` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class MacAlertReplyLoaderState: ObservableObject {
    @Published var routePlan: ReplyRoutePlan?
    @Published var conversation: ArchiveConversation?
    @Published var pendingFailedOutboxEntry: ReplyOutboxEntry?
    @Published var personNotes: String?
}

/// Bridges an `InboxEntry` + `AppModel` into `MacReplyComposerSection` without synchronous DB calls
/// or `@State` macros.
@MainActor
struct MacAlertReplySection: View {
    let alert: InboxEntry
    let personHandles: [ContactChannelHandle]
    let appModel: AppModel
    let reloadRevision: Int
    let onReplyCompleted: (@MainActor (String) -> Void)?

    @StateObject private var loader = MacAlertReplyLoaderState()

    init(
        alert: InboxEntry,
        personHandles: [ContactChannelHandle],
        appModel: AppModel,
        reloadRevision: Int = 0,
        onReplyCompleted: (@MainActor (String) -> Void)? = nil
    ) {
        self.alert = alert
        self.personHandles = personHandles
        self.appModel = appModel
        self.reloadRevision = reloadRevision
        self.onReplyCompleted = onReplyCompleted
    }

    private var draftContext: ReplyDraftContext {
        ReplyDraftContext(
            appID: alert.app,
            conversationSubject: loader.conversation?.subject
                ?? (alert.subtitle.isEmpty ? alert.title : alert.subtitle),
            notificationTitle: alert.title.isEmpty ? nil : alert.title,
            notificationBody: alert.body.isEmpty
                ? (alert.subtitle.isEmpty ? nil : alert.subtitle)
                : alert.body,
            senderDisplayName: alert.personName.isEmpty
                ? (alert.title.isEmpty ? nil : alert.title)
                : alert.personName,
            personNotes: loader.personNotes
        )
    }

    var body: some View {
        let alertID = alert.id
        let alertApp = alert.app
        let alertPersonID = alert.personID
        let alertPersonName = alert.personName
        let handlesSnapshot = personHandles
        let fallbackSubject = alert.subtitle.isEmpty ? alert.title : alert.subtitle
        let conversation = loader.conversation

        VStack(alignment: .leading, spacing: 0) {
            if let plan = loader.routePlan {
                MacReplyComposerSection(
                    contextID: "\(alertID)",
                    appID: alertApp,
                    routePlan: plan,
                    conversation: conversation,
                    draftContext: draftContext,
                    pendingFailedOutboxEntry: loader.pendingFailedOutboxEntry,
                    onGenerateDrafts: { [weak appModel] context in
                        guard let appModel else {
                            let engine = ReplyDraftEngine.makeOnDeviceGroundedEngine()
                            return try await engine.generateDrafts(context: context)
                        }
                        let resolvedNotes: String?
                        if let existingNotes = context.personNotes, !existingNotes.isEmpty {
                            resolvedNotes = existingNotes
                        } else if let alertPersonID, !alertPersonID.isEmpty {
                            resolvedNotes = await appModel.loadPersonNotesSummaryReadOnly(personID: alertPersonID)
                        } else {
                            resolvedNotes = nil
                        }
                        let request = DraftAssemblyRequest(
                            appID: alertApp,
                            conversationID: conversation?.conversationID,
                            observationID: alertID,
                            personID: alertPersonID,
                            conversationSubject: context.conversationSubject,
                            notificationTitle: context.notificationTitle,
                            notificationBody: context.notificationBody,
                            senderDisplayName: context.senderDisplayName,
                            senderHandle: context.senderHandle,
                            personNotes: resolvedNotes
                        )
                        return try await appModel.generateGroundedReplyDrafts(
                            request: request,
                            fallbackContext: context
                        )
                    },
                    onSendNativeReply: { [weak appModel] draft, providerID in
                        guard let appModel else {
                            throw ConnectorError(code: .unsupportedCapability, context: "macos_app_model_deallocated")
                        }
                        return try await appModel.sendNativeReply(draft: draft, providerID: providerID)
                    },
                    onRetryNativeReply: { [weak appModel] key, accountID, providerID, threadID in
                        guard let appModel else {
                            throw ConnectorError(code: .unsupportedCapability, context: "macos_app_model_deallocated")
                        }
                        return try await appModel.retryFailedReply(
                            clientIdempotencyKey: key,
                            accountID: accountID,
                            providerID: providerID,
                            providerThreadID: threadID
                        )
                    },
                    onRecordHandoffReply: { [weak appModel] bodyPlain in
                        guard let appModel else { return }
                        let convID = conversation?.conversationID ?? "handoff::obs::\(alertID)"
                        let participants = Self.handoffParticipants(
                            conversationID: convID,
                            appID: alertApp,
                            personHandles: handlesSnapshot,
                            displayName: alertPersonName
                        )
                        _ = try await appModel.recordHandoffReply(
                            conversationID: convID,
                            accountID: conversation?.accountID,
                            appID: alertApp,
                            providerThreadID: conversation?.providerThreadID,
                            subject: conversation?.subject ?? fallbackSubject,
                            senderHandle: "self",
                            bodyPlain: bodyPlain,
                            observationID: alertID,
                            participants: participants
                        )
                    },
                    onReplyCompleted: onReplyCompleted
                )
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: "\(alert.id)::\(alert.personID ?? "")::\(personHandles.count)::\(reloadRevision)") {
            let thread = try? await appModel.loadArchiveThread(forObservationID: alert.id)
            let resolvedConversation = thread?.conversation
            let plan = await appModel.resolveReplyRoutePlan(
                appID: alert.app,
                conversation: resolvedConversation,
                personHandles: personHandles
            )
            let pendingFailed: ReplyOutboxEntry?
            if let convID = resolvedConversation?.conversationID {
                pendingFailed = await appModel.loadPendingFailedOutboxEntry(conversationID: convID)
            } else {
                pendingFailed = nil
            }
            let loadedNotes: String?
            if let personID = alert.personID, !personID.isEmpty {
                loadedNotes = await appModel.loadPersonNotesSummaryReadOnly(personID: personID)
            } else {
                loadedNotes = nil
            }
            guard !Task.isCancelled else { return }
            loader.conversation = resolvedConversation
            loader.routePlan = plan
            loader.pendingFailedOutboxEntry = pendingFailed
            loader.personNotes = loadedNotes
        }
    }

    nonisolated private static func handoffParticipants(
        conversationID: String,
        appID: String,
        personHandles: [ContactChannelHandle],
        displayName: String
    ) -> [ArchiveParticipant] {
        guard !personHandles.isEmpty else { return [] }
        let targetProvider = canonicalProviderID(for: appID)
        let matching = personHandles.filter { canonicalProviderID(for: $0.platform) == targetProvider }
        let selected = matching.isEmpty ? personHandles : matching
        var seen = Set<String>()
        var result: [ArchiveParticipant] = []
        for handle in selected {
            let trimmedIdentifier = handle.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedIdentifier.isEmpty else { continue }
            let provider = canonicalProviderID(for: handle.platform)
            let normalized = provider.isEmpty
                ? ArchiveHandleNormalizer.normalize(trimmedIdentifier)
                : ArchiveHandleNormalizer.normalize(provider: provider, handle: trimmedIdentifier)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            result.append(
                ArchiveParticipant(
                    conversationID: conversationID,
                    normalizedHandle: normalized,
                    displayName: displayName
                )
            )
        }
        return result
    }

    nonisolated private static func canonicalProviderID(for platform: String) -> String {
        let lowered = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lowered {
        case "github", "gh":
            return "github"
        case "x", "twitter":
            return "x"
        case "gmail", "mail", "email":
            return "email"
        default:
            return lowered
        }
    }
}
#endif
