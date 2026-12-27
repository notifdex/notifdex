import NotifdexCore
import SwiftUI
import UIKit

struct InboxScopePicker: View {
    @Binding var filter: InboxTabFilter

    var body: some View {
        Picker("Filter", selection: $filter) {
            ForEach(InboxTabFilter.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(Color(.systemBackground))
    }
}

struct InboxHeaderBar: View {
    @Bindable var store: InboxStore
    let isInSelectionMode: Bool
    let topInset: CGFloat
    let onOpenHideRules: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if topInset > 0 {
                Color.clear
                    .frame(height: topInset)
                    .accessibilityHidden(true)
            }
            if !store.availableApps.isEmpty
                || store.presentation.order == .byApp
                || store.captureOrder == .oldestFirst
                || (store.filter == .unread && store.scopedUnreadCount > 0) {
                filterBar
            }
            if store.filter == .hidden {
                hideRulesBanner
            }
            if !store.items.isEmpty {
                Divider()
            }
        }
    }

    private var hideRulesBanner: some View {
        let totalCount = store.hideRules.count + store.customHideRules.count
        let activeCount = store.hideRules.filter(\.enabled).count + store.customHideRules.filter(\.enabled).count
        let summaryText: String = {
            if totalCount == 0 {
                return "No hide rules yet"
            }
            let ruleWord = totalCount == 1 ? "hide rule" : "hide rules"
            return "\(activeCount) active \(ruleWord) (\(totalCount) total)"
        }()
        return Button {
            onOpenHideRules()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .foregroundStyle(NotifdexTheme.prussian)
                Text(summaryText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text("Manage")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.prussian)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground))
        }
        .buttonStyle(.plain)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if store.filter == .unread && store.scopedUnreadCount > 0 && !isInSelectionMode {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        store.markAllScopedRead()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "envelope.open")
                                .font(.caption2.weight(.semibold))
                            Text("Mark all read")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.14)))
                        .foregroundStyle(NotifdexTheme.prussian)
                    }
                    .buttonStyle(.plain)
                }

                if store.presentation.order == .byApp {
                    Button {
                        store.presentation.order = .recent
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.grid.2x2")
                                .font(.caption2)
                            Text("By App")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(NotifdexTheme.sienna.opacity(0.16)))
                        .foregroundStyle(NotifdexTheme.sienna)
                    }
                    .buttonStyle(.plain)
                }

                if store.captureOrder == .oldestFirst {
                    Button {
                        store.captureOrder = .newestFirst
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up")
                                .font(.caption2)
                            Text("Oldest first")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(NotifdexTheme.sienna.opacity(0.16)))
                        .foregroundStyle(NotifdexTheme.sienna)
                    }
                    .buttonStyle(.plain)
                }

                if !store.availableApps.isEmpty {
                    FilterChip(
                        title: "All",
                        count: store.scopedAllAppsCount,
                        color: NotifdexTheme.prussian,
                        isSelected: store.selectedApp == nil
                    ) {
                        store.selectedApp = nil
                    }

                    ForEach(store.availableApps, id: \.self) { app in
                        FilterChip(
                            title: app,
                            count: store.scopedAppCounts[app] ?? 0,
                            color: NotifdexTheme.color(for: app),
                            isSelected: store.selectedApp?.caseInsensitiveCompare(app) == .orderedSame
                        ) {
                            if store.selectedApp?.caseInsensitiveCompare(app) == .orderedSame {
                                store.selectedApp = nil
                            } else {
                                store.selectedApp = app
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }
}

struct FilterChip: View {
    let title: String
    let count: Int?
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                Text(title)
                    .font(.subheadline.weight(.medium))
                if let count {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(isSelected ? NotifdexTheme.prussian : Color(.secondarySystemBackground))
            )
            .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}
