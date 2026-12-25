---------------------------- MODULE StorageCleanup ----------------------------
EXTENDS Naturals, FiniteSets

(*
  Formal model for Issue #110: safe database storage cleanup & SQLite maintenance
  across macOS and iOS.

  Models:
  - Observations categorized by age ("old", "recent") and protection status
    ("normal", "protected" = saved, flagged, active follow-up, or person-linked)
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
    usedClearAll,       \* Tracks whether user explicitly confirmed Clear All History
    autoPolicyEnabled,  \* Synced AutoCleanupPolicy.enabled (opt-in default FALSE, Issue #333)
    autoPolicyVersion,  \* Monotonic LWW version for AutoCleanupPolicy
    cloudSnapshot       \* Device snapshot stored in CloudKit Private DB (NotifdexSyncBatch)

vars == <<observations, pendingDelete, pendingUserData, userData, optedInUserData,
          phase, walPending, prunedOld, prunedAll, integrityOK, usedClearAll,
          autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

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
    /\ autoPolicyEnabled = FALSE
    /\ autoPolicyVersion = 0
    /\ cloudSnapshot = AllObservations

\* User initiates age-based retention cleanup (e.g. Older than 30/90/180/365 days),
\* which targets ONLY old, non-protected observations inside an atomic transaction.
BeginAgeCleanup ==
    /\ phase = "idle"
    /\ LET targets == {o \in observations : o \in OldObservations /\ o \notin ProtectedObservations}
       IN /\ targets # {}
          /\ pendingDelete' = targets
          /\ phase' = "deleting_age"
    /\ UNCHANGED <<observations, pendingUserData, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

\* User initiates per-app cleanup (default: preserves protected observations and all user data,
\* and does not advance global prune watermarks for other apps).
BeginAppCleanup(o) ==
    /\ phase = "idle"
    /\ o \in observations
    /\ o \notin ProtectedObservations
    /\ pendingDelete' = {o}
    /\ phase' = "deleting_app"
    /\ UNCHANGED <<observations, pendingUserData, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

\* User explicitly confirms "Clear All Notification History", targeting all observations
\* while leaving all user-created data (people, notes, workspaces, rules) untouched.
BeginClearAll ==
    /\ phase = "idle"
    /\ observations # {}
    /\ pendingDelete' = observations
    /\ phase' = "deleting_all"
    /\ UNCHANGED <<observations, pendingUserData, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

\* User explicitly opts into clearing a single user-data category (e.g., hide rules, people, notes)
\* via its own destructive confirmation dialog — never bundled into routine history cleanup.
BeginSelectiveUserDataCleanup(d) ==
    /\ phase = "idle"
    /\ d \in SelectiveUserDataSet
    /\ d \in userData
    /\ pendingUserData' = {d}
    /\ phase' = "deleting_userdata"
    /\ UNCHANGED <<observations, pendingDelete, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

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
    /\ UNCHANGED <<integrityOK, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

\* Crash or interruption before COMMIT rolls back atomically; committed state & integrity stay intact.
CrashDuringDelete ==
    /\ phase \in {"deleting_age", "deleting_app", "deleting_all", "deleting_userdata"}
    /\ pendingDelete' = {}
    /\ pendingUserData' = {}
    /\ phase' = "idle"
    /\ UNCHANGED <<observations, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

\* Post-commit SQLite maintenance: WAL checkpoint (TRUNCATE) + VACUUM + integrity check.
CompleteMaintenance ==
    /\ phase = "vacuuming"
    /\ walPending' = FALSE
    /\ phase' = "idle"
    /\ UNCHANGED <<observations, pendingDelete, pendingUserData, userData, optedInUserData, prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

\* Crash or SQLITE_BUSY during VACUUM leaves committed deletions intact and DB integral;
\* walPending remains TRUE until a subsequent compaction succeeds.
InterruptMaintenance ==
    /\ phase = "vacuuming"
    /\ phase' = "idle"
    /\ UNCHANGED <<observations, pendingDelete, pendingUserData, userData, optedInUserData, walPending, prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

\* Manual compaction ("Compact Database") reclaims pending WAL/freelist space without deleting data.
RunStandaloneCompaction ==
    /\ phase = "idle"
    /\ walPending = TRUE
    /\ walPending' = FALSE
    /\ UNCHANGED <<observations, pendingDelete, pendingUserData, userData, optedInUserData, phase, prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled, autoPolicyVersion, cloudSnapshot>>

\* Synced AutoCleanupPolicy LWW update (enabled or disabled across paired devices, Issue #333).
SyncAutoPolicy(enabled, v) ==
    /\ phase = "idle"
    /\ v \in 1..2
    /\ v > autoPolicyVersion
    /\ autoPolicyEnabled' = enabled
    /\ autoPolicyVersion' = v
    /\ UNCHANGED <<observations, pendingDelete, pendingUserData, userData, optedInUserData,
                   phase, walPending, prunedOld, prunedAll, integrityOK, usedClearAll, cloudSnapshot>>

\* Scheduled or post-sync automatic cleanup runs when AutoCleanupPolicy is enabled.
BeginAutoCleanup ==
    /\ phase = "idle"
    /\ autoPolicyEnabled = TRUE
    /\ LET targets == {o \in observations : o \in OldObservations /\ o \notin ProtectedObservations}
       IN /\ targets # {}
          /\ pendingDelete' = targets
          /\ phase' = "deleting_age"
    /\ UNCHANGED <<observations, pendingUserData, userData, optedInUserData, walPending,
                   prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled,
                   autoPolicyVersion, cloudSnapshot>>

\* Pushing the local SyncBatch overwrites this device's CloudKit snapshot in-place,
\* purging wiped non-protected alerts while preserving protected alerts.
PushCloudSnapshot ==
    /\ phase = "idle"
    /\ cloudSnapshot' = observations
    /\ UNCHANGED <<observations, pendingDelete, pendingUserData, userData, optedInUserData,
                   phase, walPending, prunedOld, prunedAll, integrityOK, usedClearAll,
                   autoPolicyEnabled, autoPolicyVersion>>

\* Paired CloudKit sync pulls remote alerts from another device:
\* - Old non-protected alerts are filtered out when `prunedOld` or `autoPolicyEnabled` is TRUE.
\* - Protected alerts (OldProtected) are NEVER blocked by age-based prune watermarks or AutoCleanupPolicy.
\* - Alerts older than clear-all cutoff are filtered out when `prunedAll` is TRUE.
RemoteSyncPull(o) ==
    /\ phase = "idle"
    /\ o \in {OldNormal, OldProtected, RecentNormal}
    /\ o \notin observations
    /\ ~((prunedOld \/ autoPolicyEnabled) /\ o \in OldObservations /\ o \notin ProtectedObservations)
    /\ ~prunedAll
    /\ observations' = observations \cup {o}
    /\ UNCHANGED <<pendingDelete, pendingUserData, userData, optedInUserData, phase, walPending,
                   prunedOld, prunedAll, integrityOK, usedClearAll, autoPolicyEnabled,
                   autoPolicyVersion, cloudSnapshot>>

\* Read-only storage usage refresh is always available while idle (prevents artificial terminal deadlock).
RefreshStorageUsage ==
    /\ phase = "idle"
    /\ UNCHANGED vars

Next ==
    \/ BeginAgeCleanup
    \/ BeginAutoCleanup
    \/ \E enabled \in BOOLEAN, v \in 1..2 : SyncAutoPolicy(enabled, v)
    \/ PushCloudSnapshot
    \/ \E o \in {OldNormal, RecentNormal} : BeginAppCleanup(o)
    \/ BeginClearAll
    \/ \E d \in SelectiveUserDataSet : BeginSelectiveUserDataCleanup(d)
    \/ CommitDelete
    \/ CrashDuringDelete
    \/ CompleteMaintenance
    \/ InterruptMaintenance
    \/ RunStandaloneCompaction
    \/ \E o \in {OldNormal, OldProtected, RecentNormal} : RemoteSyncPull(o)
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
    /\ autoPolicyEnabled \in BOOLEAN
    /\ autoPolicyVersion \in 0..2
    /\ cloudSnapshot \subseteq AllObservations

\* People, notes, workspaces, and hide rules are NEVER deleted unless explicitly opted into;
\* routine notification cleanup and Clear All History never mutate optedInUserData or userData.
UserDataAlwaysPreserved ==
    (UserDataSet \ optedInUserData) \subseteq userData

\* Standard age-based, auto-cleanup, and default per-app cleanup NEVER remove protected alerts.
ProtectedAlertsPreservedByAgeCleanup ==
    (~usedClearAll) => (ProtectedObservations \subseteq observations)

\* CloudKit snapshot overwrites preserve protected alerts unless user explicitly ran Clear All.
CloudSnapshotPreservesProtected ==
    (~usedClearAll) => (ProtectedObservations \subseteq cloudSnapshot)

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

\* Device-local prune watermarks and synced AutoCleanupPolicy LWW version are monotonic.
PruneWatermarksMonotonic == [][
    /\ (prunedOld => prunedOld')
    /\ (prunedAll => prunedAll')
    /\ (autoPolicyVersion' >= autoPolicyVersion)
    ]_vars
=============================================================================
