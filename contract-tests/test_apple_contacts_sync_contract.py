import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class AppleContactsSyncContractTests(unittest.TestCase):
    def test_core_contacts_sync_is_pure_without_contacts_framework(self):
        core_sync = (ROOT / "Sources" / "NotifdexCore" / "AppleContactsSync.swift").read_text(encoding="utf-8")
        self.assertNotIn("import Contacts", core_sync)
        self.assertIn("enum AppleContactsSyncPlanner", core_sync)
        self.assertIn("enum PersonSource", core_sync)
        self.assertIn("enum AppleContactMergeDecision", core_sync)

    def test_macos_entitlements_and_build_script_configure_contacts_access(self):
        for ent_name in ("NotifdexMac.entitlements", "NotifdexMacRelease.entitlements"):
            ent = (ROOT / "Resources" / ent_name).read_text(encoding="utf-8")
            self.assertIn("com.apple.security.personal-information.addressbook", ent)
        build_script = (ROOT / "tools" / "build-app.sh").read_text(encoding="utf-8")
        self.assertIn("NSContactsUsageDescription", build_script)
        self.assertIn("com.apple.security.personal-information.addressbook", build_script)

    def test_ios_info_plist_and_xcodeproj_configure_contacts_sync(self):
        plist = (ROOT / "ios" / "NotifdexiOS" / "Info.plist").read_text(encoding="utf-8")
        self.assertIn("NSContactsUsageDescription", plist)
        pbx = (ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        self.assertIn("AppleContactsService.swift", pbx)
        self.assertIn("path = Features;", pbx)
        self.assertTrue((ROOT / "ios" / "NotifdexiOS" / "Features" / "People" / "AppleContactsSyncViews.swift").is_file())

    def test_mcp_excludes_unlinked_synced_contacts_by_default(self):
        read_service = (ROOT / "Sources" / "NotifdexCore" / "AgentReadService.swift").read_text(encoding="utf-8")
        mcp = (ROOT / "Sources" / "NotifdexCore" / "AgentMCPProtocol.swift").read_text(encoding="utf-8")
        self.assertIn("includeSyncedContacts: Bool = false", read_service)
        self.assertIn("policy.includeSyncedContacts", mcp)
        self.assertIn("policy:exclude_synced_contacts", mcp)

    def test_macos_and_ios_ui_expose_sync_provenance_and_merge(self):
        mac_people = (ROOT / "Sources" / "NotifdexApp" / "PeopleSectionView.swift").read_text(encoding="utf-8")
        mac_sheet = (ROOT / "Sources" / "NotifdexApp" / "AppleContactsSyncSheet.swift").read_text(encoding="utf-8")
        ios_people = "\n".join(
            p.read_text(encoding="utf-8")
            for p in sorted((ROOT / "ios" / "NotifdexiOS" / "Features" / "People").glob("*.swift"))
        )
        ios_sheet = (ROOT / "ios" / "NotifdexiOS" / "Features" / "People" / "AppleContactsSyncViews.swift").read_text(encoding="utf-8")

        self.assertIn("Sync Apple Contacts", mac_people)
        self.assertIn("Synced from Apple Contacts", mac_people)
        self.assertIn("Merge with…", mac_people)
        self.assertIn("Unlink from Apple Contacts", mac_people)
        self.assertIn("struct MacAppleContactsSyncSheet", mac_sheet)

        self.assertIn("Sync Apple Contacts", ios_people)
        self.assertIn("Synced from Apple Contacts", ios_people)
        self.assertIn("Merge with another person…", ios_people)
        self.assertIn("Unlink from Apple Contacts", ios_people)
        self.assertIn("struct AppleContactsSyncSheetView", ios_sheet)


if __name__ == "__main__":
    unittest.main()
