import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CORE_LINKS = ROOT / "Sources" / "NotifdexCore" / "CommunitySupportLinks.swift"
IOS_SETTINGS = ROOT / "ios" / "NotifdexiOS" / "Features" / "Settings" / "SettingsScreen.swift"
MAC_GUIDE = ROOT / "Sources" / "NotifdexApp" / "UserGuideView.swift"
MAC_APP = ROOT / "Sources" / "NotifdexApp" / "NotifdexApp.swift"
MAC_MENUBAR = ROOT / "Sources" / "NotifdexApp" / "MenuBarController.swift"


class CommunitySupportLinksContractTests(unittest.TestCase):
    EXPECTED_URLS = (
        "https://notifdex.com/slack",
        "https://x.com/notifdex",
        "mailto:support@notifdex.com",
        "https://github.com/notifdex/notifdex/issues",
    )

    def test_shared_core_defines_expected_urls_and_no_expiring_slack_invite(self):
        self.assertTrue(CORE_LINKS.is_file(), "Shared CommunitySupportLinks.swift must exist in NotifdexCore")
        source = CORE_LINKS.read_text(encoding="utf-8")
        for url in self.EXPECTED_URLS:
            self.assertIn(url, source)
        self.assertIn("bubble.left.and.bubble.right", source)
        self.assertIn('"at"', source)
        self.assertIn("envelope", source)
        self.assertIn("exclamationmark.bubble", source)

        # App sources must route Slack through https://notifdex.com/slack rather than hardcoding invite URLs.
        for directory in (ROOT / "Sources", ROOT / "ios"):
            for swift_file in directory.rglob("*.swift"):
                text = swift_file.read_text(encoding="utf-8")
                self.assertNotIn(
                    "join.slack.com",
                    text,
                    f"Hardcoded Slack invite URL found in {swift_file.relative_to(ROOT)}",
                )

    def test_ios_settings_surfaces_community_and_support_links(self):
        settings = "\n".join(
            p.read_text(encoding="utf-8")
            for p in (IOS_SETTINGS, ROOT / "ios" / "NotifdexiOS" / "UI" / "RootTabView.swift")
        )
        self.assertIn("Community & Support", settings)
        self.assertIn("NotifdexCommunityLinks.all", settings)
        self.assertIn("Link(destination:", settings)

    def test_macos_guide_and_menus_surface_community_and_support_links(self):
        guide = MAC_GUIDE.read_text(encoding="utf-8")
        self.assertIn("Community & Support", guide)
        self.assertIn("NotifdexCommunityLinks.all", guide)
        self.assertIn("Link(destination:", guide)

        app = MAC_APP.read_text(encoding="utf-8")
        menubar = MAC_MENUBAR.read_text(encoding="utf-8")
        self.assertIn("Community & Support", menubar)
        self.assertIn("NotifdexCommunityLinks.all", menubar)
        self.assertIn("NSWorkspace.shared.open(", menubar)
        self.assertIn("NotifdexCommunityLinks.all", app)
        self.assertIn("NSWorkspace.shared.open(", app)
        self.assertIn("ensureHelpMenuSupportLinks()", app)


if __name__ == "__main__":
    unittest.main()
