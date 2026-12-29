import NotifdexConnectors
import NotifdexCore
import SwiftUI
import UIKit

/// Horizontal 1-tap quick-call and messaging action bar for iOS `PersonProfileView` (#352).
///
/// Builds privacy-safe deep links via `DeepLinkCatalog.quickActions(...)` (zero message text
/// embedded in URLs) and degrades cleanly to `EmptyView` when no actionable handles exist.
struct PersonQuickActionsBar: View {
    private let actions: [QuickActionTarget]
    private let wrapInSection: Bool
    private let onToast: ((String) -> Void)?
    private let onOpenURL: (@MainActor (URL, URL?) -> Void)?

    init(
        handles: [ContactChannelHandle],
        preferredAppID: String? = nil,
        preferredChannel: CommunicationChannel? = nil,
        threadWebURL: URL? = nil,
        wrapInSection: Bool = true,
        onToast: ((String) -> Void)? = nil,
        onOpenURL: (@MainActor (URL, URL?) -> Void)? = nil
    ) {
        self.actions = DeepLinkCatalog.quickActions(
            forAppID: preferredAppID ?? "",
            handles: handles,
            preferredChannel: preferredChannel,
            threadWebURL: threadWebURL
        )
        self.wrapInSection = wrapInSection
        self.onToast = onToast
        self.onOpenURL = onOpenURL
    }

    init(
        identities: [PersonIdentity],
        preferredAppID: String? = nil,
        preferredChannel: CommunicationChannel? = nil,
        threadWebURL: URL? = nil,
        wrapInSection: Bool = true,
        onToast: ((String) -> Void)? = nil,
        onOpenURL: (@MainActor (URL, URL?) -> Void)? = nil
    ) {
        let handles = identities.map {
            ContactChannelHandle(platform: $0.platform, identifier: $0.identifier)
        }
        self.init(
            handles: handles,
            preferredAppID: preferredAppID,
            preferredChannel: preferredChannel,
            threadWebURL: threadWebURL,
            wrapInSection: wrapInSection,
            onToast: onToast,
            onOpenURL: onOpenURL
        )
    }

    init(
        channelGroups: [PersonChannelGroup],
        preferredAppID: String? = nil,
        preferredChannel: CommunicationChannel? = nil,
        threadWebURL: URL? = nil,
        wrapInSection: Bool = true,
        onToast: ((String) -> Void)? = nil,
        onOpenURL: (@MainActor (URL, URL?) -> Void)? = nil
    ) {
        let identities = channelGroups.flatMap { $0.handles.map(\.identity) }
        self.init(
            identities: identities,
            preferredAppID: preferredAppID,
            preferredChannel: preferredChannel,
            threadWebURL: threadWebURL,
            wrapInSection: wrapInSection,
            onToast: onToast,
            onOpenURL: onOpenURL
        )
    }

    var body: some View {
        if !actions.isEmpty {
            if wrapInSection {
                Section {
                    actionScrollBar
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                }
            } else {
                actionScrollBar
            }
        }
    }

    private var actionScrollBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(actions) { action in
                    actionButton(for: action)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func actionButton(for action: QuickActionTarget) -> some View {
        let tint = tintColor(for: action.channel)
        return Button {
            triggerAction(action)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: symbolName(for: action))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(tint.opacity(0.14)))

                Text(shortLabel(for: action))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(minWidth: 64)
            .padding(.vertical, 8)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.label)
    }

    private func triggerAction(_ action: QuickActionTarget) {
        if let onOpenURL {
            onOpenURL(action.primaryURL, action.fallbackURL)
            return
        }
        IOSDeepLinkLauncher.open(primary: action.primaryURL, fallback: action.fallbackURL) { opened in
            if !opened {
                onToast?("Could not open \(action.label) on this device.")
            }
        }
    }

    private func shortLabel(for action: QuickActionTarget) -> String {
        switch action.channel {
        case .facetimeAudio:
            return "FT Audio"
        case .facetimeVideo:
            return "FaceTime"
        default:
            return action.label
        }
    }

    private func symbolName(for action: QuickActionTarget) -> String {
        switch action.channel {
        case .phone:
            return "phone.fill"
        case .facetimeAudio:
            return "phone.arrow.up.right.fill"
        case .facetimeVideo:
            return "video.fill"
        case .messages:
            return "message.fill"
        case .mail:
            return "envelope.fill"
        case .whatsapp:
            return "phone.bubble.fill"
        case .linkedin:
            return "briefcase.fill"
        case .instagram:
            return "camera.fill"
        case .x:
            return "at"
        case .wechat:
            return "bubble.left.and.bubble.right.fill"
        case .github:
            return "chevron.left.forwardslash.chevron.right"
        case .slack:
            return "number"
        case .linear:
            return "checklist"
        }
    }

    private func tintColor(for channel: CommunicationChannel) -> Color {
        switch channel {
        case .phone, .facetimeAudio, .facetimeVideo, .messages:
            return NotifdexTheme.celadon
        case .whatsapp:
            return Color(red: 0.14, green: 0.65, blue: 0.36)
        case .mail:
            return NotifdexTheme.vermilion
        case .linkedin, .github:
            return NotifdexTheme.prussian
        case .instagram:
            return NotifdexTheme.sienna
        case .x:
            return Color.primary
        case .wechat:
            return Color(red: 0.12, green: 0.68, blue: 0.32)
        case .slack:
            return Color(red: 0.46, green: 0.24, blue: 0.56)
        case .linear:
            return Color(red: 0.37, green: 0.42, blue: 0.85)
        }
    }
}
