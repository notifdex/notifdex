import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_DIR = ROOT / "Sources" / "NotifdexApp"
WORKFLOW_FILES = (
    "WorkflowView.swift",
    "InboxModel.swift",
    "InboxListView.swift",
    "AlertDetailView.swift",
    "PeopleSectionView.swift",
    "NotesSectionView.swift",
)
POPOVERS = APP_DIR / "ContactPopoverViews.swift"
SUGGESTIONS = ROOT / "Sources" / "NotifdexCore" / "ContactSuggestions.swift"


def _read_workflow() -> str:
    return "\n".join((APP_DIR / name).read_text(encoding="utf-8") for name in WORKFLOW_FILES)


class ContactUXContractTests(unittest.TestCase):
    def test_alert_detail_uses_contextual_contact_banners_and_popovers(self):
        workflow = _read_workflow()
        popovers = POPOVERS.read_text(encoding="utf-8")
        self.assertIn("alertContactBanners(alert, tokens: tokens)", workflow)
        self.assertIn("linkedContactPill(personID: personID", workflow)
        self.assertIn('Text("Possible match:', workflow)
        self.assertIn('Button("New Person…")', workflow)
        self.assertIn('Button("Add to Existing…")', workflow)
        self.assertIn("NewPersonPopoverView(", workflow)
        self.assertIn("SearchablePersonPopoverView(", workflow)
        self.assertIn("ContactCardPopoverView(", workflow)
        self.assertIn("Create “\\(trimmedQuery)” and link", popovers)

    def test_people_bar_has_searchable_switcher_and_persistent_new_person_button(self):
        workflow = _read_workflow()
        self.assertIn("model.openPeopleSwitcherPopover()", workflow)
        self.assertIn('Label("New Person", systemImage: "person.badge.plus")', workflow)
        self.assertIn("model.openNewPersonPopover(for: nil, inPeopleBar: true)", workflow)
        self.assertIn("Button(\"Rename…\")", workflow)
        self.assertIn("Button(\"Delete person…\", role: .destructive)", workflow)

    def test_contact_suggestions_is_read_only_in_core(self):
        source = SUGGESTIONS.read_text(encoding="utf-8")
        self.assertIn("enum ContactSuggestions", source)
        self.assertIn("case ambiguous([PersonRecord])", source)
        self.assertIn("static func availablePlatforms(", source)
        self.assertNotIn("CaptureStore", source)

    def test_handle_platform_pickers_include_custom_configured_apps(self):
        workflow = _read_workflow()
        self.assertIn("ContactSuggestions.availablePlatforms(", workflow)
        self.assertIn("configuredApps: appModel.state.settings?.apps ?? []", workflow)
        self.assertIn("observedApps: apps", workflow)
        self.assertNotIn("ForEach(ContactSuggestions.supportedPlatforms", workflow)

    def test_shared_contact_workspaces_control_is_used_across_inbox_and_people(self):
        workflow = _read_workflow()
        popovers = POPOVERS.read_text(encoding="utf-8")
        self.assertIn("struct WrappingChipLayout: Layout", popovers)
        self.assertIn("struct ContactWorkspacesControl: View", popovers)
        self.assertIn("target: .newPersonDraft", popovers)
        self.assertIn("target: .contactPopover(personID)", popovers)
        self.assertIn("target: .personCard(id)", workflow)
        self.assertNotIn('Picker("Alert workspace"', workflow)
        self.assertNotIn("legacyAlertWorkspaceName", workflow)
        self.assertNotIn("setAlertWorkspace", workflow)
        self.assertIn("ContactWorkspaceSelection.doneButtonTitle", popovers)
        self.assertIn("ContactWorkspaceSelection.newWorkspaceButtonTitle", popovers)
        self.assertIn("ContactWorkspaceSelection.checklistRowAccessibilityValue", popovers)
        self.assertIn("ContactWorkspaceSelection.checklistRowAccessibilityHint", popovers)

    def test_person_channels_unifies_handles_and_matching_rules_with_opt_in_bridges(self):
        channels_core = (ROOT / "Sources" / "NotifdexCore" / "PersonChannels.swift").read_text(encoding="utf-8")
        channels_view = (ROOT / "Sources" / "NotifdexApp" / "PersonChannelsView.swift").read_text(encoding="utf-8")
        workflow = _read_workflow()
        popovers = POPOVERS.read_text(encoding="utf-8")

        self.assertIn("enum PersonChannels", channels_core)
        self.assertNotIn("CaptureStore", channels_core)
        self.assertIn("PersonChannelsSection(", workflow)
        self.assertIn("PersonChannelsSection(", popovers)
        self.assertIn('Button("Save as handle")', channels_view)
        self.assertIn('Button("Auto-link")', channels_view)
        self.assertIn('Button("Remove rule")', channels_view)
        self.assertIn("Also auto-link future", channels_view)
        self.assertIn("Also save “\\(trimmedTitle)” as a \\(platform) handle", workflow)
