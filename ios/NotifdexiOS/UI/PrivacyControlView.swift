import NotifdexCore
import SwiftUI

enum IOSPrivacyCopy {
    static let nonLegalAdviceDisclaimer =
        "Informational overview only — not legal advice. Your obligations depend on your use case and the external services you connect."
    static let appTelemetryLabel = "Notifdex App Telemetry"
    static let appleOSCrashDiagnosticsLabel = "Apple OS Crash & Hang Diagnostics"
    static let whatSyncsSummary =
        "When paired, Notifdex syncs non-hidden alerts, read/flag/save/follow-up states, people, handles, notes, workspaces, templates, Hide Rules (including their filter text), and opaque hide markers through your Private Apple iCloud container. Hidden alert text stays strictly local."
    static let remoteSnapshotRetentionSummary =
        "Standard Apple CloudKit Private DB encryption applies (Apple manages keys unless you enabled Apple Advanced Data Protection). Revoking a device or clearing local storage stops future sync on this device without automatically deleting previously uploaded remote iCloud snapshots."
}

/// Compatibility wrapper forwarding to `Features/Settings/PrivacyControlScreen` until Phase 4 wires `AppDependencies`.
struct PrivacyControlView: View {
    @ObservedObject var viewModel: AppViewModel
    var embedded: Bool = false
    var onOpenCapture: (() -> Void)? = nil
    var onOpenSync: (() -> Void)? = nil

    var body: some View {
        PrivacyControlScreen(
            viewModel: viewModel,
            embedded: embedded,
            onOpenCapture: onOpenCapture,
            onOpenSync: onOpenSync
        )
    }
}

/// Compatibility wrapper forwarding to `Features/Settings/PrivacyChangePlanSheetContent`.
struct IOSPrivacyChangePlanSheet: View {
    let presentation: IOSPrivacyChangePlanPresentation
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        PrivacyChangePlanSheetContent(
            presentation: presentation,
            onConfirm: onConfirm,
            onCancel: onCancel
        )
    }
}
