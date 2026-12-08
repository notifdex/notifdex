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
