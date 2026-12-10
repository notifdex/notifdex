import XCTest
@testable import NotifdexCore

final class KeyboardShortcutsCatalogTests: XCTestCase {
    func testSectionsAndItemsAreNonEmptyAndWellFormed() {
        let sections = KeyboardShortcutsCatalog.sections
        XCTAssertEqual(sections.map(\.id), [
            "navigation-window",
            "inbox-triage",
            "modals-dialogs",
        ])

        for section in sections {
            XCTAssertFalse(section.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(section.shortcuts.isEmpty, "Section \(section.id) should have shortcuts")
            for item in section.shortcuts {
                XCTAssertFalse(item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertFalse(item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertFalse(item.keycaps.isEmpty, "Shortcut \(item.id) must declare keycaps")
                for cap in item.keycaps {
                    XCTAssertFalse(cap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    func testAllShortcutIDsAreUnique() {
        let allIDs = KeyboardShortcutsCatalog.allShortcuts.map(\.id)
        XCTAssertEqual(allIDs.count, Set(allIDs).count, "Shortcut IDs must be unique")
    }

    func testNoDuplicateConflictingBindingsWithinSameScope() {
        let conflicts = KeyboardShortcutsCatalog.conflictingBindings()
        XCTAssertTrue(
            conflicts.isEmpty,
            "Found conflicting keyboard shortcut bindings: \(conflicts)"
        )
    }

    func testCatalogIncludesAuditedMacOSShortcuts() {
        let byID = Dictionary(uniqueKeysWithValues: KeyboardShortcutsCatalog.allShortcuts.map { ($0.id, $0) })

        XCTAssertEqual(byID["toggle-sidebar"]?.keycaps, ["⌃", "⌘", "S"])
        XCTAssertEqual(byID["toggle-inspector"]?.keycaps, ["⌥", "⌘", "I"])
        XCTAssertEqual(byID["open-settings"]?.keycaps, ["⌘", ","])
        XCTAssertEqual(byID["close-window"]?.keycaps, ["⌘", "W"])
        XCTAssertEqual(byID["quit-app"]?.keycaps, ["⌘", "Q"])
        XCTAssertEqual(byID["show-shortcuts"]?.keycaps, ["⌘", "/"])

        XCTAssertEqual(byID["toggle-read"]?.keycaps, ["⇧", "⌘", "U"])
        XCTAssertEqual(byID["select-all"]?.keycaps, ["⌘", "A"])
        XCTAssertEqual(byID["toggle-selection"]?.keycaps, ["⌘", "Click"])
        XCTAssertEqual(byID["range-selection"]?.keycaps, ["⇧", "Click"])
        XCTAssertEqual(byID["clear-selection"]?.keycaps, ["Esc"])

        XCTAssertEqual(byID["dismiss-modal"]?.keycaps, ["Esc"])
        XCTAssertEqual(byID["confirm-dialog"]?.keycaps, ["Return"])
    }

    func testConflictDetectorCatchesDuplicateBindingsInSameScope() {
        let sample = [
            KeyboardShortcutItem(
                id: "first",
                title: "First",
                keycaps: ["⌘", "K"],
                scope: .global
            ),
            KeyboardShortcutItem(
                id: "second",
                title: "Second",
                keycaps: ["⌘", "k"],
                scope: .global
            ),
        ]
        XCTAssertEqual(
            KeyboardShortcutsCatalog.conflictingBindings(in: sample),
            ["global:⌘+k"]
        )
    }

    func testSameKeyInDifferentScopesIsAllowed() {
        let sample = [
            KeyboardShortcutItem(
                id: "inbox-esc",
                title: "Clear selection",
                keycaps: ["Esc"],
                scope: .inbox
            ),
            KeyboardShortcutItem(
                id: "modal-esc",
                title: "Close modal",
                keycaps: ["Esc"],
                scope: .modal
            ),
        ]
        XCTAssertTrue(KeyboardShortcutsCatalog.conflictingBindings(in: sample).isEmpty)
    }
}
