import NotifdexCore
import SwiftUI

/// Compatibility wrapper forwarding to `Features/Settings/SettingsScreen` until Phase 4 wires `AppDependencies`.
struct SettingsView: View {
    @ObservedObject var viewModel: AppViewModel
    var embedded: Bool = false
    var onShowWelcome: (() -> Void)? = nil
    var onOpenPrivacy: (() -> Void)? = nil

    var body: some View {
        SettingsScreen(
            viewModel: viewModel,
            embedded: embedded,
            onShowWelcome: onShowWelcome,
            onOpenPrivacy: onOpenPrivacy,
            onRequestEnableSync: { viewModel.requestEnableCloudKitSync() },
            onRequestSetAutoSync: { viewModel.requestSetAutoSyncEnabled($0) },
            communitySection: {
                Section {
                    ForEach(NotifdexCommunityLinks.all) { item in
                        Link(destination: item.url) {
                            SettingsCommunityLinkRow(item: item)
                        }
                    }
                } header: {
                    Text("Community & Support")
                } footer: {
                    Text("Optional external channels for questions, bug reports, and product updates.")
                }
            }
        )
    }
}
