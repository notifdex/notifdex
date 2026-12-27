import unittest
from pathlib import Path


APP_DIR = Path(__file__).resolve().parents[1] / "Sources" / "NotifdexApp"
WORKFLOW_FILES = (
    "WorkflowView.swift",
    "InboxModel.swift",
    "InboxListView.swift",
    "AlertDetailView.swift",
    "PeopleSectionView.swift",
    "NotesSectionView.swift",
)
APP_ENTRY_FILES = (
    "NotifdexApp.swift",
    "AppModel.swift",
    "AppsModalView.swift",
    "SettingsModalView.swift",
)


def _read_workflow() -> str:
    return "\n".join((APP_DIR / name).read_text(encoding="utf-8") for name in WORKFLOW_FILES)


def _read_app() -> str:
    return "\n".join((APP_DIR / name).read_text(encoding="utf-8") for name in APP_ENTRY_FILES)


class AppCenterLayoutContractTests(unittest.TestCase):
    def test_sidebar_and_compact_picker_share_the_workflow_mode(self):
        source = _read_workflow()
        self.assertIn("ForEach(WorkflowMode.allCases)", source)
        self.assertIn("model.mode = mode", source)
        self.assertIn('Picker("View", selection: $model.mode)', source)
        self.assertIn('Menu("Sort & group")', source)

    def test_apps_and_recovery_are_compact_glassmorphic_modals(self):
        app_source = _read_app()
        workflow = _read_workflow()
        appearance = (APP_DIR / "AppAppearance.swift").read_text()
        onboarding = (APP_DIR / "OnboardingChecklistView.swift").read_text()
        overlay_path = APP_DIR / "UtilityModalOverlay.swift"
        modal_core_path = Path(__file__).resolve().parents[1] / "Sources" / "NotifdexCore" / "UtilityModalLayout.swift"
        self.assertTrue(overlay_path.is_file(), "Expected UtilityModalOverlay.swift for compact utility modals")
        self.assertTrue(modal_core_path.is_file(), "Expected UtilityModalLayout.swift in NotifdexCore")
        overlay = overlay_path.read_text()
        modal_core = modal_core_path.read_text()

        self.assertNotIn("TabView {", app_source)
        # Apps and Settings are presented as compact glassmorphic modals, not full-width WorkflowMode pages.
        self.assertNotIn('case apps = "Apps"', workflow)
        self.assertNotIn('case settings = "Settings"', workflow)
        self.assertIn('case apps = "Apps"', modal_core)
        self.assertIn('case settings = "Settings"', modal_core)
        self.assertIn("enum SettingsModalTab", modal_core)
        self.assertIn("enum RecoveryExecutionMode", modal_core)
        self.assertIn("struct RecoveryStatusPresentation", modal_core)
        self.assertIn("Scan Notification Center", modal_core)
        self.assertIn("Check for missed alerts", modal_core)
        self.assertIn("UtilityModalOverlay(", workflow)
        self.assertIn("ForEach(UtilityModalKind.allCases)", workflow)
        self.assertIn("sidebarUtilityButton(", workflow)
        self.assertIn("appModel.openUtilityModal(.apps)", onboarding)
        self.assertIn("appModel.openSettings(tab: .recovery)", onboarding)
        self.assertIn("recoverySummary.actionTitle", workflow)
        # Content-fitted Apps modal + fixed-height two-column Settings modal with pinned chrome.
        self.assertIn("ViewThatFits(in: .vertical)", overlay)
        self.assertIn("modalGeometry.fixedHeight", overlay)
        self.assertIn("twoColumnLayout(sidebarWidth:", app_source)
        self.assertIn("scrollablePaneBody", app_source)
        self.assertIn("paneTitle", modal_core)
        self.assertIn("usesFixedHeight", modal_core)
        self.assertIn(".notifdexGlassModal(", overlay)
        self.assertIn("blendingMode: .withinWindow", appearance)
        self.assertIn("GlassModalSurfaceModifier", appearance)
        self.assertIn("confirmingStorageCleanup = nil", app_source)
        menu_bar_controller = (APP_DIR / "MenuBarController.swift").read_text()
        self.assertIn('title: "Settings…"', menu_bar_controller)
        self.assertIn("openFromMenuBar(.settings)", menu_bar_controller)

        # Formal TLA+ specification exists and is wired into tools/check-model.sh.
        spec_dir = Path(__file__).resolve().parents[1] / "spec"
        tla_text = (spec_dir / "UtilityModals.tla").read_text()
        cfg_text = (spec_dir / "UtilityModals.cfg").read_text()
        self.assertIn("AtMostOneFloatingSurfaceOpen", tla_text)
        self.assertIn("StorageSheetRequiresSettingsStorageTab", tla_text)
        self.assertIn("ModalActionsPreserveWorkspaceContext", tla_text)
        self.assertIn("AtMostOneFloatingSurfaceOpen", cfg_text)
        self.assertIn("StorageSheetRequiresSettingsStorageTab", cfg_text)
        self.assertIn("ModalActionsPreserveWorkspaceContext", cfg_text)

    def test_utility_modals_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state BFS check mirroring spec/UtilityModals.tla."""
        from collections import deque

        workspace_modes = ("inbox", "people", "notes")
        utility_modals = ("apps", "settings")
        settings_tabs = ("recovery", "sync", "storage", "agents", "appearance", "shortcuts", "general")
        width_classes = ("wide", "compact")
        alert_selections = ("none", "alert_1")

        # State tuple: (width_class, active_mode, selected_alert, active_modal, settings_tab, status_open, appearance_open, storage_sheet)
        initial_states = [
            ("wide", m, "none", "none", "recovery", False, False, False)
            for m in workspace_modes
        ]
        visited = set(initial_states)
        queue = deque(initial_states)

        saw_apps = False
        saw_storage_sheet = False

        while queue:
            state = queue.popleft()
            wc, mode, alert, modal, tab, status_open, app_open, sheet_open = state

            # Invariants
            self.assertIn(mode, workspace_modes)
            self.assertNotIn(mode, utility_modals)
            self.assertIn(tab, settings_tabs)
            floating_count = int(modal != "none") + int(status_open) + int(app_open)
            self.assertLessEqual(floating_count, 1, f"AtMostOneFloatingSurfaceOpen violated in {state}")
            if sheet_open:
                self.assertEqual(modal, "settings", f"StorageSheetRequiresSettingsStorageTab violated in {state}")
                self.assertEqual(tab, "storage", f"StorageSheetRequiresSettingsStorageTab violated in {state}")
                saw_storage_sheet = True
            if modal == "apps":
                saw_apps = True

            next_transitions = []
            # ResizeWindow
            for w in width_classes:
                if w != wc:
                    next_transitions.append(("resize", (w, mode, alert, modal, tab, status_open, app_open, sheet_open)))
            # SelectWorkspaceMode
            for m in workspace_modes:
                next_transitions.append(("select_mode", (wc, m, "none", "none", tab, status_open, app_open, False)))
            # SelectAlert
            if modal == "none":
                for a in alert_selections:
                    next_transitions.append(("select_alert", (wc, mode, a, modal, tab, status_open, app_open, sheet_open)))
            # OpenModal
            for k in utility_modals:
                next_sheet = sheet_open if (k == "settings" and tab == "storage") else False
                next_transitions.append(("open_modal", (wc, mode, alert, k, tab, False, False, next_sheet)))
            # ToggleModal
            for k in utility_modals:
                if modal == k:
                    next_transitions.append(("toggle_modal", (wc, mode, alert, "none", tab, status_open, app_open, False)))
                else:
                    next_transitions.append(("toggle_modal", (wc, mode, alert, k, tab, False, False, False)))
            # SelectSettingsTab
            if modal == "settings":
                for t in settings_tabs:
                    next_sheet = sheet_open if t == "storage" else False
                    next_transitions.append(("select_settings_tab", (wc, mode, alert, modal, t, status_open, app_open, next_sheet)))
            # DismissModal
            if modal != "none":
                next_transitions.append(("dismiss_modal", (wc, mode, alert, "none", tab, status_open, app_open, False)))
            # OpenStorageCleanupSheet
            if modal == "settings" and tab == "storage" and not sheet_open:
                next_transitions.append(("open_storage_sheet", (wc, mode, alert, modal, tab, status_open, app_open, True)))
            # CloseStorageCleanupSheet
            if sheet_open:
                next_transitions.append(("close_storage_sheet", (wc, mode, alert, modal, tab, status_open, app_open, False)))
            # ToggleStatusPopover
            next_status = not status_open
            if next_status:
                next_transitions.append(("toggle_status", (wc, mode, alert, "none", tab, True, False, False)))
            else:
                next_transitions.append(("toggle_status", (wc, mode, alert, modal, tab, False, app_open, sheet_open)))
            # ToggleAppearancePopover
            next_app = not app_open
            if next_app:
                next_transitions.append(("toggle_appearance", (wc, mode, alert, "none", tab, False, True, False)))
            else:
                next_transitions.append(("toggle_appearance", (wc, mode, alert, modal, tab, status_open, False, sheet_open)))

            for action_name, nxt in next_transitions:
                if action_name in ("open_modal", "toggle_modal", "select_settings_tab", "dismiss_modal", "open_storage_sheet", "close_storage_sheet"):
                    self.assertEqual(nxt[1], mode, f"{action_name} mutated activeMode")
                    self.assertEqual(nxt[2], alert, f"{action_name} mutated selectedAlert")
                if nxt not in visited:
                    visited.add(nxt)
                    queue.append(nxt)

        self.assertTrue(saw_apps, "Apps modal state must be reachable")
        self.assertTrue(saw_storage_sheet, "Settings Storage tab + storage cleanup sheet state must be reachable")
        self.assertGreater(len(visited), 40)

    def test_inspector_uses_model_selection_and_keeps_people_overview(self):
        source = _read_workflow()
        self.assertIn("model.mode == .people || model.selected != nil", source)
        self.assertIn("if showsInspector", source)
        self.assertIn('Label("Back to alerts", systemImage: "chevron.left")', source)
        self.assertIn('Label("Back to person", systemImage: "chevron.left")', source)
        self.assertIn("keepsOpenDetail, let selected", source)

    def test_app_center_uses_native_window_sizing(self):
        source = _read_app()
        controller_path = APP_DIR / "AppCenterWindowController.swift"
        self.assertTrue(controller_path.is_file(), "Expected dedicated native AppKit AppCenterWindowController.swift")
        controller = controller_path.read_text()
        self.assertNotIn('Menu("Window Size")', source)
        self.assertNotIn(".windowStyle(.hiddenTitleBar)", source)
        # Native AppKit window controller owns App Center (Safari/Mail architecture), never SwiftUI Window scene.
        self.assertNotIn('Window("Notifdex · App Center"', source)
        self.assertIn("AppCenterWindowController", source)
        self.assertIn("class AppCenterWindowController: NSWindowController", controller)
        self.assertIn("window.titlebarAppearsTransparent = true", controller)
        self.assertIn("sizingOptions = []", controller)
        self.assertIn("contentLayoutGuide", controller)
        self.assertIn("WindowPlacementGeometry", controller)

    def test_inbox_detail_defaults_to_the_available_maximum_and_can_resize(self):
        workflow = _read_workflow()
        self.assertIn("min(640, geometry.size.width - minimumFeedWidth - dividerWidth)", workflow)
        self.assertIn("inboxDetailWidth ?? maximumWidth", workflow)
        self.assertIn("inboxDetailWidth = clamped(startWidth - value.translation.width)", workflow)
        self.assertIn("if !visible { model.inboxDetailWidth = nil }", workflow)
        self.assertIn("ResizeCursorArea", workflow)
        self.assertIn("resetCursorRects", workflow)
        self.assertIn(".highPriorityGesture(", workflow)

    def test_appearance_studio_exposes_see_through_glass_tiers_and_custom_background(self):
        appearance = (APP_DIR / "AppAppearance.swift").read_text()
        core = (Path(__file__).resolve().parents[1] / "Sources" / "NotifdexCore" / "AppearancePreferences.swift").read_text()
        studio = (APP_DIR / "AppearanceStudioView.swift").read_text()
        app_source = _read_app()
        self.assertIn("surfaceMode: AppSurfaceMode = .ambientGlass", core)
        self.assertIn("NSVisualEffectView", appearance)
        self.assertIn("blendingMode: .behindWindow", appearance)
        self.assertIn("enum AppThemeTier", core)
        self.assertIn("ForEach(AppSurfaceMode.allCases)", studio)
        self.assertIn("ForEach(AppColorTheme.coreThemes)", studio)
        self.assertIn("ForEach(AppColorTheme.studioThemes)", studio)
        self.assertIn('Label("Show data folder"', studio)
        self.assertIn("appearance.importBackdrop(result)", app_source)
        self.assertIn("appearance.removeCustomBackdrop()", studio)

    def test_solid_surface_preserves_mode_and_applies_pigment_on_theme_change(self):
        appearance = (APP_DIR / "AppAppearance.swift").read_text()
        core_path = Path(__file__).resolve().parents[1] / "Sources" / "NotifdexCore" / "AppearancePreferences.swift"
        self.assertTrue(core_path.is_file(), "Expected platform-independent AppearancePreferences state model in NotifdexCore")
        core = core_path.read_text()
        # Bug #70 regression: selecting a color pigment in Solid (.standard) must never snap back to .clearGlass.
        self.assertNotIn("if surfaceMode == .standard {\n            surfaceMode = .clearGlass", appearance)
        self.assertNotIn("if surfaceMode == .standard {\n            surfaceMode = .clearGlass", core)
        self.assertIn("func selectTheme(", core)
        self.assertIn("func standardWindowFill(", appearance)
        self.assertIn("func standardPlane(", appearance)
        self.assertIn("tokens: ThemeTokens", appearance)

    def test_global_controls_and_banners_remain_reachable(self):
        workflow = _read_workflow()
        settings = (APP_DIR / "SettingsModalView.swift").read_text()
        studio = (APP_DIR / "AppearanceStudioView.swift").read_text()
        self.assertIn('Label("Show data folder"', studio)
        self.assertIn(".popover(isPresented: $appModel.showingCollectionStatus", workflow)
        self.assertIn("AppearanceStudioView(", settings)
        self.assertNotIn(".popover(isPresented: $appearance.showingStudio", workflow)
        self.assertIn('Toggle("Paused", isOn: appModel.pauseBinding)', workflow)
        self.assertIn('Button("Retry starting capture")', workflow)
        self.assertIn('Button("Open Accessibility Settings")', workflow)

    def test_bundled_app_icon_and_sidebar_brand_mark_are_wired(self):
        icons_dir = Path(__file__).resolve().parents[1] / "Resources" / "Icons"
        self.assertTrue((icons_dir / "AppIcon.png").is_file(), "Missing bundled AppIcon.png")
        studio = (APP_DIR / "AppearanceStudioView.swift").read_text()
        workflow = _read_workflow()
        controller_path = APP_DIR / "AppCenterWindowController.swift"
        self.assertTrue(controller_path.is_file(), "Expected dedicated native AppKit AppCenterWindowController.swift")
        controller = controller_path.read_text()
        chrome_core = Path(__file__).resolve().parents[1] / "Sources" / "NotifdexCore" / "WindowChromeLayout.swift"
        self.assertTrue(chrome_core.is_file(), "Expected platform-independent WindowChromeLayout specification in NotifdexCore")
        self.assertIn("ForEach(MenuBarIconStyle.allCases)", studio)
        self.assertIn("AppIconCatalog.appIconImage", controller)
        # Single titlebar owner: native AppKit NSToolbar + .unifiedCompact (~38-40pt), NEVER SwiftUI .toolbar fighting NSWindow.
        self.assertNotIn(".toolbar {", workflow)
        self.assertIn("window.toolbarStyle = .unifiedCompact", controller)
        self.assertIn("item.isBordered = false", controller)
        self.assertIn("item.isNavigational = true", controller)
        self.assertNotIn(".ignoresSafeArea(.container, edges: .top)", workflow)
        # Cross-monitor drag stability: native AppKit titlebar pass-through + deterministic anchor tracking + offscreen recovery.
        self.assertIn("window.isMovable = false", controller)
        self.assertIn("window.isMovableByWindowBackground = false", controller)
        self.assertIn("!event.modifierFlags.contains(.control)", controller)
        self.assertIn("WindowChromeSyncState", controller)
        self.assertIn("WindowPlacementGeometry", controller)
        self.assertIn("TitlebarDragSession", controller)
        self.assertIn("TitlebarDragZone", controller)
        self.assertIn("trackEvents(matching:", controller)
        self.assertIn("NSEvent.mouseLocation", controller)
        self.assertIn("setFrameOrigin(", controller)
        self.assertNotIn("performDrag(with:", controller)
        self.assertNotIn("performWindowDrag", controller)
        self.assertIn("didChangeScreenParametersNotification", controller)
        self.assertIn("point.y >= window.contentLayoutRect.maxY", controller)
        self.assertIn("NSApp.setActivationPolicy(.regular)", controller)
        spec_dir = Path(__file__).resolve().parents[1] / "spec"
        window_drag_tla = (spec_dir / "WindowDrag.tla").read_text()
        window_drag_cfg = (spec_dir / "WindowDrag.cfg").read_text()
        self.assertIn('dragEngine = "direct_anchor_tracking"', window_drag_tla)
        self.assertIn("ZeroCumulativeDragDrift", window_drag_tla)
        self.assertIn("NoCompetingSystemDragGesture", window_drag_tla)
        self.assertIn("ResignKeyMidDrag", window_drag_tla)
        self.assertIn("ZeroCumulativeDragDrift", window_drag_cfg)
        self.assertIn("NoCompetingSystemDragGesture", window_drag_cfg)
        self.assertIn("NoChromeMutationDuringDrag", window_drag_cfg)
        # Status & Appearance controls stay anchored in the LHS sidebar footer (with compact-header fallback).
        self.assertIn("sidebarFooter", workflow)
        self.assertNotIn("ToolbarItemGroup(placement: .primaryAction)", workflow)
        # Native macOS titlebar double-click (Zoom / Minimize per AppleActionOnDoubleClick) remains supported.
        self.assertIn("TitlebarDoubleClickAction", controller)
        self.assertIn("WindowZoomState", controller)
        self.assertIn("windowDidResize", controller)
        self.assertIn("miniaturize", controller)
        # LHS sidebar uses legible >=14pt typography and main panel does not repeat the active mode title.
        self.assertIn("WindowChromeState.sidebarLabelFontSize", workflow)
        self.assertNotIn("Text(model.mode.rawValue)", workflow)

    def test_open_in_messages_uses_bundle_id_and_can_open_guard(self):
        inbox_core = (Path(__file__).resolve().parents[1] / "Sources" / "NotifdexCore" / "Inbox.swift").read_text()
        workflow = _read_workflow()
        self.assertIn('case "Messages": "com.apple.MobileSMS"', inbox_core)
        self.assertIn("static func canOpen(", inbox_core)
        self.assertIn("if InboxDestination.canOpen(alert.app)", workflow)
        self.assertIn("InboxDestination.bundleIdentifier(for: alert.app)", workflow)

    def test_regular_macos_app_launch_close_and_reopen_lifecycle(self):
        root = Path(__file__).resolve().parents[1]
        build_app = (root / "tools" / "build-app.sh").read_text()
        smoke_app = (root / "tools" / "smoke-app.sh").read_text()
        render_cask = (root / "tools" / "render-homebrew-cask.sh").read_text()
        controller = (APP_DIR / "AppCenterWindowController.swift").read_text()
        app_source = _read_app()
        window_drag_tla = (root / "spec" / "WindowDrag.tla").read_text()

        # Issue #91: standard macOS app launch (no LSUIElement accessory hide) and stays in Dock after close.
        self.assertNotIn("LSUIElement", build_app)
        self.assertNotIn("NSApp.setActivationPolicy(.accessory)", controller)
        self.assertIn("NSApp.isHidden", controller)
        self.assertIn("NSApp.unhide(nil)", controller)
        self.assertIn("window.isMiniaturized", controller)
        self.assertIn("window.deminiaturize(nil)", controller)
        self.assertIn("applicationShouldHandleReopen", app_source)
        self.assertIn("Smoke test: closed window stayed in dock", smoke_app)
        self.assertIn("Smoke test: reopen focused single app center window", smoke_app)
        self.assertIn("Smoke test: minimized window restored", smoke_app)
        self.assertIn("ActivationPolicyAlwaysRegular", window_drag_tla)
        self.assertIn("App Center", render_cask)

    def test_inbox_app_group_headers_use_full_row_disclosure_button(self):
        workflow = _read_workflow()
        self.assertIn("appSectionHeader(app: app, section: section)", workflow)
        self.assertIn("struct AppGroupDisclosureButtonStyle: ButtonStyle", workflow)
        self.assertIn(".frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)", workflow)
        self.assertIn(".contentShape(Rectangle())", workflow)
        self.assertIn(".accessibilityLabel(section.disclosureAccessibilityLabel)", workflow)
        self.assertIn(".accessibilityValue(section.disclosureAccessibilityValue)", workflow)
        self.assertIn(".accessibilityHint(section.disclosureAccessibilityHint)", workflow)
        self.assertIn(".accessibilityAddTraits(.isHeader)", workflow)

    def test_sidebar_collapse_and_inspector_dismiss_controls_are_wired(self):
        root = Path(__file__).resolve().parents[1]
        app_source = _read_app()
        controller = (APP_DIR / "AppCenterWindowController.swift").read_text()
        workflow = _read_workflow()
        chrome_core = (root / "Sources" / "NotifdexCore" / "WindowChromeLayout.swift").read_text()
        tla_text = (root / "spec" / "WindowChrome.tla").read_text()

        # LHS sidebar collapse state is persisted across launches and toggled via native AppKit toolbar + View menu shortcut.
        self.assertIn("notifdex.macos.sidebarCollapsed", app_source)
        self.assertIn("func toggleSidebar()", app_source)
        self.assertIn("sidebar.left", controller)
        self.assertIn("toggleSidebar", controller)
        self.assertIn("TitlebarHitTesting.isInteractiveControl", controller)
        self.assertIn("TitlebarDragPassThroughView", controller)
        self.assertIn("Toggle Sidebar", app_source)

        # RHS info pane has explicit close button, Esc dismissal, and Cmd+Option+I / toolbar inspector toggle.
        self.assertIn("sidebar.right", controller)
        self.assertIn("toggleInspector", controller)
        self.assertIn("Toggle Inspector", app_source)
        self.assertIn('accessibilityLabel("Close info pane")', workflow)
        self.assertIn("InspectorPaneState", chrome_core)
        self.assertIn("dismissInspector()", workflow)

        # Collapsed sidebar falls back to compact header so global controls and mode picker stay reachable.
        self.assertIn("let showsSidebar = !compact && !appModel.sidebarCollapsed", workflow)
        self.assertIn("sidebarCollapsed", tla_text)
        self.assertIn("ToggleSidebar", tla_text)

    def test_inbox_row_and_section_hover_state_are_isolated_from_workflow_model(self):
        inbox_model = (APP_DIR / "InboxModel.swift").read_text(encoding="utf-8")
        inbox_list = (APP_DIR / "InboxListView.swift").read_text(encoding="utf-8")

        # Hovering rows or app section headers while scrolling must not invalidate WorkflowModel.
        self.assertNotIn("hoveredRowID", inbox_model)
        self.assertNotIn("hoveredAppSection", inbox_model)
        self.assertIn("private struct InboxRowView: View, Equatable", inbox_list)
        self.assertIn("private struct AppSectionHeaderView: View", inbox_list)
        self.assertIn("@StateObject private var hoverState = LocalHoverState()", inbox_list)
        self.assertIn("NSScrollView.willStartLiveScrollNotification", inbox_list)
        self.assertIn("InboxHoverGate", inbox_list)
        self.assertIn(".equatable()", inbox_list)

    def test_single_selected_alert_exposes_row_and_detail_actions_and_scroll_to_top(self):
        inbox_model = (APP_DIR / "InboxModel.swift").read_text(encoding="utf-8")
        inbox_list = (APP_DIR / "InboxListView.swift").read_text(encoding="utf-8")
        alert_detail = (APP_DIR / "AlertDetailView.swift").read_text(encoding="utf-8")

        # Clicking a row in single-selection mode keeps row quick actions visible without requiring checkbox selection.
        self.assertIn("isSelected: selected && !checked", inbox_list)
        self.assertIn("if isHovered || isSelected {", inbox_list)

        # Persistent Gmail-style checkbox selection decouples checkedIDs from List(selection:) clicks
        # and expands the checkbox hit target without altering visual density (#453).
        self.assertIn("@Published var checkedIDs: Set<Int64> = []", inbox_model)
        self.assertIn("InboxSelectionState.reconciledListClick(", inbox_list)
        self.assertIn("InboxSelectionState.contextMenuTargetIDs(", inbox_list)
        self.assertIn(".frame(width: 24, height: 24)", inbox_list)
        self.assertIn(".contentShape(Rectangle())", inbox_list)

        # Single-alert detail pane exposes direct Flag, Save, and Hide actions (not just in multi-select mode).
        detail_start = alert_detail.index("func alertDetail(_ alert: InboxEntry)")
        detail_end = alert_detail.index("if model.mode == .hidden", detail_start)
        detail_actions = alert_detail[detail_start:detail_end]
        self.assertIn('alert.isFlagged ? "Unflag" : "Flag"', detail_actions)
        self.assertIn('alert.saved ? "Saved" : "Save"', detail_actions)
        self.assertIn('Button("Hide this alert")', detail_actions)
        self.assertIn('Button("Create hide rule…")', detail_actions)

        # Jump-to-top button uses local scroll controller + pure state hysteresis without invalidating WorkflowModel.
        self.assertNotIn("scrollOffset", inbox_model)
        self.assertIn("InboxScrollToTopState", inbox_list)
        self.assertIn("Back to top", inbox_list)
        self.assertIn("scrollToTop(", inbox_list)
