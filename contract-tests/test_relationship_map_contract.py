import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / "Sources" / "NotifdexApp" / "WorkflowView.swift"
MAP_VIEW = ROOT / "Sources" / "NotifdexApp" / "PeopleMapView.swift"
CORE_NETWORK = ROOT / "Sources" / "NotifdexCore" / "RelationshipNetwork.swift"


class RelationshipMapContractTests(unittest.TestCase):
    def test_people_mode_supports_list_and_map_toggle(self):
        app_dir = ROOT / "Sources" / "NotifdexApp"
        workflow = "\n".join(
            (app_dir / name).read_text(encoding="utf-8")
            for name in ("WorkflowView.swift", "InboxListView.swift")
        )
        self.assertIn('Picker("People view", selection: $model.peopleDisplayMode)', workflow)
        self.assertIn("PeopleMapView(model: model, tokens: themeTokens, ready: ready)", workflow)

    def test_relationship_map_distinguishes_manual_override_from_computed_activity(self):
        map_source = MAP_VIEW.read_text(encoding="utf-8")
        self.assertIn("node.isManualPlacement", map_source)
        self.assertIn("Dashed = manual ring", map_source)
        self.assertIn("Closer = more active", map_source)

    def test_relationship_activity_deduplicates_banner_revisions(self):
        core = CORE_NETWORK.read_text(encoding="utf-8")
        self.assertIn("GROUP BY resolved_person_id, o.source_id, o.source_event_id", core)
        self.assertIn("personMatchRuleJoinSQL(", core)


if __name__ == "__main__":
    unittest.main()
