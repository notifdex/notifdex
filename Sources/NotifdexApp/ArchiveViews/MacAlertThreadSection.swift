#if os(macOS)
import NotifdexArchive
import NotifdexCore
import SwiftUI

/// Observable UI state for `MacAlertThreadSection` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class MacAlertThreadSectionState: ObservableObject {
    @Published var isExpanded: Bool
    @Published var loadedThread: ArchiveThread?
    @Published var isLoading = false

    init(initiallyExpanded: Bool = false, preloadedThread: ArchiveThread? = nil) {
        self.isExpanded = initiallyExpanded
        self.loadedThread = preloadedThread
    }
}

/// Lightweight collapsible 2-way conversation thread section for the macOS Inbox detail pane.
///
/// Degrades cleanly to `EmptyView` when no archived thread is linked (or when offline / disconnected),
/// leaving the raw notification preview completely intact.
@MainActor
struct MacAlertThreadSection: View {
    private let observationID: Int64?
    private let reloadRevision: Int
    private let preloadedThread: ArchiveThread?
    private let loadThread: (@Sendable (Int64) async throws -> ArchiveThread?)?
    private let onOpenInApp: (() -> Void)?

    @StateObject private var uiState: MacAlertThreadSectionState

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    /// Renders a preloaded `ArchiveThread?` (no async fetch).
    init(
        thread: ArchiveThread?,
        initiallyExpanded: Bool = true,
        onOpenInApp: (() -> Void)? = nil
    ) {
        self.observationID = nil
        self.reloadRevision = 0
        self.preloadedThread = thread
        self.loadThread = nil
        self.onOpenInApp = onOpenInApp
        _uiState = StateObject(
            wrappedValue: MacAlertThreadSectionState(
                initiallyExpanded: initiallyExpanded,
                preloadedThread: thread
            )
        )
    }

    /// Asynchronously fetches the linked thread for `observationID` using an off-main-actor loader.
    init(
        observationID: Int64,
        reloadRevision: Int = 0,
        initiallyExpanded: Bool = false,
        onOpenInApp: (() -> Void)? = nil,
        loadThread: @escaping @Sendable (Int64) async throws -> ArchiveThread?
    ) {
        self.observationID = observationID
        self.reloadRevision = reloadRevision
        self.preloadedThread = nil
        self.loadThread = loadThread
        self.onOpenInApp = onOpenInApp
        _uiState = StateObject(
            wrappedValue: MacAlertThreadSectionState(
                initiallyExpanded: initiallyExpanded,
                preloadedThread: nil
            )
        )
    }

    private var activeThread: ArchiveThread? {
        preloadedThread ?? uiState.loadedThread
    }

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        Group {
            if let thread = activeThread, !thread.messages.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    headerButton(for: thread)

                    if uiState.isExpanded {
                        Divider()
                            .overlay(tokens.hairline)

                        threadMetadata(for: thread)

                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(thread.messages) { message in
                                messageRow(message)
                            }
                        }

                        threadFooter
                    }
                }
                .padding(12)
                .notifdexSurface(.card)
            }
        }
        .task(id: "\(observationID.map(String.init) ?? "none")::\(reloadRevision)") {
            await fetchThreadIfNeeded()
        }
    }

    private func headerButton(for thread: ArchiveThread) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                uiState.isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: uiState.isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)

                Label("Conversation Thread", systemImage: "bubble.left.and.bubble.right")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("\(thread.messages.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(tokens.accent.opacity(0.14)))
                    .foregroundStyle(tokens.accent)

                Spacer(minLength: 6)

                if !thread.conversation.subject.isEmpty, !uiState.isExpanded {
                    Text(thread.conversation.subject)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func threadMetadata(for thread: ArchiveThread) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if !thread.conversation.subject.isEmpty {
                Text(thread.conversation.subject)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Text(thread.conversation.appID)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tokens.accent)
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
    }

    private func messageRow(_ message: ArchiveMessage) -> some View {
        let isOutbound = message.direction != .inbound
        return HStack(alignment: .top, spacing: 0) {
            if isOutbound {
                Spacer(minLength: 36)
            }
            VStack(alignment: isOutbound ? .trailing : .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isOutbound {
                        Text(RelativeTimeFormat.elapsed(since: message.sentAt))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(displaySender(for: message))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(tokens.accent)
                    } else {
                        Text(displaySender(for: message))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(RelativeTimeFormat.elapsed(since: message.sentAt))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if message.direction == .outboundHandoffUnconfirmed {
                        Text("Handoff")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                            .foregroundStyle(.orange)
                    }
                }

                Text(message.bodyPlain.isEmpty ? "No message text archived." : message.bodyPlain)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isOutbound ? tokens.accent.opacity(0.14) : tokens.subtleFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isOutbound ? tokens.accent.opacity(0.24) : tokens.hairline,
                                lineWidth: 0.5
                            )
                    )
            }
            if !isOutbound {
                Spacer(minLength: 36)
            }
        }
    }

    private var threadFooter: some View {
        HStack(spacing: 8) {
            Label("Local archive · Read-only", systemImage: "lock.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let onOpenInApp {
                Button("Reply in App") {
                    onOpenInApp()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .controlSize(.small)
            }
        }
        .padding(.top, 2)
    }

    private func fetchThreadIfNeeded() async {
        guard preloadedThread == nil,
              let observationID,
              let loadThread else {
            return
        }
        uiState.isLoading = true
        defer { uiState.isLoading = false }
        do {
            let fetched = try await loadThread(observationID)
            if !Task.isCancelled {
                uiState.loadedThread = fetched
            }
        } catch {
            if !Task.isCancelled {
                uiState.loadedThread = nil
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
#endif
