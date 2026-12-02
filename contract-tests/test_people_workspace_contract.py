from collections import deque
import sqlite3
import unittest
from pathlib import Path

SCHEMAS = Path(__file__).resolve().parents[1] / "Sources" / "NotifdexCore"
SPEC = Path(__file__).resolve().parents[1] / "spec" / "PeopleWorkspaces.tla"


class PeopleWorkspaceContractTests(unittest.TestCase):
    def test_people_workspaces_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state BFS check mirroring spec/PeopleWorkspaces.tla."""
        spec_text = SPEC.read_text(encoding="utf-8")
        for symbol in ("OpenDraft", "ToggleDraft", "CancelDraft", "SaveDraft", "IndependentChanges"):
            self.assertIn(symbol, spec_text)

        people = ("alex", "sam")
        workspaces = ("personal", "startup")
        alerts = ("first", "second")
        empty = "empty"

        # State: (available, members, routes, links, draft, draft_open)
        init = (
            frozenset(),
            frozenset(),
            tuple(empty for _ in alerts),
            tuple(empty for _ in alerts),
            frozenset(),
            False,
        )

        def people_in(members, w):
            if w == empty:
                return set(people)
            return {p for p in people if (p, w) in members}

        def timeline(members, routes, links, p, w):
            if p not in people_in(members, w):
                return set()
            return {
                a for idx, a in enumerate(alerts)
                if links[idx] == p and (w == empty or routes[idx] in (w, empty))
            }

        def check_invariants(state):
            available, members, routes, links, draft, draft_open = state
            # ValidReferences
            self.assertTrue(available.issubset(workspaces))
            for p, w in members:
                self.assertIn(p, people)
                self.assertIn(w, available)
            for r in routes:
                self.assertIn(r, available | {empty})
            for l in links:
                self.assertIn(l, set(people) | {empty})
            self.assertTrue(draft.issubset(available))
            if not draft_open:
                self.assertEqual(draft, frozenset())

            # ScopedTimeline & TimelineComplete
            for w in workspaces:
                for p in people:
                    tl_w = timeline(members, routes, links, p, w)
                    tl_all = timeline(members, routes, links, p, empty)
                    for a in tl_w:
                        idx = alerts.index(a)
                        self.assertIn((p, w), members)
                        self.assertEqual(links[idx], p)
                        self.assertIn(routes[idx], (w, empty))
                        self.assertIn(a, tl_all)
                    for idx, a in enumerate(alerts):
                        if (p, w) in members and links[idx] == p and routes[idx] in (w, empty):
                            self.assertIn(a, tl_w)

            # CrossPersonWorkspaceIsolation
            for w in workspaces + (empty,):
                tl_alex = timeline(members, routes, links, "alex", w)
                tl_sam = timeline(members, routes, links, "sam", w)
                self.assertEqual(tl_alex & tl_sam, set())

        def check_transition(prev, nxt, op):
            p_avail, p_mem, p_routes, p_links, _, _ = prev
            n_avail, n_mem, n_routes, n_links, _, _ = nxt
            self.assertTrue(p_avail.issubset(n_avail))
            if op == "member":
                self.assertEqual((p_routes, p_links), (n_routes, n_links))
            elif op == "route":
                self.assertEqual((p_mem, p_links), (n_mem, n_links))
            elif op == "link":
                self.assertEqual((p_avail, p_mem, p_routes), (n_avail, n_mem, n_routes))
            elif op in ("draft", "failure"):
                self.assertEqual((p_avail, p_mem, p_routes, p_links), (n_avail, n_mem, n_routes, n_links))
            elif op == "save_draft":
                self.assertEqual((p_avail, p_routes), (n_avail, n_routes))

        seen = {init}
        queue = deque([init])
        transitions = 0

        while queue:
            state = queue.popleft()
            check_invariants(state)
            available, members, routes, links, draft, draft_open = state
            next_states = []

            # Create(w)
            for w in workspaces:
                next_states.append(("create", (available | {w}, members, routes, links, draft, draft_open)))

            # SetMember(p, w, b)
            for p in people:
                for w in available:
                    next_states.append(("member", (available, members | {(p, w)}, routes, links, draft, draft_open)))
                    next_states.append(("member", (available, members - {(p, w)}, routes, links, draft, draft_open)))

            # Route(a, w)
            for idx in range(len(alerts)):
                for w in available | {empty}:
                    nr = list(routes)
                    nr[idx] = w
                    next_states.append(("route", (available, members, tuple(nr), links, draft, draft_open)))

            # Link(a, p)
            for idx in range(len(alerts)):
                for p in people + (empty,):
                    nl = list(links)
                    nl[idx] = p
                    next_states.append(("link", (available, members, routes, tuple(nl), draft, draft_open)))

            # OpenDraft / ToggleDraft / CancelDraft / SaveDraft
            if not draft_open:
                next_states.append(("draft", (available, members, routes, links, frozenset(), True)))
            else:
                for w in available:
                    nd = (draft - {w}) if w in draft else (draft | {w})
                    next_states.append(("draft", (available, members, routes, links, nd, True)))
                next_states.append(("draft", (available, members, routes, links, frozenset(), False)))
                for p in people:
                    added = frozenset((p, w) for w in draft)
                    next_states.append(("save_draft", (available, members | added, routes, links, frozenset(), False)))
                    for idx in range(len(alerts)):
                        nl = list(links)
                        nl[idx] = p
                        next_states.append(("save_draft", (available, members | added, routes, tuple(nl), frozenset(), False)))

            # FailedWrite
            next_states.append(("failure", state))

            for op, nxt in next_states:
                transitions += 1
                check_transition(state, nxt, op)
                if nxt not in seen:
                    seen.add(nxt)
                    queue.append(nxt)

        self.assertGreater(len(seen), 1000)
        self.assertGreater(transitions, 10000)

    def test_many_to_many_memberships_and_separate_routing(self):
        with sqlite3.connect(":memory:") as db:
            db.executescript("""
                PRAGMA foreign_keys = ON;
                CREATE TABLE people(id TEXT PRIMARY KEY);
                CREATE TABLE observations(id INTEGER PRIMARY KEY);
                INSERT INTO people VALUES ('alex'), ('sam');
                INSERT INTO observations VALUES (1), (2);
            """)
            db.executescript((SCHEMAS / "workspaces.sql").read_text())
            db.execute("INSERT INTO workspaces VALUES ('personal', 'Personal'), ('startup', 'Startup 1')")
            db.execute("INSERT INTO person_workspaces VALUES ('alex', 'personal'), ('alex', 'startup')")
            with self.assertRaises(sqlite3.IntegrityError):
                db.execute("INSERT INTO person_workspaces VALUES ('alex', 'personal')")
            with self.assertRaises(sqlite3.IntegrityError):
                db.execute("INSERT INTO person_workspaces VALUES ('sam', 'unknown')")
            self.assertEqual(db.execute("SELECT * FROM observation_workspaces").fetchall(), [])
            db.execute("INSERT INTO observation_workspaces VALUES (1, 'personal'), (2, 'startup')")
            with self.assertRaises(sqlite3.IntegrityError):
                db.execute("INSERT INTO observation_workspaces VALUES (1, 'startup')")
            db.execute("DELETE FROM person_workspaces WHERE person_id = 'alex' AND workspace_id = 'personal'")
            self.assertEqual(db.execute("SELECT * FROM person_workspaces").fetchall(), [('alex', 'startup')])
            self.assertEqual(db.execute("SELECT * FROM people").fetchall(), [('alex',), ('sam',)])
            self.assertEqual(db.execute("SELECT * FROM observation_workspaces").fetchall(),
                             [(1, 'personal'), (2, 'startup')])
