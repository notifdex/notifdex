#if os(macOS)
import AppKit
import XCTest
@testable import NotifdexMac

@MainActor
final class TitlebarHitTestingTests: XCTestCase {
    private final class MockBrandTitlebarView: NSView, TitlebarDragPassThroughView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private final class MockToolbarDelegate: NSObject, NSToolbarDelegate {
        let sidebarID = NSToolbarItem.Identifier("test.toolbar.sidebar")
        let brandID = NSToolbarItem.Identifier("test.toolbar.brand")
        let inspectorID = NSToolbarItem.Identifier("test.toolbar.inspector")

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [sidebarID, brandID, .flexibleSpace, inspectorID]
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            toolbarDefaultItemIdentifiers(toolbar)
        }

        func toolbar(
            _ toolbar: NSToolbar,
            itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
            willBeInsertedIntoToolbar flag: Bool
        ) -> NSToolbarItem? {
            if itemIdentifier == sidebarID {
                let item = NSToolbarItem(itemIdentifier: itemIdentifier)
                item.isBordered = true
                item.isNavigational = true
                item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle Sidebar")
                return item
            }
            if itemIdentifier == inspectorID {
                let item = NSToolbarItem(itemIdentifier: itemIdentifier)
                item.isBordered = true
                item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Toggle Inspector")
                return item
            }
            if itemIdentifier == brandID {
                let item = NSToolbarItem(itemIdentifier: itemIdentifier)
                item.isBordered = false
                item.isNavigational = true
                let container = MockBrandTitlebarView(frame: NSRect(x: 0, y: 0, width: 96, height: 24))
                let label = NSTextField(labelWithString: "Notifdex")
                label.frame = NSRect(x: 4, y: 2, width: 88, height: 20)
                container.addSubview(label)
                item.view = container
                return item
            }
            return nil
        }
    }

    func testToolbarItemViewerWrapperClassifiesButtonsInteractiveAndPassThroughDraggable() {
        // Mirrors macOS 26/27 AppKit where NSThemeFrame.hitTest(_:) returns a non-NSControl
        // NSToolbarItemViewer whose child is NSToolbarButton (NSButton).
        let buttonViewer = NSView(frame: NSRect(x: 0, y: 0, width: 44, height: 40))
        let button = NSButton(frame: NSRect(x: 6, y: 8, width: 32, height: 24))
        buttonViewer.addSubview(button)
        XCTAssertTrue(TitlebarHitTesting.isInteractiveControl(buttonViewer))
        XCTAssertTrue(TitlebarHitTesting.isInteractiveControl(button))

        // Direct child view inside an NSControl (e.g. _NSCoreHostingView inside traffic light).
        let nestedInsideControl = NSView(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
        button.addSubview(nestedInsideControl)
        XCTAssertTrue(TitlebarHitTesting.isInteractiveControl(nestedInsideControl))

        // Brand mark wrapped in a TitlebarDragPassThroughView with a static NSTextField stays draggable.
        let brandViewer = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        let brandContainer = MockBrandTitlebarView(frame: NSRect(x: 0, y: 8, width: 96, height: 24))
        let brandLabel = NSTextField(labelWithString: "Notifdex")
        brandContainer.addSubview(brandLabel)
        brandViewer.addSubview(brandContainer)
        XCTAssertFalse(TitlebarHitTesting.isInteractiveControl(brandViewer))

        // Empty flexible-space viewer stays draggable.
        let emptyViewer = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        let spacer = NSView(frame: emptyViewer.bounds)
        emptyViewer.addSubview(spacer)
        XCTAssertFalse(TitlebarHitTesting.isInteractiveControl(emptyViewer))
        XCTAssertFalse(TitlebarHitTesting.isInteractiveControl(nil))
    }

    func testBorderedToolbarButtonsAreClassifiedAsInteractiveWhileBrandAndEmptySpaceRemainDraggable() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.toolbarStyle = .unifiedCompact
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden

        let delegate = MockToolbarDelegate()
        let toolbar = NSToolbar(identifier: "TitlebarHitTestingTestToolbar")
        toolbar.delegate = delegate
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.layoutIfNeeded()

        guard let themeFrame = window.contentView?.superview else {
            return XCTFail("Expected NSThemeFrame superview")
        }

        func findViews(in root: NSView, matching predicate: (NSView) -> Bool) -> [NSView] {
            var result: [NSView] = predicate(root) ? [root] : []
            for subview in root.subviews {
                result.append(contentsOf: findViews(in: subview, matching: predicate))
            }
            return result
        }

        let toolbarButtons = findViews(in: themeFrame) { $0 is NSButton && $0.frame.width >= 24 }
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }

        // On headless CI runners without an active WindowServer display, AppKit may defer
        // realizing NSToolbarButton subviews; run live hitTest checks whenever realized.
        if let firstButton = toolbarButtons.first, let lastButton = toolbarButtons.last, toolbarButtons.count >= 2 {
            for button in [firstButton, lastButton] {
                let rect = button.convert(button.bounds, to: nil)
                let center = NSPoint(x: rect.midX, y: rect.midY)
                let hitView = themeFrame.hitTest(center)
                XCTAssertTrue(
                    TitlebarHitTesting.isInteractiveControl(hitView),
                    "Toolbar button at \(center) hit \(String(describing: hitView)) and must not be swallowed by titlebar drag"
                )
            }
        }

        if let brandView = findViews(in: themeFrame, matching: { $0 is MockBrandTitlebarView }).first {
            let rect = brandView.convert(brandView.bounds, to: nil)
            let hitView = themeFrame.hitTest(NSPoint(x: rect.midX, y: rect.midY))
            XCTAssertFalse(
                TitlebarHitTesting.isInteractiveControl(hitView),
                "Brand mark must remain draggable"
            )
        }

        let emptyCenter = NSPoint(x: window.frame.width / 2, y: window.contentLayoutRect.maxY + 18)
        let emptyHit = themeFrame.hitTest(emptyCenter)
        XCTAssertFalse(
            TitlebarHitTesting.isInteractiveControl(emptyHit),
            "Empty titlebar space must remain draggable"
        )
    }
}
#endif
