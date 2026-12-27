import NotifdexArchive
import NotifdexCore
import SwiftUI

/// Collapsible 2-way conversation thread section for iOS `AlertDetailSheet`.
///
/// Degrades gracefully to `EmptyView` when no archived thread is linked, when the account is
/// disconnected, or while offline — leaving the existing raw notification preview completely intact.
struct AlertDetailThreadSection: View {
    private let observationID: Int64?
    private let archiveRepository: ArchiveRepository?
    private let preloadedThread: ArchiveThread?
    private let maxMessages: Int
    private let onOpenInApp: (() -> Void)?

    @State private var loadedThread: ArchiveThread?
    @State private var isExpanded: Bool
    @State private var isLoading: Bool

    /// Loads the linked archive thread asynchronously off-main-actor via `ArchiveRepository`.
    init(
        observationID: Int64,
        archiveRepository: ArchiveRepository,
        maxMessages: Int = 50,
        initiallyExpanded: Bool = false,
        onOpenInApp: (() -> Void)? = nil
    ) {
        self.observationID = observationID
        self.archiveRepository = archiveRepository
        self.preloadedThread = nil
        self.maxMessages = maxMessages
        self.onOpenInApp = onOpenInApp
        _loadedThread = State(initialValue: nil)
        _isExpanded = State(initialValue: initiallyExpanded)
        _isLoading = State(initialValue: false)
    }

    /// Renders an already-loaded `ArchiveThread` (useful for parent-managed state and previews).
    init(
        thread: ArchiveThread?,
        isLoading: Bool = false,
        initiallyExpanded: Bool = true,
        onOpenInApp: (() -> Void)? = nil
    ) {
        self.observationID = nil
        self.archiveRepository = nil
        self.preloadedThread = thread
        self.maxMessages = max(1, thread?.messages.count ?? 50)
        self.onOpenInApp = onOpenInApp
        _loadedThread = State(initialValue: thread)
        _isExpanded = State(initialValue: initiallyExpanded)
        _isLoading = State(initialValue: isLoading)
    }

    private var activeThread: ArchiveThread? {
        preloadedThread ?? loadedThread
    }

    var body: some View {
        Group {
            if let thread = activeThread, !thread.messages.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $isExpanded) {
                        threadHeaderMetadata(thread)

                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(thread.messages) { message in
                                messageBubble(message)
                            }
                        }
                        .padding(.vertical, 6)

                        threadFooter(thread)
                    } label: {
                        HStack(spacing: 8) {
                            Label("Conversation Thread", systemImage: "bubble.left.and.bubble.right")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 6)
                            Text("\(thread.messages.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.14)))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                    }
                }
            }
        }
        .task(id: observationID) {
            await loadThreadIfNeeded()
            guard preloadedThread == nil, let archiveRepository else { return }
            for await _ in archiveRepository.changeBus.events(matching: .archive) {
                if Task.isCancelled { break }
                await loadThreadIfNeeded()
            }
        }
    }

    @ViewBuilder
    private func threadHeaderMetadata(_ thread: ArchiveThread) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !thread.conversation.subject.isEmpty {
                Text(thread.conversation.subject)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Text(thread.conversation.appID)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.color(for: thread.conversation.appID))
                if !thread.participants.isEmpty {
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(participantSummary(thread.participants))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.top, 2)
    }

    private func messageBubble(_ message: ArchiveMessage) -> some View {
        let isOutbound = message.direction != .inbound
        return HStack(alignment: .top, spacing: 0) {
            if isOutbound {
                Spacer(minLength: 28)
            }
            VStack(alignment: isOutbound ? .trailing : .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isOutbound {
                        CalmRelativeTimeText(date: message.sentAt)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(displaySender(for: message))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.prussian)
                    } else {
                        Text(displaySender(for: message))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        CalmRelativeTimeText(date: message.sentAt)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if message.direction == .outboundHandoffUnconfirmed {
                        Text("Handoff")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(NotifdexTheme.sienna.opacity(0.16)))
                            .foregroundStyle(NotifdexTheme.sienna)
                    }
                }

                Text(message.bodyPlain.isEmpty ? "No message text archived." : message.bodyPlain)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                isOutbound
                                    ? NotifdexTheme.prussian.opacity(0.14)
                                    : Color(.secondarySystemFill)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                isOutbound
                                    ? NotifdexTheme.prussian.opacity(0.24)
                                    : Color.primary.opacity(0.06),
                                lineWidth: 0.5
                            )
                    )
            }
            if !isOutbound {
                Spacer(minLength: 28)
            }
        }
    }

    private func threadFooter(_ thread: ArchiveThread) -> some View {
        HStack(spacing: 8) {
            Label(
                "Local archive · Read-only",
                systemImage: "lock.fill"
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            if let onOpenInApp {
                Button("Reply in App") {
                    onOpenInApp()
                }
                .font(.caption.weight(.semibold))
            }
        }
        .padding(.top, 2)
    }

    private func loadThreadIfNeeded() async {
        guard preloadedThread == nil,
              let observationID,
              let archiveRepository else {
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await archiveRepository.threadForObservation(
                observationID,
                maxMessages: maxMessages
            )
            if !Task.isCancelled {
                loadedThread = fetched
            }
        } catch {
            // Degrade cleanly without disrupting the raw notification preview.
            if !Task.isCancelled {
                loadedThread = nil
            }
        }
    }

    private func displaySender(for message: ArchiveMessage) -> String {
        if message.direction != .inbound {
            return "You"
        }
        let handle = message.senderHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colonIndex = handle.firstIndex(of: ":") {
            let suffix = handle[handle.index(after: colonIndex)...]
            if !suffix.isEmpty {
                return "@\(suffix)"
            }
        }
        return handle.isEmpty ? "Sender" : handle
    }

    private func participantSummary(_ participants: [ArchiveParticipant]) -> String {
        let labels = participants.prefix(3).map { participant -> String in
            let name = participant.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? participant.normalizedHandle : name
        }
        if participants.count > 3 {
            return labels.joined(separator: ", ") + " +\(participants.count - 3)"
        }
        return labels.joined(separator: ", ")
    }
}
