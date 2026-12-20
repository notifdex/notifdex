import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
UPDATE_CORE = ROOT / "Sources" / "NotifdexCore" / "UpdateChecker.swift"
APP_SETTINGS = ROOT / "Sources" / "NotifdexCore" / "AppSettings.swift"
PRIVACY_CORE = ROOT / "Sources" / "NotifdexCore" / "PrivacyControlPlane.swift"
ONBOARDING_VIEW = ROOT / "Sources" / "NotifdexApp" / "OnboardingChecklistView.swift"
MENU_CONTROLLER = ROOT / "Sources" / "NotifdexApp" / "MenuBarController.swift"
MENU_POPOVER = ROOT / "Sources" / "NotifdexApp" / "MenuBarPopoverView.swift"
SETTINGS_VIEW = ROOT / "Sources" / "NotifdexApp" / "SettingsModalView.swift"
PRIVACY_VIEW = ROOT / "Sources" / "NotifdexApp" / "PrivacyWorkspaceView.swift"


class UpdateCheckerContractTests(unittest.TestCase):
    def test_core_update_checker_is_anonymous_etag_cached_and_strict_local_default_off(self):
        core = UPDATE_CORE.read_text(encoding="utf-8")
        self.assertIn("/repos/notifdex/notifdex/releases/latest", core)
        self.assertIn("If-None-Match", core)
        self.assertIn("httpShouldHandleCookies = false", core)
        self.assertIn("brew upgrade --cask notifdex/tap/notifdex", core)

        settings = APP_SETTINGS.read_text(encoding="utf-8")
        self.assertIn("automaticUpdateChecksEnabled = false", settings)

        privacy = PRIVACY_CORE.read_text(encoding="utf-8")
        self.assertIn("struct UpdateCheckPrivacySpec", privacy)
        self.assertIn("supportsAutomaticUpdateChecks", privacy)

    def test_macos_onboarding_settings_privacy_and_menubar_wire_update_ux(self):
        onboarding = ONBOARDING_VIEW.read_text(encoding="utf-8")
        self.assertIn("MacOnboardingStep.automaticUpdates", onboarding)
        self.assertIn("enableAutomaticUpdateChecksFromOnboarding()", onboarding)
        self.assertIn("keepAutomaticUpdateChecksOffFromOnboarding()", onboarding)

        controller = MENU_CONTROLLER.read_text(encoding="utf-8")
        self.assertIn("hasUpdateBadge: model.hasAvailableUpdateBadge", controller)
        self.assertIn("Check for Updates…", controller)

        popover = MENU_POPOVER.read_text(encoding="utf-8")
        self.assertIn("Update available (", popover)
        self.assertIn("copyBrewUpgradeCommand()", popover)
        self.assertIn("dismissAvailableUpdate()", popover)
        self.assertIn("openLatestReleasePage()", popover)

        settings_view = SETTINGS_VIEW.read_text(encoding="utf-8")
        self.assertIn("Automatically check for updates", settings_view)
        self.assertIn("Check for Updates…", settings_view)
        self.assertIn("requestAutomaticUpdateChecksChange(", settings_view)

        privacy_view = PRIVACY_VIEW.read_text(encoding="utf-8")
        self.assertIn("Automatic Update Checks", privacy_view)
        self.assertIn("requestAutomaticUpdateChecksChange(", privacy_view)
        self.assertIn("/releases/latest", privacy_view)


if __name__ == "__main__":
    unittest.main()
