import Foundation
import NotifdexCore
#if os(macOS)
import AppKit
import SwiftUI
import ServiceManagement
import ApplicationServices
import UniformTypeIdentifiers
import NotifdexMac

func smokeTrace(_ message: String) {
    if CommandLine.arguments.contains("--smoke-test") {
        print("Smoke test: \(message)")
        fflush(stdout)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var appCenterController: AppCenterWindowController?
    private var menuBarController: MenuBarController?

    func showAppCenter() {
        NSApp.setActivationPolicy(.regular)
        let controller = appCenterController ?? AppCenterWindowController(
            model: AppModel.shared,
            appearance: AppModel.shared.appearance
        )
        appCenterController = controller
        controller.showAppCenter()
        ensureHelpMenuSupportLinks()
    }

    func closeMenuBarPopover() {
        menuBarController?.closePopover()
    }

    private func ensureCloseWindowShortcut() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let hasCloseShortcut = mainMenu.items.contains { topItem in
            topItem.submenu?.items.contains {
                $0.keyEquivalent.lowercased() == "w" && $0.action == #selector(NSWindow.performClose(_:))
            } ?? false
        }
        guard !hasCloseShortcut else { return }

        let fileMenuItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: "File")
        let closeItem = NSMenuItem(
            title: "Close Window",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        fileMenu.addItem(closeItem)
        fileMenuItem.submenu = fileMenu

        let insertIndex = min(1, mainMenu.items.count)
        mainMenu.insertItem(fileMenuItem, at: insertIndex)
    }

    private func ensureViewMenuShortcuts() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let existingViewMenu = mainMenu.items.first { $0.title == "View" }?.submenu
        let viewMenu = existingViewMenu ?? NSMenu(title: "View")

        let hasSidebarShortcut = viewMenu.items.contains {
            $0.action == #selector(toggleSidebarAction(_:))
        }
        if !hasSidebarShortcut {
            let sidebarItem = NSMenuItem(
                title: "Toggle Sidebar",
                action: #selector(toggleSidebarAction(_:)),
                keyEquivalent: "s"
            )
            sidebarItem.keyEquivalentModifierMask = [.command, .control]
            sidebarItem.target = self
            viewMenu.addItem(sidebarItem)
        }

        let hasInspectorShortcut = viewMenu.items.contains {
            $0.action == #selector(toggleInspectorAction(_:))
        }
        if !hasInspectorShortcut {
            let inspectorItem = NSMenuItem(
                title: "Toggle Inspector",
                action: #selector(toggleInspectorAction(_:)),
                keyEquivalent: "i"
            )
            inspectorItem.keyEquivalentModifierMask = [.command, .option]
            inspectorItem.target = self
            viewMenu.addItem(inspectorItem)
        }

        let hasToggleReadShortcut = viewMenu.items.contains {
            $0.action == #selector(toggleSelectedReadAction(_:))
        }
        if !hasToggleReadShortcut {
            viewMenu.addItem(.separator())
            let readItem = NSMenuItem(
                title: "Mark Read / Unread",
                action: #selector(toggleSelectedReadAction(_:)),
                keyEquivalent: "u"
            )
            readItem.keyEquivalentModifierMask = [.command, .shift]
            readItem.target = self
            viewMenu.addItem(readItem)
        }

        if existingViewMenu == nil {
            let viewMenuItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
            viewMenuItem.submenu = viewMenu
            let insertIndex = min(2, mainMenu.items.count)
            mainMenu.insertItem(viewMenuItem, at: insertIndex)
        }
    }

    private func ensureHelpMenuSupportLinks() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let existingHelpMenu = mainMenu.items.first { $0.title == "Help" }?.submenu
        let helpMenu = existingHelpMenu ?? NSMenu(title: "Help")

        let hasShortcutsItem = helpMenu.items.contains {
            $0.action == #selector(toggleKeyboardShortcutsAction(_:))
        }
        if !hasShortcutsItem {
            let shortcutsItem = NSMenuItem(
                title: "Keyboard Shortcuts",
                action: #selector(toggleKeyboardShortcutsAction(_:)),
                keyEquivalent: "/"
            )
            shortcutsItem.keyEquivalentModifierMask = [.command]
            shortcutsItem.target = self
            helpMenu.insertItem(shortcutsItem, at: 0)
            helpMenu.insertItem(.separator(), at: 1)
        }

        for link in NotifdexCommunityLinks.all {
            let alreadyPresent = helpMenu.items.contains {
                $0.action == #selector(openCommunitySupportLinkAction(_:))
                    && ($0.representedObject as? URL) == link.url
            }
            guard !alreadyPresent else { continue }
            let item = NSMenuItem(
                title: link.title,
                action: #selector(openCommunitySupportLinkAction(_:)),
                keyEquivalent: ""
            )
            item.representedObject = link.url
            item.target = self
            helpMenu.addItem(item)
        }

        if existingHelpMenu == nil {
            let helpMenuItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
            helpMenuItem.submenu = helpMenu
            mainMenu.addItem(helpMenuItem)
            NSApp.helpMenu = helpMenu
        }
    }

    @objc private func openCommunitySupportLinkAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func toggleKeyboardShortcutsAction(_ sender: Any?) {
        if appCenterController?.window?.isVisible != true {
            showAppCenter()
            if !AppModel.shared.showingKeyboardShortcuts {
                AppModel.shared.toggleKeyboardShortcuts()
            }
            return
        }
        AppModel.shared.toggleKeyboardShortcuts()
    }

    @objc private func toggleSidebarAction(_ sender: Any?) {
        AppModel.shared.toggleSidebar()
    }

    @objc private func toggleInspectorAction(_ sender: Any?) {
        AppModel.shared.toggleInspector()
    }

    @objc private func toggleSelectedReadAction(_ sender: Any?) {
        AppModel.shared.toggleSelectedRead()
    }

    @objc private func openSettingsAction(_ sender: Any?) {
        showAppCenter()
        AppModel.shared.openUtilityModal(.settings)
    }

    /// Rewires the default SwiftUI "Settings…" (Cmd+,) menu item to open Notifdex's
    /// in-app Settings modal instead of the placeholder SwiftUI Settings scene (#261).
    private func ensureSettingsMenuAction() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        for item in appMenu.items where item.keyEquivalent == "," {
            item.target = self
            item.action = #selector(openSettingsAction(_:))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        smokeTrace("application did finish launching")
        NSApp.setActivationPolicy(.regular)
        AppIconCatalog.applyDockIcon()
        AppModel.shared.appearance.applyColorSchemePreference()
        menuBarController = MenuBarController(
            model: AppModel.shared,
            appearance: AppModel.shared.appearance
        )
        ensureCloseWindowShortcut()
        ensureViewMenuShortcuts()
        ensureSettingsMenuAction()
        ensureHelpMenuSupportLinks()
        if CommandLine.arguments.contains("--smoke-test") {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.showAppCenter()
                let initialWindow = self.appCenterController?.window
                if NSApp.activationPolicy() == .regular, initialWindow?.isVisible == true {
                    smokeTrace("window entered app switcher")
                }
                initialWindow?.close()
                if NSApp.activationPolicy() == .regular, initialWindow?.isVisible == false {
                    smokeTrace("closed window stayed in dock")
                }
                _ = self.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
                if let reopenedWindow = self.appCenterController?.window,
                   reopenedWindow === initialWindow,
                   reopenedWindow.isVisible {
                    smokeTrace("reopen focused single app center window")
                }
                initialWindow?.miniaturize(nil)
                self.showAppCenter()
                if let restoredWindow = self.appCenterController?.window,
                   restoredWindow === initialWindow,
                   !restoredWindow.isMiniaturized,
                   restoredWindow.isVisible {
                    smokeTrace("minimized window restored")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
        } else {
            #if canImport(CloudKit)
            if CloudKitSyncTransport().hasCloudKitEntitlement() {
                NSApp.registerForRemoteNotifications()
            }
            #endif
            DispatchQueue.main.async { [weak self] in
                self?.showAppCenter()
            }
        }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        #if canImport(CloudKit)
        guard CloudKitSyncTransport.isSyncRemoteNotification(userInfo) else { return }
        AppModel.shared.triggerAutoSync(.remotePush)
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showAppCenter()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        smokeTrace("application requested shutdown")
        AppModel.shared.worker.stop {
            smokeTrace("worker stopped")
            if CommandLine.arguments.contains("--smoke-test") {
                try? FileManager.default.removeItem(at: AppModel.shared.worker.directory)
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@MainActor
struct NotifdexApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model: AppModel
    @StateObject private var appearance: AppearanceSettings

    init() {
        smokeTrace("constructing SwiftUI app")
        _model = StateObject(wrappedValue: AppModel.shared)
        _appearance = StateObject(wrappedValue: AppModel.shared.appearance)
    }

    var body: some Scene {
        Settings {
            SuppressEmptySettingsWindowView()
        }
    }

    fileprivate static func checkPackage() throws {
        guard Bundle.main.url(forResource: "schema", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged schema.sql is missing")
        }
        guard Bundle.main.url(forResource: "inbox-work", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged inbox-work.sql is missing")
        }
        guard Bundle.main.url(forResource: "filters", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged filters.sql is missing")
        }
        guard Bundle.main.url(forResource: "person-matches", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged person-matches.sql is missing")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        guard Bundle.main.url(forResource: "person-notes", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged person-notes.sql is missing")
        }
        guard Bundle.main.url(forResource: "flags", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged flags.sql is missing")
        }
        guard Bundle.main.url(forResource: "hide-rules", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged hide-rules.sql is missing")
        }
        let store = try CaptureStore(path: directory.appendingPathComponent("self-check.db").path)
        let run = try store.startRun(at: 1)
        let observation = Observation(sourceID: "synthetic", sourceEventID: "1", capturedAt: 2,
                                      description: "X, Example, Test, from iPhone", title: "Example", body: "Test")
        _ = try store.record(observation, runID: run)
        guard try !store.record(observation, runID: run), try store.observationCount() == 1 else {
            throw StoreError(description: "Packaged replay check failed")
        }
        guard let alert = try store.inbox(InboxQuery()).first else {
            throw StoreError(description: "Packaged inbox check failed")
        }
        let person = try store.createPerson(name: "Example", linking: alert.id)
        try store.setSaved(alert.id, saved: true)
        try store.schedule(alert.id, dueAt: 3)
        guard try store.inbox(InboxQuery(scope: .followUps)).first?.personID == person else {
            throw StoreError(description: "Packaged follow-up check failed")
        }
        try store.hideAlert(alert.id)
        guard try store.inbox(InboxQuery()).isEmpty,
              try store.inbox(InboxQuery(scope: .hidden(app: nil))).first?.id == alert.id else {
            throw StoreError(description: "Packaged Inbox filter check failed")
        }
        try store.restoreAlert(alert.id)
        let match = try store.previewPersonMatch(for: alert.id)
        try store.confirmPersonMatch(match, includeExisting: true)
        guard try store.personMatchRules(for: person).count == 1 else {
            throw StoreError(description: "Packaged person match check failed")
        }
        let note = try store.addPersonNote(person: person, body: "Synthetic note", at: 3)
        guard try store.personNotes(for: person).first?.id == note else {
            throw StoreError(description: "Packaged person notes check failed")
        }
        let folder = try store.saveNoteFolder(name: "Synthetic folder")
        let personalNote = try store.savePersonalNote(folderID: folder, title: "Test", body: "Synthetic personal note", at: 3)
        try store.deleteNoteFolder(folder)
        guard let unfiled = try store.personalNotes().first, unfiled.id == personalNote, unfiled.folderID == nil else {
            throw StoreError(description: "Packaged notebook check failed")
        }
        guard Bundle.main.url(forResource: "notebook", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged notebook.sql is missing")
        }
        try store.setFlag(alert.id, flagged: true)
        guard try store.inbox(InboxQuery(scope: .flagged(app: nil))).first?.id == alert.id else {
            throw StoreError(description: "Packaged Flagged check failed")
        }
        let titleRule = InboxRuleMatch(app: alert.app, field: .title, text: alert.title)
        guard try store.previewHideRule(titleRule) == 1, try store.addHideRule(titleRule),
              try store.inbox(InboxQuery(scope: .flagged(app: nil))).isEmpty else {
            throw StoreError(description: "Packaged title hide check failed")
        }
        try store.removeHideRule(titleRule)
        guard try store.inbox(InboxQuery(scope: .flagged(app: nil))).first?.id == alert.id else {
            throw StoreError(description: "Packaged hide-rule undo check failed")
        }
        guard Bundle.main.url(forResource: "relationship-templates", withExtension: "sql") != nil,
              Bundle.main.url(forResource: "founder-outreach-v1", withExtension: "json", subdirectory: "templates") != nil else {
            throw StoreError(description: "Packaged relationship template resources are missing")
        }
        let template = try store.installTemplate(RelationshipTemplate.bundledFounderOutreach())
        try store.applyTemplate(template, to: person)
        try store.setTemplateStage("evaluating", for: person)
        try store.setTemplateMilestone("joined-slack", completed: true, for: person)
        let replay = try store.applyTemplate(template, to: person)
        guard replay.stageID == "evaluating", replay.completedMilestones == ["joined-slack"] else {
            throw StoreError(description: "Packaged relationship template replay check failed")
        }
        guard Bundle.main.url(forResource: "workspaces", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged workspaces.sql is missing")
        }
        guard Bundle.main.url(forResource: "sync", withExtension: "sql") != nil,
              Bundle.main.url(forResource: "sync-v13", withExtension: "sql") != nil else {
            throw StoreError(description: "Packaged sync SQL schemas are missing")
        }
        let workspace = try store.createWorkspace(name: "Example workspace")
        try store.setWorkspaceMembership(person: person, workspace: workspace, isMember: true)
        guard try store.people(in: workspace).map(\.id) == [person],
              try store.inbox(InboxQuery(scope: .person(person), workspaceID: workspace)).map(\.id) == [alert.id] else {
            throw StoreError(description: "Packaged workspace scope check failed")
        }
        try store.finishRun(runID: run, at: 3)
    }
}

@main
@MainActor
struct NotifdexLauncher {
    static func main() {
        // Validate the bundle before SwiftUI starts an application session.
        if CommandLine.arguments.contains("--self-check") {
            do {
                try NotifdexApp.checkPackage()
                print("Packaged SQLite resources and replay check passed.")
                exit(0)
            } catch {
                fputs("Package check failed: \(SafeErrorFormatter.format(error))\n", stderr)
                exit(1)
            }
        }
        smokeTrace("starting SwiftUI lifecycle")
        NotifdexApp.main()
    }
}

@MainActor
struct AppCenter: View {
    @ObservedObject var model: AppModel
    @ObservedObject var appearance: AppearanceSettings

    private var config: AppearanceConfiguration {
        appearance.activeConfiguration
    }

    var body: some View {
        WorkflowView(
            appModel: model,
            appearance: appearance,
            worker: model.worker,
            ready: model.state.ready,
            total: model.state.total,
            apps: model.state.summaries.map(\.appLabel),
            appsView: { AppsModalView(model: model) },
            settingsView: { modalGeometry, showsActivityDot, onDismiss in
                SettingsModalView(
                    model: model,
                    geometry: modalGeometry,
                    showsActivityDot: showsActivityDot,
                    onDismiss: onDismiss
                )
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.notifdexAppearanceConfig, config)
        .fileImporter(isPresented: $appearance.showingBackdropImporter, allowedContentTypes: [.image]) { result in
            appearance.importBackdrop(result)
        }
    }
}

/// Immediately closes any placeholder SwiftUI Settings window if macOS auto-opens or
/// restores the scene on launch/reopen (#261).
private struct SuppressEmptySettingsWindowView: NSViewRepresentable {
    final class CloserView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.alphaValue = 0
            DispatchQueue.main.async {
                window.orderOut(nil)
                window.close()
            }
        }
    }

    func makeNSView(context: Context) -> CloserView { CloserView() }
    func updateNSView(_ nsView: CloserView, context: Context) {}
}
#else
@main
struct NotifdexApp {
    static func main() { print("The Notifdex menu bar app requires macOS.") }
}
#endif
