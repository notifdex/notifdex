import Foundation

/// Utility panels presented as compact, content-fitted glassmorphic modals
/// over the active App Center workspace instead of full-width pages.
public enum UtilityModalKind: String, CaseIterable, Hashable, Identifiable, Sendable {
    case apps = "Apps"
    case settings = "Settings"

    public var id: String { rawValue }

    public var title: String { rawValue }

    public var subtitle: String {
        switch self {
        case .apps:
            "Choose which macOS & iPhone apps Notifdex collects."
        case .settings:
            "Recovery, sync, storage, agents, appearance, shortcuts, and general."
        }
    }

    public var symbol: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .settings: "gearshape"
        }
    }

    /// Preferred modal width in points.
    public var preferredWidth: Double {
        switch self {
        case .apps: 460
        case .settings: 720
        }
    }

    /// Minimum width when the parent window is narrow.
    public var minimumWidth: Double {
        switch self {
        case .apps: 320
        case .settings: 420
        }
    }

    /// Upper bound for the modal's height before internal scrolling engages.
    public var maximumHeight: Double {
        switch self {
        case .apps: 540
        case .settings: 560
        }
    }

    /// Whether this modal uses a fixed height (clamped to available container height)
    /// so switching tabs never shifts the top edge or navigation vertically.
    public var usesFixedHeight: Bool {
        switch self {
        case .apps: false
        case .settings: true
        }
    }
}

/// Focused tabs inside the Settings utility modal so Recovery, Sync, Storage,
/// Agents, and General preferences are clearly separated instead of stacked in one wall.
public enum SettingsModalTab: String, CaseIterable, Hashable, Identifiable, Sendable {
    case recovery = "Recovery"
    case sync = "Sync"
    case accounts = "Accounts"
    case storage = "Storage"
    case agents = "Agents"
    case appearance = "Appearance"
    case shortcuts = "Shortcuts"
    case general = "General"

    public var id: String { rawValue }

    public var title: String { rawValue }

    /// Full section title rendered once in the pinned right-pane header.
    public var paneTitle: String {
        switch self {
        case .recovery: "Recovery"
        case .sync: "iOS & iCloud Sync"
        case .accounts: "Connected Accounts"
        case .storage: "Storage & Cleanup"
        case .agents: "Local Agent Access"
        case .appearance: "Appearance"
        case .shortcuts: "Keyboard Shortcuts"
        case .general: "General"
        }
    }

    public var symbol: String {
        switch self {
        case .recovery: "arrow.clockwise"
        case .sync: "icloud"
        case .accounts: "link.circle"
        case .storage: "internaldrive"
        case .agents: "terminal"
        case .appearance: "paintpalette"
        case .shortcuts: "keyboard"
        case .general: "switch.2"
        }
    }
}

/// Snapshot of whether a paired Notifdex iOS device has recently synced via CloudKit,
/// allowing macOS Visual Recovery to avoid redundant Notification Center interruptions.
public struct IOSSyncFreshness: Equatable, Sendable {
    public static let defaultMaxAgeSeconds: TimeInterval = 300

    public let hasPairedIOSPeer: Bool
    public let lastSyncedAt: TimeInterval?

    public init(hasPairedIOSPeer: Bool = false, lastSyncedAt: TimeInterval? = nil) {
        self.hasPairedIOSPeer = hasPairedIOSPeer
        self.lastSyncedAt = lastSyncedAt
    }

    public func isFresh(at now: TimeInterval, maxAge: TimeInterval = defaultMaxAgeSeconds) -> Bool {
        guard hasPairedIOSPeer, let lastSyncedAt, lastSyncedAt.isFinite else { return false }
        return now >= lastSyncedAt ? (now - lastSyncedAt) <= maxAge : true
    }

    public func coversGap(endedAt: TimeInterval?, at now: TimeInterval, maxAge: TimeInterval = defaultMaxAgeSeconds) -> Bool {
        guard isFresh(at: now, maxAge: maxAge), let lastSyncedAt else { return false }
        if let endedAt, endedAt.isFinite {
            return lastSyncedAt >= endedAt - 30
        }
        return true
    }
}

/// Which macOS missed-alert recovery engine is currently active.
public enum RecoveryExecutionMode: String, Equatable, Sendable {
    /// Reads `group.com.apple.usernoted/db2/db` silently in strict read-only mode (requires Full Disk Access).
    case silentDatabase
    /// Uses Accessibility (`AXUIElement`) to open Notification Center and expand stacks (no Full Disk Access required).
    case visualAccessibility

    public var displayName: String {
        switch self {
        case .silentDatabase: "Silent Recovery"
        case .visualAccessibility: "Visual Recovery"
        }
    }

    public var primaryActionTitle: String {
        switch self {
        case .silentDatabase: "Check for missed alerts"
        case .visualAccessibility: "Scan Notification Center"
        }
    }
}

/// Plain-English presentation of macOS missed-alert recovery state.
/// Translates raw worker telemetry and Accessibility error codes into clear user guidance
/// while keeping technical details available behind an expandable disclosure.
public struct RecoveryStatusPresentation: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        case neutral
        case active
        case positive
        case attention
    }

    public let headline: String
    public let detail: String
    public let technicalDetails: String?
    public let tone: Tone
    public let mode: RecoveryExecutionMode
    public let actionTitle: String
    public let suggestsManualOpen: Bool
    public let suggestsAccessibilitySettings: Bool

    public init(
        headline: String,
        detail: String,
        technicalDetails: String?,
        tone: Tone,
        mode: RecoveryExecutionMode = .visualAccessibility,
        actionTitle: String? = nil,
        suggestsManualOpen: Bool = false,
        suggestsAccessibilitySettings: Bool = false
    ) {
        self.headline = headline
        self.detail = detail
        self.technicalDetails = technicalDetails
        self.tone = tone
        self.mode = mode
        self.actionTitle = actionTitle ?? mode.primaryActionTitle
        self.suggestsManualOpen = suggestsManualOpen
        self.suggestsAccessibilitySettings = suggestsAccessibilitySettings
    }

    public static func describe(
        recovering: Bool,
        recoveryStatus: String,
        recoveryError: String?,
        recoveryBlocker: String?,
        mode: RecoveryExecutionMode = .visualAccessibility,
        iosSyncFresh: Bool = false
    ) -> RecoveryStatusPresentation {
        if recovering {
            return RecoveryStatusPresentation(
                headline: mode == .silentDatabase ? "Checking for missed alerts…" : "Scanning Notification Center…",
                detail: mode == .silentDatabase
                    ? "Reading retained macOS notifications silently in the background."
                    : "Briefly opening Notification Center to read missed alerts.",
                technicalDetails: recoveryStatus.isEmpty ? nil : recoveryStatus,
                tone: .active,
                mode: mode
            )
        }

        if let error = recoveryError, !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lower = error.lowercased()
            let needsAccessibility = lower.contains("accessibility permission")
                || lower.contains("-25204")
                || lower.contains("not trusted")
            if needsAccessibility {
                return RecoveryStatusPresentation(
                    headline: "Accessibility access needs attention",
                    detail: "Re-enable Notifdex in System Settings → Privacy & Security → Accessibility, then try scanning again.",
                    technicalDetails: error,
                    tone: .attention,
                    mode: mode,
                    suggestsAccessibilitySettings: true
                )
            }
            return RecoveryStatusPresentation(
                headline: "Couldn't open Notification Center automatically",
                detail: "Live capture is still running. Click the menu bar clock to open Notification Center and expand any stacked alerts — Notifdex will save them automatically.",
                technicalDetails: error,
                tone: .attention,
                mode: mode,
                suggestsManualOpen: true
            )
        }

        if let blocker = recoveryBlocker, !blocker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needsAccessibility = blocker.lowercased().contains("accessibility")
            return RecoveryStatusPresentation(
                headline: blocker,
                detail: needsAccessibility
                    ? "Allow Notifdex in Privacy & Security → Accessibility so it can read Notification Center."
                    : "Once ready, you can check for missed alerts.",
                technicalDetails: recoveryStatus == "No recovery run yet" ? nil : recoveryStatus,
                tone: needsAccessibility ? .attention : .neutral,
                mode: mode,
                suggestsAccessibilitySettings: needsAccessibility
            )
        }

        if recoveryStatus.contains("iPhone alerts synced via iCloud") {
            return RecoveryStatusPresentation(
                headline: "iPhone alerts synced via iCloud",
                detail: "Skipped opening Notification Center automatically. Click Scan Notification Center anytime to check Mac-only alerts.",
                technicalDetails: recoveryStatus,
                tone: .positive,
                mode: mode
            )
        }

        if let savedCount = parseSavedCount(in: recoveryStatus) {
            if savedCount > 0 {
                let noun = savedCount == 1 ? "missed alert" : "missed alerts"
                return RecoveryStatusPresentation(
                    headline: "Recovered \(savedCount) \(noun)",
                    detail: mode == .silentDatabase
                        ? "Read silently in the background without opening Notification Center."
                        : "Any alerts you reveal by opening Notification Center manually are also captured automatically.",
                    technicalDetails: recoveryStatus,
                    tone: .positive,
                    mode: mode
                )
            }
            return RecoveryStatusPresentation(
                headline: "All caught up",
                detail: mode == .silentDatabase
                    ? "No new missed alerts were found in the background check."
                    : (iosSyncFresh
                        ? "No new missed alerts were found. iPhone alerts are also syncing via iCloud."
                        : "No new missed alerts were found in the last scan."),
                technicalDetails: recoveryStatus,
                tone: .positive,
                mode: mode
            )
        }

        if recoveryStatus == "No recovery run yet" || recoveryStatus.isEmpty {
            return RecoveryStatusPresentation(
                headline: mode == .silentDatabase ? "Silent recovery ready" : "Ready to scan",
                detail: mode == .silentDatabase
                    ? "Checks for missed alerts invisibly in the background without opening Notification Center."
                    : (iosSyncFresh
                        ? "iPhone alerts are syncing via iCloud. Scan Notification Center anytime for Mac-only alerts."
                        : "Scan Notification Center if your Mac was asleep or paused. Opening Notification Center yourself also captures alerts passively."),
                technicalDetails: nil,
                tone: .neutral,
                mode: mode
            )
        }

        return RecoveryStatusPresentation(
            headline: mode == .silentDatabase ? "Silent recovery ready" : "Ready to scan",
            detail: mode == .silentDatabase
                ? "Live capture is running. You can check for missed alerts silently anytime."
                : "Live capture is running. You can scan Notification Center anytime.",
            technicalDetails: recoveryStatus,
            tone: .neutral,
            mode: mode
        )
    }

    private static func parseSavedCount(in status: String) -> Int? {
        guard status.hasPrefix("Saved ") else { return nil }
        let rest = status.dropFirst("Saved ".count)
        let digits = rest.prefix(while: { $0.isNumber })
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }
}

/// Deterministic sizing and presentation state for compact utility modals.
public struct UtilityModalGeometry: Equatable, Sendable {
    public let width: Double
    public let maxHeight: Double
    public let fixedHeight: Double?
    public let sidebarWidth: Double?
    public let cornerRadius: Double

    public static let defaultCornerRadius: Double = 20
    public static let horizontalInset: Double = 24
    public static let verticalInset: Double = 36
    public static let defaultSettingsSidebarWidth: Double = 148
    public static let settingsSidebarBreakpoint: Double = 500

    public init(
        width: Double,
        maxHeight: Double,
        fixedHeight: Double? = nil,
        sidebarWidth: Double? = nil,
        cornerRadius: Double = defaultCornerRadius
    ) {
        self.width = width
        self.maxHeight = maxHeight
        self.fixedHeight = fixedHeight
        self.sidebarWidth = sidebarWidth
        self.cornerRadius = cornerRadius
    }

    public static func resolve(
        for kind: UtilityModalKind,
        containerWidth: Double,
        containerHeight: Double
    ) -> UtilityModalGeometry {
        let availableWidth = max(0, containerWidth - horizontalInset * 2)
        let width: Double
        if availableWidth >= kind.minimumWidth {
            width = min(kind.preferredWidth, availableWidth)
        } else {
            width = max(240, availableWidth)
        }

        let availableHeight = max(220, containerHeight - verticalInset * 2)
        let maxHeight = min(kind.maximumHeight, availableHeight)
        let fixedHeight: Double? = kind.usesFixedHeight ? maxHeight : nil
        let sidebarWidth: Double? = (kind == .settings && width >= settingsSidebarBreakpoint)
            ? defaultSettingsSidebarWidth
            : nil

        return UtilityModalGeometry(
            width: width,
            maxHeight: maxHeight,
            fixedHeight: fixedHeight,
            sidebarWidth: sidebarWidth,
            cornerRadius: defaultCornerRadius
        )
    }
}

/// Pure presentation state machine mirroring `spec/UtilityModals.tla`.
/// Guarantees at most one floating surface (utility modal, collection status popover,
/// or appearance studio popover) is open at once and nested storage cleanup sheets
/// can never outlive the Settings → Storage tab.
public struct UtilityModalPresentationState: Equatable, Sendable {
    public var activeModal: UtilityModalKind?
    public var settingsTab: SettingsModalTab
    public var statusPopoverOpen: Bool
    public var appearancePopoverOpen: Bool
    public var storageCleanupSheetOpen: Bool

    public init(
        activeModal: UtilityModalKind? = nil,
        settingsTab: SettingsModalTab = .recovery,
        statusPopoverOpen: Bool = false,
        appearancePopoverOpen: Bool = false,
        storageCleanupSheetOpen: Bool = false
    ) {
        self.activeModal = activeModal
        self.settingsTab = settingsTab
        self.statusPopoverOpen = statusPopoverOpen
        self.appearancePopoverOpen = appearancePopoverOpen
        self.storageCleanupSheetOpen = storageCleanupSheetOpen
    }

    public var openFloatingSurfaceCount: Int {
        (activeModal != nil ? 1 : 0)
            + (statusPopoverOpen ? 1 : 0)
            + (appearancePopoverOpen ? 1 : 0)
    }

    public mutating func openModal(_ kind: UtilityModalKind) {
        activeModal = kind
        statusPopoverOpen = false
        appearancePopoverOpen = false
        if kind != .settings || settingsTab != .storage {
            storageCleanupSheetOpen = false
        }
    }

    public mutating func openSettings(tab: SettingsModalTab) {
        settingsTab = tab
        openModal(.settings)
    }

    public mutating func selectSettingsTab(_ tab: SettingsModalTab) {
        guard activeModal == .settings else { return }
        settingsTab = tab
        if tab != .storage {
            storageCleanupSheetOpen = false
        }
    }

    public mutating func toggleModal(_ kind: UtilityModalKind) {
        if activeModal == kind {
            dismissModal()
        } else {
            openModal(kind)
        }
    }

    public mutating func dismissModal() {
        activeModal = nil
        storageCleanupSheetOpen = false
    }

    public mutating func toggleStatusPopover() {
        statusPopoverOpen.toggle()
        if statusPopoverOpen {
            appearancePopoverOpen = false
            dismissModal()
        }
    }

    public mutating func toggleAppearancePopover() {
        appearancePopoverOpen.toggle()
        if appearancePopoverOpen {
            statusPopoverOpen = false
            dismissModal()
        }
    }

    public mutating func openStorageCleanupSheet() {
        guard activeModal == .settings, settingsTab == .storage else { return }
        storageCleanupSheetOpen = true
    }

    public mutating func closeStorageCleanupSheet() {
        storageCleanupSheetOpen = false
    }
}
