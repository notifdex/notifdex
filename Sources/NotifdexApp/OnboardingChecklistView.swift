#if os(macOS)
import SwiftUI
import NotifdexCore

@MainActor
struct OnboardingChecklistView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var model: WorkflowModel
    let tokens: ThemeTokens

    var body: some View {
        let progress = appModel.onboardingProgress
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                Text("Welcome to Notifdex")
                    .font(.system(size: 15, weight: .semibold))
                Text("\(progress.completedCount) of \(progress.totalStepCount) complete")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(tokens.subtleFill))
                Spacer()
                Button("Hide") {
                    appModel.dismissOnboarding()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .help("Hide setup checklist (you can reopen it anytime from Docs)")
            }

            VStack(alignment: .leading, spacing: 8) {
                stepRow(
                    number: 1,
                    title: MacOnboardingStep.accessibility.title,
                    detail: "Allow Notifdex in Privacy & Security → Accessibility so it can read notification banners.",
                    done: progress.isAccessibilityComplete,
                    highlighted: progress.nextRecommendedStep == .accessibility
                ) {
                    if !progress.isAccessibilityComplete {
                        Button("Open Accessibility Settings") { appModel.permission() }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    }
                }

                let appSummary = progress.enabledApps.isEmpty
                    ? "No apps enabled yet."
                    : "Currently enabled: \(progress.enabledApps.prefix(4).joined(separator: ", "))\(progress.enabledApps.count > 4 ? " +\(progress.enabledApps.count - 4)" : "")."
                stepRow(
                    number: 2,
                    title: MacOnboardingStep.chooseApps.title,
                    detail: appSummary,
                    done: progress.isAppsComplete,
                    highlighted: progress.nextRecommendedStep == .chooseApps
                ) {
                    Button("Open Apps") { appModel.openUtilityModal(.apps) }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: progress.isAppsComplete ? .subtle : .prominent))
                }

                stepRow(
                    number: 3,
                    title: MacOnboardingStep.iphoneForwarding.title,
                    detail: "Requires macOS 15+ & iPhone Mirroring paired. Enable Allow notifications from iPhone and keep Show Previews on.",
                    done: progress.isIPhoneStepComplete,
                    highlighted: progress.nextRecommendedStep == .iphoneForwarding
                ) {
                    HStack(spacing: 6) {
                        Button("Notification Settings") { appModel.openNotificationSettings() }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        if !progress.isIPhoneStepComplete {
                            Button("Got it") { appModel.acknowledgeIPhoneStep() }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        }
                    }
                }

                stepRow(
                    number: 4,
                    title: MacOnboardingStep.firstCapture.title,
                    detail: progress.isFirstCaptureComplete
                        ? "\(progress.totalCaptured) \(progress.totalCaptured == 1 ? "alert" : "alerts") captured locally."
                        : "Send yourself a test message, or scan alerts currently retained in Notification Center.",
                    done: progress.isFirstCaptureComplete,
                    highlighted: progress.nextRecommendedStep == .firstCapture
                ) {
                    if !progress.isFirstCaptureComplete {
                        Button("Open Recovery Settings") { appModel.openSettings(tab: .recovery) }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    }
                }

                let updateDetail: String = if appModel.automaticUpdateChecksEnabled {
                    "Enabled — checks GitHub Releases anonymously once a day. Change anytime in Settings → General."
                } else if progress.isAutomaticUpdatesStepComplete {
                    "Off — manual checks only. Change anytime in Settings → General."
                } else {
                    "Anonymously check GitHub Releases once a day for new macOS versions (zero telemetry). You can change this anytime in Settings."
                }
                stepRow(
                    number: 5,
                    title: MacOnboardingStep.automaticUpdates.title,
                    detail: updateDetail,
                    done: progress.isAutomaticUpdatesStepComplete,
                    highlighted: progress.nextRecommendedStep == .automaticUpdates
                ) {
                    if !progress.isAutomaticUpdatesStepComplete {
                        HStack(spacing: 6) {
                            Button("Enable") {
                                appModel.enableAutomaticUpdateChecksFromOnboarding()
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))

                            Button("Keep off") {
                                appModel.keepAutomaticUpdateChecksOffFromOnboarding()
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        }
                    } else {
                        Button("Settings") {
                            appModel.openSettings(tab: .general)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                }
            }

            Text("Everything stays local in SQLite by default. Closing App Center keeps Notifdex collecting in the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .notifdexSurface(.card)
    }

    private func stepRow<Action: View>(
        number: Int,
        title: String,
        detail: String,
        done: Bool,
        highlighted: Bool,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                if done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(red: 0.30, green: 0.68, blue: 0.48))
                } else {
                    Circle()
                        .strokeBorder(highlighted ? tokens.accent : tokens.hairlineStrong, lineWidth: 1.5)
                        .frame(width: 18, height: 18)
                    Text("\(number)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(highlighted ? tokens.accent : .secondary)
                }
            }
            .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(highlighted ? .semibold : .medium))
                    .foregroundStyle(done ? .secondary : .primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(highlighted ? tokens.subtleFill : Color.clear)
        )
    }
}
#endif
