import Foundation

public enum MacOnboardingStep: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case chooseApps
    case iphoneForwarding
    case firstCapture
    case automaticUpdates

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .accessibility: "Grant Accessibility access"
        case .chooseApps: "Choose apps to capture"
        case .iphoneForwarding: "Forward iPhone notifications (optional)"
        case .firstCapture: "Verify your first captured alert"
        case .automaticUpdates: "Automatic update checks (optional)"
        }
    }
}

public struct MacOnboardingProgress: Equatable, Sendable {
    public let permissionGranted: Bool
    public let enabledApps: [String]
    public let totalCaptured: Int
    public let iphoneStepAcknowledged: Bool
    public let updateCheckPreferenceDecided: Bool
    public let dismissed: Bool

    public init(
        permissionGranted: Bool,
        enabledApps: [String],
        totalCaptured: Int,
        iphoneStepAcknowledged: Bool,
        updateCheckPreferenceDecided: Bool = false,
        dismissed: Bool
    ) {
        self.permissionGranted = permissionGranted
        self.enabledApps = enabledApps
        self.totalCaptured = max(0, totalCaptured)
        self.iphoneStepAcknowledged = iphoneStepAcknowledged
        self.updateCheckPreferenceDecided = updateCheckPreferenceDecided
        self.dismissed = dismissed
    }

    public var isAccessibilityComplete: Bool { permissionGranted }
    public var isAppsComplete: Bool { !enabledApps.isEmpty }
    public var isIPhoneStepComplete: Bool { iphoneStepAcknowledged || totalCaptured > 0 }
    public var isFirstCaptureComplete: Bool { totalCaptured > 0 }
    public var isAutomaticUpdatesStepComplete: Bool { updateCheckPreferenceDecided || totalCaptured > 0 }

    public var totalStepCount: Int { MacOnboardingStep.allCases.count }

    public var completedCount: Int {
        [
            isAccessibilityComplete,
            isAppsComplete,
            isIPhoneStepComplete,
            isFirstCaptureComplete,
            isAutomaticUpdatesStepComplete
        ]
            .filter { $0 }
            .count
    }

    /// True once Accessibility is granted, at least one app is enabled, and the first alert has been captured.
    public var isAllComplete: Bool {
        isAccessibilityComplete && isAppsComplete && isFirstCaptureComplete
    }

    /// Automatically displays for fresh installs and hides for existing users or after dismissal.
    public var shouldShowBanner: Bool {
        !dismissed && !isAllComplete
    }

    public var nextRecommendedStep: MacOnboardingStep? {
        if !isAccessibilityComplete { return .accessibility }
        if !isAppsComplete { return .chooseApps }
        if !isIPhoneStepComplete { return .iphoneForwarding }
        if !isFirstCaptureComplete { return .firstCapture }
        if !isAutomaticUpdatesStepComplete { return .automaticUpdates }
        return nil
    }
}

public struct AccessibilityPromptAction: Equatable, Sendable {
    public let shouldTriggerSystemPrompt: Bool
    public let shouldOpenSystemSettings: Bool

    public init(shouldTriggerSystemPrompt: Bool, shouldOpenSystemSettings: Bool) {
        self.shouldTriggerSystemPrompt = shouldTriggerSystemPrompt
        self.shouldOpenSystemSettings = shouldOpenSystemSettings
    }
}

/// Ensures macOS `kAXTrustedCheckOptionPrompt` is triggered at most once per app session
/// (registering Notifdex in the Accessibility list) and never re-spawns repeated system
/// modals on subsequent clicks or when Accessibility is already granted.
public struct AccessibilityPromptPolicy: Equatable, Sendable {
    public private(set) var hasPromptedThisSession = false

    public init() {}

    public mutating func nextAction(isTrusted: Bool) -> AccessibilityPromptAction {
        if isTrusted {
            return AccessibilityPromptAction(
                shouldTriggerSystemPrompt: false,
                shouldOpenSystemSettings: false
            )
        }
        if !hasPromptedThisSession {
            hasPromptedThisSession = true
            return AccessibilityPromptAction(
                shouldTriggerSystemPrompt: true,
                shouldOpenSystemSettings: true
            )
        }
        return AccessibilityPromptAction(
            shouldTriggerSystemPrompt: false,
            shouldOpenSystemSettings: true
        )
    }
}
