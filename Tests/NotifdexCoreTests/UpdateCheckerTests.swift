import Foundation
import XCTest
@testable import NotifdexCore

final class UpdateCheckerTests: XCTestCase {
    // MARK: - SemVer Parsing & Comparison

    func testSemanticVersionParsingAndComparison() throws {
        let v1 = try XCTUnwrap(SemanticVersion("v0.10.2"))
        let v2 = try XCTUnwrap(SemanticVersion("0.10.2"))
        XCTAssertEqual(v1, v2)
        XCTAssertEqual(v1.description, "0.10.2")
        XCTAssertEqual(v1.tagString, "v0.10.2")

        let twoPart = try XCTUnwrap(SemanticVersion("1.2"))
        XCTAssertEqual(twoPart, SemanticVersion(major: 1, minor: 2, patch: 0))

        let withBuild = try XCTUnwrap(SemanticVersion("v1.2.3+build.42"))
        XCTAssertEqual(withBuild, SemanticVersion(major: 1, minor: 2, patch: 3))

        let beta1 = try XCTUnwrap(SemanticVersion("1.0.0-beta.1"))
        let beta2 = try XCTUnwrap(SemanticVersion("1.0.0-beta.2"))
        let beta10 = try XCTUnwrap(SemanticVersion("1.0.0-beta.10"))
        let stable = try XCTUnwrap(SemanticVersion("1.0.0"))
        let nextPatch = try XCTUnwrap(SemanticVersion("1.0.1"))
        let nextMinor = try XCTUnwrap(SemanticVersion("1.1.0"))
        let nextMajor = try XCTUnwrap(SemanticVersion("2.0.0"))

        XCTAssertLessThan(beta1, beta2)
        XCTAssertLessThan(beta2, beta10)
        XCTAssertLessThan(beta10, stable)
        XCTAssertLessThan(stable, nextPatch)
        XCTAssertLessThan(nextPatch, nextMinor)
        XCTAssertLessThan(nextMinor, nextMajor)

        XCTAssertNil(SemanticVersion(""))
        XCTAssertNil(SemanticVersion("v"))
        XCTAssertNil(SemanticVersion("not-a-version"))
        XCTAssertNil(SemanticVersion("1.2.3-"))
        XCTAssertNil(SemanticVersion("1"))
        XCTAssertNil(SemanticVersion("1.2.3.4"))
    }

    // MARK: - Anonymous Request & ETag Caching

    func testAnonymousRequestIncludesOnlyExpectedHeadersAndNoCookies() {
        let reqWithoutEtag = UpdateChecker.makeRequest(etag: nil)
        XCTAssertEqual(reqWithoutEtag.httpMethod, "GET")
        XCTAssertFalse(reqWithoutEtag.httpShouldHandleCookies)
        XCTAssertEqual(reqWithoutEtag.allHTTPHeaderFields, [
            "Accept": "application/vnd.github+json"
        ])

        let reqWithEtag = UpdateChecker.makeRequest(etag: "W/\"abc123\"")
        XCTAssertEqual(reqWithEtag.allHTTPHeaderFields, [
            "Accept": "application/vnd.github+json",
            "If-None-Match": "W/\"abc123\""
        ])
    }

    func testETagFlow200Then304PreservesCachedReleaseAndUpdatesTimestamp() async throws {
        let current = try XCTUnwrap(SemanticVersion("0.10.0"))
        let releaseJSON = """
        {
          "tag_name": "v0.11.0",
          "html_url": "https://github.com/notifdex/notifdex/releases/tag/v0.11.0",
          "name": "Notifdex 0.11.0",
          "published_at": "2026-12-19T10:00:00Z",
          "draft": false,
          "prerelease": false
        }
        """

        final class RequestRecorder: @unchecked Sendable {
            var capturedHeaders: [[String: String]] = []
            var responses: [UpdateCheckHTTPResponse] = []
        }
        let recorder = RequestRecorder()
        recorder.responses = [
            UpdateCheckHTTPResponse(statusCode: 200, etag: "\"etag-v11\"", body: Data(releaseJSON.utf8)),
            UpdateCheckHTTPResponse(statusCode: 304, etag: nil, body: Data())
        ]

        let checker = UpdateChecker { request in
            recorder.capturedHeaders.append(request.allHTTPHeaderFields ?? [:])
            return recorder.responses.removeFirst()
        }

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let first = try await checker.checkForUpdates(
            currentVersion: current,
            cache: UpdateCheckCache(),
            automaticChecksEnabled: true,
            manual: false,
            now: t0
        )

        guard case .updateAvailable(let release) = first.result else {
            return XCTFail("Expected .updateAvailable, got \(first.result)")
        }
        XCTAssertEqual(release.tagName, "v0.11.0")
        XCTAssertEqual(release.version, SemanticVersion(major: 0, minor: 11, patch: 0))
        XCTAssertEqual(first.updatedCache.etag, "\"etag-v11\"")
        XCTAssertEqual(first.updatedCache.lastCheckedAt, t0)
        XCTAssertNil(recorder.capturedHeaders[0]["If-None-Match"])

        // Within 24h interval, background check is skipped with zero network calls.
        let tSoon = t0.addingTimeInterval(3600)
        let skipped = try await checker.checkForUpdates(
            currentVersion: current,
            cache: first.updatedCache,
            automaticChecksEnabled: true,
            manual: false,
            now: tSoon
        )
        XCTAssertEqual(skipped.result, .skippedByPolicy)
        XCTAssertEqual(recorder.capturedHeaders.count, 1)

        // After 24h interval, background check sends If-None-Match and handles 304.
        let tLater = t0.addingTimeInterval(UpdateChecker.defaultCheckInterval + 60)
        let second = try await checker.checkForUpdates(
            currentVersion: current,
            cache: first.updatedCache,
            automaticChecksEnabled: true,
            manual: false,
            now: tLater
        )
        XCTAssertEqual(recorder.capturedHeaders.count, 2)
        XCTAssertEqual(recorder.capturedHeaders[1]["If-None-Match"], "\"etag-v11\"")
        XCTAssertEqual(second.result, .notModified(cached: release))
        XCTAssertEqual(second.updatedCache.etag, "\"etag-v11\"")
        XCTAssertEqual(second.updatedCache.latestRelease, release)
        XCTAssertEqual(second.updatedCache.lastCheckedAt, tLater)
    }

    func testDismissedReleaseHidesBannerUntilNewerVersionArrives() throws {
        let current = try XCTUnwrap(SemanticVersion("0.10.0"))
        let v11 = UpdateRelease(
            version: try XCTUnwrap(SemanticVersion("0.11.0")),
            tagName: "v0.11.0",
            htmlURL: URL(string: "https://github.com/notifdex/notifdex/releases/tag/v0.11.0")!
        )
        let v12 = UpdateRelease(
            version: try XCTUnwrap(SemanticVersion("0.12.0")),
            tagName: "v0.12.0",
            htmlURL: URL(string: "https://github.com/notifdex/notifdex/releases/tag/v0.12.0")!
        )

        XCTAssertEqual(
            UpdateChecker.visibleAvailableUpdate(currentVersion: current, latestRelease: v11, dismissedTag: nil),
            v11
        )
        XCTAssertNil(
            UpdateChecker.visibleAvailableUpdate(currentVersion: current, latestRelease: v11, dismissedTag: "v0.11.0")
        )
        XCTAssertEqual(
            UpdateChecker.visibleAvailableUpdate(currentVersion: current, latestRelease: v12, dismissedTag: "v0.11.0"),
            v12
        )
        XCTAssertNil(
            UpdateChecker.visibleAvailableUpdate(
                currentVersion: try XCTUnwrap(SemanticVersion("0.12.0")),
                latestRelease: v12,
                dismissedTag: nil
            )
        )
    }

    // MARK: - Strict Local-Only & Error Handling

    func testBackgroundCheckMakesZeroNetworkCallsWhenDisabledButManualCheckWorks() async throws {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let releaseJSON = """
        {
          "tag_name": "v0.10.0",
          "html_url": "https://github.com/notifdex/notifdex/releases/tag/v0.10.0",
          "draft": false,
          "prerelease": false
        }
        """
        let checker = UpdateChecker { _ in
            counter.calls += 1
            return UpdateCheckHTTPResponse(statusCode: 200, etag: "\"e1\"", body: Data(releaseJSON.utf8))
        }

        let current = try XCTUnwrap(SemanticVersion("0.10.0"))
        let bg = try await checker.checkForUpdates(
            currentVersion: current,
            cache: UpdateCheckCache(),
            automaticChecksEnabled: false,
            manual: false
        )
        XCTAssertEqual(bg.result, .skippedByPolicy)
        XCTAssertEqual(counter.calls, 0, "Strict Local-Only must make zero background network calls")

        let manual = try await checker.checkForUpdates(
            currentVersion: current,
            cache: UpdateCheckCache(),
            automaticChecksEnabled: false,
            manual: true
        )
        XCTAssertEqual(manual.result, .upToDate(latestVersion: current))
        XCTAssertEqual(counter.calls, 1)
    }

    func testRateLimitDraftAndUntrustedURLHandling() async throws {
        let current = try XCTUnwrap(SemanticVersion("0.10.0"))

        let rateLimitedChecker = UpdateChecker { _ in
            UpdateCheckHTTPResponse(statusCode: 403)
        }
        do {
            _ = try await rateLimitedChecker.checkForUpdates(
                currentVersion: current,
                cache: UpdateCheckCache(),
                automaticChecksEnabled: true,
                manual: true
            )
            XCTFail("Expected rateLimited error")
        } catch let error as UpdateCheckError {
            XCTAssertEqual(error, .rateLimited)
        }

        let prereleaseJSON = """
        {
          "tag_name": "v9.9.9-rc.1",
          "html_url": "https://github.com/notifdex/notifdex/releases/tag/v9.9.9-rc.1",
          "draft": false,
          "prerelease": true
        }
        """
        let prereleaseChecker = UpdateChecker { _ in
            UpdateCheckHTTPResponse(statusCode: 200, body: Data(prereleaseJSON.utf8))
        }
        let preResult = try await prereleaseChecker.checkForUpdates(
            currentVersion: current,
            cache: UpdateCheckCache(),
            automaticChecksEnabled: true,
            manual: true
        )
        XCTAssertEqual(preResult.result, .upToDate(latestVersion: nil))

        let badHostJSON = """
        {
          "tag_name": "v9.9.9",
          "html_url": "https://evil.example.com/release",
          "draft": false,
          "prerelease": false
        }
        """
        let badHostChecker = UpdateChecker { _ in
            UpdateCheckHTTPResponse(statusCode: 200, body: Data(badHostJSON.utf8))
        }
        do {
            _ = try await badHostChecker.checkForUpdates(
                currentVersion: current,
                cache: UpdateCheckCache(),
                automaticChecksEnabled: true,
                manual: true
            )
            XCTFail("Expected invalidPayload for non-GitHub release URL")
        } catch let error as UpdateCheckError {
            XCTAssertEqual(error, .invalidPayload)
        }
    }

    // MARK: - Settings & Privacy Control Plane Integration

    func testCaptureSettingsDefaultsAutomaticUpdateChecksOffAndDecodesLegacyJSON() throws {
        let fresh = CaptureSettings(sourceID: "mac-test")
        XCTAssertFalse(fresh.automaticUpdateChecksEnabled)

        let legacyJSON = """
        {
          "sourceID": "legacy-mac",
          "paused": false,
          "apps": []
        }
        """
        let decoded = try JSONDecoder().decode(CaptureSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.automaticUpdateChecksEnabled)
    }

    func testStrictLocalOnlyDisablesAutomaticUpdateChecksAndPlannerRequiresConsentOnEnable() {
        var settings = CaptureSettings(sourceID: "mac-1")
        settings.automaticUpdateChecksEnabled = true

        let spec = PrivacyPolicyProjection.projectMacOS(
            captureSettings: settings,
            syncPaired: false,
            autoSyncEnabled: true,
            localPrunedBefore: nil,
            agentPolicy: AgentReadPolicy.defaultSecure(enabled: false)
        )
        XCTAssertEqual(spec.updateChecks?.enabled, true)
        XCTAssertEqual(
            PrivacyPolicyProjection.classifiedPreset(for: spec),
            .custom,
            "Enabling background update checks must not be classified as Strict Local-Only"
        )

        let strict = PrivacyPolicyProjection.applyingPreset(.strictLocalOnly, to: spec)
        XCTAssertEqual(strict.updateChecks?.enabled, false)
        XCTAssertEqual(PrivacyPolicyProjection.classifiedPreset(for: strict), .strictLocalOnly)

        let appliedSettings = PrivacyPolicyProjection.apply(strict, to: settings)
        XCTAssertFalse(appliedSettings.automaticUpdateChecksEnabled)

        // Enabling automatic update checks is widening and requires confirmation + disclosure.
        let enablePlan = PrivacyPolicyPlanner.plan(current: strict, proposed: spec)
        XCTAssertEqual(enablePlan.overallDirection, .widening)
        XCTAssertTrue(enablePlan.requiresConfirmation)
        XCTAssertTrue(enablePlan.disclosures.contains(.githubReleaseUpdateCheck))

        // Disabling automatic update checks is tightening and requires no confirmation.
        let disablePlan = PrivacyPolicyPlanner.plan(current: spec, proposed: strict)
        XCTAssertEqual(disablePlan.overallDirection, .tightening)
        XCTAssertFalse(disablePlan.requiresConfirmation)

        // iOS never exposes automatic update checks.
        let iosSpec = PrivacyPolicyProjection.projectIOS(
            paused: false,
            enabledAppLabels: ["Messages"],
            syncPaired: false,
            autoSyncEnabled: true,
            localPrunedBefore: nil,
            platform: .iOS
        )
        XCTAssertNil(iosSpec.updateChecks)
    }
}
