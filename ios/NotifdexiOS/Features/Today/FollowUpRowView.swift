import NotifdexCore
import SwiftUI

struct TodayLinkedPersonBadge: View {
    let entry: InboxEntry

    var body: some View {
        if let linkedPerson = entry.linkedPersonDisplayName {
            HStack(spacing: 4) {
                Image(systemName: "person.fill")
                    .font(.caption2)
                Text(linkedPerson)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(NotifdexTheme.prussian)
            .accessibilityLabel("Linked to \(linkedPerson)")
        }
    }
}
import UIKit

struct FollowUpRowView: View {
    let item: HybridInboxItem
    let isInSelectionMode: Bool
    let isSelected: Bool
    let isCompleting: Bool
    let canOpenApp: Bool
    let onToggleSelection: () -> Void
    let onComplete: () -> Void
    let onInspect: () -> Void
    let onSnooze: (FollowUpSnoozePreset) -> Void
    let onOpenApp: () -> Void

    private var entry: InboxEntry { item.primary }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if isInSelectionMode {
                Button(action: onToggleSelection) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? NotifdexTheme.prussian : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelected ? "Deselect follow-up" : "Select follow-up")
            } else {
                Button(action: onComplete) {
                    Image(systemName: isCompleting ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(isCompleting ? NotifdexTheme.celadon : NotifdexTheme.prussian)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Complete follow-up")
            }

            Button {
                if isInSelectionMode {
                    onToggleSelection()
                } else {
                    onInspect()
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.app)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.color(for: entry.app))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        TodayLinkedPersonBadge(entry: entry)
                        Spacer(minLength: 4)
                        if let dueAt = entry.dueAt {
                            Text(Date(timeIntervalSince1970: dueAt).formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(dueAt < Date().timeIntervalSince1970 ? NotifdexTheme.vermilion : NotifdexTheme.sienna)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    Text(entry.title.isEmpty ? entry.app : entry.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isCompleting ? .secondary : .primary)
                        .strikethrough(isCompleting)
                    Text(entry.body.isEmpty ? "No message body exposed" : entry.body)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .opacity(isCompleting ? 0.55 : 1.0)
        .listRowBackground(isSelected ? NotifdexTheme.prussian.opacity(0.10) : Color.clear)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button(action: onComplete) {
                Label("Done", systemImage: "checkmark.circle")
            }
            .tint(NotifdexTheme.celadon)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.25)) {
                    onSnooze(.tomorrow)
                }
            } label: {
                Label("Tomorrow", systemImage: "clock.arrow.circlepath")
            }
            .tint(NotifdexTheme.sienna)
        }
        .contextMenu {
            Button(action: onToggleSelection) {
                Label(
                    isSelected ? "Deselect" : "Select",
                    systemImage: isSelected ? "checkmark.circle.fill" : "checkmark.circle"
                )
            }
            if canOpenApp {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onOpenApp()
                } label: {
                    Label("Open in \(entry.app)", systemImage: "arrow.up.forward.app")
                }
            }
            Divider()
            Button(action: onComplete) {
                Label("Mark Done", systemImage: "checkmark.circle")
            }
            Menu {
                ForEach(FollowUpSnoozePreset.allCases) { preset in
                    Button(preset.title) {
                        onSnooze(preset)
                    }
                }
            } label: {
                Label("Snooze", systemImage: "clock.arrow.circlepath")
            }
        }
    }
}

struct TodayAppGroupHeader: View {
    let app: String
    let count: Int
    let expanded: Bool
    let onToggle: () -> Void

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                onToggle()
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(NotifdexTheme.color(for: app))
                    .frame(width: 8, height: 8)
                Text(app)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct TodayBulkActionBar: View {
    let summary: InboxBulkActionSummary
    let onMarkDone: () -> Void
    let onSnooze: (FollowUpSnoozePreset) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onMarkDone()
            } label: {
                Label(summary.markDoneTitle, systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.celadon)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .disabled(!summary.canMarkDone)

            Divider()
                .frame(height: 20)

            Menu {
                ForEach(FollowUpSnoozePreset.allCases) { preset in
                    Button(preset.title) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSnooze(preset)
                    }
                }
            } label: {
                Label("Snooze", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.sienna)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .disabled(!summary.canSnooze)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}
