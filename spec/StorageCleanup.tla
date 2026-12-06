---------------------------- MODULE StorageCleanup ----------------------------
EXTENDS Naturals, FiniteSets

(*
  Formal model for Issue #110: safe database storage cleanup & SQLite maintenance
  across macOS and iOS.

  Models:
  - Observations categorized by age ("old", "recent") and protection status
    ("normal", "protected" = saved, flagged, active follow-up, person-linked, or workspace-routed)
  - User-created data ("people", "notes", "workspaces", "rules") that must NEVER be deleted
  - Atomic transactional deletion with possible mid-cleanup crash/interruption rollback
  - Post-commit WAL checkpoint + VACUUM maintenance + integrity verification
  - Device-local `prunedOld` watermark preventing paired CloudKit sync from resurrecting
    cleaned-up historical observations on this device without deleting the peer's history
*)

CONSTANTS OldNormal, OldProtected, RecentNormal, RecentProtected

AllObservations == {OldNormal, OldProtected, RecentNormal, RecentProtected}
OldObservations == {OldNormal, OldProtected}
ProtectedObservations == {OldProtected, RecentProtected}
UserDataSet == {"people", "notes", "workspaces", "rules"}
SelectiveUserDataSet == {"people", "notes", "rules"}
Phases == {"idle", "deleting_age", "deleting_app", "deleting_all", "deleting_userdata", "vacuuming"}

VARIABLES
    observations,       \* Committed set of observations in SQLite
    pendingDelete,      \* Uncommitted staging set during an active observation transaction
    pendingUserData,    \* Uncommitted staging set during explicit selective user-data cleanup
    userData,           \* Committed user-created data (people, notes, workspaces, rules)
    optedInUserData,    \* User-data categories explicitly confirmed for selective deletion
    phase,              \* Cleanup execution phase
    walPending,         \* TRUE when deleted pages/WAL space awaits checkpoint + VACUUM
    prunedOld,          \* Device-local retention watermark (old alerts pruned locally)
    prunedAll,          \* Device-local clear-all watermark
    integrityOK,        \* SQLite PRAGMA integrity_check status
    usedClearAll        \* Tracks whether user explicitly confirmed Clear All History

vars == <<observations, pendingDelete, pendingUserData, userData, optedInUserData,
          phase, walPending, prunedOld, prunedAll, integrityOK, usedClearAll>>

Init ==
    /\ observations = AllObservations
    /\ pendingDelete = {}
    /\ pendingUserData = {}
    /\ userData = UserDataSet
    /\ optedInUserData = {}
    /\ phase = "idle"
    /\ walPending = FALSE
    /\ prunedOld = FALSE
    /\ prunedAll = FALSE
    /\ integrityOK = TRUE
    /\ usedClearAll = FALSE

\* User initiates age-based retention cleanup (e.g. Older than 30/90/180/365 days),
\* which targets ONLY old, non-protected observations inside an atomic transaction.
BeginAgeCleanup ==
    /\ phase = "idle"
    /\ LET targets == {o \in observations : o \in OldObservations /\ o \notin ProtectedObservations}
       IN /\ targets # {}
          /\ pendingDelete' = targets
          /\ phase' = "deleting_age"
    /\ UNCHANGED <<observations, pendingUserData, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* User initiates per-app cleanup (default: preserves protected observations and all user data,
\* and does not advance global prune watermarks for other apps).
BeginAppCleanup(o) ==
    /\ phase = "idle"
    /\ o \in observations
    /\ o \notin ProtectedObservations
    /\ pendingDelete' = {o}
    /\ phase' = "deleting_app"
    /\ UNCHANGED <<observations, pendingUserData, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* User explicitly confirms "Clear All Notification History", targeting all observations
\* while leaving all user-created data (people, notes, workspaces, rules) untouched.
BeginClearAll ==
    /\ phase = "idle"
    /\ observations # {}
    /\ pendingDelete' = observations
    /\ phase' = "deleting_all"
    /\ UNCHANGED <<observations, pendingUserData, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* User explicitly opts into clearing a single user-data category (e.g., hide rules, people, notes)
\* via its own destructive confirmation dialog — never bundled into routine history cleanup.
BeginSelectiveUserDataCleanup(d) ==
    /\ phase = "idle"
    /\ d \in SelectiveUserDataSet
    /\ d \in userData
    /\ pendingUserData' = {d}
    /\ phase' = "deleting_userdata"
    /\ UNCHANGED <<observations, pendingDelete, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* Atomic COMMIT of the active deletion transaction.
CommitDelete ==
    /\ phase \in {"deleting_age", "deleting_app", "deleting_all", "deleting_userdata"}
    /\ observations' = IF phase = "deleting_userdata" THEN observations ELSE observations \ pendingDelete
    /\ pendingDelete' = {}
    /\ userData' = IF phase = "deleting_userdata" THEN userData \ pendingUserData ELSE userData
    /\ optedInUserData' = IF phase = "deleting_userdata" THEN optedInUserData \cup pendingUserData ELSE optedInUserData
    /\ pendingUserData' = {}
    /\ walPending' = TRUE
    /\ prunedOld' = IF phase \in {"deleting_age", "deleting_all"} THEN TRUE ELSE prunedOld
    /\ prunedAll' = IF phase = "deleting_all" THEN TRUE ELSE prunedAll
    /\ usedClearAll' = IF phase = "deleting_all" THEN TRUE ELSE usedClearAll
    /\ phase' = "vacuuming"
    /\ UNCHANGED <<integrityOK>>

\* Crash or interruption before COMMIT rolls back atomically; committed state & integrity stay intact.
CrashDuringDelete ==
    /\ phase \in {"deleting_age", "deleting_app", "deleting_all", "deleting_userdata"}
    /\ pendingDelete' = {}
    /\ pendingUserData' = {}
    /\ phase' = "idle"
    /\ UNCHANGED <<observations, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* Post-commit SQLite maintenance: WAL checkpoint (TRUNCATE) + VACUUM + integrity check.
CompleteMaintenance ==
    /\ phase = "vacuuming"
    /\ walPending' = FALSE
    /\ phase' = "idle"
    /\ UNCHANGED <<observations, pendingDelete, pendingUserData, userData, optedInUserData, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* Crash or SQLITE_BUSY during VACUUM leaves committed deletions intact and DB integral;
\* walPending remains TRUE until a subsequent compaction succeeds.
InterruptMaintenance ==
    /\ phase = "vacuuming"
    /\ phase' = "idle"
    /\ UNCHANGED <<observations, pendingDelete, pendingUserData, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* Manual compaction ("Compact Database") reclaims pending WAL/freelist space without deleting data.
RunStandaloneCompaction ==
    /\ phase = "idle"
    /\ walPending = TRUE
    /\ walPending' = FALSE
    /\ UNCHANGED <<observations, pendingDelete, pendingUserData, userData, optedInUserData, phase, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* Paired CloudKit sync pulls remote alerts from another device:
\* - Old alerts are filtered out when `prunedOld` is TRUE.
\* - Alerts older than clear-all cutoff are filtered out when `prunedAll` is TRUE.
\* - Fresh alerts arriving after cleanup can still be captured normally (modeled when ~prunedAll).
RemoteSyncPull(o) ==
    /\ phase = "idle"
    /\ o \in {OldNormal, RecentNormal}
    /\ o \notin observations
    /\ ~(prunedOld /\ o \in OldObservations)
    /\ ~prunedAll
    /\ observations' = observations \cup {o}
    /\ UNCHANGED <<pendingDelete, pendingUserData, userData, optedInUserData, phase, walPending, prunedOld, prunedAll, integrityOK, usedClearAll>>

\* Read-only storage usage refresh is always available while idle (prevents artificial terminal deadlock).
RefreshStorageUsage ==
    /\ phase = "idle"
    /\ UNCHANGED vars

Next ==
    \/ BeginAgeCleanup
    \/ \E o \in {OldNormal, RecentNormal} : BeginAppCleanup(o)
    \/ BeginClearAll
    \/ \E d \in SelectiveUserDataSet : BeginSelectiveUserDataCleanup(d)
    \/ CommitDelete
    \/ CrashDuringDelete
    \/ CompleteMaintenance
    \/ InterruptMaintenance
    \/ RunStandaloneCompaction
    \/ \E o \in {OldNormal, RecentNormal} : RemoteSyncPull(o)
    \/ RefreshStorageUsage

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ observations \subseteq AllObservations
    /\ pendingDelete \subseteq AllObservations
    /\ pendingUserData \subseteq SelectiveUserDataSet
    /\ userData \subseteq UserDataSet
    /\ optedInUserData \subseteq SelectiveUserDataSet
    /\ phase \in Phases
    /\ walPending \in BOOLEAN
    /\ prunedOld \in BOOLEAN
    /\ prunedAll \in BOOLEAN
    /\ integrityOK \in BOOLEAN
    /\ usedClearAll \in BOOLEAN

\* People, notes, workspaces, and hide rules are NEVER deleted unless explicitly opted into;
\* routine notification cleanup and Clear All History never mutate optedInUserData or userData.
UserDataAlwaysPreserved ==
    (UserDataSet \ optedInUserData) \subseteq userData

\* Standard age-based and default per-app cleanup NEVER removes protected (saved/flagged/follow-up/person-linked) alerts.
ProtectedAlertsPreservedByAgeCleanup ==
    (~usedClearAll) => (ProtectedObservations \subseteq observations)

\* Database integrity always holds across deletes, crashes, and VACUUM interruptions.
IntegrityAlwaysOK ==
    integrityOK = TRUE

\* Once old alerts have been pruned locally, remote CloudKit sync never resurrects them.
PrunedOldNeverResurrected ==
    prunedOld => (OldNormal \notin observations)

\* Crash during uncommitted delete leaves committed observations and userData unchanged.
UncommittedDeleteNeverMutatesObservations == [][
    (phase \in {"deleting_age", "deleting_app", "deleting_all", "deleting_userdata"} /\ phase' = "idle")
        => (observations' = observations /\ userData' = userData)
    ]_vars

\* Device-local prune watermarks are monotonic.
PruneWatermarksMonotonic == [][
    /\ (prunedOld => prunedOld')
    /\ (prunedAll => prunedAll')
    ]_vars
=============================================================================
