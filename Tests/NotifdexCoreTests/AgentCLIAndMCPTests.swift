import Foundation
import NotifdexCore
import XCTest

final class AgentCLIAndMCPTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-cli-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAgentAccessSettingsStoreDefaultsDisabledAndPersistsWith0600Permissions() throws {
        let settingsURL = directory.appendingPathComponent("agent-access.json")
        let store = AgentAccessSettingsStore(url: settingsURL)

        let defaultPolicy = try store.load()
        XCTAssertFalse(defaultPolicy.enabled, "Local Agent Access must default to disabled (opt-in).")
        XCTAssertNil(defaultPolicy.allowedApps)
        XCTAssertNil(defaultPolicy.allowedWorkspaceIDs)
        XCTAssertEqual(defaultPolicy.maxLimit, 50)

        let custom = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Messages", "Mail"],
            allowedWorkspaceIDs: ["ws-1"],
            maxLimit: 25
        )
        try store.save(custom)
        let loaded = try store.load()
        XCTAssertEqual(loaded, custom)

        let attrs = try FileManager.default.attributesOfItem(atPath: settingsURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)
    }

    func testEscapeTerminalTextNeutralizesControlAndANSISequences() {
        let malicious = "\u{001B}[31mALERT\u{001B}[0m\r\nFake\tLine\u{0000}"
        let escaped = NotifdexReadService.escapeTerminalText(malicious)
        XCTAssertFalse(escaped.contains("\u{001B}"))
        XCTAssertFalse(escaped.contains("\r"))
        XCTAssertFalse(escaped.contains("\u{0000}"))
        XCTAssertTrue(escaped.contains("\\x1B[31mALERT\\x1B[0m\\x0D Fake Line\\x00"))
    }

    func testMCPHandlerEnforcesOptInHiddenExclusionAndReadOnlyTools() throws {
        let dbURL = directory.appendingPathComponent("capture.db")
        let writer = try CaptureStore(path: dbURL.path)
        let now: Double = 1_760_000_000

        let (visibleID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Maya", subtitle: "", body: "Let's meet at 3 PM",
            capturedAt: now - 30, origin: .iphone, channel: .macosAX
        )
        let (oldID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Mail", title: "Older Sender", subtitle: "", body: "Old message",
            capturedAt: now - 5000, origin: .mac, channel: .macosAX
        )
        let (hiddenID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Secret OTP", subtitle: "", body: "999999",
            capturedAt: now - 10, origin: .iphone, channel: .macosAX
        )
        _ = oldID
        let personID = try writer.createPerson(name: "Maya Lin", linking: visibleID)
        try writer.addIdentity(person: personID, platform: "Messages", identifier: "+15555550192")
        try writer.schedule(visibleID, dueAt: now + 3600)
        try writer.schedule(hiddenID, dueAt: now + 1800)
        try writer.hideAlert(hiddenID, at: now)

        // Open strictly read-only just like notifdex-mcp does.
        let roStore = try CaptureStore(readOnlyPath: dbURL.path)

        // 1. When disabled, get_status works (no private content), but content tools return isError=true.
        let disabledHandler = AgentMCPHandler(readService: NotifdexReadService(store: roStore, policy: AgentReadPolicy(enabled: false)))
        let statusResp = try callMCP(disabledHandler, method: "tools/call", params: ["name": "get_status", "arguments": [:]])
        let statusResult = try XCTUnwrap(statusResp["result"] as? [String: Any])
        XCTAssertEqual(statusResult["isError"] as? Bool, false)
        let statusText = try XCTUnwrap((statusResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertFalse(statusText.contains("Secret OTP"))
        XCTAssertFalse(statusText.contains("Let's meet at 3 PM"))

        let deniedResp = try callMCP(disabledHandler, method: "tools/call", params: ["name": "list_notifications", "arguments": [:]])
        let deniedResult = try XCTUnwrap(deniedResp["result"] as? [String: Any])
        XCTAssertEqual(deniedResult["isError"] as? Bool, true)

        // 2. When enabled, initialize, tools/list, and all read tools work without leaking hidden alerts.
        let enabledHandler = AgentMCPHandler(readService: NotifdexReadService(store: roStore, policy: AgentReadPolicy(enabled: true, maxLimit: 50)))

        let initResp = try callMCP(enabledHandler, method: "initialize", params: [:])
        let initResult = try XCTUnwrap(initResp["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, AgentMCPHandler.protocolVersion)

        let listToolsResp = try callMCP(enabledHandler, method: "tools/list", params: [:])
        let tools = try XCTUnwrap((listToolsResp["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 5)

        // list_notifications with `since` filters out older alert and NEVER returns hiddenID.
        let listResp = try callMCP(enabledHandler, method: "tools/call", params: [
            "name": "list_notifications",
            "arguments": ["since": now - 100, "limit": 20]
        ])
        let listText = try XCTUnwrap(((listResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let dtos = try JSONDecoder().decode([AgentNotificationDTO].self, from: Data(listText.utf8))
        XCTAssertEqual(dtos.map(\.id), [visibleID])
        XCTAssertTrue(dtos[0].untrustedNotificationContent)

        // list_today_followups excludes hiddenID.
        let todayResp = try callMCP(enabledHandler, method: "tools/call", params: ["name": "list_today_followups", "arguments": [:]])
        let todayText = try XCTUnwrap(((todayResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let todayDTOs = try JSONDecoder().decode([AgentNotificationDTO].self, from: Data(todayText.utf8))
        XCTAssertEqual(todayDTOs.map(\.id), [visibleID])

        // search_notifications never finds hidden alert text.
        let hiddenSearchResp = try callMCP(enabledHandler, method: "tools/call", params: [
            "name": "search_notifications",
            "arguments": ["query": "999999"]
        ])
        let hiddenSearchText = try XCTUnwrap(((hiddenSearchResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let hiddenSearchDTOs = try JSONDecoder().decode([AgentNotificationDTO].self, from: Data(hiddenSearchText.utf8))
        XCTAssertTrue(hiddenSearchDTOs.isEmpty)

        // search_people returns Maya Lin with her handle.
        let peopleResp = try callMCP(enabledHandler, method: "tools/call", params: [
            "name": "search_people",
            "arguments": ["query": "Maya"]
        ])
        let peopleText = try XCTUnwrap(((peopleResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let peopleDTOs = try JSONDecoder().decode([AgentPersonDTO].self, from: Data(peopleText.utf8))
        XCTAssertEqual(peopleDTOs.count, 1)
        XCTAssertEqual(peopleDTOs[0].name, "Maya Lin")
        XCTAssertEqual(peopleDTOs[0].identities.first?.identifier, "+15555550192")
    }

    private func callMCP(_ handler: AgentMCPHandler, method: String, params: [String: Any]) throws -> [String: Any] {
        let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
        let reqData = try JSONSerialization.data(withJSONObject: req)
        let respData = try XCTUnwrap(handler.handleMessageData(reqData))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: respData) as? [String: Any])
    }
}
