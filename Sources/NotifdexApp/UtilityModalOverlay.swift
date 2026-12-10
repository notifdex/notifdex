#if os(macOS)
import NotifdexCore
import SwiftUI

/// Glassmorphic modal overlay for utility panels (Apps, Settings).
/// Preserves the underlying workspace view behind a soft dimming scrim so native material
/// blur samples real contrasting content while keeping the user's current selection intact.
/// Single-pane modals (Apps) stay content-fitted via `ViewThatFits`, while fixed-height
/// multi-section modals (Settings) supply their own pinned chrome and internal scroll region.
@MainActor
struct UtilityModalOverlay<BodyContent: View>: View {
    let kind: UtilityModalKind
    let badgeText: String?
    let showsActivityDot: Bool
    let containerSize: CGSize
    let onDismiss: () -> Void
    let content: (UtilityModalGeometry) -> BodyContent

    @Environment(\.notifdexAppearanceConfig) private var config
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        kind: UtilityModalKind,
        badgeText: String? = nil,
        showsActivityDot: Bool = false,
        containerSize: CGSize,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: @escaping (UtilityModalGeometry) -> BodyContent
    ) {
        self.kind = kind
        self.badgeText = badgeText
        self.showsActivityDot = showsActivityDot
        self.containerSize = containerSize
        self.onDismiss = onDismiss
        self.content = content
    }

    var body: some View {
        let dark = colorScheme == .dark
        let tokens = ThemeTokens(theme: config.colorTheme, dark: dark)
        let modalGeometry = UtilityModalGeometry.resolve(
            for: kind,
            containerWidth: Double(containerSize.width),
            containerHeight: Double(containerSize.height)
        )
        let scrimOpacity: Double = if reduceTransparency || contrast == .increased {
            dark ? 0.46 : 0.24
        } else {
            dark ? 0.30 : 0.14
        }

        ZStack {
            Color.black.opacity(scrimOpacity)
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .accessibilityHidden(true)

            Button("") { onDismiss() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)

            if let fixedHeight = modalGeometry.fixedHeight {
                content(modalGeometry)
                    .frame(width: CGFloat(modalGeometry.width), height: CGFloat(fixedHeight))
                    .notifdexGlassModal(cornerRadius: CGFloat(modalGeometry.cornerRadius))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(kind.title) modal")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    modalHeader(tokens: tokens, dark: dark)

                    Rectangle()
                        .fill(tokens.hairline)
                        .frame(height: 0.5)

                    ViewThatFits(in: .vertical) {
                        content(modalGeometry)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                            .fixedSize(horizontal: false, vertical: true)

                        ScrollView {
                            content(modalGeometry)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 16)
                        }
                    }
                }
                .frame(width: CGFloat(modalGeometry.width))
                .frame(maxHeight: CGFloat(modalGeometry.maxHeight))
                .notifdexGlassModal(cornerRadius: CGFloat(modalGeometry.cornerRadius))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(kind.title) modal")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func modalHeader(tokens: ThemeTokens, dark: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tokens.subtleFill)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                Color.white.opacity(dark ? 0.16 : 0.55),
                                lineWidth: 0.75
                            )
                    }
                Image(systemName: kind.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(tokens.accent)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(kind.title)
                        .font(.system(size: 17, weight: .regular, design: .serif))
                        .foregroundStyle(.primary)
                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background {
                                Capsule().fill(tokens.subtleFill)
                            }
                    }
                    if showsActivityDot {
                        Circle()
                            .fill(tokens.accent)
                            .frame(width: 6, height: 6)
                    }
                }
                Text(kind.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background {
                        Circle()
                            .fill(tokens.subtleFill)
                            .overlay {
                                Circle().strokeBorder(tokens.hairline, lineWidth: 0.5)
                            }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close \(kind.title)")
            .help("Close \(kind.title) (Esc)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }
}
#endif
