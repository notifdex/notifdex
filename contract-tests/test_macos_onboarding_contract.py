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

        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("OnboardingChecklistView(appModel: appModel, model: model, tokens: themeTokens)", workflow)
        self.assertIn("appModel.reopenOnboarding()", workflow)

        guide = GUIDE.read_text(encoding="utf-8")
        self.assertIn("Show setup checklist", guide)


if __name__ == "__main__":
    unittest.main()
