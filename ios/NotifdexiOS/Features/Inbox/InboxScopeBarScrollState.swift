import SwiftUI

struct InboxScrollMetrics: Equatable, Sendable {
    let offsetY: CGFloat
    let contentHeight: CGFloat
    let containerHeight: CGFloat

    var scrollableDistance: CGFloat {
        max(0, contentHeight - containerHeight)
    }

    init(offsetY: CGFloat, contentHeight: CGFloat, containerHeight: CGFloat) {
        self.offsetY = offsetY
        self.contentHeight = contentHeight
        self.containerHeight = containerHeight
    }

    init(geometry: ScrollGeometry) {
        let normalizedOffset = geometry.contentOffset.y + geometry.contentInsets.top
        let viewportHeight = max(
            0,
            geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
        )
        self.offsetY = normalizedOffset
        self.contentHeight = geometry.contentSize.height
        self.containerHeight = viewportHeight
    }
}

struct InboxScopeBarScrollState: Equatable, Sendable {
    static let topRevealThreshold: CGFloat = 12
    static let collapseOffsetThreshold: CGFloat = 36
    static let collapseTravelThreshold: CGFloat = 24
    static let revealTravelThreshold: CGFloat = 20
    static let minScrollableDistanceToCollapse: CGFloat = 120
    static let bottomBounceGuard: CGFloat = 4

    private(set) var isCollapsed = false
    private var lastOffsetY: CGFloat?
    private var directionAnchorY: CGFloat?
    private var lastDirection: ScrollDirection = .none
    private var lastContainerHeight: CGFloat?

    private enum ScrollDirection: Equatable, Sendable {
        case none
        case down
        case up
    }

    mutating func reveal() {
        isCollapsed = false
        lastOffsetY = nil
        directionAnchorY = nil
        lastDirection = .none
    }

    mutating func update(with metrics: InboxScrollMetrics) {
        let offsetY = metrics.offsetY
        let scrollableDistance = metrics.scrollableDistance

        // Non-scrollable or empty lists always keep the scope bar visible.
        if metrics.contentHeight <= 0 || scrollableDistance <= 1 {
            isCollapsed = false
            lastOffsetY = offsetY
            directionAnchorY = offsetY
            lastDirection = .none
            lastContainerHeight = metrics.containerHeight
            return
        }

        // At or above the top (including pull-to-refresh / top rubber-band bounce), always reveal.
        if offsetY <= Self.topRevealThreshold {
            isCollapsed = false
            lastOffsetY = offsetY
            directionAnchorY = max(0, offsetY)
            lastDirection = .none
            lastContainerHeight = metrics.containerHeight
            return
        }

        // First observation or container height change (e.g., scope bar collapse/expand resize,
        // keyboard, or rotation): re-anchor without interpreting layout-shift offset adjustments
        // as user scroll gestures.
        guard let previousOffsetY = lastOffsetY,
              let previousContainerHeight = lastContainerHeight,
              abs(metrics.containerHeight - previousContainerHeight) <= 0.5 else {
            lastOffsetY = offsetY
            directionAnchorY = offsetY
            lastDirection = .none
            lastContainerHeight = metrics.containerHeight
            return
        }

        let delta = offsetY - previousOffsetY
        lastOffsetY = offsetY
        lastContainerHeight = metrics.containerHeight

        if abs(delta) < 0.5 {
            return
        }

        if delta > 0 {
            if lastDirection != .down {
                lastDirection = .down
                directionAnchorY = previousOffsetY
            }
            let anchor = directionAnchorY ?? previousOffsetY
            if !isCollapsed,
               scrollableDistance >= Self.minScrollableDistanceToCollapse,
               offsetY >= Self.collapseOffsetThreshold,
               (offsetY - anchor) >= Self.collapseTravelThreshold {
                isCollapsed = true
                directionAnchorY = offsetY
            }
        } else {
            // Ignore upward bounce-back from bottom overscroll.
            let inBottomOverscroll = previousOffsetY > scrollableDistance
                || offsetY >= scrollableDistance - Self.bottomBounceGuard
            if inBottomOverscroll {
                directionAnchorY = offsetY
                return
            }

            if lastDirection != .up {
                lastDirection = .up
                directionAnchorY = previousOffsetY
            }
            let anchor = directionAnchorY ?? previousOffsetY
            if isCollapsed, (anchor - offsetY) >= Self.revealTravelThreshold {
                isCollapsed = false
                directionAnchorY = offsetY
            }
        }
    }
}

/// Non-observing holder so scroll-tick bookkeeping never triggers 60/120Hz SwiftUI body invalidations;
/// `InboxScreen` only updates `@State private var isScopeBarCollapsed` when `isCollapsed` actually flips.
@MainActor
final class InboxScopeBarScrollDriver {
    private var state = InboxScopeBarScrollState()

    var isCollapsed: Bool {
        state.isCollapsed
    }

    func update(with metrics: InboxScrollMetrics) -> Bool {
        state.update(with: metrics)
        return state.isCollapsed
    }

    func reveal() {
        state.reveal()
    }
}
