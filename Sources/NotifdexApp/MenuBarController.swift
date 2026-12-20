#if os(macOS)
import AppKit
import Combine
import NotifdexCore
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private static let statusCountFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    private let model: AppModel
    private let appearance: AppearanceSettings
    private let uiState = MenuBarPopoverUIState()
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []

    init(model: AppModel, appearance: AppearanceSettings) {
        self.model = model
        self.appearance = appearance
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configurePopover()
        configureStatusButton()
        observeState()
        updateStatusButton()
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let rootView = MenuBarPopoverView(
            model: model,
            appearance: appearance,
            uiState: uiState,
            onShowMoreMenu: { [weak self] in
                self?.showQuickMenuFromPopover()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageLeading
        button.font = Self.statusCountFont
        button.lineBreakMode = .byClipping
        button.cell?.usesSingleLineMode = true
        button.cell?.truncatesLastVisibleLine = false
    }

    private func observeState() {
        model.$menuBarCounts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        model.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        model.$syncError
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        model.$updateCheckCache
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appearance.$menuBarIconStyle
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appearance.$menuBarReadoutMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appearance.$menuBarCounterMetric
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appearance.$menuBarHidePreviews
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        appearance.$colorTheme
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let readout = model.menuBarReadout

        let dotSpec: (color: NSColor?, key: String) = {
            switch readout {
            case .count(_, let degraded), .privateLock(let degraded):
                if let degraded {
                    return degraded == .error ? (.systemRed, "err") : (.systemOrange, "warn")
                }
                return (nil, "none")
            case .dot(let active, let degraded):
                if let degraded {
                    return degraded == .error ? (.systemRed, "err") : (.systemOrange, "warn")
                }
                if active {
                    return (accentNSColor(for: appearance.colorTheme), "accent-\(appearance.colorTheme.rawValue)")
                }
                return (nil, "none")
            }
        }()

        button.image = AppIconCatalog.menuBarImage(
            style: appearance.menuBarIconStyle,
            dotColor: dotSpec.color,
            dotKey: dotSpec.key,
            hasUpdateBadge: model.hasAvailableUpdateBadge
        )

        switch readout {
        case .count(let value, let degraded):
            let formatted = MenuBarReadout.formattedCount(value)
            let color: NSColor = degraded == .error ? .systemRed : (degraded == .warning ? .systemOrange : .labelColor)
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineBreakMode = .byClipping
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Self.statusCountFont,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle
            ]
            button.attributedTitle = NSAttributedString(string: " \(formatted)", attributes: attrs)
        case .privateLock:
            let attachment = NSTextAttachment()
            if let lockImg = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Previews hidden") {
                let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
                attachment.image = lockImg.withSymbolConfiguration(config)
            }
            let result = NSMutableAttributedString(string: " ")
            result.append(NSAttributedString(attachment: attachment))
            button.attributedTitle = result
        case .dot:
            button.attributedTitle = NSAttributedString()
            button.title = ""
        }

        button.invalidateIntrinsicContentSize()
        button.needsLayout = true
        button.needsDisplay = true
        statusItem.length = NSStatusItem.variableLength
    }

    private func accentNSColor(for theme: AppColorTheme) -> NSColor {
        switch theme {
        case .mineral:   return NSColor(srgbRed: 0.52, green: 0.55, blue: 0.60, alpha: 1)
        case .vermilion: return NSColor(srgbRed: 0.88, green: 0.30, blue: 0.22, alpha: 1)
        case .prussian:  return NSColor(srgbRed: 0.30, green: 0.54, blue: 0.92, alpha: 1)
        case .sienna:    return NSColor(srgbRed: 0.85, green: 0.49, blue: 0.30, alpha: 1)
        case .celadon:   return NSColor(srgbRed: 0.36, green: 0.70, blue: 0.62, alpha: 1)
        case .nocturne:  return NSColor(srgbRed: 0.56, green: 0.48, blue: 0.90, alpha: 1)
        }
    }

    @objc private func handleStatusButtonClick(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            closePopover()
            showQuickMenu(anchoredTo: button)
        } else {
            togglePopover(anchoredTo: button)
        }
    }

    private func togglePopover(anchoredTo button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            model.menuBarPopoverOpen = true
            model.refreshMenuBarSnapshot()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showQuickMenuFromPopover() {
        closePopover()
        if let button = statusItem.button {
            showQuickMenu(anchoredTo: button)
        }
    }

    private func showQuickMenu(anchoredTo view: NSView) {
        let menu = buildQuickMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func buildQuickMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let openItem = NSMenuItem(title: "Open App Center…", action: #selector(openAppCenterAction), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let unreadCount = model.menuBarCounts.unread
        let markAllReadTitle: String
        if unreadCount > 0 && !appearance.menuBarHidePreviews {
            markAllReadTitle = "Mark All Read (\(MenuBarReadout.formattedCount(unreadCount)))"
        } else {
            markAllReadTitle = "Mark All Read"
        }
        let markAllReadItem = NSMenuItem(
            title: markAllReadTitle,
            action: #selector(markAllReadAction),
            keyEquivalent: ""
        )
        markAllReadItem.target = self
        markAllReadItem.isEnabled = model.state.ready && unreadCount > 0 && !model.menuBarBusy
        menu.addItem(markAllReadItem)

        let paused = model.state.settings?.paused == true
        let pauseItem = NSMenuItem(
            title: paused ? "Resume Collection" : "Pause Collection",
            action: #selector(togglePauseAction),
            keyEquivalent: ""
        )
        pauseItem.target = self
        pauseItem.isEnabled = model.state.ready && !model.saving
        menu.addItem(pauseItem)

        let privacyItem = NSMenuItem(title: "Hide Previews", action: #selector(togglePrivacyAction), keyEquivalent: "")
        privacyItem.target = self
        privacyItem.state = appearance.menuBarHidePreviews ? .on : .off
        menu.addItem(privacyItem)

        menu.addItem(.separator())

        let privacyWorkspaceItem = NSMenuItem(title: "Privacy Control Plane", action: #selector(openPrivacyWorkspaceAction), keyEquivalent: "")
        privacyWorkspaceItem.target = self
        menu.addItem(privacyWorkspaceItem)

        let appSettingsItem = NSMenuItem(title: "Settings…", action: #selector(openAppSettingsAction), keyEquivalent: ",")
        appSettingsItem.target = self
        menu.addItem(appSettingsItem)

        let settingsItem = NSMenuItem(title: "Menu Bar Settings…", action: #selector(openMenuBarSettingsAction), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let checkUpdatesItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdatesAction), keyEquivalent: "")
        checkUpdatesItem.target = self
        checkUpdatesItem.isEnabled = !model.updateCheckInFlight
        menu.addItem(checkUpdatesItem)

        let communityItem = NSMenuItem(title: "Community & Support", action: nil, keyEquivalent: "")
        let communitySubmenu = NSMenu(title: "Community & Support")
        for link in NotifdexCommunityLinks.all {
            let item = NSMenuItem(
                title: link.title,
                action: #selector(openCommunityLinkAction(_:)),
                keyEquivalent: ""
            )
            item.representedObject = link.url
            item.target = self
            communitySubmenu.addItem(item)
        }
        communityItem.submenu = communitySubmenu
        menu.addItem(communityItem)

        let quitItem = NSMenuItem(title: "Quit Notifdex", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func openCommunityLinkAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openAppCenterAction() {
        model.openFromMenuBar(.inbox(unreadOnly: false, app: nil))
    }

    @objc private func markAllReadAction() {
        model.markAllMenuBarRead()
    }

    @objc private func togglePauseAction() {
        model.pauseBinding.wrappedValue.toggle()
    }

    @objc private func togglePrivacyAction() {
        appearance.menuBarHidePreviews.toggle()
    }

    @objc private func openPrivacyWorkspaceAction() {
        model.openFromMenuBar(.privacy)
    }

    @objc private func openAppSettingsAction() {
        model.openFromMenuBar(.settings)
    }

    @objc private func openMenuBarSettingsAction() {
        model.openFromMenuBar(.appearanceStudio)
    }

    @objc private func checkForUpdatesAction() {
        model.openFromMenuBar(.settings)
        model.openSettings(tab: .general)
        model.checkForUpdatesManually()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        model.menuBarPopoverOpen = true
        model.refreshMenuBarSnapshot()
    }

    func popoverDidClose(_ notification: Notification) {
        model.menuBarPopoverOpen = false
    }
}
#endif
