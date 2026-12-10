#if os(macOS)
import NotifdexCore
import SwiftUI

/// Styled macOS keycap badge tuned for readability across Light/Dark modes,
/// Clear/Ambient Glass, Custom Image, Solid surfaces, and Increase Contrast.
@MainActor
struct KeycapBadge: View {
    let label: String

    @Environment(\.notifdexAppearanceConfig) private var config
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = colorScheme == .dark
        let highContrast = contrast == .increased || reduceTransparency
        let fillOpacity: Double = if highContrast {
            dark ? 0.22 : 0.12
        } else {
            dark ? 0.12 : 0.065
        }
        let borderOpacity: Double = if highContrast {
            dark ? 0.42 : 0.36
        } else {
            dark ? 0.22 : 0.16
        }
        let isWordKey = label.count > 1
        let fillColor: Color = if config.surfaceMode == .standard {
            dark ? Color.white.opacity(fillOpacity) : Color.black.opacity(fillOpacity)
        } else if dark {
            Color.white.opacity(fillOpacity)
        } else {
            Color.white.opacity(highContrast ? 0.85 : 0.65)
        }
        let borderColor: Color = (dark ? Color.white : Color.black).opacity(borderOpacity)
        let shadowColor: Color = Color.black.opacity(dark ? 0.24 : 0.08)

        Text(label)
            .font(
                .system(
                    size: isWordKey ? 11 : 12,
                    weight: .medium,
                    design: isWordKey ? .default : .rounded
                )
            )
            .foregroundStyle(Color.primary)
            .padding(.horizontal, isWordKey ? 7 : 5)
            .frame(minWidth: 22, minHeight: 22)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(fillColor)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: highContrast ? 1 : 0.75)
                    }
                    .shadow(color: shadowColor, radius: 0.5, x: 0, y: 1)
            }
    }
}

/// Shared keyboard shortcuts list rendered in both the Docs User Guide
/// and the quick `Cmd+/` Keyboard Shortcuts cheat sheet modal.
@MainActor
struct KeyboardShortcutsReferenceList: View {
    var compact: Bool = false

    @Environment(\.notifdexAppearanceConfig) private var config
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tokens = ThemeTokens(theme: config.colorTheme, dark: colorScheme == .dark)

        VStack(alignment: .leading, spacing: compact ? 16 : 18) {
            ForEach(KeyboardShortcutsCatalog.sections) { section in
                VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                    Text(section.title)
                        .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .tracking(0.4)
                        .accessibilityAddTraits(.isHeader)

                    VStack(spacing: 0) {
                        ForEach(Array(section.shortcuts.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Rectangle()
                                    .fill(tokens.hairline)
                                    .frame(height: 0.5)
                                    .padding(.horizontal, 10)
                            }
                            shortcutRow(item)
                        }
                    }
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tokens.subtleFill)
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(tokens.hairline, lineWidth: 0.75)
                            }
                    }
                }
            }
        }
    }

    private func shortcutRow(_ item: KeyboardShortcutItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.primary)
                if let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 4) {
                ForEach(Array(item.keycaps.enumerated()), id: \.offset) { _, keycap in
                    KeycapBadge(label: keycap)
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 8 : 9)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.keycaps.joined(separator: " "))")
    }
}

/// Lightweight glassmorphic cheat sheet overlay toggled by `Cmd+/` or `Help → Keyboard Shortcuts`.
@MainActor
struct KeyboardShortcutsModalOverlay: View {
    let containerSize: CGSize
    let onDismiss: () -> Void

    @Environment(\.notifdexAppearanceConfig) private var config
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = colorScheme == .dark
        let tokens = ThemeTokens(theme: config.colorTheme, dark: dark)
        let modalWidth = max(360, min(540, containerSize.width - 48))
        let modalMaxHeight = max(320, min(580, containerSize.height - 56))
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

            VStack(alignment: .leading, spacing: 0) {
                modalHeader(tokens: tokens, dark: dark)

                Rectangle()
                    .fill(tokens.hairline)
                    .frame(height: 0.5)

                ViewThatFits(in: .vertical) {
                    KeyboardShortcutsReferenceList(compact: true)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        .fixedSize(horizontal: false, vertical: true)

                    ScrollView {
                        KeyboardShortcutsReferenceList(compact: true)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                    }
                }
            }
            .frame(width: modalWidth)
            .frame(maxHeight: modalMaxHeight)
            .notifdexGlassModal()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Keyboard Shortcuts modal")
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
                Image(systemName: "keyboard")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(tokens.accent)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text("Keyboard Shortcuts")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.primary)
                Text("Navigation, multi-select triage, and dialog keys.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(tokens.subtleFill)
                            .overlay {
                                Circle().strokeBorder(tokens.hairline, lineWidth: 0.75)
                            }
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Keyboard Shortcuts")
            .help("Close Keyboard Shortcuts (Esc or ⌘/)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}
#endif
