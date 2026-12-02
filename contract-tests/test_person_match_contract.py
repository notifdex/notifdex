"""Check that version four gives each app/title at most one destination and verify PersonMatch.tla."""
from collections import deque
import sqlite3
import unittest

from test_storage_contract import SCHEMA


class PersonMatchContract(unittest.TestCase):
    def test_unique_destination_and_preserved_manual_link(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.execute("PRAGMA foreign_keys = ON")
        for name in ["schema.sql", "inbox-work.sql", "filters.sql"]:
            db.executescript(SCHEMA.with_name(name).read_text())
        db.executescript("""
            INSERT INTO capture_runs VALUES ('run', 1, 1, NULL);
            INSERT INTO observations VALUES (1,'device','alert','run',2,'iphone','X','Alex','','Hi','fixture',1);
            INSERT INTO people VALUES ('alex', 'Alex'), ('other', 'Alex');
            INSERT INTO person_observations VALUES (1, 'other', 'manual');
        """)
        db.executescript(SCHEMA.with_name("person-matches.sql").read_text())
        db.execute("INSERT INTO person_match_rules VALUES ('rule','X','Alex','alex',0)")
        with self.assertRaises(sqlite3.IntegrityError):
            db.execute("INSERT INTO person_match_rules VALUES ('conflict','X','Alex','other',0)")
        db.execute("DELETE FROM person_match_rules")
        self.assertEqual(db.execute("SELECT person_id FROM person_observations WHERE observation_id=1").fetchone(), ("other",))

    def test_person_match_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state BFS check mirroring spec/PersonMatch.tla."""
        alerts = ("anchor", "match", "otherApp")
        people = ("alex", "otherAlex")
        same = frozenset(("anchor", "match"))
        none = "none"
        skip = "skip"

        def no_conflict(seen, manual, person):
            return all(
                manual[alerts.index(a)] not in people or manual[alerts.index(a)] == person
                for a in seen & same
            )

        def has_conflict(seen, manual, rule):
            return any(
                manual[alerts.index(a)] in people and manual[alerts.index(a)] != rule
                for a in seen & same
            )

        def resolved(a, seen, manual, rule, eligible):
            m = manual[alerts.index(a)]
            if m == skip:
                return none
            if m != none:
                return m
            if a in (eligible & same) and not has_conflict(seen, manual, rule):
                return rule
            return none

        def check_invariants(state):
            seen, manual, rule, eligible, handle = state
            # TypeOK
            self.assertTrue(seen <= frozenset(alerts))
            self.assertTrue(all(v in (*people, none, skip) for v in manual))
            self.assertIn(rule, (*people, none))
            self.assertIn(handle, (*people, none))
            self.assertTrue(eligible <= seen)
            if rule == none:
                self.assertEqual(eligible, frozenset())

            # ExplicitChoiceWins
            for a in seen:
                m = manual[alerts.index(a)]
                r = resolved(a, seen, manual, rule, eligible)
                if m in people:
                    self.assertEqual(r, m)
                elif m == skip:
                    self.assertEqual(r, none)

            # OnlyEligibleMatches
            conflict = has_conflict(seen, manual, rule)
            for a in seen:
                m = manual[alerts.index(a)]
                r = resolved(a, seen, manual, rule, eligible)
                if m == none and r != none:
                    self.assertIn(a, same & eligible)
                    self.assertEqual(r, rule)
                    self.assertFalse(conflict)

            # HandleNeverAutoLinksAlone
            if rule == none:
                for a in seen:
                    if manual[alerts.index(a)] == none:
                        self.assertEqual(resolved(a, seen, manual, rule, eligible), none)

        init = (frozenset(), (none, none, none), none, frozenset(), none)
        visited = {init}
        queue = deque([init])
        saw_handle_created_rule = False
        saw_rule_saved_handle = False

        while queue:
            state = queue.popleft()
            check_invariants(state)
            seen, manual, rule, eligible, handle = state
            next_states = []

            # Capture(a)
            for a in alerts:
                if a not in seen:
                    next_seen = seen | {a}
                    next_elig = eligible | {a} if rule != none else eligible
                    next_states.append((next_seen, manual, rule, next_elig, handle))

            # Confirm(p, backfill, saveHandle)
            if rule == none:
                for p in people:
                    if any(manual[alerts.index(a)] == p for a in seen & same) and no_conflict(seen, manual, p):
                        for backfill in (False, True):
                            for save_handle in (False, True):
                                if not save_handle or handle in (none, p):
                                    next_elig = seen if backfill else frozenset()
                                    next_handle = p if save_handle else handle
                                    next_states.append((seen, manual, p, next_elig, next_handle))

            # AddHandle(p, createRule)
            for p in people:
                if handle in (none, p):
                    next_states.append((seen, manual, rule, eligible, p))
                    if rule == none and no_conflict(seen, manual, p):
                        saw_handle_created_rule = True
                        next_states.append((seen, manual, p, frozenset(), p))

            # AddRuleFromHandle(p)
            for p in people:
                if handle == p and rule == none and no_conflict(seen, manual, p):
                    next_states.append((seen, manual, p, frozenset(), handle))

            # SaveHandleFromRule
            if rule in people and handle == none:
                saw_rule_saved_handle = True
                next_states.append((seen, manual, rule, eligible, rule))

            # Remove (rule)
            if rule != none:
                next_states.append((seen, manual, none, frozenset(), handle))

            # RemoveHandle
            if handle != none:
                next_states.append((seen, manual, rule, eligible, none))

            # SetManual(a, p)
            for idx, a in enumerate(alerts):
                if a in seen:
                    for p in (*people, skip):
                        next_manual = manual[:idx] + (p,) + manual[idx + 1:]
                        next_states.append((seen, next_manual, rule, eligible, handle))

            for nxt in next_states:
                if nxt not in visited:
                    visited.add(nxt)
                    queue.append(nxt)

        self.assertGreater(len(visited), 1000)
        self.assertTrue(saw_handle_created_rule)
        self.assertTrue(saw_rule_saved_handle)
