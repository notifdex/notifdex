#if os(macOS)
import AppKit

/// Protocol implemented by custom titlebar views (such as the brand wordmark) that
/// intentionally pass mouse events through for window dragging and double-click zoom.
@MainActor
public protocol TitlebarDragPassThroughView: AnyObject {}

/// Pure AppKit hit-test classification for `AppCenterWindow`'s custom titlebar drag
/// interceptor so interactive toolbar controls (`NSControl`, including bordered
/// `NSToolbarItem` buttons wrapped in `NSToolbarItemViewer` on macOS 26/27) are never
/// swallowed by titlebar drag tracking, while empty titlebar space inside container views
/// (`NSTitlebarView`, `NSToolbarView`, `NSThemeFrame`) remains draggable across all macOS versions.
@MainActor
public enum TitlebarHitTesting {
    public static func isInteractiveControl(
        _ view: NSView?,
        atWindowPoint windowPoint: NSPoint? = nil
    ) -> Bool {
        guard let view else { return false }
        var cursor: NSView? = view
        while let current = cursor {
            if current is TitlebarDragPassThroughView {
                return false
            }
            if let textField = current as? NSTextField {
                if textField.isEditable || textField.isSelectable {
                    return true
                }
            } else if current is NSControl {
                return true
            }
            cursor = current.superview
        }

        // On macOS 26/27 AppKit, NSThemeFrame.hitTest(_:) on a bordered NSToolbarItem
        // returns NSToolbarItemViewer (not an NSControl) whose subview is NSToolbarButton.
        if isToolbarItemViewer(view) {
            return view.subviews.contains { isInteractiveControlDescendant($0) }
        }

        // For container views (e.g. NSTitlebarView / NSToolbarView / NSThemeFrame), only
        // classify as interactive if the click point actually falls inside a visible
        // interactive control subview—never because an NSButton exists elsewhere in the bar.
        guard let windowPoint else { return false }
        let localPoint = view.window != nil ? view.convert(windowPoint, from: nil) : windowPoint
        return containsInteractiveControl(at: localPoint, in: view)
    }

    private static func isToolbarItemViewer(_ view: NSView) -> Bool {
        NSStringFromClass(type(of: view)).contains("ToolbarItemViewer")
    }

    private static func containsInteractiveControl(at pointInView: NSPoint, in view: NSView) -> Bool {
        guard !view.isHidden, view.alphaValue > 0 else { return false }
        for subview in view.subviews {
            guard !subview.isHidden, subview.alphaValue > 0 else { continue }
            if subview is TitlebarDragPassThroughView { continue }
            let pointInSubview = subview.convert(pointInView, from: view)
            guard subview.bounds.contains(pointInSubview) else { continue }
            if let textField = subview as? NSTextField {
                if textField.isEditable || textField.isSelectable {
                    return true
                }
            } else if subview is NSControl {
                return true
            }
            if containsInteractiveControl(at: pointInSubview, in: subview) {
                return true
            }
        }
        return false
    }

    private static func isInteractiveControlDescendant(_ view: NSView) -> Bool {
        guard !view.isHidden, view.alphaValue > 0 else { return false }
        if view is TitlebarDragPassThroughView { return false }
        if let textField = view as? NSTextField {
            return textField.isEditable || textField.isSelectable
        }
        if view is NSControl { return true }
        return view.subviews.contains { isInteractiveControlDescendant($0) }
    }
}
#endif
