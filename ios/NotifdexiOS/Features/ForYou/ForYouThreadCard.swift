import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI
import UIKit

struct ForYouThreadCard: View {
    let item: HybridInboxItem
    let dependencies: AppDependencies
    let onInspect: () -> Void
    let onSkip: () -> Void
    let onAddToToday: () -> Void
    let onHide: () -> Void
    let onOpenInInbox: () -> Void

    @State private var routePlan: ReplyRoutePlan?
    @State private var linkedConversation: ArchiveConversation?
    @State private var draftText: String = ""
    @State private var provenanceCaption: String = "From alert only"
    @State private var isDraftLoading = true
    @State private var isEditingDraft = false
    @State private var isSending = false
    @State private var statusNote: String?

    private var entry: InboxEntry {
        dependencies.inboxStore.latestEntry(for: item)
    }

    private var senderTitle: String {
        if !entry.personName.isEmpty {
            return entry.personName
        }
        if !entry.title.isEmpty {
            return entry.title
        }
        return entry.app
    }

    private var messageBody: String {
        if !entry.body.isEmpty {
            return entry.body
        }
        if !entry.subtitle.isEmpty {
            return entry.subtitle
        }
        return entry.title
    }

    private var appColor: Color {
        NotifdexTheme.color(for: entry.app)
    }

    private var ctaState: ForYouCardCTAState {
        ForYouCardCTAState.resolve(from: routePlan)
    }

    private var trimmedDraft: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var linkedPersonHandles: [ContactChannelHandle] {
        guard let personID = entry.personID else { return [] }
        let identities = dependencies.peopleStore.identitiesByPerson[personID] ?? []
        return identities.map { ContactChannelHandle(platform: $0.platform, identifier: $0.identifier) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // Left rail: Avatar + vertical thread connector line
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    Circle()
                        .fill(appColor.opacity(0.16))
                        .frame(width: 38, height: 38)
                        .overlay {
                            Text(ForYouQueueEngine.senderInitials(for: entry))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(appColor)
                        }

                    Circle()
                        .fill(Color(.secondarySystemGroupedBackground))
                        .frame(width: 16, height: 16)
                        .overlay {
                            Image(systemName: NotifdexTheme.symbol(for: entry.app))
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(appColor)
                        }
                }

                Rectangle()
                    .fill(Color(.separator).opacity(0.45))
                    .frame(width: 1.5)
                    .frame(maxHeight: .infinity)
                    .padding(.bottom, 10)
            }
            .frame(width: 38)

            // Right column: Sender meta + message + pre-written draft bubble + 3-tier CTAs
            VStack(alignment: .leading, spacing: 10) {
                headerRow
                messagePreview
                draftBubble
                actionBar

                if let statusNote {
                    Label(statusNote, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(NotifdexTheme.celadon)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .task(id: item.id) {
            await loadDraftAndRoute()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onInspect) {
                HStack(spacing: 6) {
                    Text(senderTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text("·")
                        .foregroundStyle(.tertiary)

                    Text(entry.app)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appColor)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            CalmRelativeTimeText(timestamp: entry.capturedAt)
                .font(.caption)
                .foregroundStyle(.secondary)

            Menu {
                Button(action: onAddToToday) {
                    Label("Add to Today", systemImage: "calendar.badge.plus")
                }
                Button(action: onInspect) {
                    Label("Open Details", systemImage: "info.circle")
                }
                Button(action: onOpenInInbox) {
                    Label("Open in Inbox", systemImage: "tray.full")
                }
                Divider()
                Button(role: .destructive, action: onHide) {
                    Label("Hide / Mute", systemImage: "eye.slash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Thread actions")
        }
    }

    private var messagePreview: some View {
        Button(action: onInspect) {
            VStack(alignment: .leading, spacing: 3) {
                if !entry.subtitle.isEmpty && entry.subtitle != messageBody {
                    Text(entry.subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(messageBody)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private var draftBubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isDraftLoading {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Drafting on-device reply…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if isEditingDraft {
                TextField("Edit reply draft…", text: $draftText, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(2...6)
                    .textFieldStyle(.plain)
            } else {
                Text(draftText.isEmpty ? "Tap Edit to write a reply…" : draftText)
                    .font(.subheadline)
                    .foregroundStyle(draftText.isEmpty ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(provenanceCaption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                if ctaState.tier == .directAPI {
                    Text("Direct API")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(NotifdexTheme.prussian)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.tertiarySystemGroupedBackground))
        )
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            Button {
                Task { await performPrimaryCTA() }
            } label: {
                HStack(spacing: 5) {
                    if isSending {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Sending…")
                    } else {
                        Image(systemName: ctaState.primarySystemImage)
                        Text(ctaState.primaryLabel)
                    }
                }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .tint(ctaState.tier == .directAPI ? NotifdexTheme.prussian : appColor)
            .controlSize(.small)
            .disabled(isSending || (ctaState.tier == .directAPI && trimmedDraft.isEmpty))

            if let secondaryLabel = ctaState.secondaryOpenLabel,
               let secondaryURL = ctaState.secondaryOpenURL {
                Button {
                    openSecondaryApp(primary: secondaryURL, fallback: ctaState.secondaryOpenFallbackURL)
                } label: {
                    Text(secondaryLabel)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSending)
            }

            Spacer(minLength: 2)

            Button(isEditingDraft ? "Done" : "Edit") {
                withAnimation(.snappy(duration: 0.18)) {
                    isEditingDraft.toggle()
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
            .disabled(isSending)

            Button("Skip", action: onSkip)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .disabled(isSending)
        }
    }

    // MARK: - Loading & Execution

    private func loadDraftAndRoute() async {
        isDraftLoading = true
        defer { isDraftLoading = false }

        if let thread = try? await dependencies.archiveRepository.threadForObservation(entry.id, maxMessages: 1) {
            linkedConversation = thread.conversation
        }

        let personNotes: String?
        if let personID = entry.personID, !personID.isEmpty {
            personNotes = try? await dependencies.peopleRepository.fetchPersonNotesSummary(personID: personID)
        } else {
            personNotes = nil
        }

        let plan = try? await dependencies.replyCoordinator.resolveReplyRoutePlan(
            appID: entry.app,
            conversation: linkedConversation,
            personHandles: linkedPersonHandles,
            threadWebURL: nil
        )
        if !Task.isCancelled {
            routePlan = plan
        }

        let baseContext = ReplyDraftContext(
            appID: entry.app,
            conversationSubject: linkedConversation?.subject ?? (entry.subtitle.isEmpty ? entry.title : entry.subtitle),
            notificationTitle: entry.title.isEmpty ? nil : entry.title,
            notificationBody: entry.body.isEmpty ? (entry.subtitle.isEmpty ? nil : entry.subtitle) : entry.body,
            senderDisplayName: entry.personName.isEmpty ? (entry.title.isEmpty ? nil : entry.title) : entry.personName,
            personNotes: personNotes
        )

        do {
            let (assembled, result) = try await dependencies.replyCoordinator.assembleAndGenerateStyledReplyDrafts(
                baseContext: baseContext,
                conversationID: linkedConversation?.conversationID,
                observationID: entry.id,
                personID: entry.personID
            )
            if !Task.isCancelled {
                provenanceCaption = assembled.provenance.caption
                if draftText.isEmpty, let first = result.options.first {
                    draftText = first.body
                }
            }
        } catch {
            if !Task.isCancelled {
                provenanceCaption = baseContext.provenance.caption
            }
        }
    }

    private func performPrimaryCTA() async {
        guard let plan = routePlan else {
            copyDraftOnly()
            return
        }

        switch plan.ctaTier {
        case .directAPI:
            guard case .nativeAPI(let providerID, let accountID, let providerThreadID) = plan.mode,
                  plan.canReplyNatively else {
                copyDraftOnly()
                return
            }
            let body = trimmedDraft
            guard !body.isEmpty else { return }
            isSending = true
            defer { isSending = false }
            let draft = NativeReplyDraft(
                accountID: accountID,
                conversationID: linkedConversation?.conversationID ?? "native::\(providerID)::\(providerThreadID)",
                providerThreadID: providerThreadID,
                bodyPlain: body
            )
            let providerName = ReplyErrorPresentation.providerDisplayName(for: providerID)
            do {
                let outcome = try await dependencies.replyCoordinator.sendNativeReply(
                    draft: draft,
                    providerID: providerID,
                    senderHandle: "self"
                )
                switch outcome {
                case .sent:
                    statusNote = "Sent via \(providerName)"
                    dependencies.showToast("Sent via \(providerName)")
                    dependencies.inboxStore.setRead([entry.id], read: true)
                case .failed(_, let errorCode):
                    dependencies.showToast(
                        ReplyErrorPresentation.userMessage(for: errorCode, providerDisplayName: providerName)
                    )
                }
            } catch {
                let code = ArchiveReplyCoordinator.classifyErrorCode(error)
                dependencies.showToast(
                    ReplyErrorPresentation.userMessage(for: code, providerDisplayName: providerName)
                )
            }

        case .copyAndOpenChat:
            copyDraftToPasteboardAndJournal(providerID: plan.handoffTarget?.providerID ?? entry.app)
            if let target = plan.handoffTarget {
                IOSDeepLinkLauncher.open(primary: target.destinationURL, fallback: target.fallbackURL) { opened in
                    if !opened {
                        dependencies.showToast("Draft copied — couldn't open \(entry.app) on this device.")
                    }
                }
            }

        case .copyDraft:
            copyDraftOnly()
        }
    }

    private func copyDraftOnly() {
        copyDraftToPasteboardAndJournal(providerID: routePlan?.handoffTarget?.providerID ?? entry.app)
        statusNote = "Draft copied to clipboard"
        dependencies.showToast("Draft copied to clipboard.")
    }

    private func copyDraftToPasteboardAndJournal(providerID: String) {
        let body = trimmedDraft
        guard !body.isEmpty else { return }
        UIPasteboard.general.string = body
        let convID = linkedConversation?.conversationID ?? "handoff::obs::\(entry.id)"
        let participants = ArchiveRepository.handoffParticipants(
            conversationID: convID,
            appID: entry.app,
            personHandles: linkedPersonHandles,
            displayName: senderTitle
        )
        Task {
            _ = try? await dependencies.replyCoordinator.recordHandoffReply(
                conversationID: convID,
                accountID: linkedConversation?.accountID,
                appID: entry.app,
                providerThreadID: linkedConversation?.providerThreadID,
                subject: linkedConversation?.subject ?? entry.subtitle,
                senderHandle: "self",
                bodyPlain: body,
                observationID: entry.id,
                participants: participants
            )
        }
    }

    private func openSecondaryApp(primary: URL, fallback: URL?) {
        IOSDeepLinkLauncher.open(primary: primary, fallback: fallback) { opened in
            if !opened {
                dependencies.showToast("Could not open \(entry.app) on this device.")
            }
        }
    }
}
