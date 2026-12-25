import collections
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class StorageCleanupContractTests(unittest.TestCase):
    def test_storage_cleanup_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state check mirroring spec/StorageCleanup.tla."""
        old_norm, old_prot, rec_norm, rec_prot = "old_n", "old_p", "rec_n", "rec_p"
        all_obs = frozenset({old_norm, old_prot, rec_norm, rec_prot})
        old_obs = frozenset({old_norm, old_prot})
        prot_obs = frozenset({old_prot, rec_prot})
        user_data = frozenset({"people", "notes", "workspaces", "rules"})
        selective_user_data = frozenset({"people", "notes", "rules"})

        # State: (obs, pending, pend_ud, user_data, opted_in_ud, phase, wal_pending, pruned_old, pruned_all, integrity_ok, used_clear_all, auto_enabled, auto_ver, cloud_snap)
        init = (all_obs, frozenset(), frozenset(), user_data, frozenset(), "idle", False, False, False, True, False, False, 0, all_obs)
        visited = {init}
        queue = collections.deque([init])
        transitions = 0

        def next_states(s):
            obs, pend, pend_ud, udata, opted_ud, phase, wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud = s
            out = []
            if phase == "idle":
                targets = frozenset(o for o in obs if o in old_obs and o not in prot_obs)
                if targets:
                    out.append((obs, targets, pend_ud, udata, opted_ud, "deleting_age", wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
                for en in (False, True):
                    for nv in (1, 2):
                        if nv > auto_v:
                            out.append((obs, pend, pend_ud, udata, opted_ud, "idle", wal, p_old, p_all, ok, clear_all, en, nv, cloud))
                if cloud != obs:
                    out.append((obs, pend, pend_ud, udata, opted_ud, "idle", wal, p_old, p_all, ok, clear_all, auto_en, auto_v, obs))
                for o in (old_norm, rec_norm):
                    if o in obs and o not in prot_obs:
                        out.append((obs, frozenset({o}), pend_ud, udata, opted_ud, "deleting_app", wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
                if obs:
                    out.append((obs, obs, pend_ud, udata, opted_ud, "deleting_all", wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
                for d in selective_user_data:
                    if d in udata:
                        out.append((obs, pend, frozenset({d}), udata, opted_ud, "deleting_userdata", wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
                if wal:
                    out.append((obs, pend, pend_ud, udata, opted_ud, "idle", False, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
                for o in (old_norm, old_prot, rec_norm):
                    if o not in obs and not ((p_old or auto_en) and o in old_obs and o not in prot_obs) and not p_all:
                        out.append((obs | {o}, pend, pend_ud, udata, opted_ud, "idle", wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
            elif phase in ("deleting_age", "deleting_app", "deleting_all", "deleting_userdata"):
                # CommitDelete
                out.append((
                    obs if phase == "deleting_userdata" else obs - pend,
                    frozenset(),
                    frozenset(),
                    udata - pend_ud if phase == "deleting_userdata" else udata,
                    opted_ud | pend_ud if phase == "deleting_userdata" else opted_ud,
                    "vacuuming",
                    True,
                    True if phase in ("deleting_age", "deleting_all") else p_old,
                    True if phase == "deleting_all" else p_all,
                    ok,
                    True if phase == "deleting_all" else clear_all,
                    auto_en,
                    auto_v,
                    cloud,
                ))
                # CrashDuringDelete (atomic rollback)
                out.append((obs, frozenset(), frozenset(), udata, opted_ud, "idle", wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
            elif phase == "vacuuming":
                # CompleteMaintenance
                out.append((obs, pend, pend_ud, udata, opted_ud, "idle", False, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
                # InterruptMaintenance
                out.append((obs, pend, pend_ud, udata, opted_ud, "idle", wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud))
            return out

        while queue:
            s = queue.popleft()
            obs, pend, pend_ud, udata, opted_ud, phase, wal, p_old, p_all, ok, clear_all, auto_en, auto_v, cloud = s
            self.assertTrue((user_data - opted_ud).issubset(udata))
            self.assertTrue(ok)
            if not clear_all:
                self.assertTrue(prot_obs.issubset(obs))
                self.assertTrue(prot_obs.issubset(cloud))
            if p_old:
                self.assertNotIn(old_norm, obs)

            for ns in next_states(s):
                transitions += 1
                nobs, _, _, nudata, _, nphase, _, np_old, np_all, _, _, _, nauto_v, _ = ns
                if phase in ("deleting_age", "deleting_app", "deleting_all", "deleting_userdata") and nphase == "idle":
                    self.assertEqual(nobs, obs)
                    self.assertEqual(nudata, udata)
                if p_old:
                    self.assertTrue(np_old)
                if p_all:
                    self.assertTrue(np_all)
                self.assertGreaterEqual(nauto_v, auto_v)
                if ns not in visited:
                    visited.add(ns)
                    queue.append(ns)

        self.assertGreaterEqual(len(visited), 40)
        self.assertGreaterEqual(transitions, 80)
        self.assertTrue((ROOT / "spec" / "StorageCleanup.tla").is_file())
        self.assertTrue((ROOT / "spec" / "StorageCleanup.cfg").is_file())

    def test_macos_and_ios_expose_storage_management_with_confirmation(self):
        mac_view = ROOT / "Sources" / "NotifdexApp" / "StorageManagementView.swift"
        ios_view = ROOT / "ios" / "NotifdexiOS" / "Features" / "Settings" / "StorageManagementScreen.swift"
        core_file = ROOT / "Sources" / "NotifdexCore" / "StorageManagement.swift"
        self.assertTrue(core_file.is_file())
        self.assertTrue(mac_view.is_file())
        self.assertTrue(ios_view.is_file())
        mac_text = mac_view.read_text(encoding="utf-8")
        modal_layout_text = (ROOT / "Sources" / "NotifdexCore" / "UtilityModalLayout.swift").read_text(encoding="utf-8")
        ios_text = ios_view.read_text(encoding="utf-8")
        self.assertIn("Storage & Cleanup", modal_layout_text)
        self.assertIn("Clear all notification history", mac_text)
        self.assertIn("confirmingStorageCleanup", mac_text)
        self.assertIn("Automatic Cleanup", mac_text)
        self.assertIn("Storage & Cleanup", ios_text)
        self.assertIn("Clear All Notification History", ios_text)
        self.assertIn("Automatic Cleanup", ios_text)
        self.assertIn("confirmationDialog", ios_text)
        self.assertIn("AutoCleanupPolicy", core_file.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
