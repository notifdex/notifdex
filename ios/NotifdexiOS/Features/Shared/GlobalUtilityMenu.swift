import NotifdexCore
import SwiftUI

/// Utility destinations presented from the shared top-right `…` menu across all 4 tabs.
enum GlobalUtilityDestination: String, CaseIterable, Identifiable, Hashable {
    case notes = "Notes"
    case captureSetup = "Capture Setup"
    case privacy = "Privacy"
    case storage = "Storage"
    case settings = "Settings"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .notes: "note.text"
        case .captureSetup: "bolt.badge.automatic"
        case .privacy: "lock.shield"
        case .storage: "internaldrive"
        case .settings: "gearshape"
        }
    }
}

/// Pure, testable inventory of the shared global utility menu sections appended to each tab's `…` menu.
enum GlobalUtilityMenuLayout {
    static let primarySection: [GlobalUtilityDestination] = [.notes]
    static let systemSection: [GlobalUtilityDestination] = [.captureSetup, .privacy, .storage, .settings]

    static func isCaptureSetupIncomplete(
        capturedCount: Int,
        isSyncPaired: Bool,
        inboxItemCount: Int,
        isScreenshotDemo: Bool
    ) -> Bool {
        guard !isScreenshotDemo else { return false }
        return capturedCount == 0 && !isSyncPaired && inboxItemCount == 0
    }
}

/// Reusable SwiftUI menu sections appended to the bottom of every tab's top-right `…` menu:
/// `Divider()` → `Notes` → `Divider()` → `Capture Setup` (amber indicator if incomplete), `Privacy`, `Storage`, `Settings`.
struct GlobalUtilityMenuSections: View {
    let captureSetupIncomplete: Bool
    let onSelect: (GlobalUtilityDestination) -> Void

    var body: some View {
        Divider()

        Button {
            onSelect(.notes)
        } label: {
            Label("Notes", systemImage: "note.text")
        }

        Divider()

        Button {
            onSelect(.captureSetup)
        } label: {
            if captureSetupIncomplete {
                Label {
                    Text("Capture Setup")
                } icon: {
                    Image(systemName: "bolt.badge.automatic.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(NotifdexTheme.sienna, .primary)
                }
            } else {
                Label("Capture Setup", systemImage: "bolt.badge.automatic")
            }
        }

        Button {
            onSelect(.privacy)
        } label: {
            Label("Privacy", systemImage: "lock.shield")
        }

        Button {
            onSelect(.storage)
        } label: {
            Label("Storage", systemImage: "internaldrive")
        }

        Button {
            onSelect(.settings)
        } label: {
            Label("Settings", systemImage: "gearshape")
        }
    }
}
