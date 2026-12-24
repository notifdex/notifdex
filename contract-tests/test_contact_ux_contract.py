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

    def test_new_person_popover_keeps_workspaces_immediately_visible_and_high_contrast(self):
        inbox_model = (APP_DIR / "InboxModel.swift").read_text(encoding="utf-8")
        popovers = POPOVERS.read_text(encoding="utf-8")

        # Opening New Person from Inbox/People must show the workspace checklist right away.
        self.assertIn("openWorkspaceChecklist = .newPersonDraft", inbox_model)

        # Inline workspace creation must immediately apply the updated workspaces list
        # instead of waiting for a separate async load(query:) that can lag or be dropped.
        self.assertIn("let updatedWorkspaces = try store.workspaces()", inbox_model)
        self.assertIn("self.workspaces = created.workspaces", inbox_model)

        # Edit workspaces toggle must never use invisible .subtle chrome.
        self.assertNotIn("NotifdexGlassButtonStyle(emphasis: isOpen ? .regular : .subtle)", popovers)
        self.assertIn("NotifdexGlassButtonStyle(emphasis: .regular)", popovers)

        # Checklist panel and selected chips must use high-contrast borders and bounded ScrollView sizing,
        # and NewPersonPopoverView must declare vertical fixedSize so NSPopover does not clip.
        self.assertIn("tokens.hairlineStrong", popovers)
        self.assertIn(".frame(minHeight: 132, idealHeight: 168, maxHeight: 190)", popovers)
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", popovers)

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

    def test_new_person_popover_has_use_name_copy_button_and_match_mode_picker(self):
        popovers = POPOVERS.read_text(encoding="utf-8")
        channels_view = (APP_DIR / "PersonChannelsView.swift").read_text(encoding="utf-8")
        self.assertIn("copyNewPersonNameToHandle()", popovers)
        self.assertIn("Use name", popovers)
        self.assertIn("newPersonMatchMode", popovers)
        self.assertIn("PersonMatchMode.allCases", popovers)
        self.assertIn("addHandleMatchMode", channels_view)

    def test_notification_rows_display_linked_person_consistently_across_macos_and_ios(self):
        mac_inbox = (APP_DIR / "InboxListView.swift").read_text(encoding="utf-8")
        ios_inbox = "\n".join(
            p.read_text(encoding="utf-8")
            for p in [ROOT / "ios" / "NotifdexiOS" / "UI" / "InboxView.swift", *sorted((ROOT / "ios" / "NotifdexiOS" / "Features" / "Inbox").glob("*.swift"))]
            if p.is_file()
        )
        ios_today = "\n".join(
            p.read_text(encoding="utf-8")
            for p in [ROOT / "ios" / "NotifdexiOS" / "UI" / "TodayView.swift", *sorted((ROOT / "ios" / "NotifdexiOS" / "Features" / "Today").glob("*.swift"))]
            if p.is_file()
        )

        # macOS row must not suppress the linked person's name when title matches personName.
        self.assertNotIn("entry.personName.caseInsensitiveCompare(trimmedTitle)", mac_inbox)
        self.assertIn("entry.linkedPersonDisplayName", mac_inbox)
        self.assertIn('Image(systemName: "person.fill")', mac_inbox)
        self.assertIn("Text(linkedPerson)", mac_inbox)
        self.assertIn('.accessibilityLabel("Linked to \\(linkedPerson)")', mac_inbox)
        self.assertIn(".truncationMode(.tail)", mac_inbox)

        # iOS Inbox and Today rows must use the same shared helper and single-line truncation.
        for source in (ios_inbox, ios_today):
            self.assertIn("entry.linkedPersonDisplayName", source)
            self.assertIn('Image(systemName: "person.fill")', source)
            self.assertIn("Text(linkedPerson)", source)
            self.assertIn(".lineLimit(1)", source)
            self.assertIn(".truncationMode(.tail)", source)
            self.assertIn('.accessibilityLabel("Linked to \\(linkedPerson)")', source)

    def test_people_page_uses_contact_book_directory_and_onboarding_state(self):
        workflow = _read_workflow()
        directory_core = (ROOT / "Sources" / "NotifdexCore" / "PeopleDirectory.swift").read_text(encoding="utf-8")

        self.assertIn("enum PeopleDirectory", directory_core)
        self.assertIn("enum PeopleDirectoryOrder", directory_core)
        self.assertIn("struct FrequentUnlinkedSender", directory_core)
        self.assertNotIn("CaptureStore", directory_core)

        self.assertIn("peopleDirectoryPane", workflow)
        self.assertIn("peopleEmptyOnboardingView", workflow)
        self.assertIn("peopleEmptyDetailState", workflow)
        self.assertIn("model.peopleDirectorySections", workflow)
        self.assertIn("model.quickAddFrequentSender(", workflow)
        self.assertIn("Frequent people from your notifications", workflow)
        self.assertIn("personRecentNotificationsCard(", workflow)

        ios_people = "\n".join(
            p.read_text(encoding="utf-8")
            for p in [ROOT / "ios" / "NotifdexiOS" / "UI" / "PeopleView.swift", *sorted((ROOT / "ios" / "NotifdexiOS" / "Features" / "People").glob("*.swift"))]
            if p.is_file()
        )
        self.assertIn("peopleDirectorySections", ios_people)
        self.assertIn("PeopleDirectoryOnboardingSection", ios_people)
        self.assertIn("profileHeroSection", ios_people)
        self.assertIn("quickAddFrequentSender(", ios_people)
