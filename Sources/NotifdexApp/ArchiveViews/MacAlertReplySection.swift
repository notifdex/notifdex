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
}

/// Bridges an `InboxEntry` + `AppModel` into `MacReplyComposerSection` without synchronous DB calls
/// or `@State` macros.
@MainActor
struct MacAlertReplySection: View {
    let alert: InboxEntry
    let personHandles: [ContactChannelHandle]
    let appModel: AppModel

    @StateObject private var loader = MacAlertReplyLoaderState()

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
                : alert.personName
        )
    }

    var body: some View {
        let alertID = alert.id
        let alertApp = alert.app
        let alertPersonID = alert.personID
        let fallbackSubject = alert.subtitle.isEmpty ? alert.title : alert.subtitle
        let conversation = loader.conversation

        Group {
            if let plan = loader.routePlan {
                MacReplyComposerSection(
                    contextID: "\(alertID)::\(conversation?.conversationID ?? alertApp)",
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
                            personNotes: context.personNotes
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
                        _ = try await appModel.recordHandoffReply(
                            conversationID: conversation?.conversationID ?? "handoff::obs::\(alertID)",
                            accountID: conversation?.accountID,
                            appID: alertApp,
                            providerThreadID: conversation?.providerThreadID,
                            subject: conversation?.subject ?? fallbackSubject,
                            senderHandle: "self",
                            bodyPlain: bodyPlain
                        )
                    }
                )
            }
        }
        .task(id: "\(alert.id)::\(personHandles.count)") {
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
            guard !Task.isCancelled else { return }
            loader.conversation = resolvedConversation
            loader.routePlan = plan
            loader.pendingFailedOutboxEntry = pendingFailed
        }
    }
}
#endif
