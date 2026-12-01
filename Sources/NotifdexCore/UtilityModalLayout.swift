import Foundation

/// Utility panels presented as compact, content-fitted glassmorphic modals
/// over the active App Center workspace instead of full-width pages.
public enum UtilityModalKind: String, CaseIterable, Hashable, Identifiable, Sendable {
    case apps = "Apps"
    case recovery = "Recovery"

    public var id: String { rawValue }

    public var title: String { rawValue }

    public var subtitle: String {
        switch self {
        case .apps:
            "Choose which macOS & iPhone apps Notifdex collects."
        case .recovery:
            "Scan retained notifications, sync devices, and manage local storage."
        }
    }

    public var symbol: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .recovery: "arrow.clockwise"
        }
    }

    /// Preferred modal width in points (within the 440–560pt compact band).
    public var preferredWidth: Double {
        switch self {
        case .apps: 460
        case .recovery: 540
        }
    }

    /// Minimum width when the parent window is narrow.
    public var minimumWidth: Double {
        switch self {
        case .apps: 320
        case .recovery: 340
        }
    }

    /// Upper bound for the modal's height before internal scrolling engages.
    public var maximumHeight: Double {
        switch self {
        case .apps: 540
        case .recovery: 680
        }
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
/// can never outlive the Recovery modal.
public struct UtilityModalPresentationState: Equatable, Sendable {
    public var activeModal: UtilityModalKind?
    public var statusPopoverOpen: Bool
    public var appearancePopoverOpen: Bool
    public var storageCleanupSheetOpen: Bool

    public init(
        activeModal: UtilityModalKind? = nil,
        statusPopoverOpen: Bool = false,
        appearancePopoverOpen: Bool = false,
        storageCleanupSheetOpen: Bool = false
    ) {
        self.activeModal = activeModal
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
        if kind != .recovery {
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
        guard activeModal == .recovery else { return }
        storageCleanupSheetOpen = true
    }

    public mutating func closeStorageCleanupSheet() {
        storageCleanupSheetOpen = false
    }
}
