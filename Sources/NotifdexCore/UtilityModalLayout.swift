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
            "Missed-alert recovery, iCloud sync, storage, agents, and startup."
        }
    }

    public var symbol: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .settings: "gearshape"
        }
    }

    /// Preferred modal width in points (within the 440–560pt compact band).
    public var preferredWidth: Double {
        switch self {
        case .apps: 460
        case .settings: 560
        }
    }

    /// Minimum width when the parent window is narrow.
    public var minimumWidth: Double {
        switch self {
        case .apps: 320
        case .settings: 360
        }
    }

    /// Upper bound for the modal's height before internal scrolling engages.
    public var maximumHeight: Double {
        switch self {
        case .apps: 540
        case .settings: 640
        }
    }
}

/// Focused tabs inside the Settings utility modal so Recovery, Sync, Storage,
/// Agents, and General preferences are clearly separated instead of stacked in one wall.
public enum SettingsModalTab: String, CaseIterable, Hashable, Identifiable, Sendable {
    case recovery = "Recovery"
    case sync = "Sync"
    case storage = "Storage"
    case agents = "Agents"
    case general = "General"

    public var id: String { rawValue }

    public var title: String { rawValue }

    public var symbol: String {
        switch self {
        case .recovery: "arrow.clockwise"
        case .sync: "icloud"
        case .storage: "internaldrive"
        case .agents: "terminal"
        case .general: "switch.2"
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
    public let suggestsManualOpen: Bool
    public let suggestsAccessibilitySettings: Bool

    public init(
        headline: String,
        detail: String,
        technicalDetails: String?,
        tone: Tone,
        suggestsManualOpen: Bool = false,
        suggestsAccessibilitySettings: Bool = false
    ) {
        self.headline = headline
        self.detail = detail
        self.technicalDetails = technicalDetails
        self.tone = tone
        self.suggestsManualOpen = suggestsManualOpen
        self.suggestsAccessibilitySettings = suggestsAccessibilitySettings
    }

    public static func describe(
        recovering: Bool,
        recoveryStatus: String,
        recoveryError: String?,
        recoveryBlocker: String?
    ) -> RecoveryStatusPresentation {
        if recovering {
            return RecoveryStatusPresentation(
                headline: "Scanning Notification Center…",
                detail: "Briefly opening Notification Center to read missed alerts.",
                technicalDetails: recoveryStatus.isEmpty ? nil : recoveryStatus,
                tone: .active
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
                    suggestsAccessibilitySettings: true
                )
            }
            return RecoveryStatusPresentation(
                headline: "Couldn't open Notification Center automatically",
                detail: "Live capture is still running. Click the menu bar clock to open Notification Center and expand any stacked alerts — Notifdex will save them automatically.",
                technicalDetails: error,
                tone: .attention,
                suggestsManualOpen: true
            )
        }

        if let blocker = recoveryBlocker, !blocker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needsAccessibility = blocker.lowercased().contains("accessibility")
            return RecoveryStatusPresentation(
                headline: blocker,
                detail: needsAccessibility
                    ? "Allow Notifdex in Privacy & Security → Accessibility so it can read Notification Center."
                    : "Once ready, you can scan Notification Center for missed alerts.",
                technicalDetails: recoveryStatus == "No recovery run yet" ? nil : recoveryStatus,
                tone: needsAccessibility ? .attention : .neutral,
                suggestsAccessibilitySettings: needsAccessibility
            )
        }

        if let savedCount = parseSavedCount(in: recoveryStatus) {
            if savedCount > 0 {
                let noun = savedCount == 1 ? "missed alert" : "missed alerts"
                return RecoveryStatusPresentation(
                    headline: "Recovered \(savedCount) \(noun)",
                    detail: "Any alerts you reveal by opening Notification Center manually are also captured automatically.",
                    technicalDetails: recoveryStatus,
                    tone: .positive
                )
            }
            return RecoveryStatusPresentation(
                headline: "All caught up",
                detail: "No new missed alerts were found in the last scan.",
                technicalDetails: recoveryStatus,
                tone: .positive
            )
        }

        if recoveryStatus == "No recovery run yet" || recoveryStatus.isEmpty {
            return RecoveryStatusPresentation(
                headline: "Ready to scan",
                detail: "Scan Notification Center if your Mac was asleep or paused. Opening Notification Center yourself also captures alerts passively.",
                technicalDetails: nil,
                tone: .neutral
            )
        }

        return RecoveryStatusPresentation(
            headline: "Ready to scan",
            detail: "Live capture is running. You can scan Notification Center anytime.",
            technicalDetails: recoveryStatus,
            tone: .neutral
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
    public let cornerRadius: Double

    public static let defaultCornerRadius: Double = 20
    public static let horizontalInset: Double = 24
    public static let verticalInset: Double = 36

    public init(width: Double, maxHeight: Double, cornerRadius: Double = defaultCornerRadius) {
        self.width = width
        self.maxHeight = maxHeight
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

        return UtilityModalGeometry(
            width: width,
            maxHeight: maxHeight,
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
