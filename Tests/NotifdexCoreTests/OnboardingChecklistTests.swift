import XCTest
@testable import NotifdexCore

final class OnboardingChecklistTests: XCTestCase {
    func testFreshInstallShowsChecklistStartingAtAccessibility() {
        let progress = MacOnboardingProgress(
            permissionGranted: false,
            enabledApps: ["X", "Messages"],
            totalCaptured: 0,
            iphoneStepAcknowledged: false,
            dismissed: false
        )
        XCTAssertTrue(progress.shouldShowBanner)
        XCTAssertFalse(progress.isAccessibilityComplete)
        XCTAssertTrue(progress.isAppsComplete)
        XCTAssertFalse(progress.isIPhoneStepComplete)
        XCTAssertFalse(progress.isFirstCaptureComplete)
        XCTAssertEqual(progress.completedCount, 1)
        XCTAssertEqual(progress.nextRecommendedStep, .accessibility)
    }

    func testExistingUserWithCapturedAlertsAutoHidesChecklist() {
        let progress = MacOnboardingProgress(
            permissionGranted: true,
            enabledApps: ["X", "Messages", "WhatsApp"],
            totalCaptured: 42,
            iphoneStepAcknowledged: false,
            dismissed: false
        )
        XCTAssertTrue(progress.isAllComplete)
        XCTAssertFalse(progress.shouldShowBanner, "Existing users with permission and captured alerts must not be spammed")
        XCTAssertEqual(progress.completedCount, 5)
        XCTAssertNil(progress.nextRecommendedStep)
    }

    func testDismissedChecklistStaysHiddenUnlessExplicitlyReopened() {
        let progress = MacOnboardingProgress(
            permissionGranted: false,
            enabledApps: ["Messages"],
            totalCaptured: 0,
            iphoneStepAcknowledged: false,
            dismissed: true
        )
        XCTAssertFalse(progress.shouldShowBanner)
        XCTAssertFalse(progress.isAllComplete)
    }

    func testStepProgressionMovesToIPhoneAndFirstCaptureAfterPermission() {
        let afterPermission = MacOnboardingProgress(
            permissionGranted: true,
            enabledApps: ["Messages"],
            totalCaptured: 0,
            iphoneStepAcknowledged: false,
            dismissed: false
        )
        XCTAssertTrue(afterPermission.shouldShowBanner)
        XCTAssertEqual(afterPermission.completedCount, 2)
        XCTAssertEqual(afterPermission.nextRecommendedStep, .iphoneForwarding)

        let afterIPhone = MacOnboardingProgress(
            permissionGranted: true,
            enabledApps: ["Messages"],
            totalCaptured: 0,
            iphoneStepAcknowledged: true,
            dismissed: false
        )
        XCTAssertTrue(afterIPhone.shouldShowBanner)
        XCTAssertEqual(afterIPhone.completedCount, 3)
        XCTAssertEqual(afterIPhone.nextRecommendedStep, .firstCapture)

        let afterUpdateChoice = MacOnboardingProgress(
            permissionGranted: true,
            enabledApps: ["Messages"],
            totalCaptured: 0,
            iphoneStepAcknowledged: true,
            updateCheckPreferenceDecided: true,
            dismissed: false
        )
        XCTAssertTrue(afterUpdateChoice.isAutomaticUpdatesStepComplete)
        XCTAssertEqual(afterUpdateChoice.completedCount, 4)
        XCTAssertEqual(afterUpdateChoice.nextRecommendedStep, .firstCapture)
    }

    func testAccessibilityPromptPolicyPromptsAtMostOncePerSessionAndShortCircuitsWhenTrusted() {
        var policy = AccessibilityPromptPolicy()

        // First click while untrusted: registers with macOS prompt once AND opens Settings.
        let first = policy.nextAction(isTrusted: false)
        XCTAssertTrue(first.shouldTriggerSystemPrompt)
        XCTAssertTrue(first.shouldOpenSystemSettings)

        // Second click while still untrusted: opens Settings directly without re-spawning modal.
        let second = policy.nextAction(isTrusted: false)
        XCTAssertFalse(second.shouldTriggerSystemPrompt)
        XCTAssertTrue(second.shouldOpenSystemSettings)

        // Once trusted: short-circuits completely (no prompt, no Settings window).
        let trusted = policy.nextAction(isTrusted: true)
        XCTAssertFalse(trusted.shouldTriggerSystemPrompt)
        XCTAssertFalse(trusted.shouldOpenSystemSettings)
    }
}
