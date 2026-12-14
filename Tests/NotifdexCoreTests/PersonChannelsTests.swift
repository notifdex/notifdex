import XCTest
@testable import NotifdexCore

final class PersonChannelsTests: XCTestCase {
    func testGroupsHandlesAndRulesByNormalizedPlatformWithPairing() {
        let identities = [
            PersonIdentity(id: "id-msg", platform: "Messages", identifier: "+1 (415) 555-0192"),
            PersonIdentity(id: "id-x", platform: "X", identifier: "alexchen"),
            PersonIdentity(id: "id-wc", platform: "WeChat", identifier: "alex_wc")
        ]
        let rules = [
            // Exact match for Messages handle
            PersonMatchRule(id: "r-msg-phone", app: "Messages", title: "+1 (415) 555-0192", hasConflict: false),
            // Display-name rule on Messages (unpaired, eligible to save as handle if desired)
            PersonMatchRule(id: "r-msg-name", app: "Messages", title: "Alex Chen", hasConflict: false),
            // Normalized @handle match on Twitter -> X, with conflict paused
            PersonMatchRule(id: "r-x", app: "Twitter", title: "@AlexChen", hasConflict: true),
            // Standalone Gmail rule with no saved handle yet
            PersonMatchRule(id: "r-gmail", app: "Gmail", title: "alex@acme.io", hasConflict: false)
        ]

        let groups = PersonChannels.groups(identities: identities, matchRules: rules)

        // Supported platforms ordered first (Messages, X, Gmail), then custom apps (WeChat).
        XCTAssertEqual(groups.map(\.platform), ["Messages", "X", "Gmail", "WeChat"])

        // Messages: 1 paired handle (active auto-linking) + 1 unpaired display-name rule
        let messages = groups[0]
        XCTAssertEqual(messages.handles.count, 1)
        XCTAssertEqual(messages.handles[0].identity.id, "id-msg")
        XCTAssertEqual(messages.handles[0].matchedRule?.id, "r-msg-phone")
        XCTAssertTrue(messages.handles[0].hasExactRule)
        XCTAssertTrue(messages.handles[0].isAutoLinking)
        XCTAssertFalse(messages.handles[0].hasRuleConflict)
        XCTAssertEqual(messages.unpairedRules.count, 1)
        XCTAssertEqual(messages.unpairedRules[0].rule.id, "r-msg-name")
        XCTAssertTrue(messages.unpairedRules[0].canSaveAsHandle)
        XCTAssertFalse(messages.unpairedRules[0].looksLikeIdentifier)

        // X: normalized @AlexChen paired onto alexchen handle, marked conflicted
        let xGroup = groups[1]
        XCTAssertEqual(xGroup.handles.count, 1)
        XCTAssertEqual(xGroup.handles[0].matchedRule?.id, "r-x")
        XCTAssertFalse(xGroup.handles[0].hasExactRule)
        XCTAssertFalse(xGroup.handles[0].isAutoLinking)
        XCTAssertTrue(xGroup.handles[0].hasRuleConflict)
        XCTAssertTrue(xGroup.unpairedRules.isEmpty)

        // Gmail: no handles yet, 1 unpaired rule that looks like an identifier and can be saved
        let gmail = groups[2]
        XCTAssertTrue(gmail.handles.isEmpty)
        XCTAssertEqual(gmail.unpairedRules.count, 1)
        XCTAssertEqual(gmail.unpairedRules[0].suggestedPlatform, "Gmail")
        XCTAssertTrue(gmail.unpairedRules[0].canSaveAsHandle)
        XCTAssertTrue(gmail.unpairedRules[0].looksLikeIdentifier)

        // WeChat: custom app handle with no matching rule yet
        let wechat = groups[3]
        XCTAssertEqual(wechat.handles.count, 1)
        XCTAssertNil(wechat.handles[0].matchedRule)
        XCTAssertFalse(wechat.handles[0].isAutoLinking)
        XCTAssertTrue(wechat.unpairedRules.isEmpty)
    }

    func testEmptyInputsReturnNoGroups() {
        XCTAssertTrue(PersonChannels.groups(identities: [], matchRules: []).isEmpty)
    }

    func testNonExactRulesStayUnpairedAndDoNotSuggestSaveAsHandle() {
        let identities = [
            PersonIdentity(id: "id-x", platform: "X", identifier: "Maya Lin")
        ]
        let rules = [
            PersonMatchRule(id: "r-starts", app: "X", title: "Maya Lin", matchMode: .startsWith, hasConflict: false),
            PersonMatchRule(id: "r-contains", app: "X", title: "@mayalin", matchMode: .contains, hasConflict: false)
        ]

        let groups = PersonChannels.groups(identities: identities, matchRules: rules)
        XCTAssertEqual(groups.count, 1)
        XCTAssertNil(groups[0].handles[0].matchedRule)
        XCTAssertEqual(groups[0].unpairedRules.map(\.rule.id), ["r-starts", "r-contains"])
        XCTAssertEqual(groups[0].unpairedRules.map(\.rule.matchMode), [.startsWith, .contains])
        XCTAssertTrue(groups[0].unpairedRules.allSatisfy { !$0.canSaveAsHandle })
        XCTAssertFalse(PersonChannels.hasExactRule(app: "X", title: "Maya Lin", in: rules))
    }
}
