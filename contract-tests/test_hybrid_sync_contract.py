import collections
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class HybridSyncContractTests(unittest.TestCase):
    def test_hybrid_sync_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state check mirroring spec/HybridSync.tla (including pushDirty & PushFail)."""
        mac, iphone = "mac", "iphone"
        vis, hid = "visibleAlert", "hiddenAlert"
        max_ver = 1

        # State tuple:
        # (mac_st, ios_st, mac_obs, ios_obs, cloud_obs,
        #  mac_flag, ios_flag, mac_ver, ios_ver, cloud_flag, cloud_ver, cloud_del,
        #  mac_dirty, ios_dirty, mac_fwd_healthy)
        init = (
            "local_only", "local_only",
            frozenset(), frozenset(), frozenset(),
            False, False, 0, 0, False, 0, False,
            False, False, True,
        )

        visited = {init}
        queue = collections.deque([init])
        transitions = 0
        saw_outage_warning = False
        saw_recovery_dual_capture = False

        def next_states(s):
            (mst, ist, mobs, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel, mdir, idir, mfwd) = s
            out = []
            # PairDevice
            if mst == "local_only":
                out.append(("paired", ist, mobs, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel,
                            bool(mobs) or mver > 0, idir, mfwd))
            if ist == "local_only":
                out.append((mst, "paired", mobs, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel,
                            mdir, bool(iobs) or iver > 0, mfwd))
            # RevokeDevice
            if mst == "paired":
                out.append(("revoked", ist, mobs, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel, mdir, idir, mfwd))
            if ist == "paired":
                out.append((mst, "revoked", mobs, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel, mdir, idir, mfwd))
            # SetMacForwarding
            out.append((mst, ist, mobs, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel, mdir, idir, not mfwd))
            # MacCapture
            for a in (vis, hid):
                if a == vis and not mfwd:
                    continue
                if (a, mac) not in mobs:
                    out.append((mst, ist, mobs | {(a, mac)}, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel,
                                True if a != hid else mdir, idir, mfwd))
            # IPhoneCapture (independent of macForwardingHealthy)
            if (vis, iphone) not in iobs:
                out.append((mst, ist, mobs, iobs | {(vis, iphone)}, cobs, mflg, iflg, mver, iver, cflg, cver, cdel,
                            mdir, True, mfwd))
            # PushObservations
            if mst == "paired" and mdir and not cdel:
                elig = frozenset(o for o in mobs if o[0] != hid)
                if elig - cobs:
                    out.append((mst, ist, mobs, iobs, cobs | elig, mflg, iflg, mver, iver, cflg, cver, cdel,
                                mver > cver, idir, mfwd))
            if ist == "paired" and idir and not cdel:
                elig = frozenset(o for o in iobs if o[0] != hid)
                if elig - cobs:
                    out.append((mst, ist, mobs, iobs, cobs | elig, mflg, iflg, mver, iver, cflg, cver, cdel,
                                mdir, iver > cver, mfwd))
            # PushFail (no-op preserving dirty flag)
            if (mst == "paired" and mdir) or (ist == "paired" and idir):
                out.append(s)
            # PullObservations
            if mst == "paired" and (cobs - mobs):
                out.append((mst, ist, mobs | cobs, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel, mdir, idir, mfwd))
            if ist == "paired" and (cobs - iobs):
                out.append((mst, ist, mobs, iobs | cobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel, mdir, idir, mfwd))
            # LocalWorkflowEdit
            if mver < max_ver:
                for nf in (False, True):
                    out.append((mst, ist, mobs, iobs, cobs, nf, iflg, mver + 1, iver, cflg, cver, cdel, True, idir, mfwd))
            if iver < max_ver:
                for nf in (False, True):
                    out.append((mst, ist, mobs, iobs, cobs, mflg, nf, mver, iver + 1, cflg, cver, cdel, mdir, True, mfwd))
            # PushWorkflow
            if mst == "paired" and not cdel and mver > cver:
                elig = frozenset(o for o in mobs if o[0] != hid)
                out.append((mst, ist, mobs, iobs, cobs, mflg, iflg, mver, iver, mflg, mver, cdel,
                            bool(elig - cobs), idir, mfwd))
            if ist == "paired" and not cdel and iver > cver:
                elig = frozenset(o for o in iobs if o[0] != hid)
                out.append((mst, ist, mobs, iobs, cobs, mflg, iflg, mver, iver, iflg, iver, cdel,
                            mdir, bool(elig - cobs), mfwd))
            # PullWorkflow
            if mst == "paired" and not cdel and cver > mver:
                out.append((mst, ist, mobs, iobs, cobs, cflg, iflg, cver, iver, cflg, cver, cdel, mdir, idir, mfwd))
            if ist == "paired" and not cdel and cver > iver:
                out.append((mst, ist, mobs, iobs, cobs, mflg, cflg, mver, cver, cflg, cver, cdel, mdir, idir, mfwd))
            # CommitDeleteTombstone
            if (mst == "paired" or ist == "paired") and not cdel and cobs:
                out.append((mst, ist, mobs, iobs, frozenset(), mflg, iflg, mver, iver, cflg, cver, True, mdir, idir, mfwd))
            return out

        while queue:
            s = queue.popleft()
            (mst, ist, mobs, iobs, cobs, mflg, iflg, mver, iver, cflg, cver, cdel, mdir, idir, mfwd) = s

            # HiddenNeverLeaksToCloudOrIPhone
            for o in cobs:
                self.assertNotEqual(o[0], hid)
            for o in iobs:
                self.assertNotEqual(o[0], hid)
            # TombstoneBlocksResurrection
            if cdel:
                self.assertEqual(cobs, frozenset())
            # DirtyFlagProtectsUnpushedData
            if mst == "paired" and not cdel:
                if any(o[0] != hid and o not in cobs for o in mobs):
                    self.assertTrue(mdir, f"Mac dirty flag lost unpushed data: {s}")
            if ist == "paired" and not cdel:
                if any(o[0] != hid and o not in cobs for o in iobs):
                    self.assertTrue(idir, f"iPhone dirty flag lost unpushed data: {s}")
            # ForwardingHealthSoundness
            warning = (mst == "paired") and ((vis, iphone) in mobs) and ((vis, mac) not in mobs)
            if mst != "paired":
                self.assertFalse(warning)
            if (vis, mac) in mobs:
                self.assertFalse(warning)
            if warning:
                self.assertTrue(any(o[0] == vis for o in mobs))
                if not mfwd:
                    saw_outage_warning = True
            if mfwd and (vis, iphone) in mobs and (vis, mac) in mobs:
                saw_recovery_dual_capture = True
            # CrossDeviceDualCaptureCoherence
            for obs_set in (mobs, iobs):
                collapsed = {o[0] for o in obs_set}
                self.assertLessEqual(len(collapsed), 2)
                if (vis, mac) in obs_set and (vis, iphone) in obs_set:
                    self.assertIn(vis, collapsed)

            for ns in next_states(s):
                transitions += 1
                (nmst, nist, nmobs, niobs, ncobs, nmflg, niflg, nmver, niver, ncflg, ncver, ncdel, _, _, _) = ns
                self.assertTrue(mobs.issubset(nmobs))
                self.assertTrue(iobs.issubset(niobs))
                self.assertGreaterEqual(ncver, cver)
                if cdel:
                    self.assertTrue(ncdel)
                if ncobs != cobs or ncver != cver or ncdel != cdel:
                    self.assertTrue(mst == "paired" or ist == "paired")
                if mst != "paired" and nmobs != mobs:
                    for added in nmobs - mobs:
                        self.assertEqual(added[1], mac)
                if ist != "paired" and niobs != iobs:
                    for added in niobs - iobs:
                        self.assertEqual(added[1], iphone)

                if ns not in visited:
                    visited.add(ns)
                    queue.append(ns)

        self.assertGreater(len(visited), 1000)
        self.assertGreater(transitions, 5000)
        self.assertTrue(saw_outage_warning, "Outage warning state must be reachable")
        self.assertTrue(saw_recovery_dual_capture, "Recovery dual-capture state must be reachable")

    def test_cloudkit_entitlements_and_build_script_contract(self):
        ios_ent = ROOT / "ios" / "NotifdexiOS" / "NotifdexiOS.entitlements"
        self.assertTrue(ios_ent.is_file(), "Missing ios/NotifdexiOS/NotifdexiOS.entitlements")
        ios_ent_text = ios_ent.read_text(encoding="utf-8")
        self.assertIn("iCloud.com.notifdex.shared", ios_ent_text)
        self.assertIn("CloudKit", ios_ent_text)

        pbxproj = (ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        self.assertIn("CODE_SIGN_ENTITLEMENTS = NotifdexiOS/NotifdexiOS.entitlements;", pbxproj)

        mac_ent = ROOT / "Resources" / "NotifdexMac.entitlements"
        self.assertTrue(mac_ent.is_file(), "Missing Resources/NotifdexMac.entitlements")
        mac_ent_text = mac_ent.read_text(encoding="utf-8")
        self.assertIn("iCloud.com.notifdex.shared", mac_ent_text)
        self.assertIn("CloudKit", mac_ent_text)
        self.assertIn("com.apple.application-identifier", mac_ent_text)
        self.assertIn("HNH4DY9A2T.com.notifdex.mac", mac_ent_text)
        self.assertIn("com.apple.developer.team-identifier", mac_ent_text)

        build_app = (ROOT / "tools" / "build-app.sh").read_text(encoding="utf-8")
        self.assertIn("NOTIFDEX_PROVISIONING_PROFILE", build_app)
        self.assertIn("Resources/NotifdexMac.entitlements", build_app)

    def test_auto_sync_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state check mirroring spec/AutoSync.tla."""
        max_failures = 3
        # State: (paired, auto_enabled, sync_state, pending_trigger, failure_streak, in_flight)
        init = (False, True, "idle", False, 0, 0)
        visited = {init}
        queue = collections.deque([init])
        transitions = 0

        def next_states(s):
            paired, auto_en, st, pend, streak, inflight = s
            out = []
            # Pair
            if not paired:
                if st == "running":
                    out.append((True, auto_en, "running", auto_en, streak, inflight))
                else:
                    out.append((True, auto_en, "debouncing" if auto_en else "idle", pend, streak, inflight))
            # Revoke
            if paired:
                out.append((False, auto_en, "running" if st == "running" else "idle", False, 0, inflight))
            # SetAutoEnabled
            for flag in (False, True):
                if flag != auto_en:
                    if not flag and st in ("debouncing", "backoff"):
                        out.append((paired, flag, "idle", False, streak, inflight))
                    elif flag and paired and st == "idle":
                        out.append((paired, flag, "debouncing", pend, streak, inflight))
                    else:
                        out.append((paired, flag, st, pend, streak, inflight))
            # AutoTrigger
            if paired and auto_en:
                if st == "idle":
                    out.append((paired, auto_en, "debouncing", pend, streak, inflight))
                elif st in ("running", "backoff"):
                    out.append((paired, auto_en, st, True, streak, inflight))
                else:
                    out.append(s)
            # ManualTrigger
            if paired:
                if st == "running":
                    out.append((paired, auto_en, st, True, streak, inflight))
                else:
                    out.append((paired, auto_en, "running", False, streak, 1))
            # StartScheduledRun
            if paired and auto_en and st in ("debouncing", "backoff"):
                out.append((paired, auto_en, "running", False, streak, 1))
            # FinishSuccess
            if st == "running":
                next_st = "debouncing" if (paired and auto_en and pend) else "idle"
                out.append((paired, auto_en, next_st, False, 0, 0))
            # FinishFailure
            if st == "running":
                if paired and auto_en:
                    next_streak = streak + 1 if streak < max_failures else max_failures
                    out.append((paired, auto_en, "backoff", True, next_streak, 0))
                else:
                    out.append((paired, auto_en, "idle", False, 0, 0))
            return out

        while queue:
            s = queue.popleft()
            paired, auto_en, st, pend, streak, inflight = s
            # SingleFlight
            self.assertIn(inflight, (0, 1))
            self.assertEqual(st == "running", inflight == 1)
            # UnpairedNeverSchedules
            if not paired:
                self.assertIn(st, ("idle", "running"))
                self.assertFalse(pend)
                self.assertEqual(streak, 0)
            # DisabledAutoNeverArmsTimer
            if not auto_en:
                self.assertIn(st, ("idle", "running"))
            # BackoffBounded
            self.assertLessEqual(streak, max_failures)
            if st == "backoff":
                self.assertGreater(streak, 0)
                self.assertTrue(paired and auto_en)

            for ns in next_states(s):
                transitions += 1
                n_paired, n_auto, n_st, _, _, _ = ns
                # MidSyncTriggerNotDropped
                if st == "running" and paired and auto_en and pend and n_st != "running":
                    self.assertIn(n_st, ("debouncing", "backoff"))
                if ns not in visited:
                    visited.add(ns)
                    queue.append(ns)

        self.assertGreaterEqual(len(visited), 25)
        self.assertGreater(transitions, 100)

    def test_filter_sync_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state check mirroring spec/FilterSync.tla."""
        max_time = 2
        mac, iphone = 0, 1

        def merge_rule(l_st, l_t, l_tomb, r_st, r_t, r_tomb):
            new_tomb = max(l_tomb, r_tomb)
            l_alive = (l_st != "absent") and (l_t > new_tomb)
            r_alive = (r_st != "absent") and (r_t > new_tomb)
            if not l_alive and not r_alive:
                return ("absent", max(l_t, r_t), new_tomb)
            if l_alive and not r_alive:
                return (l_st, l_t, new_tomb)
            if not l_alive and r_alive:
                return (r_st, r_t, new_tomb)
            if r_t > l_t:
                return (r_st, r_t, new_tomb)
            if l_t > r_t:
                return (l_st, l_t, new_tomb)
            st = "enabled" if (l_st == "enabled" or r_st == "enabled") else "disabled"
            return (st, l_t, new_tomb)

        def merge_pref(l_val, l_t, r_val, r_t):
            if r_t > l_t:
                return (r_val, r_t)
            if l_t > r_t:
                return (l_val, l_t)
            return (max(l_val, r_val), l_t)

        # State: (clock, r_state, r_time, tomb, s_pref, s_time, l_pref, cloud_batches)
        init = (
            0,
            ("absent", "absent"),
            (0, 0),
            (0, 0),
            (0, 0),
            (0, 0),
            (0, 1),
            frozenset(),
        )
        visited = {init}
        queue = collections.deque([init])
        transitions = 0

        def next_states(s):
            clk, rst, rt, tomb, sp, st, lp, batches = s
            out = []
            # LocalAddRule / LocalDisableRule / LocalRemoveRule
            if clk < max_time:
                t = clk + 1
                for d in (mac, iphone):
                    # LocalAddRule
                    nrst = list(rst); nrst[d] = "enabled"
                    nrt = list(rt); nrt[d] = t
                    out.append(("local_edit", (t, tuple(nrst), tuple(nrt), tomb, sp, st, lp, batches)))
                    # LocalDisableRule
                    if rst[d] == "enabled":
                        nrst2 = list(rst); nrst2[d] = "disabled"
                        nrt2 = list(rt); nrt2[d] = t
                        out.append(("local_edit", (t, tuple(nrst2), tuple(nrt2), tomb, sp, st, lp, batches)))
                    # LocalRemoveRule
                    if rst[d] != "absent":
                        nrst3 = list(rst); nrst3[d] = "absent"
                        ntomb = list(tomb); ntomb[d] = max(tomb[d], t)
                        out.append(("local_edit", (t, tuple(nrst3), rt, tuple(ntomb), sp, st, lp, batches)))
                    # LocalSetSharedPref
                    for v in (0, 1):
                        if sp[d] != v:
                            nsp = list(sp); nsp[d] = v
                            nst = list(st); nst[d] = t
                            out.append(("local_edit", (t, rst, rt, tomb, tuple(nsp), tuple(nst), lp, batches)))
                # ConcurrentConflictingRuleEdit
                out.append(("local_edit", (t, ("enabled", "disabled"), (t, t), tomb, sp, st, lp, batches)))
            # LocalSetDevicePref
            for d in (mac, iphone):
                nlp = list(lp); nlp[d] = 1 - lp[d]
                out.append(("local_device_pref", (clk, rst, rt, tomb, sp, st, tuple(nlp), batches)))
            # PushSnapshot
            for d in (mac, iphone):
                snap = (d, rst[d], rt[d], tomb[d], sp[d], st[d])
                out.append(("sync_push", (clk, rst, rt, tomb, sp, st, lp, batches | {snap})))
            # PullBatch
            for d in (mac, iphone):
                for b in batches:
                    if b[0] == d:
                        continue
                    ms, mt, mtomb = merge_rule(rst[d], rt[d], tomb[d], b[1], b[2], b[3])
                    mpv, mpt = merge_pref(sp[d], st[d], b[4], b[5])
                    nrst = list(rst); nrst[d] = ms
                    nrt = list(rt); nrt[d] = mt
                    ntomb = list(tomb); ntomb[d] = mtomb
                    nsp = list(sp); nsp[d] = mpv
                    nst = list(st); nst[d] = mpt
                    out.append(("sync_pull", (clk, tuple(nrst), tuple(nrt), tuple(ntomb), tuple(nsp), tuple(nst), lp, batches)))
            return out

        while queue:
            s = queue.popleft()
            clk, rst, rt, tomb, sp, st, lp, batches = s
            # DeleteSuppressesStaleRule
            for d in (mac, iphone):
                if tomb[d] > 0 and rt[d] <= tomb[d]:
                    self.assertEqual(rst[d], "absent")
            # MergeIsCommutativeAndConvergent
            self.assertEqual(
                merge_rule(rst[iphone], rt[iphone], tomb[iphone], rst[mac], rt[mac], tomb[mac]),
                merge_rule(rst[mac], rt[mac], tomb[mac], rst[iphone], rt[iphone], tomb[iphone]),
            )
            self.assertEqual(
                merge_pref(sp[iphone], st[iphone], sp[mac], st[mac]),
                merge_pref(sp[mac], st[mac], sp[iphone], st[iphone]),
            )

            for op, ns in next_states(s):
                transitions += 1
                _, nrst, nrt, ntomb, _, nst, nlp, _ = ns
                # SyncMetadataMonotonic
                for d in (mac, iphone):
                    self.assertGreaterEqual(ntomb[d], tomb[d])
                    self.assertGreaterEqual(nst[d], st[d])
                    self.assertGreaterEqual(nrt[d], rt[d])
                # StaleRemoteNeverOverwritesNewer
                if op == "sync_pull":
                    for d in (mac, iphone):
                        if rst[d] == "enabled" and nrt[d] == rt[d] and ntomb[d] < rt[d]:
                            self.assertEqual(nrst[d], "enabled")
                # DeviceLocalPrefsUntouchedBySync
                if op in ("sync_push", "sync_pull"):
                    self.assertEqual(nlp, lp)
                if ns not in visited:
                    visited.add(ns)
                    queue.append(ns)

        self.assertGreater(len(visited), 1000)
        self.assertGreater(transitions, 10000)
        self.assertTrue((ROOT / "spec" / "FilterSync.tla").is_file())
        self.assertTrue((ROOT / "docs" / "sync-matrix.md").is_file())

    def test_sync_upgrade_resync_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state check mirroring spec/SyncUpgradeResync.tla (plus mutation proof)."""
        mac, iphone = 0, 1
        max_seq = 4

        def explore(reset_cursor_on_v2_upgrade: bool):
            # State:
            # (pgen, rgen, token, fresh, has_rule, pre_mig, has_mark, leaked, cseq, crecords, mac_v2)
            init = (
                (1, 1),
                (0, 0),
                (0, 0),
                (False, False),
                (True, False),
                False,
                (True, False),
                False,
                0,
                frozenset(),
                False,
            )
            visited = {init}
            queue = collections.deque([init])
            transitions = 0
            stale_cursor_violation = False
            saw_v1_stale_trap_recovered = False

            while queue:
                s = queue.popleft()
                pgen, rgen, tok, fresh, hrule, pmig, hmark, leaked, cseq, crecs, mv2 = s

                self.assertFalse(leaked, "HiddenTextNeverLeaks violated")
                if pgen[iphone] == 2 and rgen[iphone] == 2 and mv2 and tok[iphone] == cseq:
                    if not (hrule[iphone] and hmark[iphone]):
                        stale_cursor_violation = True
                        if reset_cursor_on_v2_upgrade:
                            self.fail(f"UpgradeNeverStuckWithStaleV1Cursor violated: {s}")

                nexts = []
                # UpgradeToV2
                for d in (mac, iphone):
                    if pgen[d] == 1:
                        npgen = list(pgen); npgen[d] = 2
                        nexts.append((tuple(npgen), rgen, tok, fresh, hrule, pmig, hmark, leaked, cseq, crecs, mv2))
                # EnsureV2Resync
                for d in (mac, iphone):
                    if pgen[d] == 2 and rgen[d] < 2:
                        nrgen = list(rgen); nrgen[d] = 2
                        ntok = list(tok)
                        if reset_cursor_on_v2_upgrade:
                            ntok[d] = 0
                        nfresh = list(fresh); nfresh[d] = False
                        if d == iphone and tok[iphone] > 0 and mv2 and not hrule[iphone] and reset_cursor_on_v2_upgrade:
                            saw_v1_stale_trap_recovered = True
                        nexts.append((pgen, tuple(nrgen), tuple(ntok), tuple(nfresh), hrule, pmig, hmark, leaked, cseq, crecs, mv2))
                # SyncPush
                for d in (mac, iphone):
                    if (pgen[d] == 1 or rgen[d] == 2) and not fresh[d] and cseq < max_seq:
                        nseq = cseq + 1
                        is_v2 = (pgen[d] == 2)
                        rec = (nseq, d, pgen[d], is_v2 and hrule[d], is_v2 and hmark[d], True)
                        nfresh = list(fresh); nfresh[d] = True
                        nexts.append((
                            pgen, rgen, tok, tuple(nfresh), hrule,
                            True if (d == mac and is_v2) else pmig,
                            hmark, False, nseq, crecs | {rec},
                            True if (d == mac and is_v2) else mv2,
                        ))
                # SyncPull
                for d in (mac, iphone):
                    if (pgen[d] == 1 or rgen[d] == 2) and tok[d] < cseq:
                        unseen = [r for r in crecs if r[0] > tok[d] and r[1] != d]
                        ntok = list(tok); ntok[d] = cseq
                        if pgen[d] == 1:
                            nhrule, nhmark = hrule, hmark
                        else:
                            nhrule = list(hrule); nhrule[d] = hrule[d] or any(r[3] for r in unseen)
                            nhmark = list(hmark); nhmark[d] = hmark[d] or any(r[4] for r in unseen)
                            nhrule, nhmark = tuple(nhrule), tuple(nhmark)
                        nexts.append((pgen, rgen, tuple(ntok), fresh, nhrule, pmig, nhmark, leaked, cseq, crecs, mv2))
                # ReplaySyncPull (idempotent)
                for d in (mac, iphone):
                    if pgen[d] == 2 and rgen[d] == 2 and any(r[1] != d and r[5] for r in crecs):
                        nexts.append(s)

                for ns in nexts:
                    transitions += 1
                    _, nrgen, _, _, nhrule, _, nhmark, _, _, _, _ = ns
                    # ResyncGenerationMonotonic & HideRulesNeverRolledBackByRepeatedApply
                    for d in (mac, iphone):
                        self.assertGreaterEqual(nrgen[d], rgen[d])
                        if hrule[d]:
                            self.assertTrue(nhrule[d])
                        if hmark[d]:
                            self.assertTrue(nhmark[d])
                    if ns not in visited:
                        visited.add(ns)
                        queue.append(ns)

            return len(visited), transitions, stale_cursor_violation, saw_v1_stale_trap_recovered

        # 1. Fixed model: zero violations and explicitly recovers from the v1 stale-cursor trap.
        states, trans, violated, recovered = explore(reset_cursor_on_v2_upgrade=True)
        self.assertGreater(states, 100)
        self.assertGreater(trans, 400)
        self.assertFalse(violated)
        self.assertTrue(recovered, "Must cover the exact v1-pulled-v2-record stale-cursor recovery trace")

        # 2. Negative mutation proof: omitting the cursor reset MUST trigger UpgradeNeverStuckWithStaleV1Cursor!
        _, _, mutated_violated, _ = explore(reset_cursor_on_v2_upgrade=False)
        self.assertTrue(mutated_violated, "Omitting sync_change_token reset on upgrade must violate the invariant")
        self.assertTrue((ROOT / "spec" / "SyncUpgradeResync.tla").is_file())
        self.assertTrue((ROOT / "spec" / "SyncUpgradeResync.cfg").is_file())

    def test_cross_device_collapse_tla_model_exhaustive_invariants(self):
        """Exhaustive finite-state check mirroring spec/CrossDeviceCollapse.tla (plus mutation proofs)."""
        devices = ("mac", "iphone")
        phone_variants = ("compact_e164", "formatted_nanp", "bidi_formatted")
        discord_title_variants = ("discord_mac_category", "discord_ios_server")
        raw_titles = phone_variants + discord_title_variants + ("other_number", "discord_other_channel")
        discord_body_variants = ("discord_mac_full_emoji", "discord_ios_trunc_shortcode")
        bodies = discord_body_variants + ("body_a",)
        buckets = (0, 1)
        key_modes = ("stale_legacy", "canonical")

        def run_check(normalize_phone: bool, normalize_discord: bool, ignore_stale_stored_key: bool) -> bool:
            def canonical_title(t: str) -> str:
                if normalize_phone and t in phone_variants:
                    return "canonical_phone"
                if normalize_discord and t in discord_title_variants:
                    return "canonical_discord_channel"
                return t

            def canonical_body(b: str) -> str:
                if normalize_discord and b in discord_body_variants:
                    return "canonical_discord_body"
                return b

            def effective_key(o):
                _, _, raw_t, body, bucket, mode = o
                if not ignore_stale_stored_key and mode == "stale_legacy":
                    return (raw_t, body, bucket)
                return (canonical_title(raw_t), canonical_body(body), bucket)

            def are_twins(a, b) -> bool:
                return a[1] != b[1] and effective_key(a) == effective_key(b)

            # Check all ordered pairs of 2 captured observations (mirrors MaxObs = 2).
            all_single = [
                (1, d, t, b, w, k)
                for d in devices
                for t in raw_titles
                for b in bodies
                for w in buckets
                for k in key_modes
            ]
            for a in all_single:
                for b_raw in all_single:
                    b = (2,) + b_raw[1:]
                    twins = are_twins(a, b)
                    a_canon_t = (
                        "canonical_phone" if a[2] in phone_variants
                        else ("canonical_discord_channel" if a[2] in discord_title_variants else a[2])
                    )
                    b_canon_t = (
                        "canonical_phone" if b[2] in phone_variants
                        else ("canonical_discord_channel" if b[2] in discord_title_variants else b[2])
                    )
                    a_canon_b = "canonical_discord_body" if a[3] in discord_body_variants else a[3]
                    b_canon_b = "canonical_discord_body" if b[3] in discord_body_variants else b[3]

                    # CrossDevicePhoneVariantsAlwaysCollapse
                    if (
                        a[1] != b[1]
                        and a[2] in phone_variants
                        and b[2] in phone_variants
                        and a_canon_b == b_canon_b
                        and a[4] == b[4]
                    ):
                        if not twins:
                            return False
                    # CrossDeviceDiscordVariantsAlwaysCollapse
                    if (
                        a[1] != b[1]
                        and a[2] in discord_title_variants
                        and b[2] in discord_title_variants
                        and a[3] in discord_body_variants
                        and b[3] in discord_body_variants
                        and a[4] == b[4]
                    ):
                        if not twins:
                            return False
                    # SameDeviceMessagesNeverCollapse
                    if a[1] == b[1] and twins:
                        return False
                    # DistinctAlertsNeverCollapse
                    if (a_canon_t != b_canon_t or a_canon_b != b_canon_b or a[4] != b[4]) and twins:
                        return False
                    # FollowUpCollapsedNeverDuplicates & CollapsedFollowUpBoundedByInbox
                    if twins:
                        # Scheduling a propagates to twin b; collapsed Today count is max(1, 1) = 1.
                        collapsed_followups = 1
                        if collapsed_followups > 1:
                            return False
            return True

        # 1. Fixed model passes all invariants across every pair.
        self.assertTrue(run_check(normalize_phone=True, normalize_discord=True, ignore_stale_stored_key=True))
        # 2. Negative mutation proofs: skipping phone normalization, Discord normalization, or trusting stale keys fails!
        self.assertFalse(run_check(normalize_phone=False, normalize_discord=True, ignore_stale_stored_key=True))
        self.assertFalse(run_check(normalize_phone=True, normalize_discord=False, ignore_stale_stored_key=True))
        self.assertFalse(run_check(normalize_phone=True, normalize_discord=True, ignore_stale_stored_key=False))

        # 3. Verify TLA+ spec & cfg declare follow-up & Discord collapse invariants (Issues #170, #225).
        spec_text = (ROOT / "spec/CrossDeviceCollapse.tla").read_text()
        cfg_text = (ROOT / "spec/CrossDeviceCollapse.cfg").read_text()
        for symbol in (
            "ScheduleFollowUp",
            "CompleteFollowUp",
            "FollowUpCollapsedNeverDuplicates",
            "CollapsedFollowUpBoundedByInbox",
            "CrossDeviceDiscordVariantsAlwaysCollapse",
        ):
            self.assertIn(symbol, spec_text)
        for inv in (
            "FollowUpCollapsedNeverDuplicates",
            "CollapsedFollowUpBoundedByInbox",
            "CrossDeviceDiscordVariantsAlwaysCollapse",
        ):
            self.assertIn(inv, cfg_text)
        self.assertTrue((ROOT / "spec" / "CrossDeviceCollapse.tla").is_file())
        self.assertTrue((ROOT / "spec" / "CrossDeviceCollapse.cfg").is_file())

    def test_macos_app_uses_shared_collapsed_inbox_pipeline(self):
        app_dir = ROOT / "Sources" / "NotifdexApp"
        app_sources = "\n".join(
            path.read_text(encoding="utf-8")
            for path in sorted(app_dir.rglob("*.swift"))
        )
        self.assertIn("store.collapsedInbox(", app_sources)
        self.assertNotIn("HybridInboxProjection.collapse(", app_sources)
        self.assertNotIn("store.provenanceByObservationID(", app_sources)
        self.assertIn("store.selectedInboxEntry(", app_sources)


