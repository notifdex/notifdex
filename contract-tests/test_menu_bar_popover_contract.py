import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CORE_MENUBAR = ROOT / "Sources" / "NotifdexCore" / "MenuBarSummary.swift"
APP_MODEL = ROOT / "Sources" / "NotifdexApp" / "AppModel.swift"
APP_CONTROLLER = ROOT / "Sources" / "NotifdexApp" / "MenuBarController.swift"
APP_POPOVER = ROOT / "Sources" / "NotifdexApp" / "MenuBarPopoverView.swift"
APP_APPEARANCE_VIEW = ROOT / "Sources" / "NotifdexApp" / "AppearanceStudioView.swift"


class MenuBarPopoverContractTests(unittest.TestCase):
    def test_core_menu_bar_queries_enforce_hide_rule_exclusion(self):
        core = CORE_MENUBAR.read_text(encoding="utf-8")
        self.assertIn("excludeHidden: true", core)
        self.assertIn("case count", core)
        self.assertIn("case dot", core)
        self.assertIn("showICloudSync", core)
        self.assertIn("showIPhoneForwarding", core)
        self.assertIn("showMCPAgent", core)

    def test_menu_bar_controller_uses_status_item_and_lazy_popover(self):
        controller = APP_CONTROLLER.read_text(encoding="utf-8")
        self.assertIn("NSStatusBar.system.statusItem", controller)
        self.assertIn("NSPopover", controller)
        self.assertIn("popoverWillShow", controller)
        self.assertIn("popoverDidClose", controller)
        self.assertIn("refreshMenuBarSnapshot()", controller)
        self.assertIn("Menu Bar Settings…", controller)

    def test_hybrid_popover_and_appearance_studio_controls_are_wired(self):
        popover = APP_POPOVER.read_text(encoding="utf-8")
        self.assertIn('case feed = "Feed"', popover)
        self.assertIn('case pulse = "Pulse"', popover)
        self.assertIn("toggleMenuBarAlertRead", popover)
        self.assertIn("toggleMenuBarAlertFlag", popover)
        self.assertIn("visibility.showICloudSync", popover)
        self.assertIn("visibility.showIPhoneForwarding", popover)
        self.assertIn("visibility.showMCPAgent", popover)

        studio = APP_APPEARANCE_VIEW.read_text(encoding="utf-8")
        self.assertIn("Color scheme", studio)
        self.assertIn("Menu bar readout", studio)
        self.assertIn("Hide previews in popover", studio)

    def test_menu_bar_count_formatting_and_single_line_status_button_contract(self):
        core = CORE_MENUBAR.read_text(encoding="utf-8")
        self.assertIn("public static let maxDisplayedCount = 99", core)
        self.assertIn("public static func formattedCount(", core)
        self.assertIn(r'"\(maxDisplayedCount)+"', core)

        controller = APP_CONTROLLER.read_text(encoding="utf-8")
        self.assertIn("MenuBarReadout.formattedCount(", controller)
        self.assertIn("usesSingleLineMode = true", controller)
        self.assertIn("lineBreakMode = .byClipping", controller)
        self.assertIn("button.attributedTitle = NSAttributedString()", controller)
        self.assertIn("button.invalidateIntrinsicContentSize()", controller)
        self.assertNotIn("button.sizeToFit()", controller)

    def test_menu_bar_mark_all_read_contract(self):
        core = CORE_MENUBAR.read_text(encoding="utf-8")
        self.assertIn("func markAllMenuBarUnreadRead()", core)
        self.assertIn("markAllRead(", core)

        app_model = APP_MODEL.read_text(encoding="utf-8")
        self.assertIn("func markAllMenuBarRead()", app_model)
        self.assertIn("store.markAllMenuBarUnreadRead()", app_model)

        popover = APP_POPOVER.read_text(encoding="utf-8")
        self.assertIn("model.markAllMenuBarRead()", popover)
        self.assertIn("Mark All Read", popover)

        controller = APP_CONTROLLER.read_text(encoding="utf-8")
        self.assertIn("menu.autoenablesItems = false", controller)
        self.assertIn("Mark All Read", controller)
        self.assertIn("model.markAllMenuBarRead()", controller)


if __name__ == "__main__":
    unittest.main()
