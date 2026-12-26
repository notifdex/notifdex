import XCTest
@testable import NotifdexCore

final class UtilityModalLayoutTests: XCTestCase {
    func testPreferredWidthsStayWithinModalBand() {
        XCTAssertEqual(UtilityModalKind.apps.preferredWidth, 460)
        XCTAssertEqual(UtilityModalKind.settings.preferredWidth, 720)
        XCTAssertLessThan(UtilityModalKind.apps.preferredWidth, UtilityModalKind.settings.preferredWidth)
        XCTAssertFalse(UtilityModalKind.apps.usesFixedHeight)
        XCTAssertTrue(UtilityModalKind.settings.usesFixedHeight)
    }

    func testWideWindowUsesPreferredWidthAndFixedHeightForSettings() {
        let apps = UtilityModalGeometry.resolve(for: .apps, containerWidth: 1440, containerHeight: 900)
        XCTAssertEqual(apps.width, 460)
        XCTAssertEqual(apps.maxHeight, 540)
        XCTAssertNil(apps.fixedHeight)
        XCTAssertNil(apps.sidebarWidth)
        XCTAssertEqual(apps.cornerRadius, 20)

        let settings = UtilityModalGeometry.resolve(for: .settings, containerWidth: 1440, containerHeight: 900)
        XCTAssertEqual(settings.width, 720)
        XCTAssertEqual(settings.maxHeight, 560)
        XCTAssertEqual(settings.fixedHeight, 560)
        XCTAssertEqual(settings.sidebarWidth, 148)
        XCTAssertEqual(settings.cornerRadius, 20)
    }

    func testNarrowWindowClampsWidthHeightAndCollapsesSettingsSidebar() {
        let apps = UtilityModalGeometry.resolve(for: .apps, containerWidth: 420, containerHeight: 500)
        XCTAssertEqual(apps.width, 372)
        XCTAssertEqual(apps.maxHeight, 428)
        XCTAssertNil(apps.fixedHeight)
        XCTAssertNil(apps.sidebarWidth)

        let settings = UtilityModalGeometry.resolve(for: .settings, containerWidth: 480, containerHeight: 600)
        XCTAssertEqual(settings.width, 432)
        XCTAssertEqual(settings.maxHeight, 528)
        XCTAssertEqual(settings.fixedHeight, 528)
        XCTAssertNil(settings.sidebarWidth, "Settings sidebar should collapse below 500pt resolved width")
    }

    func testSettingsTabsExposeDistinctPaneTitles() {
        XCTAssertEqual(SettingsModalTab.recovery.paneTitle, "Recovery")
        XCTAssertEqual(SettingsModalTab.sync.paneTitle, "iOS & iCloud Sync")
        XCTAssertEqual(SettingsModalTab.accounts.paneTitle, "Connected Accounts")
        XCTAssertEqual(SettingsModalTab.storage.paneTitle, "Storage & Cleanup")
        XCTAssertEqual(SettingsModalTab.agents.paneTitle, "Local Agent Access")
        XCTAssertEqual(SettingsModalTab.appearance.paneTitle, "Appearance")
        XCTAssertEqual(SettingsModalTab.shortcuts.paneTitle, "Keyboard Shortcuts")
        XCTAssertEqual(SettingsModalTab.general.paneTitle, "General")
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

        // Toggling Settings opens Settings and closes Appearance popover.
        state.toggleModal(.settings)
        XCTAssertEqual(state.activeModal, .settings)
        XCTAssertFalse(state.appearancePopoverOpen)
        XCTAssertEqual(state.openFloatingSurfaceCount, 1)

        // Toggling Settings again dismisses it cleanly.
        state.toggleModal(.settings)
        XCTAssertNil(state.activeModal)
        XCTAssertEqual(state.openFloatingSurfaceCount, 0)
    }

    func testStorageCleanupSheetRequiresSettingsStorageTabAndNeverOutlivesIt() {
        var state = UtilityModalPresentationState()

        // Cannot open storage cleanup sheet outside Settings → Storage.
        state.openStorageCleanupSheet()
        XCTAssertFalse(state.storageCleanupSheetOpen)

        state.openModal(.apps)
        state.openStorageCleanupSheet()
        XCTAssertFalse(state.storageCleanupSheetOpen)

        // Opening Settings defaults to Recovery tab — storage sheet must still be blocked.
        state.openModal(.settings)
        XCTAssertEqual(state.settingsTab, .recovery)
        state.openStorageCleanupSheet()
        XCTAssertFalse(state.storageCleanupSheetOpen)

        // Switching to Storage tab allows the sheet; switching away closes it.
        state.selectSettingsTab(.storage)
        state.openStorageCleanupSheet()
        XCTAssertTrue(state.storageCleanupSheetOpen)

        state.selectSettingsTab(.sync)
        XCTAssertFalse(state.storageCleanupSheetOpen)

        // Opening directly to Storage tab, then switching to Apps or status popover dismisses both.
        state.openSettings(tab: .storage)
        state.openStorageCleanupSheet()
        XCTAssertTrue(state.storageCleanupSheetOpen)

        state.openModal(.apps)
        XCTAssertEqual(state.activeModal, .apps)
        XCTAssertFalse(state.storageCleanupSheetOpen)

        state.openSettings(tab: .storage)
        state.openStorageCleanupSheet()
        XCTAssertTrue(state.storageCleanupSheetOpen)

        state.toggleStatusPopover()
        XCTAssertNil(state.activeModal)
        XCTAssertFalse(state.storageCleanupSheetOpen)
        XCTAssertTrue(state.statusPopoverOpen)
    }

    func testRecoveryStatusPresentationTranslatesRawTelemetryToPlainEnglish() {
        let active = RecoveryStatusPresentation.describe(
            recovering: true,
            recoveryStatus: "Opening retained notifications",
            recoveryError: nil,
            recoveryBlocker: nil
        )
        XCTAssertEqual(active.headline, "Scanning Notification Center…")
        XCTAssertEqual(active.tone, .active)

        let recovered = RecoveryStatusPresentation.describe(
            recovering: false,
            recoveryStatus: "Saved 4; peak observed 6; duplicate sightings 2. Expanded 1 stack (X).",
            recoveryError: nil,
            recoveryBlocker: nil
        )
        XCTAssertEqual(recovered.headline, "Recovered 4 missed alerts")
        XCTAssertEqual(recovered.tone, .positive)
        XCTAssertEqual(recovered.technicalDetails, "Saved 4; peak observed 6; duplicate sightings 2. Expanded 1 stack (X).")

        let caughtUp = RecoveryStatusPresentation.describe(
            recovering: false,
            recoveryStatus: "Saved 0; peak observed 3; duplicate sightings 3. Recovery reached a stable viewport.",
            recoveryError: nil,
            recoveryBlocker: nil
        )
        XCTAssertEqual(caughtUp.headline, "All caught up")
        XCTAssertEqual(caughtUp.tone, .positive)

        let clockFailure = RecoveryStatusPresentation.describe(
            recovering: false,
            recoveryStatus: "Menu bar clock controls were not exposed",
            recoveryError: "Menu bar clock controls were not exposed",
            recoveryBlocker: nil
        )
        XCTAssertEqual(clockFailure.headline, "Couldn't open Notification Center automatically")
        XCTAssertTrue(clockFailure.suggestsManualOpen)
        XCTAssertFalse(clockFailure.suggestsAccessibilitySettings)

        let axError = RecoveryStatusPresentation.describe(
            recovering: false,
            recoveryStatus: "Accessibility AXChildren error -25204",
            recoveryError: "Accessibility AXChildren error -25204",
            recoveryBlocker: nil
        )
        XCTAssertEqual(axError.headline, "Accessibility access needs attention")
        XCTAssertTrue(axError.suggestsAccessibilitySettings)

        let skippedForIOS = RecoveryStatusPresentation.describe(
            recovering: false,
            recoveryStatus: "Skipped automatic visual scan — iPhone alerts synced via iCloud. Click Scan Notification Center anytime for Mac-only alerts.",
            recoveryError: nil,
            recoveryBlocker: nil,
            mode: .visualAccessibility,
            iosSyncFresh: true
        )
        XCTAssertEqual(skippedForIOS.headline, "iPhone alerts synced via iCloud")
        XCTAssertEqual(skippedForIOS.tone, .positive)
    }

    func testIOSSyncFreshnessEvaluatesPeerAgeAndGapCoverage() {
        let now: TimeInterval = 1_750_000_000
        let unpaired = IOSSyncFreshness(hasPairedIOSPeer: false, lastSyncedAt: now - 10)
        XCTAssertFalse(unpaired.isFresh(at: now))

        let stale = IOSSyncFreshness(hasPairedIOSPeer: true, lastSyncedAt: now - 600)
        XCTAssertFalse(stale.isFresh(at: now))
        XCTAssertFalse(stale.coversGap(endedAt: now - 700, at: now))

        let fresh = IOSSyncFreshness(hasPairedIOSPeer: true, lastSyncedAt: now - 20)
        XCTAssertTrue(fresh.isFresh(at: now))
        XCTAssertTrue(fresh.coversGap(endedAt: now - 40, at: now))
        XCTAssertFalse(fresh.coversGap(endedAt: now + 60, at: now))
    }
}
