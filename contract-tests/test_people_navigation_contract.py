import re
import unittest
from pathlib import Path

APP_DIR = Path(__file__).resolve().parents[1] / "Sources" / "NotifdexApp"
WORKFLOW_FILES = (
    "WorkflowView.swift",
    "InboxModel.swift",
    "AlertDetailView.swift",
    "PeopleSectionView.swift",
)


def _read_workflow() -> str:
    return "\n".join((APP_DIR / name).read_text(encoding="utf-8") for name in WORKFLOW_FILES)


class PeopleNavigationContractTests(unittest.TestCase):
    def test_overview_button_clears_only_the_selected_alert(self):
        source = _read_workflow()
        self.assertRegex(
            source,
            r'Button\s*\{\s*model\.selected = nil\s*\}\s*label:\s*\{'
            r'\s*Label\("Back to person", systemImage: "chevron.left"\)',
        )

    def test_people_overview_uses_the_left_list_for_activity(self):
        source = _read_workflow()
        self.assertIn("personCard(id: card.id, name: card.name, showRecentActivity: false)", source)
        self.assertTrue(re.search(r'if showRecentActivity\s*\{\s*Text\("Recent activity"\)', source))

    def test_person_card_has_workspace_control_and_template_removal_confirmation(self):
        source = _read_workflow()
        self.assertIn("ContactWorkspacesControl(", source)
        self.assertIn("target: .personCard(id)", source)
        self.assertIn("selectedIDs: model.personWorkspaceIDs", source)
        self.assertIn("try $0.setWorkspaceMembership(person: id, workspace: workspace.id, isMember: isMember)", source)
        self.assertIn('Button("Remove template…")', source)
        self.assertIn('Button("Remove template", role: .destructive)', source)
