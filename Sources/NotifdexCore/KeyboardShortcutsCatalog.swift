import Foundation

/// Execution context for a keyboard shortcut so conflict checks allow
/// context-dependent keys (such as `Esc` in Inbox vs. `Esc` in a modal)
/// while catching duplicate bindings within the same scope.
public enum KeyboardShortcutScope: String, Hashable, Sendable {
    case global
    case inbox
    case modal
}

/// A single macOS keyboard shortcut or modifier-click interaction surfaced in
/// the Keyboard Shortcuts cheat sheet and the built-in offline User Guide.
public struct KeyboardShortcutItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let detail: String?
    public let keycaps: [String]
    public let scope: KeyboardShortcutScope

    public init(
        id: String,
        title: String,
        detail: String? = nil,
        keycaps: [String],
        scope: KeyboardShortcutScope
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.keycaps = keycaps
        self.scope = scope
    }

    /// Normalized binding key used to detect duplicate/conflicting shortcuts
    /// within the same scope.
    public var normalizedBindingKey: String {
        let normalizedCaps = keycaps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .joined(separator: "+")
        return "\(scope.rawValue):\(normalizedCaps)"
    }
}

/// A logical group of shortcuts rendered together in the cheat sheet and Docs.
public struct KeyboardShortcutSection: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let shortcuts: [KeyboardShortcutItem]

    public init(id: String, title: String, shortcuts: [KeyboardShortcutItem]) {
        self.id = id
        self.title = title
        self.shortcuts = shortcuts
    }
}

/// Single source of truth for Notifdex macOS keyboard shortcuts.
///
/// Consumed by both the in-app Keyboard Shortcuts cheat sheet (`Cmd+/`,
/// `Help → Keyboard Shortcuts`) and the offline User Guide (`Docs`), so new
/// shortcuts only need to be added in one place.
public enum KeyboardShortcutsCatalog {
    public static let sections: [KeyboardShortcutSection] = [
        KeyboardShortcutSection(
            id: "navigation-window",
            title: "Navigation & Window",
            shortcuts: [
                KeyboardShortcutItem(
                    id: "toggle-sidebar",
                    title: "Toggle Sidebar",
                    detail: "Show or collapse the navigation sidebar.",
                    keycaps: ["⌃", "⌘", "S"],
                    scope: .global
                ),
                KeyboardShortcutItem(
                    id: "toggle-inspector",
                    title: "Toggle Inspector",
                    detail: "Show or hide the right-hand alert or person info pane.",
                    keycaps: ["⌥", "⌘", "I"],
                    scope: .global
                ),
                KeyboardShortcutItem(
                    id: "open-settings",
                    title: "Open Settings",
                    detail: "Recovery, sync, storage, agents, appearance, shortcuts, and general.",
                    keycaps: ["⌘", ","],
                    scope: .global
                ),
                KeyboardShortcutItem(
                    id: "show-shortcuts",
                    title: "Keyboard Shortcuts",
                    detail: "Show or hide this shortcuts reference.",
                    keycaps: ["⌘", "/"],
                    scope: .global
                ),
                KeyboardShortcutItem(
                    id: "close-window",
                    title: "Close App Center Window",
                    detail: "Keeps notification collection running in the menu bar.",
                    keycaps: ["⌘", "W"],
                    scope: .global
                ),
                KeyboardShortcutItem(
                    id: "quit-app",
                    title: "Quit Notifdex",
                    detail: "Stop collection and quit the menu bar app.",
                    keycaps: ["⌘", "Q"],
                    scope: .global
                ),
            ]
        ),
        KeyboardShortcutSection(
            id: "inbox-triage",
            title: "Inbox & Multi-Select",
            shortcuts: [
                KeyboardShortcutItem(
                    id: "toggle-read",
                    title: "Mark Read / Unread",
                    detail: "Toggle read status for the selected alert or bulk selection.",
                    keycaps: ["⇧", "⌘", "U"],
                    scope: .inbox
                ),
                KeyboardShortcutItem(
                    id: "select-all",
                    title: "Select All Visible Alerts",
                    detail: "Select all loaded alerts in the current list for bulk actions.",
                    keycaps: ["⌘", "A"],
                    scope: .inbox
                ),
                KeyboardShortcutItem(
                    id: "toggle-selection",
                    title: "Toggle Alert Selection",
                    detail: "Add or remove an individual alert in a multi-selection.",
                    keycaps: ["⌘", "Click"],
                    scope: .inbox
                ),
                KeyboardShortcutItem(
                    id: "range-selection",
                    title: "Select Range of Alerts",
                    detail: "Extend selection between alerts or row checkboxes.",
                    keycaps: ["⇧", "Click"],
                    scope: .inbox
                ),
                KeyboardShortcutItem(
                    id: "clear-selection",
                    title: "Clear Selection / Close Info Pane",
                    detail: "Dismiss active selection or close the right-hand inspector.",
                    keycaps: ["Esc"],
                    scope: .inbox
                ),
            ]
        ),
        KeyboardShortcutSection(
            id: "modals-dialogs",
            title: "Modals & Dialogs",
            shortcuts: [
                KeyboardShortcutItem(
                    id: "dismiss-modal",
                    title: "Close Modal or Cancel Dialog",
                    detail: "Dismiss Apps, Settings, Shortcuts, or an open sheet.",
                    keycaps: ["Esc"],
                    scope: .modal
                ),
                KeyboardShortcutItem(
                    id: "confirm-dialog",
                    title: "Confirm / Save Dialog",
                    detail: "Submit active note, folder, workspace, or link dialogs.",
                    keycaps: ["Return"],
                    scope: .modal
                ),
            ]
        ),
    ]

    public static var allShortcuts: [KeyboardShortcutItem] {
        sections.flatMap(\.shortcuts)
    }

    /// Returns sorted normalized binding keys that appear more than once in `items`.
    public static func conflictingBindings(
        in items: [KeyboardShortcutItem] = allShortcuts
    ) -> [String] {
        var counts: [String: Int] = [:]
        for item in items {
            counts[item.normalizedBindingKey, default: 0] += 1
        }
        return counts
            .filter { $0.value > 1 }
            .map(\.key)
            .sorted()
    }
}
