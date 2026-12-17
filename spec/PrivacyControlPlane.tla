----------------------- MODULE PrivacyControlPlane -----------------------
(*
 * Formal model for Issue #356: Dedicated Privacy Control Plane (Spec-vs-Status,
 * orthogonal Sync & Local AI gates, widening Plan/Diff confirmation with high-risk
 * acknowledgment, non-destructive tightening, runtime drift detection, #231 remote
 * CloudKit snapshot honesty, and strict App Review 5.1.2(i) iOS platform isolation).
 *
 * Mirrors:
 *   - Sources/NotifdexCore/PrivacyControlPlane.swift  (PrivacyPolicySpec, PrivacyPolicyProjection)
 *   - Sources/NotifdexCore/PrivacyRuntimeStatus.swift (PrivacyRuntimeStatus, PrivacyDriftEvaluator)
 *   - Sources/NotifdexCore/PrivacyChangePlanner.swift (PrivacyChangePlan, PrivacyPolicyPlanner)
 *   - Sources/NotifdexApp/AppModel.swift & PrivacyChangePlanSheet.swift
 *   - ios/NotifdexiOS/UI/AppViewModel.swift & PrivacyControlView.swift
 *
 * Safety Invariants & Action Properties:
 *   - TypeOK
 *   - IOSPlatformIsolation
 *   - DriftDetectionSoundness
 *   - RemoteSnapshotHonesty
 *   - NoSilentWidening
 *   - HighRiskWideningRequiresAck
 *   - TighteningPreservesCuratedRules
 *)
EXTENDS Naturals

Platforms == {"macos", "ios"}
SyncModes == {"off", "manual", "auto"}
AllowlistModes == {"empty", "explicit", "legacy_unrestricted"}
CloudKitStatuses == {"available", "account_unavailable", "unentitled"}
LocalFileHealths == {"healthy", "perms_too_open", "disk_digest_drift"}

PendingPlans == {
    "none",
    "enable_sync",
    "enable_auto_sync",
    "enable_fda_silent",
    "enable_agent",
    "widen_allowlist",
    "disable_safeguards",
    "import_legacy_unrestricted"
}

HighRiskPlans == {"disable_safeguards", "import_legacy_unrestricted"}

IOSAllowedPlans == {"none", "enable_sync", "enable_auto_sync"}

VARIABLES
    platform,               \* "macos" | "ios" (immutable after Init)
    fdaSilentRecovery,      \* CaptureSettings.silentDatabaseRecoveryEnabled (macOS only)
    syncMode,               \* "off" | "manual" | "auto"
    localAgentEnabled,      \* AgentReadPolicy.enabled (macOS only)
    allowlistMode,          \* "empty" (v2 default-deny) | "explicit" | "legacy_unrestricted" (v1 nil)
    safeguardsAllOn,        \* AgentProtectionFlags.allEnabled (macOS only)
    axGranted,              \* macOS AXIsProcessTrusted() (TRUE on iOS)
    fdaOSGranted,           \* macOS UserNotedRecoveryReader.isReadable() (FALSE on iOS)
    cloudKitStatus,         \* "available" | "account_unavailable" | "unentitled"
    hasPreviouslySynced,    \* TRUE once this device has pushed a CloudKit snapshot
    remoteSnapshotRetained, \* #231: TRUE once a remote snapshot exists in Private CloudKit
    localFileHealth,        \* "healthy" | "perms_too_open" | "disk_digest_drift" (macOS only)
    pendingPlan,            \* Active widening plan awaiting confirmation, or "none"
    pendingAcked            \* Explicit acknowledgment checkbox for HighRiskPlans

vars == <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
          allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
          cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
          localFileHealth, pendingPlan, pendingAcked>>

\* --- Derived Drift Predicates (mirrors PrivacyDriftEvaluator.evaluate) ---

DriftAXRevoked ==
    (platform = "macos") /\ ~axGranted

\* Optional FDA: ungranted FDA is NEVER drift; granted OS FDA while paused in Notifdex is calm .info.
DriftFDAMismatchInfo ==
    (platform = "macos") /\ fdaOSGranted /\ ~fdaSilentRecovery

DriftCKUnentitled ==
    (syncMode # "off") /\ (cloudKitStatus = "unentitled")

DriftCKAccountUnavailable ==
    (syncMode # "off") /\ (cloudKitStatus = "account_unavailable")

DriftFilePerms ==
    (platform = "macos") /\ (localFileHealth = "perms_too_open")

DriftDiskDigest ==
    (platform = "macos") /\ (localFileHealth = "disk_digest_drift")

DriftLegacyAllowlist ==
    (platform = "macos") /\ (allowlistMode = "legacy_unrestricted")

\* Honest #231 informational notice when sync is off after a previous CloudKit push.
DriftRemoteSnapshotInfo ==
    (syncMode = "off") /\ remoteSnapshotRetained

HasCriticalDrift ==
    \/ DriftCKUnentitled
    \/ DriftFilePerms
    \/ DriftDiskDigest
    \/ (DriftLegacyAllowlist /\ localAgentEnabled)

HasWarningDrift ==
    \/ DriftAXRevoked
    \/ DriftCKAccountUnavailable
    \/ (DriftLegacyAllowlist /\ ~localAgentEnabled)

HasIssueDrift == HasCriticalDrift \/ HasWarningDrift

\* --- Widening & Tightening Step Predicates (mirrors PrivacyPolicyPlanner.plan) ---

SyncModeRank(m) ==
    IF m = "off" THEN 0
    ELSE IF m = "manual" THEN 1
    ELSE 2

AllowlistRank(m) ==
    IF m = "empty" THEN 0
    ELSE IF m = "explicit" THEN 1
    ELSE 2

IsSyncWideningStep ==
    SyncModeRank(syncMode') > SyncModeRank(syncMode)

IsFDAWideningStep ==
    ~fdaSilentRecovery /\ fdaSilentRecovery'

IsAgentEnableWideningStep ==
    ~localAgentEnabled /\ localAgentEnabled'

IsAllowlistWideningStep ==
    AllowlistRank(allowlistMode') > AllowlistRank(allowlistMode)

IsSafeguardWeakeningStep ==
    safeguardsAllOn /\ ~safeguardsAllOn'

IsWideningStep ==
    \/ IsSyncWideningStep
    \/ IsFDAWideningStep
    \/ IsAgentEnableWideningStep
    \/ IsAllowlistWideningStep
    \/ IsSafeguardWeakeningStep

IsHighRiskWideningStep ==
    \/ IsSafeguardWeakeningStep
    \/ (allowlistMode # "legacy_unrestricted" /\ allowlistMode' = "legacy_unrestricted")

IsAgentDisableStep ==
    localAgentEnabled /\ ~localAgentEnabled'

\* --- Initial State ---

Init ==
    /\ platform \in Platforms
    /\ fdaSilentRecovery = (platform = "macos")
    /\ syncMode = "off"
    /\ localAgentEnabled = FALSE
    /\ allowlistMode \in IF platform = "macos" THEN {"empty", "legacy_unrestricted"} ELSE {"empty"}
    /\ safeguardsAllOn = TRUE
    /\ axGranted = TRUE
    /\ fdaOSGranted \in IF platform = "macos" THEN BOOLEAN ELSE {FALSE}
    /\ cloudKitStatus = "available"
    /\ hasPreviouslySynced = FALSE
    /\ remoteSnapshotRetained = FALSE
    /\ localFileHealth = "healthy"
    /\ pendingPlan = "none"
    /\ pendingAcked = FALSE

\* --- Plan / Diff Confirmation Workflow ---

CanPropose(p) ==
    CASE p = "enable_sync" ->
            syncMode = "off"
      [] p = "enable_auto_sync" ->
            syncMode = "manual"
      [] p = "enable_fda_silent" ->
            platform = "macos" /\ ~fdaSilentRecovery
      [] p = "enable_agent" ->
            platform = "macos" /\ ~localAgentEnabled
      [] p = "widen_allowlist" ->
            platform = "macos" /\ allowlistMode = "empty"
      [] p = "disable_safeguards" ->
            platform = "macos" /\ safeguardsAllOn
      [] p = "import_legacy_unrestricted" ->
            platform = "macos" /\ allowlistMode # "legacy_unrestricted"
      [] OTHER -> FALSE

ProposeChange(p) ==
    /\ pendingPlan = "none"
    /\ p \in PendingPlans \ {"none"}
    /\ CanPropose(p)
    /\ pendingPlan' = p
    /\ pendingAcked' = FALSE
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   localFileHealth>>

AcknowledgeHighRiskPlan ==
    /\ pendingPlan \in HighRiskPlans
    /\ ~pendingAcked
    /\ pendingAcked' = TRUE
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   localFileHealth, pendingPlan>>

CancelPlan ==
    /\ pendingPlan # "none"
    /\ pendingPlan' = "none"
    /\ pendingAcked' = FALSE
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   localFileHealth>>

ConfirmWideningPlan ==
    /\ pendingPlan # "none"
    /\ (pendingPlan \in HighRiskPlans => pendingAcked)
    /\ syncMode' =
        IF pendingPlan \in {"enable_sync", "enable_auto_sync"} THEN "auto"
        ELSE syncMode
    /\ fdaSilentRecovery' =
        IF pendingPlan = "enable_fda_silent" THEN TRUE
        ELSE fdaSilentRecovery
    /\ localAgentEnabled' =
        IF pendingPlan = "enable_agent" THEN TRUE
        ELSE localAgentEnabled
    /\ allowlistMode' =
        IF pendingPlan = "widen_allowlist" THEN "explicit"
        ELSE IF pendingPlan = "import_legacy_unrestricted" THEN "legacy_unrestricted"
        ELSE allowlistMode
    /\ safeguardsAllOn' =
        IF pendingPlan = "disable_safeguards" THEN FALSE
        ELSE safeguardsAllOn
    /\ pendingPlan' = "none"
    /\ pendingAcked' = FALSE
    /\ UNCHANGED <<platform, axGranted, fdaOSGranted, cloudKitStatus,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth>>

\* --- Immediate Non-Destructive Tightening Actions ---

TightenDisableSync ==
    /\ pendingPlan = "none"
    /\ syncMode # "off"
    /\ syncMode' = "off"
    /\ UNCHANGED <<platform, fdaSilentRecovery, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   localFileHealth, pendingPlan, pendingAcked>>

TightenManualSyncOnly ==
    /\ pendingPlan = "none"
    /\ syncMode = "auto"
    /\ syncMode' = "manual"
    /\ UNCHANGED <<platform, fdaSilentRecovery, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   localFileHealth, pendingPlan, pendingAcked>>

TightenDisableFDASilent ==
    /\ pendingPlan = "none"
    /\ platform = "macos"
    /\ fdaSilentRecovery
    /\ fdaSilentRecovery' = FALSE
    /\ UNCHANGED <<platform, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   localFileHealth, pendingPlan, pendingAcked>>

\* Disabling Local AI preserves curated allowlistMode and safeguardsAllOn verbatim.
TightenDisableAgent ==
    /\ pendingPlan = "none"
    /\ platform = "macos"
    /\ localAgentEnabled
    /\ localAgentEnabled' = FALSE
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   localFileHealth, pendingPlan, pendingAcked>>

TightenClearAllowlist ==
    /\ pendingPlan = "none"
    /\ platform = "macos"
    /\ allowlistMode = "explicit"
    /\ allowlistMode' = "empty"
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   safeguardsAllOn, axGranted, fdaOSGranted, cloudKitStatus,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth,
                   pendingPlan, pendingAcked>>

TightenEnableSafeguards ==
    /\ pendingPlan = "none"
    /\ platform = "macos"
    /\ ~safeguardsAllOn
    /\ safeguardsAllOn' = TRUE
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, axGranted, fdaOSGranted, cloudKitStatus,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth,
                   pendingPlan, pendingAcked>>

ApplyTightening ==
    \/ TightenDisableSync
    \/ TightenManualSyncOnly
    \/ TightenDisableFDASilent
    \/ TightenDisableAgent
    \/ TightenClearAllowlist
    \/ TightenEnableSafeguards

\* --- CloudKit Sync Completion (establishes remote snapshot per #231) ---

CompleteCloudKitSync ==
    /\ syncMode # "off"
    /\ cloudKitStatus = "available"
    /\ ~hasPreviouslySynced
    /\ hasPreviouslySynced' = TRUE
    /\ remoteSnapshotRetained' = TRUE
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, localFileHealth, pendingPlan, pendingAcked>>

\* --- External OS / Disk / iCloud Faults ---

FaultRevokeAX ==
    /\ platform = "macos"
    /\ axGranted
    /\ axGranted' = FALSE
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, fdaOSGranted, cloudKitStatus,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth,
                   pendingPlan, pendingAcked>>

FaultToggleOSFDA ==
    /\ platform = "macos"
    /\ fdaOSGranted' = ~fdaOSGranted
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, cloudKitStatus,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth,
                   pendingPlan, pendingAcked>>

FaultCloudKitStatus(s) ==
    /\ s \in {"account_unavailable", "unentitled"}
    /\ cloudKitStatus # s
    /\ cloudKitStatus' = s
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth,
                   pendingPlan, pendingAcked>>

FaultLocalFile(h) ==
    /\ platform = "macos"
    /\ h \in {"perms_too_open", "disk_digest_drift"}
    /\ localFileHealth # h
    /\ localFileHealth' = h
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   pendingPlan, pendingAcked>>

ExternalOSOrDiskFault ==
    \/ FaultRevokeAX
    \/ FaultToggleOSFDA
    \/ \E s \in {"account_unavailable", "unentitled"} : FaultCloudKitStatus(s)
    \/ \E h \in {"perms_too_open", "disk_digest_drift"} : FaultLocalFile(h)

\* --- 1-Click Drift Reconciliation Actions ---

ReconcileAX ==
    /\ DriftAXRevoked
    /\ axGranted' = TRUE
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, fdaOSGranted, cloudKitStatus,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth,
                   pendingPlan, pendingAcked>>

ReconcileCloudKitAvailable ==
    /\ cloudKitStatus # "available"
    /\ cloudKitStatus' = "available"
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth,
                   pendingPlan, pendingAcked>>

ReconcileDisableUnentitledSync ==
    /\ pendingPlan = "none"
    /\ DriftCKUnentitled
    /\ syncMode' = "off"
    /\ UNCHANGED <<platform, fdaSilentRecovery, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   localFileHealth, pendingPlan, pendingAcked>>

ReconcileLocalFileHealth ==
    /\ (DriftFilePerms \/ DriftDiskDigest)
    /\ localFileHealth' = "healthy"
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   allowlistMode, safeguardsAllOn, axGranted, fdaOSGranted,
                   cloudKitStatus, hasPreviouslySynced, remoteSnapshotRetained,
                   pendingPlan, pendingAcked>>

ReconcileMigrateLegacyAllowlist ==
    /\ pendingPlan = "none"
    /\ DriftLegacyAllowlist
    /\ allowlistMode' = "empty"
    /\ UNCHANGED <<platform, fdaSilentRecovery, syncMode, localAgentEnabled,
                   safeguardsAllOn, axGranted, fdaOSGranted, cloudKitStatus,
                   hasPreviouslySynced, remoteSnapshotRetained, localFileHealth,
                   pendingPlan, pendingAcked>>

ReconcileDrift ==
    \/ ReconcileAX
    \/ ReconcileCloudKitAvailable
    \/ ReconcileDisableUnentitledSync
    \/ ReconcileLocalFileHealth
    \/ ReconcileMigrateLegacyAllowlist

\* --- Next-State Relation & Specification ---

Next ==
    \/ \E p \in PendingPlans \ {"none"} : ProposeChange(p)
    \/ AcknowledgeHighRiskPlan
    \/ CancelPlan
    \/ ConfirmWideningPlan
    \/ ApplyTightening
    \/ CompleteCloudKitSync
    \/ ExternalOSOrDiskFault
    \/ ReconcileDrift

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

TypeOK ==
    /\ platform \in Platforms
    /\ fdaSilentRecovery \in BOOLEAN
    /\ syncMode \in SyncModes
    /\ localAgentEnabled \in BOOLEAN
    /\ allowlistMode \in AllowlistModes
    /\ safeguardsAllOn \in BOOLEAN
    /\ axGranted \in BOOLEAN
    /\ fdaOSGranted \in BOOLEAN
    /\ cloudKitStatus \in CloudKitStatuses
    /\ hasPreviouslySynced \in BOOLEAN
    /\ remoteSnapshotRetained \in BOOLEAN
    /\ localFileHealth \in LocalFileHealths
    /\ pendingPlan \in PendingPlans
    /\ pendingAcked \in BOOLEAN
    /\ (pendingAcked => pendingPlan \in HighRiskPlans)

\* App Review 5.1.2(i): iOS never exposes Local AI, macOS FDA, AX, or macOS-only plans.
IOSPlatformIsolation ==
    (platform = "ios") =>
        /\ ~localAgentEnabled
        /\ ~fdaSilentRecovery
        /\ allowlistMode = "empty"
        /\ safeguardsAllOn
        /\ axGranted
        /\ ~fdaOSGranted
        /\ localFileHealth = "healthy"
        /\ pendingPlan \in IOSAllowedPlans
        /\ ~pendingAcked

\* Drift flags match real spec-vs-status divergence; optional FDA ungranted or calm info
\* notices never trigger false-positive warning/critical drift.
DriftDetectionSoundness ==
    /\ (platform = "ios" =>
            /\ ~DriftAXRevoked
            /\ ~DriftFDAMismatchInfo
            /\ ~DriftFilePerms
            /\ ~DriftDiskDigest
            /\ ~DriftLegacyAllowlist)
    /\ ((axGranted /\ localFileHealth = "healthy" /\ allowlistMode # "legacy_unrestricted"
         /\ (syncMode = "off" \/ cloudKitStatus = "available"))
        => ~HasIssueDrift)
    /\ (DriftCKUnentitled => HasCriticalDrift)
    /\ (DriftFilePerms => HasCriticalDrift)
    /\ (DriftDiskDigest => HasCriticalDrift)
    /\ ((DriftLegacyAllowlist /\ localAgentEnabled) => HasCriticalDrift)
    /\ ((DriftLegacyAllowlist /\ ~localAgentEnabled) => HasWarningDrift)
    /\ (DriftAXRevoked => HasWarningDrift)
    /\ (DriftCKAccountUnavailable => HasWarningDrift)

\* #231 honesty: revoking sync after a prior CloudKit push retains remoteSnapshotRetained = TRUE.
RemoteSnapshotHonesty ==
    /\ (remoteSnapshotRetained <=> hasPreviouslySynced)
    /\ ((hasPreviouslySynced /\ syncMode = "off") => DriftRemoteSnapshotInfo)
    /\ (~hasPreviouslySynced => ~DriftRemoteSnapshotInfo)

\* --- Temporal Action Safety Properties ---

\* No widening spec change ever commits without a confirmed PendingPlan.
NoSilentWidening == [][
    IsWideningStep => (pendingPlan # "none" /\ pendingPlan' = "none")
]_vars

\* Disabling safeguards or introducing legacy unrestricted allowlist requires explicit ack.
HighRiskWideningRequiresAck == [][
    IsHighRiskWideningStep => (pendingPlan \in HighRiskPlans /\ pendingAcked /\ pendingPlan' = "none")
]_vars

\* Disabling Local AI never wipes curated allowlist or safeguard settings.
TighteningPreservesCuratedRules == [][
    IsAgentDisableStep => (allowlistMode' = allowlistMode /\ safeguardsAllOn' = safeguardsAllOn)
]_vars
=============================================================================
