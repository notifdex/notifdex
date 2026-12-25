import NotifdexArchive
import NotifdexCore
import SwiftUI

/// Displays 2-way archived conversation turns matched to a person's normalized handles
/// (e.g. `github:<login>`) alongside notification activity in iOS `PersonProfileView`.
///
/// Degrades cleanly when no archived turns match (hidden by default, or compact empty hint
/// when `hideWhenEmpty == false`).
struct PersonArchiveTimelineSection: View {
    private let handles: [String]
    private let archiveRepository: ArchiveRepository?
    private let preloadedItems: [ArchiveTimelineItem]?
    private let limit: Int
    private let hideWhenEmpty: Bool

    @State private var loadedItems: [ArchiveTimelineItem] = []
    @State private var isLoading: Bool
    @State private var isExpanded: Bool

    /// Queries archived timeline turns for explicit normalized handles via `ArchiveRepository`.
    init(
        handles: [String],
        archiveRepository: ArchiveRepository,
        limit: Int = 50,
        initiallyExpanded: Bool = false,
        hideWhenEmpty: Bool = true
    ) {
        self.handles = Array(
            Set(handles.map(ArchiveHandleNormalizer.normalize).filter { !$0.isEmpty })
        ).sorted()
        self.archiveRepository = archiveRepository
        self.preloadedItems = nil
        self.limit = limit
        self.hideWhenEmpty = hideWhenEmpty
        _isLoading = State(initialValue: false)
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    /// Queries archived timeline turns derived from a person's `PersonIdentity` handles.
    init(
        identities: [PersonIdentity],
        archiveRepository: ArchiveRepository,
        limit: Int = 50,
        initiallyExpanded: Bool = false,
        hideWhenEmpty: Bool = true
    ) {
        self.init(
            handles: ArchiveRepository.normalizedArchiveHandles(from: identities),
            archiveRepository: archiveRepository,
            limit: limit,
            initiallyExpanded: initiallyExpanded,
            hideWhenEmpty: hideWhenEmpty
        )
    }

    /// Renders preloaded `ArchiveTimelineItem` rows (for parent-managed state or previews).
    init(
        items: [ArchiveTimelineItem],
        isLoading: Bool = false,
        initiallyExpanded: Bool = true,
        hideWhenEmpty: Bool = true
    ) {
        self.handles = []
        self.archiveRepository = nil
        self.preloadedItems = items
        self.limit = max(1, items.count)
        self.hideWhenEmpty = hideWhenEmpty
        _isLoading = State(initialValue: isLoading)
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    private var activeItems: [ArchiveTimelineItem] {
        preloadedItems ?? loadedItems
    }

    private var handlesTaskID: String {
        handles.joined(separator: "|")
    }

    private var directionCounts: (inbound: Int, outbound: Int) {
        var inbound = 0
        var outbound = 0
        for item in activeItems {
            if item.message.direction == .inbound {
                inbound += 1
            } else {
                outbound += 1
            }
        }
        return (inbound, outbound)
    }

    var body: some View {
        Group {
            if !activeItems.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $isExpanded) {
                        ForEach(activeItems) { item in
                            timelineRow(item)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Label("Archive Timeline", systemImage: "tray.full")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 6)
                            let counts = directionCounts
                            Text("\(counts.inbound) in · \(counts.outbound) out")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("\(activeItems.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(NotifdexTheme.celadon.opacity(0.15)))
                                .foregroundStyle(NotifdexTheme.celadon)
                        }
                    }
                }
            } else if !hideWhenEmpty {
                Section("Archive Timeline") {
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Checking local archive…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No archived 2-way messages matched this person's handles.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: handlesTaskID) {
            await loadTimelineIfNeeded()
        }
    }

    private func timelineRow(_ item: ArchiveTimelineItem) -> some View {
        let isOutbound = item.message.direction != .inbound
        let accent = isOutbound ? NotifdexTheme.prussian : NotifdexTheme.celadon
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: isOutbound ? "arrow.up.right.circle.fill" : "arrow.down.left.circle.fill")
                    .font(.caption)
                    .foregroundStyle(accent)

                Text(isOutbound ? "Sent" : "Received")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)

                Text(item.conversation.appID)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color(.secondarySystemFill)))
                    .foregroundStyle(.secondary)

                if item.message.direction == .outboundHandoffUnconfirmed {
                    Text("Handoff")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(NotifdexTheme.sienna.opacity(0.15)))
                        .foregroundStyle(NotifdexTheme.sienna)
                }

                Spacer(minLength: 6)

                CalmRelativeTimeText(date: item.message.sentAt)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if !item.conversation.subject.isEmpty {
                Text(item.conversation.subject)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }

            Text(item.message.bodyPlain.isEmpty ? "No message text archived." : item.message.bodyPlain)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Text(formattedSender(item.message))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }

    private func loadTimelineIfNeeded() async {
        guard preloadedItems == nil,
              let archiveRepository else {
            return
        }
        guard !handles.isEmpty else {
            loadedItems = []
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let items = try await archiveRepository.timelineForHandles(handles, limit: limit)
            if !Task.isCancelled {
                loadedItems = items
            }
        } catch {
            if !Task.isCancelled {
                loadedItems = []
            }
        }
    }

    private func formattedSender(_ message: ArchiveMessage) -> String {
        if message.direction != .inbound {
            return "From you (\(message.senderHandle))"
        }
        return "From \(message.senderHandle)"
    }
}
