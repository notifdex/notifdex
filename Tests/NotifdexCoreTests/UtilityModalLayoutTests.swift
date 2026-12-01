import XCTest
@testable import NotifdexCore

final class UtilityModalLayoutTests: XCTestCase {
    func testPreferredWidthsStayWithinCompactModalBand() {
        for kind in UtilityModalKind.allCases {
            XCTAssertGreaterThanOrEqual(kind.preferredWidth, 440, "\(kind.title) should be at least 440pt wide")
            XCTAssertLessThanOrEqual(kind.preferredWidth, 560, "\(kind.title) should be at most 560pt wide")
        }
        XCTAssertLessThan(UtilityModalKind.apps.preferredWidth, UtilityModalKind.recovery.preferredWidth)
    }

    func testWideWindowUsesPreferredCompactWidthInsteadOfFullWidth() {
        let apps = UtilityModalGeometry.resolve(for: .apps, containerWidth: 1440, containerHeight: 900)
        XCTAssertEqual(apps.width, 460)
        XCTAssertEqual(apps.maxHeight, 540)
        XCTAssertEqual(apps.cornerRadius, 20)

        let recovery = UtilityModalGeometry.resolve(for: .recovery, containerWidth: 1440, containerHeight: 900)
        XCTAssertEqual(recovery.width, 540)
        XCTAssertEqual(recovery.maxHeight, 680)
        XCTAssertEqual(recovery.cornerRadius, 20)
    }

    func testNarrowWindowClampsWidthAndHeightWithinInsets() {
        let apps = UtilityModalGeometry.resolve(for: .apps, containerWidth: 420, containerHeight: 500)
        XCTAssertEqual(apps.width, 372)
        XCTAssertEqual(apps.maxHeight, 428)

        let recovery = UtilityModalGeometry.resolve(for: .recovery, containerWidth: 480, containerHeight: 600)
        XCTAssertEqual(recovery.width, 432)
        XCTAssertEqual(recovery.maxHeight, 528)
    }

    func testTinyWindowNeverCollapsesBelowReadableFloor() {
        let apps = UtilityModalGeometry.resolve(for: .apps, containerWidth: 260, containerHeight: 240)
        XCTAssertEqual(apps.width, 240)
        XCTAssertEqual(apps.maxHeight, 220)
    }

    func testPresentationStateEnforcesAtMostOneFloatingSurfaceAndMutualExclusion() {
        var state = UtilityModalPresentationState()
        XCTAssertEqual(state.openFloatingSurfaceCount, 0)

        state.toggleStatusPopover()
        XCTAssertTrue(state.statusPopoverOpen)
        XCTAssertEqual(state.openFloatingSurfaceCount, 1)

        // Opening Apps modal must close status popover.
        state.openModal(.apps)
        XCTAssertEqual(state.activeModal, .apps)
        XCTAssertFalse(state.statusPopoverOpen)
        XCTAssertFalse(state.appearancePopoverOpen)
        XCTAssertEqual(state.openFloatingSurfaceCount, 1)

        // Toggling Appearance popover must dismiss active modal.
        state.toggleAppearancePopover()
        XCTAssertNil(state.activeModal)
        XCTAssertTrue(state.appearancePopoverOpen)
        XCTAssertEqual(state.openFloatingSurfaceCount, 1)

        // Toggling Recovery opens Recovery and closes Appearance popover.
        state.toggleModal(.recovery)
        XCTAssertEqual(state.activeModal, .recovery)
        XCTAssertFalse(state.appearancePopoverOpen)
        XCTAssertEqual(state.openFloatingSurfaceCount, 1)

        // Toggling Recovery again dismisses it cleanly.
        state.toggleModal(.recovery)
        XCTAssertNil(state.activeModal)
        XCTAssertEqual(state.openFloatingSurfaceCount, 0)
    }

    func testStorageCleanupSheetNeverOutlivesRecoveryModal() {
        var state = UtilityModalPresentationState()

        // Cannot open storage cleanup sheet outside Recovery.
        state.openStorageCleanupSheet()
        XCTAssertFalse(state.storageCleanupSheetOpen)

        state.openModal(.apps)
        state.openStorageCleanupSheet()
        XCTAssertFalse(state.storageCleanupSheetOpen)

        // Can open inside Recovery; switching to Apps or dismissing closes it.
        state.openModal(.recovery)
        state.openStorageCleanupSheet()
        XCTAssertTrue(state.storageCleanupSheetOpen)

        state.openModal(.apps)
        XCTAssertEqual(state.activeModal, .apps)
        XCTAssertFalse(state.storageCleanupSheetOpen)

        // Opening again in Recovery, then opening status popover dismisses both.
        state.openModal(.recovery)
        state.openStorageCleanupSheet()
        XCTAssertTrue(state.storageCleanupSheetOpen)

        state.toggleStatusPopover()
        XCTAssertNil(state.activeModal)
        XCTAssertFalse(state.storageCleanupSheetOpen)
        XCTAssertTrue(state.statusPopoverOpen)
    }
}
