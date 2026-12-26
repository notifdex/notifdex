import collections
import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def _iter_ios_ui_swift_files() -> list[Path]:
    files: list[Path] = []
    for rel in ("ios/NotifdexiOS/UI", "ios/NotifdexiOS/Features"):
        base = ROOT / rel
        if base.is_dir():
            files.extend(sorted(base.rglob("*.swift")))
    return files


def _combined_ios_ui_sources() -> str:
    files = list(_iter_ios_ui_swift_files())
    app_deps = ROOT / "ios" / "NotifdexiOS" / "Core" / "AppDependencies.swift"
    if app_deps.is_file():
        files.append(app_deps)
    return "\n".join(path.read_text(encoding="utf-8") for path in files)


class IOSCaptureContractTests(unittest.TestCase):
    def test_ios_capture_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state check mirroring spec/IOSCapture.tla."""
        apps = ("x", "gmail")
        events = ("evX", "evGmail")
        app_of = {"evX": "x", "evGmail": "gmail"}
        no_event = None
        ev_empty = "evEmpty"

        # State tuple:
        # (selected, configured, verified, paused, in_flight, stored, spooled, acknowledged, last_result, last_threw_error)
        init = (
            frozenset(("x",)),
            frozenset(),
            frozenset(),
            False,
            no_event,
            frozenset(),
            frozenset(),
            frozenset(),
            "none",
            False,
        )

        visited = {init}
        queue = collections.deque([init])
        transitions_checked = 0

        def next_states(state):
            selected, configured, verified, paused, in_flight, stored, spooled, ack, last_result, last_threw = state
            out = []

            # ToggleSelectedApp(a)
            for a in apps:
                new_sel = selected - {a} if a in selected else selected | {a}
                out.append((new_sel, configured, verified, paused, in_flight, stored, spooled, ack, last_result, last_threw))

            # SetPaused(b)
            out.append((selected, configured, verified, not paused, in_flight, stored, spooled, ack, last_result, last_threw))

            # ConfigureAutomation(a)
            for a in apps:
                if a not in configured:
                    out.append((selected, configured | {a}, verified, paused, in_flight, stored, spooled, ack, last_result, last_threw))

            # DisableAutomation(a)
            for a in apps:
                if a in configured:
                    out.append((selected, configured - {a}, verified, paused, in_flight, stored, spooled, ack, last_result, last_threw))

            # ShortcutInvoke(e)
            if in_flight is no_event:
                for e in events:
                    if app_of[e] in configured:
                        out.append((
                            selected, configured, verified | {app_of[e]}, paused, e, stored, spooled, ack, last_result, last_threw
                        ))
                # ShortcutInvokeEmpty
                out.append((selected, configured, verified, paused, ev_empty, stored, spooled, ack, last_result, last_threw))

            # IntentSkip
            if in_flight is not no_event and (in_flight == ev_empty or paused or app_of[in_flight] not in selected):
                out.append((selected, configured, verified, paused, no_event, stored, spooled, ack, "skipped", False))

            # IntentCommitNew
            if (
                in_flight is not no_event
                and in_flight != ev_empty
                and not paused
                and app_of[in_flight] in selected
                and in_flight not in stored
            ):
                out.append((
                    selected, configured, verified, paused, no_event,
                    stored | {in_flight}, spooled - {in_flight}, ack | {in_flight}, "captured", False
                ))

            # IntentCommitDuplicate
            if (
                in_flight is not no_event
                and in_flight != ev_empty
                and not paused
                and app_of[in_flight] in selected
                and in_flight in stored
            ):
                out.append((
                    selected, configured, verified, paused, no_event,
                    stored, spooled, ack | {in_flight}, "duplicate", False
                ))

            # IntentSpoolOnBusy
            if (
                in_flight is not no_event
                and in_flight != ev_empty
                and not paused
                and app_of[in_flight] in selected
                and in_flight not in stored
            ):
                out.append((
                    selected, configured, verified, paused, no_event,
                    stored, spooled | {in_flight}, ack | {in_flight}, "spooled", False
                ))

            # DrainSpool(e)
            for e in spooled:
                out.append((
                    selected, configured, verified, paused, in_flight,
                    stored | {e}, spooled - {e}, ack, last_result, last_threw
                ))

            # IntentCommitFail
            if (
                in_flight is not no_event
                and in_flight != ev_empty
                and not paused
                and app_of[in_flight] in selected
                and in_flight not in stored
            ):
                out.append((selected, configured, verified, paused, no_event, stored, spooled, ack, "failed", True))

            return out

        while queue:
            s = queue.popleft()
            selected, configured, verified, paused, in_flight, stored, spooled, ack, last_result, last_threw = s
            durable = stored | spooled

            # Invariant: AcknowledgedIsDurable
            self.assertTrue(ack.issubset(durable), f"AcknowledgedIsDurable violated: {s}")
            # Invariant: StoredImpliesVerifiedApp
            for e in durable:
                self.assertNotEqual(e, ev_empty, f"StoredImpliesVerifiedApp violated (empty): {s}")
                self.assertIn(app_of[e], verified, f"StoredImpliesVerifiedApp violated: {s}")
            # Invariant: OnlyStorageFailureThrows
            self.assertEqual(last_threw, last_result == "failed", f"OnlyStorageFailureThrows violated: {s}")

            for ns in next_states(s):
                transitions_checked += 1
                n_sel, _, n_ver, _, n_inf, n_sto, n_spo, n_ack, n_res, n_threw = ns

                # Action property: DurableNeverDisappears
                self.assertTrue(durable.issubset(n_sto | n_spo), f"DurableNeverDisappears violated: {s} -> {ns}")
                self.assertTrue(stored.issubset(n_sto), f"DurableNeverDisappears (stored) violated: {s} -> {ns}")

                # Action property: SkipAndFailNeverWrite
                if in_flight is not no_event and n_inf is no_event and n_res in ("skipped", "failed"):
                    self.assertEqual(n_sto, stored)
                    self.assertEqual(n_spo, spooled)
                    self.assertEqual(n_ack, ack)
                if in_flight is not no_event and n_inf is no_event and (
                    in_flight == ev_empty or paused or app_of[in_flight] not in selected
                ):
                    self.assertEqual(n_sto, stored)
                    self.assertEqual(n_spo, spooled)
                    self.assertEqual(n_res, "skipped")
                    self.assertFalse(n_threw)

                # Action property: ToggleNeverFabricatesVerification
                if n_sel != selected:
                    self.assertEqual(n_ver, verified)
                    self.assertEqual(n_sto, stored)
                    self.assertEqual(n_spo, spooled)

                if ns not in visited:
                    visited.add(ns)
                    queue.append(ns)

        self.assertGreater(len(visited), 100)
        self.assertGreater(transitions_checked, 500)

    def test_ios_project_is_isolated_from_macos_package(self):
        package_swift = (ROOT / "Package.swift").read_text(encoding="utf-8")
        self.assertIn('"ios"', package_swift)
        self.assertNotIn("ios/", package_swift)
        self.assertTrue((ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").is_file())
        intent_swift = (ROOT / "ios" / "NotifdexiOS" / "Intents" / "CaptureNotificationIntent.swift").read_text(
            encoding="utf-8"
        )
        self.assertIn("CaptureNotificationIntent: AppIntent", intent_swift)
        self.assertIn("var app: String?", intent_swift)
        self.assertIn("var title: String?", intent_swift)
        self.assertIn("var subtitle: String?", intent_swift)
        self.assertIn("var body: String?", intent_swift)
        self.assertEqual(
            intent_swift.count("default: nil"),
            4,
            "All four CaptureNotificationIntent @Parameter properties must declare default: nil so Shortcuts never fails parameter binding on missing fields",
        )
        self.assertIn("supportedModes: IntentModes = .background", intent_swift)
        self.assertIn("authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed", intent_swift)

    def test_ios_testflight_app_store_readiness_contract(self):
        import plistlib
        import struct

        # AppIcon.png must be an opaque 1024x1024 PNG (color type 2 = RGB, no alpha channel).
        icon_path = ROOT / "ios" / "NotifdexiOS" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"
        self.assertTrue(icon_path.is_file(), "Missing iOS AppIcon.png")
        raw = icon_path.read_bytes()
        self.assertEqual(raw[:8], b"\x89PNG\r\n\x1a\n", "AppIcon.png must be a valid PNG")
        width, height, _bit_depth, color_type = struct.unpack(">IIBB", raw[16:26])
        self.assertEqual((width, height), (1024, 1024), "iOS AppIcon.png must be 1024x1024")
        self.assertEqual(color_type, 2, "iOS AppIcon.png must be opaque RGB (no alpha channel) for App Store Connect")

        # PrivacyInfo.xcprivacy must exist, declare no tracking, and be bundled in Resources.
        privacy_path = ROOT / "ios" / "NotifdexiOS" / "PrivacyInfo.xcprivacy"
        self.assertTrue(privacy_path.is_file(), "Missing ios/NotifdexiOS/PrivacyInfo.xcprivacy")
        privacy = plistlib.loads(privacy_path.read_bytes())
        self.assertFalse(privacy.get("NSPrivacyTracking", True))
        self.assertEqual(privacy.get("NSPrivacyCollectedDataTypes"), [])

        pbxproj = (ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        self.assertIn("PrivacyInfo.xcprivacy in Resources", pbxproj)
        self.assertNotIn("IPHONEOS_DEPLOYMENT_TARGET = 26.0;", pbxproj)
        self.assertEqual(
            pbxproj.count("IPHONEOS_DEPLOYMENT_TARGET = 27.0;"),
            6,
            "Expected IPHONEOS_DEPLOYMENT_TARGET = 27.0 across project, NotifdexiOS, and NotifdexiOSTests (Debug & Release)",
        )

        # Info.plist must declare remote-notification background mode, export compliance exemption,
        # dynamic Xcode version variables, and full iPad orientation support (preventing ITMS-90474).
        info_plist = plistlib.loads((ROOT / "ios" / "NotifdexiOS" / "Info.plist").read_bytes())
        self.assertIn("remote-notification", info_plist.get("UIBackgroundModes", []))
        self.assertIs(info_plist.get("ITSAppUsesNonExemptEncryption"), False)
        self.assertEqual(info_plist.get("CFBundleShortVersionString"), "$(MARKETING_VERSION)")
        self.assertEqual(info_plist.get("CFBundleVersion"), "$(CURRENT_PROJECT_VERSION)")
        self.assertEqual(
            set(info_plist.get("UISupportedInterfaceOrientations~ipad", [])),
            {
                "UIInterfaceOrientationPortrait",
                "UIInterfaceOrientationPortraitUpsideDown",
                "UIInterfaceOrientationLandscapeLeft",
                "UIInterfaceOrientationLandscapeRight",
            },
        )

        # Entitlements must include APNs environment alongside CloudKit container.
        ent = plistlib.loads((ROOT / "ios" / "NotifdexiOS" / "NotifdexiOS.entitlements").read_bytes())
        self.assertIn("aps-environment", ent)
        self.assertIn("iCloud.com.notifdex.shared", ent.get("com.apple.developer.icloud-container-identifiers", []))

        # TestFlight export options and archive script must exist and target team HNH4DY9A2T.
        export_plist_path = ROOT / "ios" / "ExportOptions-AppStore.plist"
        self.assertTrue(export_plist_path.is_file(), "Missing ios/ExportOptions-AppStore.plist")
        export_opts = plistlib.loads(export_plist_path.read_bytes())
        self.assertEqual(export_opts.get("method"), "app-store-connect")
        self.assertEqual(export_opts.get("teamID"), "HNH4DY9A2T")
        self.assertEqual(export_opts.get("signingStyle"), "automatic")

        archive_script_path = ROOT / "tools" / "archive-ios-testflight.sh"
        self.assertTrue(archive_script_path.is_file(), "Missing tools/archive-ios-testflight.sh")
        archive_script = archive_script_path.read_text(encoding="utf-8")
        for required in (
            "xcodebuild",
            "archive",
            "-exportArchive",
            "ios/ExportOptions-AppStore.plist",
            "PrivacyInfo.xcprivacy",
            "iCloud.com.notifdex.shared",
        ):
            self.assertIn(required, archive_script)

    def test_ios_people_search_inbox_scroll_to_top_and_setup_button_layout_contract(self):
        ui_sources = _combined_ios_ui_sources()
        self.assertIn(".searchable(text:", ui_sources)
        self.assertIn("No Matching People", ui_sources)

        self.assertIn("TabSelectionCoordinator", ui_sources)
        self.assertIn("scrollToTopToken:", ui_sources)
        self.assertIn("todayScrollToTopToken", ui_sources)

        self.assertIn("ScrollViewReader", ui_sources)
        self.assertNotIn(".scrollPosition(", ui_sources)
        self.assertIn(".onChange(of: scrollToTopToken)", ui_sources)

        today_screen = (
            ROOT / "ios" / "NotifdexiOS" / "Features" / "Today" / "TodayScreen.swift"
        ).read_text(encoding="utf-8")
        calendar_screen = (
            ROOT / "ios" / "NotifdexiOS" / "Features" / "Today" / "CalendarAgendaScreen.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("ScrollViewReader", today_screen)
        self.assertIn(".onChange(of: scrollToTopToken)", today_screen)
        self.assertIn("scrollToTopToken: scrollToTopToken", today_screen)
        self.assertIn("ScrollViewReader", calendar_screen)
        self.assertIn(".onChange(of: scrollToTopToken)", calendar_screen)

        capture_components = (
            ROOT / "ios" / "NotifdexiOS" / "Features" / "Settings" / "CaptureSetupComponents.swift"
        ).read_text(encoding="utf-8")
        add_shortcut_idx = capture_components.index('Label("Add Notifdex Shortcut"')
        # Ensure "Add Notifdex Shortcut", "Watch Video Walkthrough", "Open Shortcuts", and "Setup Guide"
        # are stacked in a VStack rather than squeezed in an HStack.
        snippet_end = capture_components.index(".labelStyle(.titleAndIcon)", add_shortcut_idx)
        snippet = capture_components[max(0, add_shortcut_idx - 120):snippet_end]
        self.assertIn("VStack(spacing:", snippet)
        self.assertNotIn("HStack(spacing:", snippet)
        self.assertIn('Label("Watch Video Walkthrough"', snippet)
        self.assertIn('Label("Open Shortcuts"', snippet)
        self.assertIn('Label("Setup Guide"', snippet)
        self.assertIn('DisclosureGroup("Manual Setup (Fallback)"', ui_sources)

        # ShortcutsGuideSheet also exposes the walkthrough video action inside the 1-Tap section.
        guide_idx = ui_sources.index('Section("1-Tap Shortcut Install (Recommended)")')
        guide_snippet = ui_sources[guide_idx:guide_idx + 900]
        self.assertIn('Label("Watch Video Walkthrough"', guide_snippet)
        self.assertIn("onWatchWalkthrough()", guide_snippet)

        self.assertIn("https://www.icloud.com/shortcuts/d7652e3b1e164775aeb7bff32e3413de", ui_sources)
        self.assertIn("https://notifdex.com/ios-setup", ui_sources)
        self.assertIn("func openSetupWalkthrough(", ui_sources)
        self.assertIn(".universalLinksOnly: true", ui_sources)
        self.assertIn("SFSafariViewController", ui_sources)
        self.assertIn('Label("Watch 1-min Setup Video"', ui_sources)

    def test_ios_inbox_header_controls_and_async_snapshot_contract(self):
        ui_sources = _combined_ios_ui_sources()

        # Scope bar uses native Liquid Glass segmented Picker, collapses via .onScrollGeometryChange,
        # and List uses ScrollViewReader (never .scrollPosition on iOS).
        self.assertIn(".pickerStyle(.segmented)", ui_sources)
        self.assertIn(".onScrollGeometryChange(for: InboxScrollMetrics.self", ui_sources)
        self.assertIn("struct InboxScopeBarScrollState", ui_sources)
        self.assertIn("ScrollViewReader", ui_sources)
        self.assertNotIn(".scrollPosition(", ui_sources)
        self.assertNotIn("scrollPosition.scrollTo(", ui_sources)
        self.assertIn(".safeAreaInset(edge: .bottom", ui_sources)

        # Scope bar collapse must keep List in a fixed-frame ZStack (never conditionally removing
        # InboxScopePicker inside a VStack, which shifts the List frame mid-scroll; #418).
        inbox_screen = (
            ROOT / "ios" / "NotifdexiOS" / "Features" / "Inbox" / "InboxScreen.swift"
        ).read_text(encoding="utf-8")
        inbox_header = (
            ROOT / "ios" / "NotifdexiOS" / "Features" / "Inbox" / "InboxHeaderBar.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("ZStack(alignment: .top)", inbox_screen)
        self.assertNotIn("if !isScopeBarCollapsed", inbox_screen)
        self.assertIn(".offset(y: isScopeBarCollapsed ? -scopeBarHeight : 0)", inbox_screen)
        self.assertIn(".allowsHitTesting(!isScopeBarCollapsed)", inbox_screen)
        self.assertIn("topInset: scopeBarHeight", inbox_screen)
        self.assertIn(".background(Color(.systemBackground))", inbox_header)

        # Inbox & Today use shared NotifdexCore bulk summary, selection presets, and follow-up presets.
        self.assertIn("InboxBulkActionSummary(", ui_sources)
        self.assertIn("InboxSelectionPreset", ui_sources)
        self.assertIn("FollowUpSchedulePreset.allCases", ui_sources)
        self.assertIn("FollowUpSnoozePreset.allCases", ui_sources)
        self.assertIn("Sort & Group", ui_sources)

        # CaptureService exposes off-main-thread async inbox snapshot API, and Core uses domain repositories.
        capture_service = (ROOT / "ios" / "NotifdexiOS" / "Core" / "CaptureService.swift").read_text(encoding="utf-8")
        self.assertIn("func fetchInboxSnapshot(", capture_service)
        self.assertNotIn("func fetchFullSnapshot(", capture_service)
        self.assertTrue((ROOT / "ios" / "NotifdexiOS" / "Core" / "Repositories" / "InboxRepository.swift").is_file())

    def test_ios_open_in_app_contract(self):
        resolver = (ROOT / "ios" / "NotifdexiOS" / "Core" / "AppLaunchResolver.swift").read_text(encoding="utf-8")
        pbxproj = (ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        info_plist = (ROOT / "ios" / "NotifdexiOS" / "Info.plist").read_text(encoding="utf-8")
        ui_sources = _combined_ios_ui_sources()

        self.assertIn("enum IOSAppLaunchResolver", resolver)
        self.assertIn("AppLaunchResolver.swift in Sources", pbxproj)

        # Keep LSApplicationQueriesSchemes minimal (shortcuts only) — open on user tap avoids installed-app enumeration.
        self.assertIn("<string>shortcuts</string>", info_plist)
        self.assertNotIn("<string>whatsapp</string>", info_plist)
        self.assertNotIn("<string>googlegmail</string>", info_plist)

        # Wired into Alert Detail and row context menus across UI/Features.
        self.assertIn("func openAlertApp(", ui_sources)
        self.assertGreaterEqual(
            ui_sources.count('Label("Open in \\(entry.app)", systemImage: "arrow.up.forward.app")'),
            3,
            "Open-in-app action must remain wired across Inbox, Today, and People surfaces",
        )
        self.assertIn("showOpenAppFailure(", ui_sources)

    def test_ios_ui_and_features_never_call_sync_queues_directly(self):
        """Structural guardrail (#400): UI and Feature views/stores must never call ingestQueue.sync or captureQueue.sync."""
        forbidden_re = re.compile(r"\b(ingestQueue|captureQueue)\.sync\b")
        violations: list[str] = []
        for path in _iter_ios_ui_swift_files():
            rel = path.relative_to(ROOT)
            for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
                if line.lstrip().startswith("//"):
                    continue
                if forbidden_re.search(line):
                    violations.append(f"{rel}:{lineno}: direct sync queue call forbidden in UI/Features -> {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_ios_xcodeproj_uses_swarm_safe_synchronized_groups(self):
        """Structural guardrail (#400): Features, Repositories, and NotifdexiOSTests are PBXFileSystemSynchronizedRootGroup."""
        pbxproj = (ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        self.assertIn("isa = PBXFileSystemSynchronizedRootGroup;", pbxproj)
        self.assertIn("path = Features;", pbxproj)
        self.assertIn("path = Repositories;", pbxproj)
        self.assertIn("path = NotifdexiOSTests;", pbxproj)
        self.assertIn("fileSystemSynchronizedGroups = (", pbxproj)
