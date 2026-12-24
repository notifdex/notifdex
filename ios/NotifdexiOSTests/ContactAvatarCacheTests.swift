import NotifdexCore
import UIKit
import XCTest
@testable import NotifdexiOS

final class ContactAvatarCacheTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContactAvatarCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private static func makeSyntheticPNGData(color: UIColor = .systemBlue) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        return image.pngData() ?? Data()
    }

    func testLazyLoadCachesImageInvalidatesAndEvictsOnMemoryWarning() async {
        let pngData = Self.makeSyntheticPNGData()
        let loadCounter = LoadCounter()

        let cache = ContactAvatarCache { personID in
            await loadCounter.increment(personID)
            return personID == "person-1" ? pngData : nil
        }

        XCTAssertNil(cache.cachedImage(for: "person-1"))

        let first = await cache.image(for: "person-1")
        XCTAssertNotNil(first)
        XCTAssertNotNil(cache.cachedImage(for: "person-1"))
        let countAfterFirst = await loadCounter.count(for: "person-1")
        XCTAssertEqual(countAfterFirst, 1)

        // Second request hits memory cache without calling loader again.
        let second = await cache.image(for: "person-1")
        XCTAssertNotNil(second)
        let countAfterSecond = await loadCounter.count(for: "person-1")
        XCTAssertEqual(countAfterSecond, 1)

        // Missing person is negatively cached until invalidated.
        let missing1 = await cache.image(for: "person-missing")
        XCTAssertNil(missing1)
        let missing2 = await cache.image(for: "person-missing")
        XCTAssertNil(missing2)
        let missingCount = await loadCounter.count(for: "person-missing")
        XCTAssertEqual(missingCount, 1)

        // Memory warning evicts cached images cleanly.
        cache.handleMemoryWarning()
        XCTAssertNil(cache.cachedImage(for: "person-1"))

        // Subsequent load re-fetches from loader.
        let reloaded = await cache.image(for: "person-1")
        XCTAssertNotNil(reloaded)
        let countAfterReload = await loadCounter.count(for: "person-1")
        XCTAssertEqual(countAfterReload, 2)

        // Single-person invalidation drops cache entry.
        cache.invalidate(personID: "person-1")
        XCTAssertNil(cache.cachedImage(for: "person-1"))
    }

    @MainActor
    func testAsyncAppleContactsSyncLoadsAvatarLazilyAndUpdatesSnapshotStatus() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let viewModel = AppViewModel(service: service, isScreenshotDemo: false, synchronousReloads: true)

        let pngData = Self.makeSyntheticPNGData(color: .systemGreen)
        let contact = AppleContactRecord(
            id: "cn-avatar-test-1",
            displayName: "Ada Lovelace",
            phoneNumbers: ["+14155550199"],
            emailAddresses: ["ada@example.com"],
            thumbnailImageData: pngData
        )
        let plan = AppleContactsSyncPlanner.plan(
            contacts: [contact],
            existingPeople: [],
            identitiesByPerson: [:],
            existingLinks: [:],
            frequentSenders: [],
            scope: .all
        )

        await viewModel.applyAppleContactsSync(
            plan: plan,
            includedAutoLinkIDs: [],
            nameMatchDecisions: [:],
            includedNewContactIDs: [contact.id]
        )

        XCTAssertTrue(viewModel.appleContactsSyncStatus.isConnected)
        XCTAssertEqual(viewModel.appleContactsSyncStatus.linkedCount, 1)
        let links = await viewModel.appleContactLinks()
        XCTAssertEqual(links.count, 1)

        let personID = try XCTUnwrap(viewModel.people.first?.id)
        let avatar = await viewModel.contactAvatarCache.image(for: personID)
        XCTAssertNotNil(avatar)

        // Unlinking clears the link and invalidates the cached avatar.
        await viewModel.unlinkAppleContact(for: personID)
        XCTAssertNil(viewModel.contactAvatarCache.cachedImage(for: personID))
        let afterUnlinkLinks = await viewModel.appleContactLinks()
        XCTAssertTrue(afterUnlinkLinks.isEmpty)
        let afterUnlinkAvatar = await viewModel.contactAvatarCache.image(for: personID)
        XCTAssertNil(afterUnlinkAvatar)
    }
}

private actor LoadCounter {
    private var counts: [String: Int] = [:]

    func increment(_ key: String) {
        counts[key, default: 0] += 1
    }

    func count(for key: String) -> Int {
        counts[key, default: 0]
    }
}
