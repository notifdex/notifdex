import SwiftUI

/// Compatibility wrapper forwarding to `Features/Settings/CaptureSetupScreen` until Phase 4 wires `AppDependencies`.
struct CaptureSetupView: View {
    @ObservedObject var viewModel: AppViewModel
    var embedded: Bool = false

    var body: some View {
        CaptureSetupScreen(viewModel: viewModel, embedded: embedded)
    }
}

struct CaptureShortcutActionButtons: View {
    let onInstallShortcut: () -> Void
    let onWatchWalkthrough: () -> Void
    let onOpenShortcuts: () -> Void
    let onShowGuide: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: onInstallShortcut) {
                Label("Add Notifdex Shortcut", systemImage: "plus.app.fill")
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button(action: onWatchWalkthrough) {
                Label("Watch Video Walkthrough", systemImage: "play.rectangle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button(action: onOpenShortcuts) {
                Label("Open Shortcuts", systemImage: "arrow.up.forward.app.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button(action: onShowGuide) {
                Label("Setup Guide", systemImage: "list.number")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .labelStyle(.titleAndIcon)
        .padding(.top, 4)
    }
}
