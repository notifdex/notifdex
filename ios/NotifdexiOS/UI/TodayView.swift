import NotifdexCore
import SwiftUI

/// Shared linked-person badge rendered in Today follow-up rows.
struct TodayLinkedPersonBadge: View {
    let entry: InboxEntry

    var body: some View {
        if let linkedPerson = entry.linkedPersonDisplayName {
            HStack(spacing: 3) {
                Text("·")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Image(systemName: "person.fill")
                    .font(.system(size: 9.5))
                    .accessibilityHidden(true)
                Text(linkedPerson)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(NotifdexTheme.prussian)
            .layoutPriority(-1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Linked to \(linkedPerson)")
        }
    }
}

/// Thin compatibility wrapper forwarding to `Features/Today/TodayScreen`.
struct TodayView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        TodayScreen(viewModel: viewModel)
    }
}
