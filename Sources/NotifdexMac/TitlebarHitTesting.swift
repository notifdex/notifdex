#if os(macOS)
import AppKit

/// Protocol implemented by custom titlebar views (such as the brand wordmark) that
/// intentionally pass mouse events through for window dragging and double-click zoom.
@MainActor
public protocol TitlebarDragPassThroughView: AnyObject {}

/// Pure AppKit hit-test classification for `AppCenterWindow`'s custom titlebar drag
/// interceptor so interactive toolbar controls (`NSControl`, including bordered
/// `NSToolbarItem` buttons wrapped in `NSToolbarItemViewer` on macOS 26/27) are never
/// swallowed by titlebar drag tracking.
@MainActor
public enum TitlebarHitTesting {
    public static func isInteractiveControl(_ view: NSView?) -> Bool {
        guard let view else { return false }
        var cursor: NSView? = view
        while let current = cursor {
            if current is NSControl {
                return true
            }
            cursor = current.superview
        }
        // On macOS 26/27 AppKit, NSThemeFrame.hitTest(_:) on a bordered NSToolbarItem
        // returns NSToolbarItemViewer (not an NSControl) whose subview is NSToolbarButton.
        return view.subviews.contains { isInteractiveControlDescendant($0) }
    }

    private static func isInteractiveControlDescendant(_ view: NSView) -> Bool {
        if view is TitlebarDragPassThroughView { return false }
        if let textField = view as? NSTextField {
            return textField.isEditable || textField.isSelectable
        }
        if view is NSControl { return true }
        return view.subviews.contains { isInteractiveControlDescendant($0) }
    }
}
#endif
