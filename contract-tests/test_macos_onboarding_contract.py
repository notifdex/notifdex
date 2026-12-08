import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ONBOARDING_VIEW = ROOT / "Sources" / "NotifdexApp" / "OnboardingChecklistView.swift"
WORKFLOW = ROOT / "Sources" / "NotifdexApp" / "WorkflowView.swift"
GUIDE = ROOT / "Sources" / "NotifdexApp" / "UserGuideView.swift"


class MacOSOnboardingContractTests(unittest.TestCase):
    def test_first_run_onboarding_checklist_is_wired_in_inbox_and_reopenable_from_docs(self):
        view_source = ONBOARDING_VIEW.read_text(encoding="utf-8")
        for required in (
            "Welcome to Notifdex",
            "Open Accessibility Settings",
            "Open Apps",
            "Notification Settings",
            "Open Recovery",
            "appModel.dismissOnboarding()",
        ):
            self.assertIn(required, view_source)

        workflow = "\n".join(
            (ROOT / "Sources" / "NotifdexApp" / name).read_text(encoding="utf-8")
            for name in ("WorkflowView.swift", "InboxListView.swift")
        )
        self.assertIn("OnboardingChecklistView(appModel: appModel, model: model, tokens: themeTokens)", workflow)
        self.assertIn("appModel.reopenOnboarding()", workflow)

        guide = GUIDE.read_text(encoding="utf-8")
        self.assertIn("Show setup checklist", guide)

    def test_accessibility_permission_uses_prompt_once_policy(self):
        app_source = (ROOT / "Sources" / "NotifdexApp" / "AppModel.swift").read_text(encoding="utf-8")
        self.assertIn("accessibilityPromptPolicy.nextAction(", app_source)
        self.assertIn("if action.shouldTriggerSystemPrompt", app_source)


if __name__ == "__main__":
    unittest.main()
