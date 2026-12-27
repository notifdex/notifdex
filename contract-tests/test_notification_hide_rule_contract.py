import sqlite3
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCHEMAS = ROOT / "Sources" / "NotifdexCore"
WORKFLOW_VIEW = ROOT / "Sources" / "NotifdexApp" / "WorkflowView.swift"


class NotificationHideRuleContractTests(unittest.TestCase):
    def test_subject_rules_migrate_to_body_and_match_fields_can_coexist(self):
        with sqlite3.connect(":memory:") as db:
            db.executescript((SCHEMAS / "filters.sql").read_text())
            stored = "Daily digest  "
            db.execute("INSERT INTO inbox_filters VALUES (9, 'Gmail', ?)", (stored,))
            db.executescript((SCHEMAS / "hide-rules.sql").read_text())

            query = "SELECT id, app, field, value FROM inbox_filters ORDER BY id"
            self.assertEqual(db.execute(query).fetchall(), [(9, "Gmail", "body", stored)])
            db.execute("INSERT INTO inbox_filters (app, field, value) VALUES ('Gmail', 'title', ?)", (stored,))
            db.execute("INSERT INTO inbox_filters (app, field, value) VALUES ('X', 'body', ?)", (stored,))
            for field in ("body", "subject"):
                with self.assertRaises(sqlite3.IntegrityError):
                    db.execute("INSERT INTO inbox_filters (app, field, value) VALUES ('Gmail', ?, ?)", (field, stored))
            self.assertEqual(db.execute(query).fetchall(), [
                (9, "Gmail", "body", stored),
                (10, "Gmail", "title", stored),
                (11, "X", "body", stored),
            ])

    def test_alert_hide_menu_omits_hide_all_from_app_while_preserving_existing_app_rule_management(self):
        app_dir = ROOT / "Sources" / "NotifdexApp"
        source = "\n".join(
            (app_dir / name).read_text(encoding="utf-8")
            for name in ("InboxListView.swift", "AlertDetailView.swift")
        )
        start = source.index("func hideMenu(_ entry: InboxEntry)")
        end = source.index("var hideRules:", start)
        hide_menu = source[start:end]

        self.assertIn('Button("Hide this alert")', hide_menu)
        self.assertIn('Button("Hide all with this \\(field.rawValue)")', hide_menu)
        self.assertNotIn("Hide all from", hide_menu)
        self.assertNotIn("case .app:", hide_menu)
        self.assertNotIn("hide all alerts from this app", hide_menu)

        # Existing app-level hide rules remain manageable and removable in Hidden.
        self.assertIn('Button("Remove \\(alert.app) app hide rule")', source)
        self.assertIn('match.field == .app', source)

    def test_custom_hide_rules_share_rule_matcher_and_wire_macos_and_ios_ui(self):
        agent_filter = (SCHEMAS / "AgentEgressFilter.swift").read_text(encoding="utf-8")
        self.assertIn("NotificationRuleMatcher.matchesBlockedWord", agent_filter)
        self.assertIn("policy:hide_rule_custom", agent_filter)

        mac_sheet = (ROOT / "Sources" / "NotifdexApp" / "CustomHideRulesSheet.swift").read_text(encoding="utf-8")
        self.assertIn("HideRulesManagerSheet", mac_sheet)
        self.assertIn("CustomHideRuleEditorSheet", mac_sheet)
        self.assertIn("CustomHideRuleCombinator", mac_sheet)
        self.assertIn("CustomHideRuleConditionField", mac_sheet)
        self.assertIn("supportedOperators", mac_sheet)
        self.assertIn("Add condition", mac_sheet)

        ios_inbox = "\n".join(
            p.read_text(encoding="utf-8")
            for p in [
                *sorted((ROOT / "ios" / "NotifdexiOS" / "UI").rglob("*.swift")),
                *sorted((ROOT / "ios" / "NotifdexiOS" / "Features").rglob("*.swift")),
            ]
            if p.is_file()
        )
        self.assertIn("CustomHideRuleEditorSheet", ios_inbox)
        self.assertIn("customHideRules", ios_inbox)
        self.assertIn("CustomHideRuleCombinator", ios_inbox)
        self.assertIn("CustomHideRuleConditionField", ios_inbox)
        self.assertIn("CustomHideRuleConditionOperator", ios_inbox)
        self.assertIn("Add Condition", ios_inbox)

    def test_sender_contacts_and_name_list_hide_rules_wire_core_macos_and_ios(self):
        matcher = (SCHEMAS / "NotificationRuleMatcher.swift").read_text(encoding="utf-8")
        for token in (
            "case sender = \"sender\"",
            "case inContacts = \"in_contacts\"",
            "case notInContacts = \"not_in_contacts\"",
            "case isOneOf = \"is_one_of\"",
            "case isNotOneOf = \"is_not_one_of\"",
            "ContactsLookupIndex",
            "ContactsLookupAuthorizationState",
            "requiresV2SyncEncoding",
        ):
            self.assertIn(token, matcher)

        hybrid_sync = (SCHEMAS / "HybridSync.swift").read_text(encoding="utf-8")
        self.assertIn("extendedHideRules", hybrid_sync)

        mac_sheet = (ROOT / "Sources" / "NotifdexApp" / "CustomHideRulesSheet.swift").read_text(encoding="utf-8")
        self.assertIn("supportedOperators", mac_sheet)
        self.assertIn("usesContactsLookup", mac_sheet)
        self.assertIn("requiresValueList", mac_sheet)

        mac_list = (ROOT / "Sources" / "NotifdexApp" / "InboxListView.swift").read_text(encoding="utf-8")
        self.assertIn("Create hide rule", mac_list)

        ios_editor = (ROOT / "ios" / "NotifdexiOS" / "Features" / "Inbox" / "CustomHideRuleEditorSheet.swift").read_text(encoding="utf-8")
        self.assertIn("supportedOperators", ios_editor)
        self.assertIn("usesContactsLookup", ios_editor)
        self.assertIn("requiresValueList", ios_editor)
        self.assertIn("SenderContactPickerSheet", ios_editor)
