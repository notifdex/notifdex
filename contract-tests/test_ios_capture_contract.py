import collections
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class IOSCaptureContractTests(unittest.TestCase):
    def test_ios_capture_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state check mirroring spec/IOSCapture.tla."""
        apps = ("x", "gmail")
        events = ("evX", "evGmail")
        app_of = {"evX": "x", "evGmail": "gmail"}
        no_event = None
        ev_empty = "evEmpty"

        # State tuple:
        # (selected, configured, verified, paused, in_flight, stored, acknowledged, last_result, last_threw_error)
        init = (
            frozenset(("x",)),
            frozenset(),
            frozenset(),
            False,
            no_event,
            frozenset(),
            frozenset(),
            "none",
            False,
        )

        visited = {init}
        queue = collections.deque([init])
        transitions_checked = 0

        def next_states(state):
            selected, configured, verified, paused, in_flight, stored, ack, last_result, last_threw = state
            out = []

            # ToggleSelectedApp(a)
            for a in apps:
                new_sel = selected - {a} if a in selected else selected | {a}
                out.append((new_sel, configured, verified, paused, in_flight, stored, ack, last_result, last_threw))

            # SetPaused(b)
            out.append((selected, configured, verified, not paused, in_flight, stored, ack, last_result, last_threw))

            # ConfigureAutomation(a)
            for a in apps:
                if a not in configured:
                    out.append((selected, configured | {a}, verified, paused, in_flight, stored, ack, last_result, last_threw))

            # DisableAutomation(a)
            for a in apps:
                if a in configured:
                    out.append((selected, configured - {a}, verified, paused, in_flight, stored, ack, last_result, last_threw))

            # ShortcutInvoke(e)
            if in_flight is no_event:
                for e in events:
                    if app_of[e] in configured:
                        out.append((
                            selected, configured, verified | {app_of[e]}, paused, e, stored, ack, last_result, last_threw
                        ))
                # ShortcutInvokeEmpty
                out.append((selected, configured, verified, paused, ev_empty, stored, ack, last_result, last_threw))

            # IntentSkip
            if in_flight is not no_event and (in_flight == ev_empty or paused or app_of[in_flight] not in selected):
                out.append((selected, configured, verified, paused, no_event, stored, ack, "skipped", False))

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
                    stored | {in_flight}, ack | {in_flight}, "captured", False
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
                    stored, ack | {in_flight}, "duplicate", False
                ))

            # IntentCommitFail
            if (
                in_flight is not no_event
                and in_flight != ev_empty
                and not paused
                and app_of[in_flight] in selected
                and in_flight not in stored
            ):
                out.append((selected, configured, verified, paused, no_event, stored, ack, "failed", True))

            return out

        while queue:
            s = queue.popleft()
            selected, configured, verified, paused, in_flight, stored, ack, last_result, last_threw = s

            # Invariant: AcknowledgedIsDurable
            self.assertTrue(ack.issubset(stored), f"AcknowledgedIsDurable violated: {s}")
            # Invariant: StoredImpliesVerifiedApp
            for e in stored:
                self.assertNotEqual(e, ev_empty, f"StoredImpliesVerifiedApp violated (empty): {s}")
                self.assertIn(app_of[e], verified, f"StoredImpliesVerifiedApp violated: {s}")
            # Invariant: OnlyStorageFailureThrows
            self.assertEqual(last_threw, last_result == "failed", f"OnlyStorageFailureThrows violated: {s}")

            for ns in next_states(s):
                transitions_checked += 1
                n_sel, _, n_ver, _, n_inf, n_sto, n_ack, n_res, n_threw = ns

                # Action property: DurableNeverDisappears
                self.assertTrue(stored.issubset(n_sto), f"DurableNeverDisappears violated: {s} -> {ns}")

                # Action property: SkipAndFailNeverWrite
                if in_flight is not no_event and n_inf is no_event and n_res in ("skipped", "failed"):
                    self.assertEqual(n_sto, stored)
                    self.assertEqual(n_ack, ack)
                if in_flight is not no_event and n_inf is no_event and (
                    in_flight == ev_empty or paused or app_of[in_flight] not in selected
                ):
                    self.assertEqual(n_sto, stored)
                    self.assertEqual(n_res, "skipped")
                    self.assertFalse(n_threw)

                # Action property: ToggleNeverFabricatesVerification
                if n_sel != selected:
                    self.assertEqual(n_ver, verified)
                    self.assertEqual(n_sto, stored)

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
        people_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "PeopleView.swift").read_text(encoding="utf-8")
        self.assertIn(".searchable(text: $viewModel.peopleSearchText", people_view)
        self.assertIn("viewModel.peopleDirectorySections", people_view)
        self.assertIn("No Matching People", people_view)

        root_tab_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "RootTabView.swift").read_text(encoding="utf-8")
        self.assertIn("TabSelectionCoordinator", root_tab_view)
        self.assertIn("scrollToTopToken:", root_tab_view)

        inbox_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "InboxView.swift").read_text(encoding="utf-8")
        self.assertIn("ScrollViewReader", inbox_view)
        self.assertIn("proxy.scrollTo(Self.topAnchorID, anchor: .top)", inbox_view)
        self.assertNotIn(".scrollPosition(", inbox_view)
        self.assertIn(".onChange(of: scrollToTopToken)", inbox_view)

        setup_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "CaptureSetupView.swift").read_text(encoding="utf-8")
        add_shortcut_idx = setup_view.index('Label("Add Notifdex Shortcut"')
        # Ensure "Add Notifdex Shortcut", "Watch Video Walkthrough", "Open Shortcuts", and "Setup Guide"
        # are stacked in a VStack rather than squeezed in an HStack.
        snippet_end = setup_view.index(".labelStyle(.titleAndIcon)", add_shortcut_idx)
        snippet = setup_view[max(0, add_shortcut_idx - 220):snippet_end]
        self.assertIn("VStack(spacing:", snippet)
        self.assertNotIn("HStack(spacing:", snippet)
        self.assertIn('Label("Watch Video Walkthrough"', snippet)
        self.assertIn('Label("Open Shortcuts"', snippet)
        self.assertIn('Label("Setup Guide"', snippet)
        self.assertIn('DisclosureGroup("Manual Setup (Fallback)"', setup_view)
        self.assertIn("viewModel.skippedAppSuggestions", setup_view)
        self.assertIn("viewModel.enableSkippedApp(", setup_view)
        self.assertIn("viewModel.dismissSkippedApp(", setup_view)

        # ShortcutsGuideSheet also exposes the walkthrough video action inside the 1-Tap section.
        guide_idx = setup_view.index('Section("1-Tap Shortcut Install (Recommended)")')
        guide_snippet = setup_view[guide_idx:guide_idx + 900]
        self.assertIn('Label("Watch Video Walkthrough"', guide_snippet)
        self.assertIn("onWatchWalkthrough()", guide_snippet)

        app_view_model = (ROOT / "ios" / "NotifdexiOS" / "UI" / "AppViewModel.swift").read_text(encoding="utf-8")
        self.assertIn("https://www.icloud.com/shortcuts/0ab793f12ebe4879a276d377e8cf3666", app_view_model)
        self.assertIn("https://notifdex.com/ios-setup", app_view_model)
        self.assertIn("func openSetupWalkthrough(", app_view_model)
        self.assertIn(".universalLinksOnly: true", app_view_model)
        self.assertIn("SFSafariViewController", root_tab_view)
        self.assertIn('Label("Add Notifdex Shortcut"', root_tab_view)
        self.assertIn('Label("Watch 1-min Setup Video"', root_tab_view)

    def test_ios_inbox_header_controls_scroll_with_list_contract(self):
        inbox_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "InboxView.swift").read_text(encoding="utf-8")
        body_start = inbox_view.index("var body: some View")
        body_end = inbox_view.index("private var inboxHeaderControls", body_start)
        body = inbox_view[body_start:body_end]

        list_idx = body.index("List {")
        header_idx = body.index("inboxHeaderControls")
        items_idx = body.index("ForEach(viewModel.inboxSections)")

        # App filter chips live inside the List above the notification rows so they scroll away smoothly,
        # while native segmented scopePicker lives in a VStack(spacing: 0) directly above List so List
        # clips cleanly below scopePicker (preventing overlap or bleed-through) while avoiding
        # UISegmentedControl-in-UICollectionViewCell touch contention and preserving native Liquid Glass.
        # Scrolling down collapses scopePicker via .onScrollGeometryChange, and scrolling up, reaching
        # the top, or re-tapping the Inbox tab reveals it cleanly.
        self.assertGreater(header_idx, list_idx, "inboxHeaderControls must be inside List")
        self.assertLess(header_idx, items_idx, "inboxHeaderControls must precede notification rows")
        self.assertNotIn("filterBar", body[:list_idx], "filterBar must not be pinned above List")
        self.assertIn("VStack(spacing: 0)", body[:list_idx], "scopePicker and List must be stacked in VStack(spacing: 0)")
        self.assertIn("scopePicker", body[:list_idx], "scopePicker must sit directly above List")
        self.assertIn("if !isScopeBarCollapsed", body[:list_idx], "scopePicker must collapse when scrolled down")
        self.assertIn(".onScrollGeometryChange(for: InboxScrollMetrics.self", body, "List must drive scopePicker collapse from scroll geometry")
        self.assertIn("revealScopeBar()", body, "Jump-to-top and reset paths must reveal scopePicker")
        self.assertIn("struct InboxScopeBarScrollState", inbox_view, "InboxView must define InboxScopeBarScrollState")
        self.assertNotIn(".safeAreaInset(edge: .top", body, "scopePicker must not float over List via safeAreaInset")

        # Compact inline navigation title, search, pull-to-refresh, top-anchor ScrollViewReader jump-to-top
        # (SwiftUI List ignores .scrollPosition on iOS), and bottom bulk bar.
        self.assertIn(".navigationBarTitleDisplayMode(.inline)", body)
        self.assertIn(".searchable(text: $viewModel.searchText", body)
        self.assertIn(".refreshable {", body)
        self.assertIn("ScrollViewReader", body)
        self.assertIn(".id(Self.topAnchorID)", body)
        self.assertIn("proxy.scrollTo(Self.topAnchorID, anchor: .top)", body)
        self.assertNotIn(".scrollPosition(", body)
        self.assertNotIn("scrollPosition.scrollTo(", body)
        self.assertIn(".safeAreaInset(edge: .bottom", body)

        # Verify inboxHeaderControls embeds filterBar (scroll-away) and does NOT embed scopePicker inside List.
        header_def_start = inbox_view.index("private var inboxHeaderControls")
        header_def_end = inbox_view.index("private var scopePicker", header_def_start)
        header_def = inbox_view[header_def_start:header_def_end]
        self.assertIn("filterBar", header_def)
        self.assertNotIn("scopePicker", header_def)

    def test_ios_inbox_and_today_bulk_triage_and_sort_group_contract(self):
        inbox_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "InboxView.swift").read_text(encoding="utf-8")
        today_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "TodayView.swift").read_text(encoding="utf-8")
        root_tab_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "RootTabView.swift").read_text(encoding="utf-8")

        # Inbox uses shared NotifdexCore bulk summary, selection presets, and macOS-parity Sort & Group.
        self.assertIn("InboxBulkActionSummary(", inbox_view)
        self.assertIn("InboxSelectionPreset", inbox_view)
        self.assertIn("FollowUpSchedulePreset.allCases", inbox_view)
        self.assertIn("Sort & Group", inbox_view)
        self.assertIn("viewModel.inboxPresentation.order", inbox_view)
        self.assertIn("viewModel.inboxCaptureOrder", inbox_view)
        self.assertIn("summary.hideByTitleTitle", inbox_view)
        self.assertIn("summary.hideByBodyTitle", inbox_view)
        self.assertIn("onTapAvatar:", inbox_view)

        # Today supports bulk Done + Snooze with shared core presets.
        self.assertIn(".navigationBarTitleDisplayMode(.inline)", today_view)
        self.assertIn("InboxBulkActionSummary(", today_view)
        self.assertIn("FollowUpSnoozePreset.allCases", today_view)
        self.assertIn("todayBulkActionBar", today_view)

        # Unified bottom Undo toast in RootTabView.
        self.assertIn("viewModel.toastUndoAction != nil", root_tab_view)
        self.assertIn("viewModel.performToastUndo()", root_tab_view)

        # Scope bar uses native Liquid Glass segmented Picker (outside List)
        # and inbox reloads must use off-main-thread async snapshots with generation cancellation.
        scope_start = inbox_view.index("private var scopePicker")
        scope_end = inbox_view.index("private var filterBar", scope_start)
        scope_block = inbox_view[scope_start:scope_end]
        self.assertIn(".pickerStyle(.segmented)", scope_block)

        capture_service = (ROOT / "ios" / "NotifdexiOS" / "Core" / "CaptureService.swift").read_text(encoding="utf-8")
        app_view_model = (ROOT / "ios" / "NotifdexiOS" / "UI" / "AppViewModel.swift").read_text(encoding="utf-8")
        self.assertIn("func fetchInboxSnapshot(", capture_service)
        self.assertIn("func fetchFullSnapshot(", capture_service)
        self.assertIn("inboxQueryGeneration", app_view_model)
        self.assertIn("fullReloadGeneration", app_view_model)

    def test_ios_open_in_app_contract(self):
        resolver = (ROOT / "ios" / "NotifdexiOS" / "Core" / "AppLaunchResolver.swift").read_text(encoding="utf-8")
        pbxproj = (ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        info_plist = (ROOT / "ios" / "NotifdexiOS" / "Info.plist").read_text(encoding="utf-8")
        inbox_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "InboxView.swift").read_text(encoding="utf-8")
        today_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "TodayView.swift").read_text(encoding="utf-8")
        people_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "PeopleView.swift").read_text(encoding="utf-8")
        app_view_model = (ROOT / "ios" / "NotifdexiOS" / "UI" / "AppViewModel.swift").read_text(encoding="utf-8")

        self.assertIn("enum IOSAppLaunchResolver", resolver)
        self.assertIn("AppLaunchResolver.swift in Sources", pbxproj)

        # Keep LSApplicationQueriesSchemes minimal (shortcuts only) — open on user tap avoids installed-app enumeration.
        self.assertIn("<string>shortcuts</string>", info_plist)
        self.assertNotIn("<string>whatsapp</string>", info_plist)
        self.assertNotIn("<string>googlegmail</string>", info_plist)

        # Wired into Alert Detail and row context menus across Inbox, Today, and People.
        self.assertIn("func openAlertApp(", app_view_model)
        self.assertIn('Label("Open in \\(entry.app)", systemImage: "arrow.up.forward.app")', inbox_view)
        self.assertIn('Label("Open in \\(entry.app)", systemImage: "arrow.up.forward.app")', today_view)
        self.assertIn('Label("Open in \\(entry.app)", systemImage: "arrow.up.forward.app")', people_view)
        self.assertIn("showOpenAppFailure(", inbox_view)

    def test_ios_opening_notification_marks_read_contract(self):
        inbox_view = (ROOT / "ios" / "NotifdexiOS" / "UI" / "InboxView.swift").read_text(encoding="utf-8")
        app_view_model = (ROOT / "ios" / "NotifdexiOS" / "UI" / "AppViewModel.swift").read_text(encoding="utf-8")

        self.assertIn("func markOpened(", app_view_model)
        detail_start = inbox_view.index("struct HybridNotificationDetailSheet: View")
        detail_body = inbox_view[detail_start:]
        self.assertIn(".task(id: item.id)", detail_body)
        self.assertIn("viewModel.markOpened(", detail_body)
