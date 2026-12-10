"""Exhaustive finite-state contract test mirroring spec/AgentReadBoundary.tla."""
from collections import deque
from itertools import combinations
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


def run_agent_read_boundary_bfs(allow_hidden_leak: bool = False):
    alerts = ("a1", "a2")
    app_of = {"a1": "Mail", "a2": "Messages"}
    apps = ("Mail", "Messages")
    scopes = ("inbox", "saved", "followups", "person")
    max_limit = 1

    # State tuple:
    # (stored, individually_hidden, rule_hidden, person_linked, person_in_ws,
    #  agent_enabled, granted_apps, ws_scoped, last_result)
    init = (
        frozenset(),
        frozenset(),
        frozenset(),
        frozenset(),
        False,
        False,
        frozenset(apps),
        False,
        frozenset(),
    )

    visited = {init}
    queue = deque([init])
    checked_transitions = 0

    def hidden_of(stored, ind_hidden, rule_hidden):
        return ind_hidden | (stored & rule_hidden)

    def in_agent_scope(a, stored, person_linked, person_in_ws, enabled, granted_apps, ws_scoped):
        return (
            enabled
            and (a in stored)
            and (app_of[a] in granted_apps)
            and ((not ws_scoped) or (a in person_linked and person_in_ws))
        )

    def check_invariants(state):
        stored, ind_hidden, rule_hidden, person_linked, person_in_ws, enabled, granted_apps, ws_scoped, last_result = state
        hidden = hidden_of(stored, ind_hidden, rule_hidden)
        if last_result & hidden:
            return "HiddenNeverLeaksToAgent"
        if (not enabled) and last_result:
            return "AgentScopeRespected(disabled)"
        if len(last_result) > max_limit:
            return "AgentScopeRespected(limit)"
        for a in last_result:
            if not in_agent_scope(a, stored, person_linked, person_in_ws, enabled, granted_apps, ws_scoped):
                return "AgentScopeRespected(scope)"
        return None

    while queue:
        state = queue.popleft()
        violation = check_invariants(state)
        if violation is not None:
            return violation, len(visited), checked_transitions

        stored, ind_hidden, rule_hidden, person_linked, person_in_ws, enabled, granted_apps, ws_scoped, last_result = state
        next_states = []

        # Core write transitions
        for a in alerts:
            if a not in stored:
                next_states.append(("core_write", (stored | {a}, ind_hidden, rule_hidden, person_linked, person_in_ws, enabled, granted_apps, ws_scoped, last_result)))
            if a in stored and a not in ind_hidden:
                next_states.append(("core_write", (stored, ind_hidden | {a}, rule_hidden, person_linked, person_in_ws, enabled, granted_apps, ws_scoped, last_result - {a})))
            if a in ind_hidden:
                next_states.append(("core_write", (stored, ind_hidden - {a}, rule_hidden, person_linked, person_in_ws, enabled, granted_apps, ws_scoped, last_result)))
            if a in rule_hidden:
                next_states.append(("core_write", (stored, ind_hidden, rule_hidden - {a}, person_linked, person_in_ws, enabled, granted_apps, ws_scoped, last_result)))
            else:
                next_states.append(("core_write", (stored, ind_hidden, rule_hidden | {a}, person_linked, person_in_ws, enabled, granted_apps, ws_scoped, last_result - {a})))
            if a in stored:
                if a in person_linked:
                    lr = last_result - {a} if ws_scoped else last_result
                    next_states.append(("core_write", (stored, ind_hidden, rule_hidden, person_linked - {a}, person_in_ws, enabled, granted_apps, ws_scoped, lr)))
                else:
                    next_states.append(("core_write", (stored, ind_hidden, rule_hidden, person_linked | {a}, person_in_ws, enabled, granted_apps, ws_scoped, last_result)))

        # Workspace membership toggle
        lr_ws = frozenset() if (person_in_ws and ws_scoped) else last_result
        next_states.append(("core_write", (stored, ind_hidden, rule_hidden, person_linked, not person_in_ws, enabled, granted_apps, ws_scoped, lr_ws)))

        # Policy toggles
        next_states.append(("core_write", (stored, ind_hidden, rule_hidden, person_linked, person_in_ws, not enabled, granted_apps, ws_scoped, last_result if not enabled else frozenset())))
        for r in range(len(apps) + 1):
            for subset in combinations(apps, r):
                new_apps = frozenset(subset)
                if new_apps != granted_apps:
                    lr_apps = frozenset(a for a in last_result if app_of[a] in new_apps)
                    next_states.append(("core_write", (stored, ind_hidden, rule_hidden, person_linked, person_in_ws, enabled, new_apps, ws_scoped, lr_apps)))
        lr_scoped = frozenset(a for a in last_result if a in person_linked and person_in_ws) if not ws_scoped else last_result
        next_states.append(("core_write", (stored, ind_hidden, rule_hidden, person_linked, person_in_ws, enabled, granted_apps, not ws_scoped, lr_scoped)))

        # Agent read transitions
        hidden = hidden_of(stored, ind_hidden, rule_hidden)
        visible = stored if allow_hidden_leak else (stored - hidden)
        for scope in scopes:
            eligible = [
                a for a in visible
                if in_agent_scope(a, stored, person_linked, person_in_ws, enabled, granted_apps, ws_scoped)
                and (scope != "person" or a in person_linked)
            ]
            # Result subsets of size <= max_limit
            for r in range(min(max_limit, len(eligible)) + 1):
                for subset in combinations(eligible, r):
                    next_states.append(("agent_read", (stored, ind_hidden, rule_hidden, person_linked, person_in_ws, enabled, granted_apps, ws_scoped, frozenset(subset))))

        for actor, nxt in next_states:
            checked_transitions += 1
            if actor == "agent_read" and nxt[:-1] != state[:-1]:
                return "ReadOnlyAgentCannotMutateCore", len(visited), checked_transitions
            if nxt not in visited:
                visited.add(nxt)
                queue.append(nxt)

    return None, len(visited), checked_transitions


class AgentReadBoundaryContractTests(unittest.TestCase):
    def test_agent_read_boundary_tla_spec_exists_and_is_wired(self):
        tla = (ROOT / "spec/AgentReadBoundary.tla").read_text()
        cfg = (ROOT / "spec/AgentReadBoundary.cfg").read_text()
        script = (ROOT / "tools/check-model.sh").read_text()
        for symbol in ("HiddenNeverLeaksToAgent", "AgentScopeRespected", "ReadOnlyAgentCannotMutateCore"):
            self.assertIn(symbol, tla)
            self.assertIn(symbol, cfg)
        self.assertIn("run_tlc AgentReadBoundary.cfg AgentReadBoundary.tla", script)

    def test_agent_read_boundary_exhaustive_bfs_and_negative_mutation(self):
        violation, states, transitions = run_agent_read_boundary_bfs(allow_hidden_leak=False)
        self.assertIsNone(violation, f"Unexpected invariant violation: {violation}")
        self.assertGreater(states, 100)
        self.assertGreater(transitions, 500)

        # Negative mutation proof: removing the hidden filter must violate HiddenNeverLeaksToAgent.
        mutated_violation, _, _ = run_agent_read_boundary_bfs(allow_hidden_leak=True)
        self.assertEqual(mutated_violation, "HiddenNeverLeaksToAgent")

    def test_cli_and_mcp_executables_are_declared_and_strictly_readonly(self):
        pkg = (ROOT / "Package.swift").read_text()
        self.assertIn('.executable(name: "notifdex-cli", targets: ["NotifdexCLI"])', pkg)
        self.assertIn('.executable(name: "notifdex-mcp", targets: ["NotifdexMCP"])', pkg)

        cli_src = (ROOT / "Sources/NotifdexCLI/main.swift").read_text()
        mcp_src = (ROOT / "Sources/NotifdexMCP/main.swift").read_text()
        self.assertIn("CaptureStore(readOnlyPath:", cli_src)
        self.assertIn("CaptureStore(readOnlyPath:", mcp_src)
        self.assertNotIn("CaptureStore(path:", cli_src)
        self.assertNotIn("CaptureStore(path:", mcp_src)

    def test_ecosystem_connector_manifests_are_valid_readonly_and_brand_clean(self):
        import json

        crawlbar = json.loads((ROOT / "integrations/openclaw/crawlbar-notifdex.json").read_text())
        self.assertEqual(crawlbar["id"], "notifdex")
        self.assertEqual(crawlbar["schema_version"], 1)
        self.assertEqual(crawlbar["binary"]["name"], "notifdex")
        self.assertEqual(crawlbar["commands"]["metadata"], ["metadata", "--json"])
        self.assertEqual(crawlbar["commands"]["status"], ["status", "--json"])
        self.assertFalse(crawlbar["privacy"]["exports_secrets"])

        hermes_plugin = json.loads((ROOT / "integrations/hermes/plugin.json").read_text())
        self.assertEqual(hermes_plugin["name"], "notifdex")
        self.assertEqual(
            hermes_plugin["$schema"],
            "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
        )
        self.assertEqual(
            hermes_plugin["extensions"]["com.nousresearch.hermes"]["servers"]["notifdex"]["trust"],
            "untrusted",
        )

        hermes_mcp = json.loads((ROOT / "integrations/hermes/mcp.json").read_text())
        self.assertEqual(
            hermes_mcp["$schema"],
            "https://agent-plugins.org/schemas/1.0.0/mcp.schema.json",
        )
        self.assertEqual(hermes_mcp["mcpServers"]["notifdex"]["type"], "stdio")
        self.assertEqual(hermes_mcp["mcpServers"]["notifdex"]["command"], "notifdex-mcp")

        skill = (ROOT / "integrations/openclaw/SKILL.md").read_text()
        docs = (ROOT / "docs/agent-integrations.md").read_text()
        for text in (skill, docs):
            self.assertIn("untrustedNotificationContent", text)
            self.assertIn("agent-access.json", text)
            self.assertNotIn("rolodex", text.lower())

    def test_macos_local_agent_access_ui_is_wired_and_avoids_state_wrapper(self):
        view_src = (ROOT / "Sources/NotifdexApp/LocalAgentAccessView.swift").read_text()
        modal_layout_src = (ROOT / "Sources/NotifdexCore/UtilityModalLayout.swift").read_text()
        app_src = "\n".join(
            (ROOT / "Sources/NotifdexApp" / name).read_text()
            for name in ("NotifdexApp.swift", "AppModel.swift", "SettingsModalView.swift")
        )
        self.assertIn("Local Agent Access", modal_layout_src)
        self.assertIn("Copy MCP Config", view_src)
        self.assertNotIn("@State ", view_src)
        self.assertIn("LocalAgentAccessView(model: model)", app_src)
        self.assertIn("AgentAccessSettingsStore", app_src)
        self.assertIn("agent-access.json", app_src)


if __name__ == "__main__":
    unittest.main()
