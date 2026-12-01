import Foundation

public enum AppWindowWidthClass: String, Equatable, Sendable {
    case wide
    case compact

    public static let compactThreshold: Double = 860

    public init(windowWidth: Double) {
        self = windowWidth < Self.compactThreshold ? .compact : .wide
    }
}

public enum AppWindowOwner: String, Equatable, Sendable {
    case appKitWindowController
    case swiftUIWindowScene
}

public enum AppTitlebarOwner: String, Equatable, Sendable {
    case appKitToolbar
    case swiftUIToolbar
    case manualView
    case both
}

public enum AppTitlebarHitTarget: String, Equatable, Sendable {
    case nativeThemeFrame
    case swiftUIHostingView
}

public enum AppTitlebarStyle: String, Equatable, Sendable {
    /// macOS `.unifiedCompact` (~38pt) — matches Chrome / Antigravity compact top bar height.
    case unifiedCompact
    /// macOS `.unified` (~52pt) — taller standard toolbar.
    case unified

    public var nominalHeight: Double {
        switch self {
        case .unifiedCompact: 38
        case .unified: 52
        }
    }
}

/// Mirrors macOS System Settings -> Desktop & Dock -> "Double-click a window's title bar to".
public enum TitlebarDoubleClickAction: String, Equatable, Sendable {
    case zoom
    case minimize
    case none

    public static func resolved(systemSetting: String?) -> TitlebarDoubleClickAction {
        switch systemSetting?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "minimize":
            .minimize
        case "none":
            .none
        default:
            // "Maximize", "Fill", or unset default on macOS maps to zoom.
            .zoom
        }
    }

    public static func isPointInTitlebar(
        locationY: Double,
        windowHeight: Double,
        contentMaxY: Double,
        fallbackTitlebarHeight: Double = AppTitlebarStyle.unifiedCompact.nominalHeight
    ) -> Bool {
        guard windowHeight > 0 else { return false }
        let threshold: Double
        if contentMaxY > 0 && contentMaxY < windowHeight {
            threshold = contentMaxY
        } else {
            threshold = max(0, windowHeight - fallbackTitlebarHeight)
        }
        return locationY >= threshold && locationY <= windowHeight
    }

    public static func actionForClick(
        clickCount: Int,
        locationY: Double,
        windowHeight: Double,
        contentMaxY: Double,
        hitInteractiveControl: Bool,
        didDrag: Bool = false,
        systemSetting: String?,
        fallbackTitlebarHeight: Double = AppTitlebarStyle.unifiedCompact.nominalHeight
    ) -> TitlebarDoubleClickAction {
        guard clickCount == 2,
              !hitInteractiveControl,
              !didDrag,
              isPointInTitlebar(
                  locationY: locationY,
                  windowHeight: windowHeight,
                  contentMaxY: contentMaxY,
                  fallbackTitlebarHeight: fallbackTitlebarHeight
              ) else {
            return .none
        }
        return resolved(systemSetting: systemSetting)
    }
}

/// Minimal mutation plan returned by `WindowChromeSyncState` so AppKit never receives
/// redundant structural chrome writes during idle updates or mid-drag monitor transitions.
public struct WindowChromeMutationPlan: Equatable, Sendable {
    public var applyStructuralChrome: Bool
    public var applyTransparency: Bool
    public var transparentWindow: Bool
    public var shouldCheckBoundsRecovery: Bool

    public static let noOp = WindowChromeMutationPlan(
        applyStructuralChrome: false,
        applyTransparency: false,
        transparentWindow: true,
        shouldCheckBoundsRecovery: false
    )

    public init(
        applyStructuralChrome: Bool,
        applyTransparency: Bool,
        transparentWindow: Bool,
        shouldCheckBoundsRecovery: Bool = false
    ) {
        self.applyStructuralChrome = applyStructuralChrome
        self.applyTransparency = applyTransparency
        self.transparentWindow = transparentWindow
        self.shouldCheckBoundsRecovery = shouldCheckBoundsRecovery
    }

    public var mutatesWindow: Bool {
        applyStructuralChrome || applyTransparency
    }
}

/// Platform-independent 2D point or size in global AppKit screen coordinates (bottom-left origin).
public struct WindowPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Pure hit-testing policy deciding whether a window-local mouse-down belongs to the
/// draggable titlebar strip (excluding window content, traffic lights/controls, resize
/// borders, and native full-screen mode).
public enum TitlebarDragZone {
    public static func isInDraggableTitlebar(
        point: WindowPoint,
        windowSize: WindowPoint,
        contentMaxY: Double,
        hitInteractiveControl: Bool,
        isFullScreen: Bool,
        topResizeInset: Double = 5,
        horizontalEdgeInset: Double = 8,
        fallbackTitlebarHeight: Double = AppTitlebarStyle.unifiedCompact.nominalHeight
    ) -> Bool {
        guard !isFullScreen,
              !hitInteractiveControl,
              windowSize.x > horizontalEdgeInset * 2,
              windowSize.y > topResizeInset else {
            return false
        }
        guard point.x >= horizontalEdgeInset,
              point.x <= windowSize.x - horizontalEdgeInset,
              point.y <= windowSize.y - topResizeInset else {
            return false
        }
        return TitlebarDoubleClickAction.isPointInTitlebar(
            locationY: point.y,
            windowHeight: windowSize.y,
            contentMaxY: contentMaxY,
            fallbackTitlebarHeight: fallbackTitlebarHeight
        )
    }
}

/// Deterministic anchor-based titlebar drag session matching `spec/WindowDrag.tla`.
///
/// Computes every dragged origin directly from `(startOrigin, startMouse)` so horizontal
/// motion across any number of monitors has zero snapping and zero cumulative drift
/// (`origin.x == startOrigin.x + (mouse.x - startMouse.x)`), while clamping only Y
/// against the active display's menu-bar ceiling (`visibleFrame.maxY`) and keeping the
/// titlebar above the lowest connected display floor.
public struct TitlebarDragSession: Equatable, Sendable {
    public let startMouse: WindowPoint
    public let startOrigin: WindowPoint
    public let windowSize: WindowPoint
    public let titlebarHeight: Double
    public let dragActivationDistance: Double
    public private(set) var didMove: Bool = false

    public init(
        startMouse: WindowPoint,
        startOrigin: WindowPoint,
        windowSize: WindowPoint,
        titlebarHeight: Double = AppTitlebarStyle.unifiedCompact.nominalHeight,
        dragActivationDistance: Double = 2.0
    ) {
        self.startMouse = startMouse
        self.startOrigin = startOrigin
        self.windowSize = windowSize
        self.titlebarHeight = titlebarHeight
        self.dragActivationDistance = dragActivationDistance
    }

    public mutating func updatedOrigin(
        for currentMouse: WindowPoint,
        visibleScreens: [WindowRect]
    ) -> WindowPoint? {
        let dx = currentMouse.x - startMouse.x
        let dy = currentMouse.y - startMouse.y

        if !didMove {
            if hypot(dx, dy) < dragActivationDistance {
                return nil
            }
            didMove = true
        }

        let nextX = startOrigin.x + dx
        var nextY = startOrigin.y + dy

        if !visibleScreens.isEmpty {
            let activeScreen = screen(for: currentMouse, in: visibleScreens)
            let maxOriginY = activeScreen.maxY - windowSize.y
            if nextY > maxOriginY {
                nextY = maxOriginY
            }
            if let lowestMinY = visibleScreens.map(\.minY).min() {
                let minOriginY = lowestMinY + titlebarHeight - windowSize.y
                if nextY < minOriginY {
                    nextY = minOriginY
                }
            }
        }

        return WindowPoint(x: nextX, y: nextY)
    }

    private func screen(for point: WindowPoint, in screens: [WindowRect]) -> WindowRect {
        if let containing = screens.first(where: {
            point.x >= $0.minX && point.x <= $0.maxX && point.y >= $0.minY && point.y <= $0.maxY
        }) {
            return containing
        }
        return screens.min { lhs, rhs in
            squaredDistance(from: point, to: lhs) < squaredDistance(from: point, to: rhs)
        } ?? screens[0]
    }

    private func squaredDistance(from point: WindowPoint, to rect: WindowRect) -> Double {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - clampedX
        let dy = point.y - clampedY
        return dx * dx + dy * dy
    }
}

/// Platform-independent rectangle in global AppKit screen coordinates (bottom-left origin).
public struct WindowRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    public func intersection(_ other: WindowRect) -> WindowRect? {
        let left = max(minX, other.minX)
        let right = min(maxX, other.maxX)
        let bottom = max(minY, other.minY)
        let top = min(maxY, other.maxY)
        guard right > left, top > bottom else { return nil }
        return WindowRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }
}

/// Deterministic zoom/restore frame state machine for titlebar double-click (Issue #130).
///
/// Records the pre-maximized frame before expanding to the active display's visible frame,
/// restores that frame on a second double-click while maximized (within tolerance), and clears
/// the stored restore frame when the user manually resizes or moves the window.
public struct WindowZoomState: Equatable, Sendable {
    public static let defaultTolerance: Double = 2.0

    public private(set) var restoreFrame: WindowRect?
    public private(set) var maximizedFrame: WindowRect?

    public init(restoreFrame: WindowRect? = nil, maximizedFrame: WindowRect? = nil) {
        self.restoreFrame = restoreFrame
        self.maximizedFrame = maximizedFrame
    }

    public static func framesApproximatelyEqual(
        _ lhs: WindowRect,
        _ rhs: WindowRect,
        tolerance: Double = defaultTolerance
    ) -> Bool {
        abs(lhs.x - rhs.x) <= tolerance
            && abs(lhs.y - rhs.y) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    /// Computes the next window frame for a titlebar zoom toggle.
    ///
    /// - Returns: The target `WindowRect` to animate to, or `nil` when the window is already
    ///   maximized and no prior restore frame is stored.
    public mutating func toggleZoom(
        currentFrame: WindowRect,
        screenVisibleFrame: WindowRect,
        visibleScreens: [WindowRect],
        titlebarHeight: Double = AppTitlebarStyle.unifiedCompact.nominalHeight,
        tolerance: Double = defaultTolerance
    ) -> WindowRect? {
        let isCurrentlyMaximized = Self.framesApproximatelyEqual(
            currentFrame,
            screenVisibleFrame,
            tolerance: tolerance
        ) || (maximizedFrame.map { Self.framesApproximatelyEqual(currentFrame, $0, tolerance: tolerance) } ?? false)

        if isCurrentlyMaximized {
            guard let previous = restoreFrame else {
                maximizedFrame = nil
                return nil
            }
            restoreFrame = nil
            maximizedFrame = nil
            if let recovered = WindowPlacementGeometry.recoveredFrame(
                for: previous,
                visibleScreens: visibleScreens,
                isDragging: false,
                titlebarHeight: titlebarHeight
            ) {
                return recovered
            }
            return previous
        }

        restoreFrame = currentFrame
        maximizedFrame = screenVisibleFrame
        return screenVisibleFrame
    }

    /// Records the actual post-animation maximized frame reported by AppKit so slight OS
    /// constraints (such as menu bar, notch, or Dock rounding) still match on the next toggle.
    public mutating func recordAppliedMaximizedFrame(_ actualFrame: WindowRect) {
        guard restoreFrame != nil else { return }
        maximizedFrame = actualFrame
    }

    /// Clears the stored restore frame when the user manually resizes the window away from
    /// its maximized bounds. Safe to call from `windowDidResize` when not in a programmatic
    /// zoom animation.
    public mutating func noteManualResize(
        currentFrame: WindowRect,
        tolerance: Double = defaultTolerance
    ) {
        guard let maximized = maximizedFrame else {
            restoreFrame = nil
            return
        }
        if !Self.framesApproximatelyEqual(currentFrame, maximized, tolerance: tolerance) {
            restoreFrame = nil
            maximizedFrame = nil
        }
    }

    /// Clears any stored restore frame after a user-initiated drag moves the window.
    public mutating func noteManualMove() {
        restoreFrame = nil
        maximizedFrame = nil
    }
}

/// Pure multi-monitor placement and offscreen-titlebar recovery policy matching `spec/WindowDrag.tla`.
///
/// Key invariants:
/// - Never mutates window frames while `isDragging == true`.
/// - Never snaps a window horizontally when straddling two connected displays with a reachable titlebar.
/// - Recovers an unreachable/offscreen titlebar onto the nearest connected display's visible frame.
public enum WindowPlacementGeometry {
    public static func titlebarBand(
        for frame: WindowRect,
        titlebarHeight: Double = AppTitlebarStyle.unifiedCompact.nominalHeight
    ) -> WindowRect {
        let height = min(max(0, titlebarHeight), max(0, frame.height))
        return WindowRect(
            x: frame.minX,
            y: frame.maxY - height,
            width: max(0, frame.width),
            height: height
        )
    }

    public static func hasReachableTitlebar(
        frame: WindowRect,
        visibleScreens: [WindowRect],
        titlebarHeight: Double = AppTitlebarStyle.unifiedCompact.nominalHeight,
        minimumVisibleWidth: Double = 120,
        minimumVisibleHeight: Double = 20
    ) -> Bool {
        guard frame.width > 0, frame.height > 0, !visibleScreens.isEmpty else { return false }
        let band = titlebarBand(for: frame, titlebarHeight: titlebarHeight)
        let requiredWidth = min(minimumVisibleWidth, band.width)
        let requiredHeight = min(minimumVisibleHeight, band.height)
        return visibleScreens.contains { screen in
            guard let overlap = band.intersection(screen) else { return false }
            return overlap.width >= requiredWidth && overlap.height >= requiredHeight
        }
    }

    public static func recoveredFrame(
        for frame: WindowRect,
        visibleScreens: [WindowRect],
        isDragging: Bool,
        titlebarHeight: Double = AppTitlebarStyle.unifiedCompact.nominalHeight,
        minimumVisibleWidth: Double = 120,
        minimumVisibleHeight: Double = 20
    ) -> WindowRect? {
        guard !isDragging, !visibleScreens.isEmpty else { return nil }
        if hasReachableTitlebar(
            frame: frame,
            visibleScreens: visibleScreens,
            titlebarHeight: titlebarHeight,
            minimumVisibleWidth: minimumVisibleWidth,
            minimumVisibleHeight: minimumVisibleHeight
        ) {
            return nil
        }

        let target = nearestScreen(to: frame, in: visibleScreens)
        let clampedWidth = min(max(1, frame.width), target.width)
        let clampedHeight = min(max(1, frame.height), target.height)
        let clampedX = min(max(frame.minX, target.minX), target.maxX - clampedWidth)
        let clampedY = min(max(frame.minY, target.minY), target.maxY - clampedHeight)
        return WindowRect(x: clampedX, y: clampedY, width: clampedWidth, height: clampedHeight)
    }

    private static func nearestScreen(to frame: WindowRect, in screens: [WindowRect]) -> WindowRect {
        let centerX = frame.midX
        let centerY = frame.midY
        return screens.min { lhs, rhs in
            squaredDistance(fromX: centerX, y: centerY, to: lhs) < squaredDistance(fromX: centerX, y: centerY, to: rhs)
        } ?? screens[0]
    }

    private static func squaredDistance(fromX x: Double, y: Double, to rect: WindowRect) -> Double {
        let clampedX = min(max(x, rect.minX), rect.maxX)
        let clampedY = min(max(y, rect.minY), rect.maxY)
        let dx = x - clampedX
        let dy = y - clampedY
        return dx * dx + dy * dy
    }
}

/// Deterministic state machine guarding `NSWindow` chrome mutations across SwiftUI
/// updates and cross-monitor drags (mirrors `spec/WindowChrome.tla` and `spec/WindowDrag.tla`).
public struct WindowChromeSyncState: Equatable, Sendable {
    public private(set) var attachedWindowID: ObjectIdentifier?
    public private(set) var chromeApplied: Bool = false
    public private(set) var appliedTransparentWindow: Bool?
    public private(set) var desiredTransparentWindow: Bool = true
    public private(set) var isDragging: Bool = false
    public private(set) var draggedSinceMouseDown: Bool = false
    public private(set) var pendingChromeSync: Bool = false
    public private(set) var pendingBoundsRecovery: Bool = false

    public init() {}

    public mutating func attach(windowID: ObjectIdentifier, transparentWindow: Bool) -> WindowChromeMutationPlan {
        desiredTransparentWindow = transparentWindow
        if attachedWindowID == windowID && chromeApplied {
            return requestSync(transparentWindow: transparentWindow)
        }
        attachedWindowID = windowID
        isDragging = false
        draggedSinceMouseDown = false
        chromeApplied = true
        appliedTransparentWindow = transparentWindow
        pendingChromeSync = false
        pendingBoundsRecovery = false
        return WindowChromeMutationPlan(
            applyStructuralChrome: true,
            applyTransparency: true,
            transparentWindow: transparentWindow
        )
    }

    public mutating func detach() {
        attachedWindowID = nil
        chromeApplied = false
        appliedTransparentWindow = nil
        isDragging = false
        draggedSinceMouseDown = false
        pendingChromeSync = false
        pendingBoundsRecovery = false
    }

    public mutating func mouseDown() {
        draggedSinceMouseDown = false
    }

    public mutating func beginDrag() {
        isDragging = true
        draggedSinceMouseDown = true
    }

    /// Returns `true` when it is safe to check/recover offscreen window bounds immediately,
    /// or `false` when a drag is active (deferring recovery until `endDrag()`).
    public mutating func noteDisplayReconfiguration() -> Bool {
        if isDragging {
            pendingBoundsRecovery = true
            return false
        }
        pendingBoundsRecovery = false
        return true
    }

    public mutating func requestSync(transparentWindow: Bool) -> WindowChromeMutationPlan {
        desiredTransparentWindow = transparentWindow
        guard attachedWindowID != nil else { return .noOp }

        if isDragging {
            pendingChromeSync = (appliedTransparentWindow != transparentWindow) || !chromeApplied
            return .noOp
        }

        let needsStructural = !chromeApplied
        let needsTransparency = appliedTransparentWindow != transparentWindow
        guard needsStructural || needsTransparency else {
            pendingChromeSync = false
            return .noOp
        }

        chromeApplied = true
        appliedTransparentWindow = transparentWindow
        pendingChromeSync = false
        return WindowChromeMutationPlan(
            applyStructuralChrome: needsStructural,
            applyTransparency: needsTransparency,
            transparentWindow: transparentWindow
        )
    }

    public mutating func endDrag() -> WindowChromeMutationPlan {
        let wasDragging = isDragging
        let shouldRecoverBounds = pendingBoundsRecovery || wasDragging
        isDragging = false
        pendingBoundsRecovery = false
        guard wasDragging, attachedWindowID != nil else { return .noOp }

        let needsStructural = !chromeApplied
        let needsTransparency = appliedTransparentWindow != desiredTransparentWindow
        pendingChromeSync = false
        guard needsStructural || needsTransparency else {
            return WindowChromeMutationPlan(
                applyStructuralChrome: false,
                applyTransparency: false,
                transparentWindow: desiredTransparentWindow,
                shouldCheckBoundsRecovery: shouldRecoverBounds
            )
        }

        chromeApplied = true
        appliedTransparentWindow = desiredTransparentWindow
        return WindowChromeMutationPlan(
            applyStructuralChrome: needsStructural,
            applyTransparency: needsTransparency,
            transparentWindow: desiredTransparentWindow,
            shouldCheckBoundsRecovery: shouldRecoverBounds
        )
    }
}

public enum AppSidebarSection: String, CaseIterable, Equatable, Sendable {
    case primary = "Primary"
    case library = "Library"
    case system = "System"
}

public enum AppNavigationDestination: String, CaseIterable, Equatable, Hashable, Sendable {
    case inbox = "Inbox"
    case today = "Today"
    case people = "People"
    case notes = "Notes"
    case docs = "Docs"
    case flagged = "Flagged"
    case saved = "Saved"
    case hidden = "Hidden"
    case apps = "Apps"
    case recovery = "Recovery"

    public var section: AppSidebarSection {
        switch self {
        case .inbox, .today, .people, .notes, .docs:
            .primary
        case .flagged, .saved, .hidden:
            .library
        case .apps, .recovery:
            .system
        }
    }

    public static func destinations(in section: AppSidebarSection) -> [AppNavigationDestination] {
        allCases.filter { $0.section == section }
    }

    public static var allDestinationsAccountedFor: Bool {
        let grouped = AppSidebarSection.allCases.flatMap { destinations(in: $0) }
        return grouped.count == allCases.count && Set(grouped) == Set(allCases)
    }
}

/// Pure, platform-independent window chrome & sidebar specification matching `spec/WindowChrome.tla`.
public struct WindowChromeState: Equatable, Sendable {
    public static let maxTitlebarHeight: Double = 44
    public static let minimumSidebarLabelFontSize: Double = 14
    public static let sidebarLabelFontSize: Double = 14.5
    public static let sidebarWidth: Double = 196

    public var widthClass: AppWindowWidthClass
    public var activeDestination: AppNavigationDestination
    public var sidebarCollapsed: Bool
    public var windowOwner: AppWindowOwner
    public var toolbarOwner: AppTitlebarOwner
    public var titlebarHitTarget: AppTitlebarHitTarget
    public var hostingSizingIsolated: Bool
    public var toolbarStyle: AppTitlebarStyle
    public var brandInToolbar: Bool
    public var brandToolbarPillHidden: Bool
    public var statusInSidebarFooter: Bool
    public var appearanceInSidebarFooter: Bool
    public var statusInCompactHeader: Bool
    public var appearanceInCompactHeader: Bool
    public var statusPopoverOpen: Bool
    public var appearancePopoverOpen: Bool
    public var doubleClickAction: TitlebarDoubleClickAction
    public var zoomed: Bool
    public var minimized: Bool

    public static let production = WindowChromeState()

    public init(
        widthClass: AppWindowWidthClass = .wide,
        activeDestination: AppNavigationDestination = .inbox,
        sidebarCollapsed: Bool = false,
        windowOwner: AppWindowOwner = .appKitWindowController,
        toolbarOwner: AppTitlebarOwner = .appKitToolbar,
        titlebarHitTarget: AppTitlebarHitTarget = .nativeThemeFrame,
        hostingSizingIsolated: Bool = true,
        toolbarStyle: AppTitlebarStyle = .unifiedCompact,
        brandInToolbar: Bool = true,
        brandToolbarPillHidden: Bool = true,
        statusInSidebarFooter: Bool = true,
        appearanceInSidebarFooter: Bool = true,
        statusInCompactHeader: Bool = true,
        appearanceInCompactHeader: Bool = true,
        statusPopoverOpen: Bool = false,
        appearancePopoverOpen: Bool = false,
        doubleClickAction: TitlebarDoubleClickAction = .zoom,
        zoomed: Bool = false,
        minimized: Bool = false
    ) {
        self.widthClass = widthClass
        self.activeDestination = activeDestination
        self.sidebarCollapsed = sidebarCollapsed
        self.windowOwner = windowOwner
        self.toolbarOwner = toolbarOwner
        self.titlebarHitTarget = titlebarHitTarget
        self.hostingSizingIsolated = hostingSizingIsolated
        self.toolbarStyle = toolbarStyle
        self.brandInToolbar = brandInToolbar
        self.brandToolbarPillHidden = brandToolbarPillHidden
        self.statusInSidebarFooter = statusInSidebarFooter
        self.appearanceInSidebarFooter = appearanceInSidebarFooter
        self.statusInCompactHeader = statusInCompactHeader
        self.appearanceInCompactHeader = appearanceInCompactHeader
        self.statusPopoverOpen = statusPopoverOpen
        self.appearancePopoverOpen = appearancePopoverOpen
        self.doubleClickAction = doubleClickAction
        self.zoomed = zoomed
        self.minimized = minimized
    }

    public var usesNativeAppKitWindowDrag: Bool {
        windowOwner == .appKitWindowController
            && toolbarOwner == .appKitToolbar
            && titlebarHitTarget == .nativeThemeFrame
            && hostingSizingIsolated
    }

    public var titlebarHeight: Double {
        if toolbarOwner == .both {
            return AppTitlebarStyle.unified.nominalHeight * 2
        }
        return toolbarStyle.nominalHeight
    }

    public var isHeightBounded: Bool {
        titlebarHeight <= Self.maxTitlebarHeight
    }

    public var controlsOccluded: Bool {
        toolbarOwner == .both
    }

    public var brandVisible: Bool {
        brandInToolbar && !controlsOccluded
    }

    public var hasBrandToolbarBubble: Bool {
        !brandToolbarPillHidden
    }

    public var statusReachable: Bool {
        showsSidebar ? statusInSidebarFooter : statusInCompactHeader
    }

    public var appearanceReachable: Bool {
        showsSidebar ? appearanceInSidebarFooter : appearanceInCompactHeader
    }

    public var atMostOnePopoverOpen: Bool {
        !(statusPopoverOpen && appearancePopoverOpen)
    }

    public var showsSidebar: Bool {
        widthClass == .wide && !sidebarCollapsed
    }

    public var showsCompactPicker: Bool {
        !showsSidebar
    }

    /// The active section is indicated by the LHS sidebar (wide) or the View picker (compact),
    /// never repeated as a separate section heading inside the main panel.
    public var showsMainPanelModeHeading: Bool {
        false
    }

    public var activeModeAlwaysIndicated: Bool {
        showsSidebar || showsCompactPicker
    }

    public var hasDuplicateModeHeading: Bool {
        showsSidebar && showsMainPanelModeHeading
    }

    public mutating func resize(windowWidth: Double) {
        widthClass = AppWindowWidthClass(windowWidth: windowWidth)
    }

    public mutating func selectDestination(_ destination: AppNavigationDestination) {
        activeDestination = destination
    }

    public mutating func toggleSidebar() {
        sidebarCollapsed.toggle()
    }

    public mutating func toggleStatusPopover() {
        guard statusReachable else { return }
        statusPopoverOpen.toggle()
        if statusPopoverOpen {
            appearancePopoverOpen = false
        }
    }

    public mutating func toggleAppearancePopover() {
        guard appearanceReachable else { return }
        appearancePopoverOpen.toggle()
        if appearancePopoverOpen {
            statusPopoverOpen = false
        }
    }

    public mutating func doubleClickTitlebar(hitInteractiveControl: Bool) {
        guard !controlsOccluded, !minimized, !hitInteractiveControl else { return }
        switch doubleClickAction {
        case .zoom:
            zoomed.toggle()
        case .minimize:
            minimized = true
        case .none:
            break
        }
    }
}

/// Pure, platform-independent state machine for dismissing and reopening the RHS
/// info/detail inspector pane (issue #149).
public struct InspectorPaneState: Equatable, Sendable {
    public var isDismissed: Bool
    public var lastInspectedIDs: Set<Int64>

    public init(isDismissed: Bool = false, lastInspectedIDs: Set<Int64> = []) {
        self.isDismissed = isDismissed
        self.lastInspectedIDs = lastInspectedIDs
    }

    public func isVisible(isPeopleMode: Bool, currentSelection: Set<Int64>) -> Bool {
        guard !isDismissed else { return false }
        return isPeopleMode || !currentSelection.isEmpty
    }

    @discardableResult
    public mutating func dismiss(isPeopleMode: Bool, currentSelection: Set<Int64>) -> Set<Int64> {
        if !currentSelection.isEmpty {
            lastInspectedIDs = currentSelection
        }
        isDismissed = true
        return isPeopleMode ? currentSelection : []
    }

    @discardableResult
    public mutating func toggle(
        isPeopleMode: Bool,
        currentSelection: Set<Int64>,
        visibleIDs: [Int64]
    ) -> Set<Int64> {
        if isVisible(isPeopleMode: isPeopleMode, currentSelection: currentSelection) {
            return dismiss(isPeopleMode: isPeopleMode, currentSelection: currentSelection)
        }
        if isPeopleMode {
            isDismissed = false
            return currentSelection
        }
        if !currentSelection.isEmpty {
            isDismissed = false
            lastInspectedIDs = currentSelection
            return currentSelection
        }
        let visibleSet = Set(visibleIDs)
        let restored = lastInspectedIDs.intersection(visibleSet)
        if !restored.isEmpty {
            isDismissed = false
            lastInspectedIDs = restored
            return restored
        }
        if let first = visibleIDs.first {
            isDismissed = false
            lastInspectedIDs = [first]
            return [first]
        }
        isDismissed = false
        return []
    }

    public mutating func noteSelectionChanged(_ selection: Set<Int64>) {
        if !selection.isEmpty {
            isDismissed = false
            lastInspectedIDs = selection
        }
    }

    public mutating func resetForModeChange() {
        isDismissed = false
        lastInspectedIDs = []
    }
}
