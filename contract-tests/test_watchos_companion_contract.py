import json
import plistlib
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class WatchOSCompanionContractTests(unittest.TestCase):
    def test_package_declares_watchos_platform_and_watch_pulse_snapshot(self):
        pkg = (ROOT / "Package.swift").read_text(encoding="utf-8")
        self.assertIn(".watchOS(", pkg)
        self.assertIn("Sources/NotifdexCore/WatchPulseSnapshot.swift", pkg)
        self.assertIn("os(watchOS)", pkg)

    def test_cloudkit_and_hybrid_sync_support_watch_peer(self):
        ck = (ROOT / "Sources" / "NotifdexCore" / "CloudKitSyncTransport.swift").read_text(encoding="utf-8")
        self.assertIn("os(watchOS)", ck)
        self.assertIn("targetEnvironment(simulator)", ck)
        self.assertIn("evaluateMobileEntitlement", ck)

        sync = (ROOT / "Sources" / "NotifdexCore" / "HybridSync.swift").read_text(encoding="utf-8")
        self.assertIn("case watch", sync)
        self.assertIn('"Apple Watch"', sync)

    def test_watch_app_and_widget_targets_exist_with_entitlements_and_privacy(self):
        watch_dir = ROOT / "ios" / "NotifdexWatch"
        widget_dir = ROOT / "ios" / "NotifdexWatchWidgets"
        self.assertTrue((watch_dir / "NotifdexWatchApp.swift").is_file())
        self.assertTrue((watch_dir / "WatchAppModel.swift").is_file())
        self.assertTrue((watch_dir / "WatchPulseViews.swift").is_file())
        self.assertTrue((widget_dir / "NotifdexWatchWidgets.swift").is_file())

        # Watch entitlements must declare CloudKit shared container + App Group + APNs.
        watch_ent = plistlib.loads((watch_dir / "NotifdexWatch.entitlements").read_bytes())
        self.assertIn("iCloud.com.notifdex.shared", watch_ent.get("com.apple.developer.icloud-container-identifiers", []))
        self.assertIn("CloudKit", watch_ent.get("com.apple.developer.icloud-services", []))
        self.assertIn("group.com.notifdex.watch", watch_ent.get("com.apple.security.application-groups", []))
        self.assertIn("aps-environment", watch_ent)

        # Widget extension must share the same App Group.
        widget_ent = plistlib.loads((widget_dir / "NotifdexWatchWidgets.entitlements").read_bytes())
        self.assertIn("group.com.notifdex.watch", widget_ent.get("com.apple.security.application-groups", []))

        # PrivacyInfo.xcprivacy present with no tracking on both Watch app and Watch widget extension (#354).
        for manifest_path in (watch_dir / "PrivacyInfo.xcprivacy", widget_dir / "PrivacyInfo.xcprivacy"):
            self.assertTrue(manifest_path.is_file(), f"Missing {manifest_path}")
            privacy = plistlib.loads(manifest_path.read_bytes())
            self.assertFalse(privacy.get("NSPrivacyTracking", True))
            self.assertEqual(privacy.get("NSPrivacyCollectedDataTypes"), [])

        # Views must apply .privacySensitive() for wrist-down AOD redaction and avoid random app icon maps.
        views = (watch_dir / "WatchPulseViews.swift").read_text(encoding="utf-8")
        self.assertIn(".privacySensitive()", views)
        self.assertIn("NSUserActivity", views)
        self.assertIn("model.syncState.footerText()", views)
        self.assertIn("model.syncState.badgeKind", views)

        # Formal model for mobile CloudKit entitlement and Watch sync state must exist.
        self.assertTrue((ROOT / "spec" / "MobileCloudKitSync.tla").is_file())
        self.assertTrue((ROOT / "spec" / "MobileCloudKitSync.cfg").is_file())

        # Xcode project must contain both targets with WATCHOS_DEPLOYMENT_TARGET = 27.0 and embed NotifdexWatch in NotifdexiOS.
        pbxproj = (ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        self.assertIn("com.notifdex.ios.watchkitapp", pbxproj)
        self.assertIn("com.notifdex.ios.watchkitapp.widgets", pbxproj)
        self.assertIn("WATCHOS_DEPLOYMENT_TARGET = 27.0;", pbxproj)
        self.assertIn("Embed Watch Content", pbxproj)
        self.assertIn("$(CONTENTS_FOLDER_PATH)/Watch", pbxproj)
        self.assertIn("NotifdexWatch.app in Embed Watch Content", pbxproj)
        self.assertGreaterEqual(pbxproj.count("SKIP_INSTALL = YES;"), 4)

        # Watch & widget Info.plist version keys must stay dynamic for unified archiving.
        for plist_path in (watch_dir / "Info.plist", widget_dir / "Info.plist"):
            info = plistlib.loads(plist_path.read_bytes())
            self.assertEqual(info.get("CFBundleShortVersionString"), "$(MARKETING_VERSION)")
            self.assertEqual(info.get("CFBundleVersion"), "$(CURRENT_PROJECT_VERSION)")

        # Archive verification script must validate embedded Watch app and WidgetKit extension.
        archive_script = (ROOT / "tools" / "archive-ios-testflight.sh").read_text(encoding="utf-8")
        self.assertIn('Watch" / "NotifdexWatch.app', archive_script)
        self.assertIn("NotifdexWatchWidgets.appex", archive_script)

    def test_watch_sqlite_avoids_app_group_dead10cc_and_enables_watchos_pragmas(self):
        watch_model = (ROOT / "ios" / "NotifdexWatch" / "WatchAppModel.swift").read_text(encoding="utf-8")
        watch_app = (ROOT / "ios" / "NotifdexWatch" / "NotifdexWatchApp.swift").read_text(encoding="utf-8")
        capture_store = (ROOT / "Sources" / "NotifdexCore" / "CaptureStore.swift").read_text(encoding="utf-8")

        # Issue #391: capture.db must live in the Watch app's private Application Support directory,
        # never inside the shared App Group container (which causes RUNNINGBOARD 0xdead10cc on suspension).
        self.assertIn("applicationSupportDirectory", watch_model)
        self.assertIn("func closeStore()", watch_model)
        self.assertIn("migrateLegacyAppGroupDatabaseIfNeeded", watch_model)
        self.assertIn("handleScenePhase", watch_app)
        self.assertIn("prepareForBackgroundSuspension", watch_model)

        # watchOS must share iOS background-friendly file protection and PRAGMA synchronous = NORMAL.
        self.assertIn("#if os(iOS) || os(watchOS)", capture_store)


if __name__ == "__main__":
    unittest.main()
