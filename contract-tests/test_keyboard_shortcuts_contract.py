import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CORE_CATALOG = ROOT / "Sources" / "NotifdexCore" / "KeyboardShortcutsCatalog.swift"
MAC_VIEW = ROOT / "Sources" / "NotifdexApp" / "KeyboardShortcutsView.swift"
MAC_GUIDE = ROOT / "Sources" / "NotifdexApp" / "UserGuideView.swift"
MAC_APP = ROOT / "Sources" / "NotifdexApp" / "NotifdexApp.swift"
MAC_MODEL = ROOT / "Sources" / "NotifdexApp" / "AppModel.swift"
MAC_WORKFLOW = ROOT / "Sources" / "NotifdexApp" / "WorkflowView.swift"
MAC_SETTINGS = ROOT / "Sources" / "NotifdexApp" / "SettingsModalView.swift"
MAC_CONTROLLER = ROOT / "Sources" / "NotifdexApp" / "AppCenterWindowController.swift"


class KeyboardShortcutsContractTests(unittest.TestCase):
    def test_shared_core_defines_keyboard_shortcuts_catalog(self):
        self.assertTrue(
            CORE_CATALOG.is_file(),
            "KeyboardShortcutsCatalog.swift must exist in Sources/NotifdexCore/",
        )
        source = CORE_CATALOG.read_text(encoding="utf-8")
        self.assertIn("public enum KeyboardShortcutsCatalog", source)
        self.assertIn("Navigation & Window", source)
        self.assertIn("Inbox & Multi-Select", source)
        self.assertIn("Modals & Dialogs", source)
        for shortcut_id in (
            "toggle-sidebar",
            "toggle-inspector",
            "open-settings",
            "close-window",
            "quit-app",
            "show-shortcuts",
            "toggle-read",
            "select-all",
            "toggle-selection",
            "range-selection",
            "clear-selection",
            "dismiss-modal",
            "confirm-dialog",
        ):
            self.assertIn(f'"{shortcut_id}"', source)

    def test_help_menu_exposes_keyboard_shortcuts_with_cmd_slash(self):
        app = MAC_APP.read_text(encoding="utf-8")
        self.assertIn("Keyboard Shortcuts", app)
        self.assertIn('keyEquivalent: "/"', app)
        self.assertIn("toggleKeyboardShortcutsAction", app)
        self.assertIn("toggleKeyboardShortcuts()", app)

        controller = MAC_CONTROLLER.read_text(encoding="utf-8")
        self.assertIn("override func performKeyEquivalent(with event: NSEvent) -> Bool", controller)
        self.assertIn('event.charactersIgnoringModifiers == "/"', controller)
        self.assertIn("AppModel.shared.toggleKeyboardShortcuts()", controller)

    def test_user_guide_settings_and_workflow_wire_shortcuts_reference(self):
        self.assertTrue(
            MAC_VIEW.is_file(),
            "KeyboardShortcutsView.swift must exist in Sources/NotifdexApp/",
        )
        view_source = MAC_VIEW.read_text(encoding="utf-8")
        self.assertIn("KeyboardShortcutsCatalog.sections", view_source)
        self.assertIn("KeyboardShortcutsReferenceList", view_source)
        self.assertIn("KeyboardShortcutsModalOverlay", view_source)
        self.assertIn(".notifdexGlassModal(", view_source)
        self.assertIn(".keyboardShortcut(.cancelAction)", view_source)

        guide = MAC_GUIDE.read_text(encoding="utf-8")
        self.assertIn("Keyboard shortcuts", guide)
        self.assertIn("KeyboardShortcutsReferenceList", guide)

        settings = MAC_SETTINGS.read_text(encoding="utf-8")
        self.assertIn("case .shortcuts:", settings)
        self.assertIn("case .appearance:", settings)
        self.assertIn("KeyboardShortcutsReferenceList(", settings)
        self.assertIn("AppearanceStudioView(", settings)

        model = MAC_MODEL.read_text(encoding="utf-8")
        self.assertIn("showingKeyboardShortcuts", model)
        self.assertIn("func toggleKeyboardShortcuts()", model)

        workflow = MAC_WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("appModel.showingKeyboardShortcuts", workflow)
        self.assertIn("KeyboardShortcutsModalOverlay", workflow)
        self.assertNotIn(".popover(isPresented: $appearance.showingStudio", workflow)


if __name__ == "__main__":
    unittest.main()
