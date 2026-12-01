import unittest
from pathlib import Path


APP_DIR = Path(__file__).resolve().parents[1] / "Sources" / "NotifdexApp"


class AppCenterLayoutContractTests(unittest.TestCase):
    def test_sidebar_and_compact_picker_share_the_workflow_mode(self):
        source = (APP_DIR / "WorkflowView.swift").read_text()
        self.assertIn("ForEach(WorkflowMode.allCases)", source)
        self.assertIn("model.mode = mode", source)
        self.assertIn('Picker("View", selection: $model.mode)', source)
        self.assertIn('Menu("Sort & group")', source)

    def test_apps_and_recovery_are_folded_into_the_unified_sidebar(self):
        app_source = (APP_DIR / "NotifdexApp.swift").read_text()
        workflow = (APP_DIR / "WorkflowView.swift").read_text()
        self.assertNotIn("TabView {", app_source)
        self.assertIn('case apps = "Apps"', workflow)
        self.assertIn('case recovery = "Recovery"', workflow)
        self.assertIn("else if model.mode == .apps", workflow)
        self.assertIn("else if model.mode == .recovery", workflow)

    def test_inspector_uses_model_selection_and_keeps_people_overview(self):
        source = (APP_DIR / "WorkflowView.swift").read_text()
        self.assertIn("model.mode == .people || model.selected != nil", source)
        self.assertIn("if showsInspector", source)
        self.assertIn('Label("Back to alerts", systemImage: "chevron.left")', source)
        self.assertIn('Label("Back to person", systemImage: "chevron.left")', source)
        self.assertIn("keepsOpenDetail, let selected", source)

    def test_app_center_uses_native_window_sizing(self):
        source = (APP_DIR / "NotifdexApp.swift").read_text()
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
        workflow = (APP_DIR / "WorkflowView.swift").read_text()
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
        app_source = (APP_DIR / "NotifdexApp.swift").read_text()
        self.assertIn("surfaceMode: AppSurfaceMode = .clearGlass", core)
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
        workflow = (APP_DIR / "WorkflowView.swift").read_text()
        studio = (APP_DIR / "AppearanceStudioView.swift").read_text()
        self.assertIn('Label("Show data folder"', studio)
        self.assertIn(".popover(isPresented: $appModel.showingCollectionStatus", workflow)
        self.assertIn(".popover(isPresented: $appearance.showingStudio", workflow)
        self.assertIn('Toggle("Paused", isOn: appModel.pauseBinding)', workflow)
        self.assertIn('Button("Retry starting capture")', workflow)
        self.assertIn('Button("Open Accessibility Settings")', workflow)

    def test_bundled_app_icon_and_sidebar_brand_mark_are_wired(self):
        icons_dir = Path(__file__).resolve().parents[1] / "Resources" / "Icons"
        self.assertTrue((icons_dir / "AppIcon.png").is_file(), "Missing bundled AppIcon.png")
        studio = (APP_DIR / "AppearanceStudioView.swift").read_text()
        workflow = (APP_DIR / "WorkflowView.swift").read_text()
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
        self.assertIn("performZoom", controller)
        self.assertIn("miniaturize", controller)
        # LHS sidebar uses legible >=14pt typography and main panel does not repeat the active mode title.
        self.assertIn("WindowChromeState.sidebarLabelFontSize", workflow)
        self.assertNotIn("Text(model.mode.rawValue)", workflow)

    def test_open_in_messages_uses_bundle_id_and_can_open_guard(self):
        inbox_core = (Path(__file__).resolve().parents[1] / "Sources" / "NotifdexCore" / "Inbox.swift").read_text()
        workflow = (APP_DIR / "WorkflowView.swift").read_text()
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
        app_source = (APP_DIR / "NotifdexApp.swift").read_text()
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
        workflow = (APP_DIR / "WorkflowView.swift").read_text()
        self.assertIn("appSectionHeader(app: app, section: section)", workflow)
        self.assertIn("struct AppGroupDisclosureButtonStyle: ButtonStyle", workflow)
        self.assertIn(".frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)", workflow)
        self.assertIn(".contentShape(Rectangle())", workflow)
        self.assertIn(".accessibilityLabel(section.disclosureAccessibilityLabel)", workflow)
        self.assertIn(".accessibilityValue(section.disclosureAccessibilityValue)", workflow)
        self.assertIn(".accessibilityHint(section.disclosureAccessibilityHint)", workflow)
        self.assertIn(".accessibilityAddTraits(.isHeader)", workflow)
