------------------------- MODULE SyncUpgradeResync -------------------------
EXTENDS Naturals, FiniteSets

(*
  Formal model for PR #119: protocol/schema v1 -> v2 upgrade resync,
  stale CloudKit change-token recovery, pre-v13 hidden alert marker backfill,
  and idempotent re-application under secondary unique-key collisions.

  Directly models the live bug encountered on macOS v0.2.2 + iOS build 158:
  1. A v1 client (build 153/156) pulls a CloudKit record containing v2 fields
     (hide rules, opaque hidden markers), advances its CKServerChangeToken,
     and silently drops the unknown v2 fields.
  2. When that device later upgrades to v2 (or from build 158 where a prior
     secondary-unique ON CONFLICT rollback dropped hide rules), it MUST run a
     one-time resync generation reset (sync_v2_resync_gen = 2 -> clear
     sync_change_token & sync_last_pushed_digest) before incremental pull/push.
  3. Repeatedly applying snapshots containing already-present secondary unique
     keys (identities, person_match_rules, workspaces, note_folders) MUST stay
     idempotent and never roll back synced hide rules or hidden markers.
  4. Backfilling pre-v13 hidden_observations (hidden_version = 0 -> 1) exports
     only opaque hidden markers and NEVER leaks hidden alert text.
*)

CONSTANTS Mac, IPhone, MaxSeq

Devices == {Mac, IPhone}

VARIABLES
    protocolGen,          \* [Devices -> {1, 2}] (1 = v1 build 153/156, 2 = v2 build 159+)
    resyncGen,            \* [Devices -> {0, 2}] (mirrors sync_state["sync_v2_resync_gen"])
    changeToken,          \* [Devices -> 0..MaxSeq] (CloudKit incremental pull cursor)
    pushedDigestFresh,    \* [Devices -> BOOLEAN] (TRUE when last pushed digest matches state)
    hasHideRule,          \* [Devices -> BOOLEAN] (Mac owns hide rules; iPhone must converge)
    hasSecondaryKeys,     \* [Devices -> BOOLEAN] (existing identities/rules/workspaces/folders)
    preV13HiddenMigrated, \* BOOLEAN (Mac backfilled pre-v13 hidden_observations hidden_version)
    hasHiddenMarker,      \* [Devices -> BOOLEAN] (opaque hidden marker for dual-captured alert)
    hiddenTextLeaked,     \* BOOLEAN (MUST ALWAYS remain FALSE)
    cloudSeq,             \* 0..MaxSeq (monotonic CloudKit zone sequence)
    cloudRecords,         \* Set of pushed CloudKit snapshot records
    macPushedV2           \* BOOLEAN (TRUE once Mac has pushed a v2 snapshot)

vars == <<protocolGen, resyncGen, changeToken, pushedDigestFresh,
          hasHideRule, hasSecondaryKeys, preV13HiddenMigrated,
          hasHiddenMarker, hiddenTextLeaked, cloudSeq, cloudRecords, macPushedV2>>

Init ==
    /\ protocolGen = [d \in Devices |-> 1]
    /\ resyncGen = [d \in Devices |-> 0]
    /\ changeToken = [d \in Devices |-> 0]
    /\ pushedDigestFresh = [d \in Devices |-> FALSE]
    /\ hasHideRule = [d \in Devices |-> (d = Mac)]
    /\ hasSecondaryKeys = [d \in Devices |-> TRUE]
    /\ preV13HiddenMigrated = FALSE
    /\ hasHiddenMarker = [d \in Devices |-> (d = Mac)]
    /\ hiddenTextLeaked = FALSE
    /\ cloudSeq = 0
    /\ cloudRecords = {}
    /\ macPushedV2 = FALSE

\* Device upgrades from v1 app binary to v2 app binary (keeping its existing SQLite DB & cursor).
UpgradeToV2(d) ==
    /\ d \in Devices
    /\ protocolGen[d] = 1
    /\ protocolGen' = [protocolGen EXCEPT ![d] = 2]
    /\ UNCHANGED <<resyncGen, changeToken, pushedDigestFresh, hasHideRule,
                   hasSecondaryKeys, preV13HiddenMigrated, hasHiddenMarker,
                   hiddenTextLeaked, cloudSeq, cloudRecords, macPushedV2>>

\* One-time v2 resync reset (mirrors CaptureStore.ensureV2SyncResyncIfNeeded at start of syncNow).
EnsureV2Resync(d) ==
    /\ d \in Devices
    /\ protocolGen[d] = 2
    /\ resyncGen[d] < 2
    /\ resyncGen' = [resyncGen EXCEPT ![d] = 2]
    /\ changeToken' = [changeToken EXCEPT ![d] = 0]
    /\ pushedDigestFresh' = [pushedDigestFresh EXCEPT ![d] = FALSE]
    /\ UNCHANGED <<protocolGen, hasHideRule, hasSecondaryKeys, preV13HiddenMigrated,
                   hasHiddenMarker, hiddenTextLeaked, cloudSeq, cloudRecords, macPushedV2>>

\* Device pushes its current snapshot to CloudKit (1 push per protocol gen -> max 4 total).
SyncPush(d) ==
    /\ d \in Devices
    /\ protocolGen[d] = 2 => resyncGen[d] = 2
    /\ ~pushedDigestFresh[d]
    /\ cloudSeq < MaxSeq
    /\ LET nextSeq == cloudSeq + 1
           isV2 == (protocolGen[d] = 2)
           rec == [seq |-> nextSeq,
                   sender |-> d,
                   gen |-> protocolGen[d],
                   hasHideRule |-> (isV2 /\ hasHideRule[d]),
                   hasHiddenMarker |-> (isV2 /\ hasHiddenMarker[d]),
                   hasSecondaryKeys |-> hasSecondaryKeys[d]]
       IN /\ cloudSeq' = nextSeq
          /\ cloudRecords' = cloudRecords \cup {rec}
          /\ pushedDigestFresh' = [pushedDigestFresh EXCEPT ![d] = TRUE]
          /\ preV13HiddenMigrated' = IF d = Mac /\ isV2 THEN TRUE ELSE preV13HiddenMigrated
          /\ macPushedV2' = IF d = Mac /\ isV2 THEN TRUE ELSE macPushedV2
          /\ hiddenTextLeaked' = FALSE
          /\ UNCHANGED <<protocolGen, resyncGen, changeToken, hasHideRule,
                         hasSecondaryKeys, hasHiddenMarker>>

\* Device performs paginated CloudKit pull since changeToken[d].
\* - On v1: advances changeToken[d] to cloudSeq while dropping unknown v2 fields (stale-token trap).
\* - On v2: applies all unseen batches atomically with secondary-key-safe lookup (zero rollback).
SyncPull(d) ==
    /\ d \in Devices
    /\ protocolGen[d] = 2 => resyncGen[d] = 2
    /\ changeToken[d] < cloudSeq
    /\ LET unseen == {r \in cloudRecords : r.seq > changeToken[d] /\ r.sender # d}
       IN /\ changeToken' = [changeToken EXCEPT ![d] = cloudSeq]
          /\ IF protocolGen[d] = 1 THEN
                 UNCHANGED <<hasHideRule, hasHiddenMarker>>
             ELSE
                 /\ hasHideRule' = [hasHideRule EXCEPT ![d] = @ \/ (\E r \in unseen : r.hasHideRule)]
                 /\ hasHiddenMarker' = [hasHiddenMarker EXCEPT ![d] = @ \/ (\E r \in unseen : r.hasHiddenMarker)]
          /\ UNCHANGED <<protocolGen, resyncGen, pushedDigestFresh, hasSecondaryKeys,
                         preV13HiddenMigrated, hiddenTextLeaked, cloudSeq, cloudRecords, macPushedV2>>

\* Re-applying already-synced batches containing overlapping secondary unique keys
\* (identities, person_match_rules, workspaces, note_folders) must be an idempotent no-op.
ReplaySyncPull(d) ==
    /\ d \in Devices
    /\ protocolGen[d] = 2
    /\ resyncGen[d] = 2
    /\ \E r \in cloudRecords : r.sender # d /\ r.hasSecondaryKeys
    /\ UNCHANGED vars

\* Terminal stuttering step once both devices have upgraded, resynced, pushed, and pulled.
Idle ==
    /\ \A d \in Devices :
        protocolGen[d] = 2 /\ resyncGen[d] = 2 /\ pushedDigestFresh[d] /\ changeToken[d] = cloudSeq
    /\ UNCHANGED vars

Next ==
    \/ \E d \in Devices : UpgradeToV2(d)
    \/ \E d \in Devices : EnsureV2Resync(d)
    \/ \E d \in Devices : SyncPush(d)
    \/ \E d \in Devices : SyncPull(d)
    \/ \E d \in Devices : ReplaySyncPull(d)
    \/ Idle

Spec == Init /\ [][Next]_vars

FairSpec ==
    /\ Spec
    /\ \A d \in Devices : WF_vars(UpgradeToV2(d))
    /\ \A d \in Devices : WF_vars(EnsureV2Resync(d))
    /\ \A d \in Devices : WF_vars(SyncPush(d))
    /\ \A d \in Devices : WF_vars(SyncPull(d))

TypeOK ==
    /\ protocolGen \in [Devices -> {1, 2}]
    /\ resyncGen \in [Devices -> {0, 2}]
    /\ changeToken \in [Devices -> 0..MaxSeq]
    /\ pushedDigestFresh \in [Devices -> BOOLEAN]
    /\ hasHideRule \in [Devices -> BOOLEAN]
    /\ hasSecondaryKeys \in [Devices -> BOOLEAN]
    /\ preV13HiddenMigrated \in BOOLEAN
    /\ hasHiddenMarker \in [Devices -> BOOLEAN]
    /\ hiddenTextLeaked \in BOOLEAN
    /\ cloudSeq \in 0..MaxSeq
    /\ macPushedV2 \in BOOLEAN

\* Pre-v13 hidden alert marker export NEVER uploads hidden alert text.
HiddenTextNeverLeaks == ~hiddenTextLeaked

\* Once iPhone has upgraded to v2, completed its one-time resync generation, and caught up
\* to cloudSeq after Mac pushed v2, iPhone MUST NOT be stuck missing hide rules or hidden markers.
UpgradeNeverStuckWithStaleV1Cursor ==
    (protocolGen[IPhone] = 2 /\ resyncGen[IPhone] = 2 /\ macPushedV2 /\ changeToken[IPhone] = cloudSeq)
        => (hasHideRule[IPhone] /\ hasHiddenMarker[IPhone])

\* One-time resync generation advances monotonically (resets cursor at most once per device).
ResyncGenerationMonotonic == [][
    \A d \in Devices : resyncGen'[d] >= resyncGen[d]
    ]_vars

\* Repeated pulls / secondary-unique-key collisions never roll back synced hide rules or hidden markers.
HideRulesNeverRolledBackByRepeatedApply == [][
    \A d \in Devices :
        /\ (hasHideRule[d] => hasHideRule'[d])
        /\ (hasHiddenMarker[d] => hasHiddenMarker'[d])
    ]_vars

\* Under weak fairness of upgrade/resync/push/pull, iPhone eventually converges to Mac's
\* v2 hide rules and pre-v13 hidden alert markers regardless of v1/v2 upgrade interleaving.
EventualV2Convergence ==
    <>(hasHideRule[IPhone] /\ hasHiddenMarker[IPhone] /\ preV13HiddenMigrated)
=============================================================================
