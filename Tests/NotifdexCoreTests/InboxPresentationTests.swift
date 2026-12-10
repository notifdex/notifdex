import XCTest
@testable import NotifdexCore

final class InboxPresentationTests: XCTestCase {
    func testRecentAndGroupedLayoutsKeepTheSameFilteredRows() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)
        for (index, app) in ["Gmail", "Twitter", "Messages", "X"].enumerated() {
            try store.record(Observation(sourceID: "fixture", sourceEventID: String(index),
                                         capturedAt: Double(index + 2),
                                         description: "\(app), Example, Sample, from iPhone",
                                         title: "Example", body: "Sample"), runID: run)
        }
        let rows = try store.inbox(InboxQuery(search: "Sample"))
        var layout = InboxPresentation()
        XCTAssertEqual(layout.sections(for: rows).flatMap(\.rows).map(\.id), rows.map(\.id))
        layout.order = .byApp
        XCTAssertEqual(layout.sections(for: rows).compactMap(\.app), ["Gmail", "Messages", "X"])
        let xRows = rows.filter { $0.app == "X" }.map(\.id)
        XCTAssertEqual(layout.sections(for: rows).last?.rows.map(\.id), xRows)

        let olderFirst = try store.inbox(InboxQuery(search: "Sample", order: .oldestFirst))
        XCTAssertEqual(layout.sections(for: olderFirst).last?.rows.map(\.id), Array(xRows.reversed()))

        layout.toggle("X")
        let collapsed = try XCTUnwrap(layout.sections(for: rows).last)
        XCTAssertFalse(collapsed.expanded)
        XCTAssertEqual(collapsed.rows.map(\.id), xRows)
        layout.order = .recent
        XCTAssertTrue(layout.sections(for: rows)[0].expanded)
        XCTAssertEqual(layout.sections(for: rows)[0].rows.map(\.id), rows.map(\.id))
        layout.order = .byApp
        XCTAssertEqual(layout.sections(for: rows).last?.expanded, false)
        layout.toggle("X")
        XCTAssertEqual(layout.sections(for: rows).last?.expanded, true)
    }

    func testDisclosureAccessibilityReportsAppNameStateAndCount() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)
        try store.record(Observation(sourceID: "fixture", sourceEventID: "1", capturedAt: 2,
                                     description: "Messages, Alice, Ping, from iPhone",
                                     title: "Alice", body: "Ping"), runID: run)
        try store.record(Observation(sourceID: "fixture", sourceEventID: "2", capturedAt: 3,
                                     description: "X, Bob, First, from iPhone",
                                     title: "Bob", body: "First"), runID: run)
        try store.record(Observation(sourceID: "fixture", sourceEventID: "3", capturedAt: 4,
                                     description: "X, Carol, Second, from iPhone",
                                     title: "Carol", body: "Second"), runID: run)

        let rows = try store.inbox(InboxQuery())
        var layout = InboxPresentation(order: .byApp)

        let expandedSections = layout.sections(for: rows)
        let messages = try XCTUnwrap(expandedSections.first { $0.app == "Messages" })
        XCTAssertEqual(messages.disclosureAccessibilityLabel, "Messages")
        XCTAssertEqual(messages.disclosureAccessibilityValue, "Expanded, 1 alert")
        XCTAssertEqual(messages.disclosureAccessibilityHint, "Collapses Messages alerts")

        let xExpanded = try XCTUnwrap(expandedSections.first { $0.app == "X" })
        XCTAssertEqual(xExpanded.disclosureAccessibilityLabel, "X")
        XCTAssertEqual(xExpanded.disclosureAccessibilityValue, "Expanded, 2 alerts")
        XCTAssertEqual(xExpanded.disclosureAccessibilityHint, "Collapses X alerts")

        layout.toggle("X")
        let xCollapsed = try XCTUnwrap(layout.sections(for: rows).first { $0.app == "X" })
        XCTAssertEqual(xCollapsed.disclosureAccessibilityLabel, "X")
        XCTAssertEqual(xCollapsed.disclosureAccessibilityValue, "Collapsed, 2 alerts")
        XCTAssertEqual(xCollapsed.disclosureAccessibilityHint, "Expands X alerts")
    }

    func testRapidTogglesAndLiveArrivalsPreserveCollapsedState() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)
        try store.record(Observation(sourceID: "fixture", sourceEventID: "1", capturedAt: 2,
                                     description: "Messages, Alice, Hello, from iPhone",
                                     title: "Alice", body: "Hello"), runID: run)
        try store.record(Observation(sourceID: "fixture", sourceEventID: "2", capturedAt: 3,
                                     description: "X, Bob, Update, from iPhone",
                                     title: "Bob", body: "Update"), runID: run)

        var layout = InboxPresentation(order: .byApp)
        // Rapid odd number of toggles leaves Messages collapsed.
        for _ in 0..<5 { layout.toggle("Messages") }
        XCTAssertFalse(layout.isExpanded("Messages"))
        XCTAssertTrue(layout.isExpanded("X"))

        // Rapid even number of toggles leaves X expanded.
        for _ in 0..<4 { layout.toggle("X") }
        XCTAssertTrue(layout.isExpanded("X"))

        // New alerts arrive in both the collapsed app and a brand-new app.
        try store.record(Observation(sourceID: "fixture", sourceEventID: "3", capturedAt: 4,
                                     description: "Messages, Alice, Follow-up, from iPhone",
                                     title: "Alice", body: "Follow-up"), runID: run)
        try store.record(Observation(sourceID: "fixture", sourceEventID: "4", capturedAt: 5,
                                     description: "WhatsApp, Dana, Hey, from iPhone",
                                     title: "Dana", body: "Hey"), runID: run)

        let updatedRows = try store.inbox(InboxQuery())
        let sections = layout.sections(for: updatedRows)
        let messages = try XCTUnwrap(sections.first { $0.app == "Messages" })
        let whatsApp = try XCTUnwrap(sections.first { $0.app == "WhatsApp" })
        XCTAssertFalse(messages.expanded)
        XCTAssertEqual(messages.rows.count, 2)
        XCTAssertTrue(whatsApp.expanded)
        XCTAssertEqual(whatsApp.rows.count, 1)

        // Switching to Recent and back to By App preserves collapsed state.
        layout.order = .recent
        XCTAssertTrue(layout.isExpanded("Messages"))
        layout.order = .byApp
        XCTAssertFalse(layout.isExpanded("Messages"))
        XCTAssertTrue(layout.isExpanded("WhatsApp"))
    }

    func testLinkedPersonDisplayNameIsConsistentRegardlessOfTitleMatch() {
        func makeEntry(title: String, personID: String?, personName: String) -> InboxEntry {
            InboxEntry(
                id: 1,
                app: "Messages",
                title: title,
                subtitle: "",
                body: "Hello",
                capturedAt: 100,
                saved: false,
                dueAt: nil,
                done: false,
                personID: personID,
                personName: personName,
                subject: "",
                individuallyHidden: false,
                titleFiltered: false,
                bodyFiltered: false,
                isRead: false,
                isFlagged: false,
                personRuleID: nil
            )
        }

        // Exact title match still returns the linked person's name.
        let exactMatch = makeEntry(title: "Alex Chen", personID: "p-1", personName: "Alex Chen")
        XCTAssertEqual(exactMatch.linkedPersonDisplayName, "Alex Chen")

        // Case-insensitive title match still returns the linked person's name.
        let caseMatch = makeEntry(title: "alex chen", personID: "p-1", personName: "Alex Chen")
        XCTAssertEqual(caseMatch.linkedPersonDisplayName, "Alex Chen")

        // Handle / phone number title returns the same linked person's name.
        let handleTitle = makeEntry(title: "+1 (555) 123-4567", personID: "p-1", personName: "Alex Chen")
        XCTAssertEqual(handleTitle.linkedPersonDisplayName, "Alex Chen")

        // Leading/trailing whitespace is trimmed.
        let paddedName = makeEntry(title: "@alexchen", personID: "p-1", personName: "  Alex Chen  ")
        XCTAssertEqual(paddedName.linkedPersonDisplayName, "Alex Chen")

        // Unlinked or blank-name entries return nil.
        let unlinked = makeEntry(title: "Alex Chen", personID: nil, personName: "Alex Chen")
        XCTAssertNil(unlinked.linkedPersonDisplayName)

        let blankName = makeEntry(title: "Alex Chen", personID: "p-1", personName: "   ")
        XCTAssertNil(blankName.linkedPersonDisplayName)
    }
}
