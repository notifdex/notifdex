-------------------------- MODULE MobileCloudKitSync --------------------------
EXTENDS Naturals

\* Formal model of iOS/watchOS CloudKit entitlement evaluation and Watch sync UI state
\* (Issue #335). Mirrors:
\*   - CloudKitSyncTransport.evaluateMobileEntitlement(...) in Sources/NotifdexCore/CloudKitSyncTransport.swift
\*   - WatchSyncState reducer in Sources/NotifdexCore/WatchPulseSnapshot.swift
\*   - WatchPulseRootView badge/footer rendering in ios/NotifdexWatch/WatchPulseViews.swift

Platforms == {"ios", "watchos"}
BuildChannels == {"dev_entitled", "dev_unentitled", "app_store", "simulator"}
SyncPhases == {"idle", "syncing", "synced", "local_preview", "failed"}
BadgeStates == {"neutral", "healthy", "warning", "bypassed"}

VARIABLES platform, buildChannel, ubiquityToken, iCloudAccountAvailable,
          syncPhase, hasSyncedOnce

vars == <<platform, buildChannel, ubiquityToken, iCloudAccountAvailable,
          syncPhase, hasSyncedOnce>>

\* Matches CloudKitSyncTransport.evaluateMobileEntitlement(...)
CloudKitEntitled ==
    IF buildChannel = "dev_entitled" THEN TRUE
    ELSE IF buildChannel = "dev_unentitled" THEN FALSE
    ELSE IF buildChannel = "app_store" THEN TRUE
    ELSE ubiquityToken

\* Matches WatchSyncState.badgeKind
BadgeState ==
    IF syncPhase = "synced" THEN "healthy"
    ELSE IF syncPhase = "failed" THEN "warning"
    ELSE IF syncPhase = "local_preview" THEN "bypassed"
    ELSE IF syncPhase = "syncing" /\ hasSyncedOnce THEN "healthy"
    ELSE "neutral"

\* Matches WatchPulseRootView footer fallback (always renders error, lastSyncedAt, or syncStatusMessage)
StatusTextVisible == TRUE

Init ==
    /\ platform \in Platforms
    /\ buildChannel \in BuildChannels
    \* watchOS does not support iCloud Drive, so FileManager.ubiquityIdentityToken is always nil.
    /\ ubiquityToken \in IF platform = "watchos" THEN {FALSE} ELSE BOOLEAN
    /\ iCloudAccountAvailable \in BOOLEAN
    /\ syncPhase = "idle"
    /\ hasSyncedOnce = FALSE

\* User signs in or out of iCloud in Settings.
ToggleICloudAccount ==
    /\ iCloudAccountAvailable' = ~iCloudAccountAvailable
    /\ UNCHANGED <<platform, buildChannel, ubiquityToken, syncPhase, hasSyncedOnce>>

\* User toggles iCloud Drive on iOS (never available on watchOS).
ToggleUbiquityToken ==
    /\ platform = "ios"
    /\ ubiquityToken' = ~ubiquityToken
    /\ UNCHANGED <<platform, buildChannel, iCloudAccountAvailable, syncPhase, hasSyncedOnce>>

\* WatchAppModel.syncNow() begins a single-flight sync attempt.
BeginSync ==
    /\ syncPhase # "syncing"
    /\ syncPhase' = "syncing"
    /\ UNCHANGED <<platform, buildChannel, ubiquityToken, iCloudAccountAvailable, hasSyncedOnce>>

\* WatchSyncWorker finishes when CloudKit entitlement is present and iCloud account is available.
FinishSyncSuccess ==
    /\ syncPhase = "syncing"
    /\ CloudKitEntitled
    /\ iCloudAccountAvailable
    /\ syncPhase' = "synced"
    /\ hasSyncedOnce' = TRUE
    /\ UNCHANGED <<platform, buildChannel, ubiquityToken, iCloudAccountAvailable>>

\* WatchSyncWorker finishes with a surfaced error when entitled but iCloud account is unavailable
\* (or a transient CloudKit/network error occurs).
FinishSyncFailure ==
    /\ syncPhase = "syncing"
    /\ CloudKitEntitled
    /\ syncPhase' = "failed"
    /\ UNCHANGED <<platform, buildChannel, ubiquityToken, iCloudAccountAvailable, hasSyncedOnce>>

\* WatchSyncWorker skips CloudKit when build is not entitled (dev_unentitled or unsigned simulator).
FinishLocalPreview ==
    /\ syncPhase = "syncing"
    /\ ~CloudKitEntitled
    /\ syncPhase' = "local_preview"
    /\ UNCHANGED <<platform, buildChannel, ubiquityToken, iCloudAccountAvailable, hasSyncedOnce>>

Next ==
    \/ ToggleICloudAccount
    \/ ToggleUbiquityToken
    \/ BeginSync
    \/ FinishSyncSuccess
    \/ FinishSyncFailure
    \/ FinishLocalPreview

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ platform \in Platforms
    /\ buildChannel \in BuildChannels
    /\ ubiquityToken \in BOOLEAN
    /\ (platform = "watchos" => ~ubiquityToken)
    /\ iCloudAccountAvailable \in BOOLEAN
    /\ syncPhase \in SyncPhases
    /\ hasSyncedOnce \in BOOLEAN
    /\ BadgeState \in BadgeStates

\* Issue #335 core invariant: App Store builds (where embedded.mobileprovision is stripped)
\* must ALWAYS be treated as CloudKit-entitled on both iOS and watchOS, even without ubiquityToken.
AppStoreAlwaysEntitled ==
    (buildChannel = "app_store") => CloudKitEntitled

\* App Store builds must never silently fall back into local_preview.
AppStoreNeverLocalPreview ==
    (buildChannel = "app_store") => (syncPhase # "local_preview")

\* Unentitled dev builds must never invoke CKContainer.
DevUnentitledNeverCallsCloudKit ==
    (buildChannel = "dev_unentitled") => (~CloudKitEntitled /\ syncPhase # "synced")

\* When sync is bypassed into local_preview, the UI must never display a healthy green iCloud badge
\* and must surface visible status text.
BypassedSyncNeverShowsHealthyBadge ==
    (syncPhase = "local_preview") => (BadgeState = "bypassed" /\ StatusTextVisible)

\* Failed sync always surfaces a warning badge and visible error text.
FailedSyncSurfacesWarning ==
    (syncPhase = "failed") => (BadgeState = "warning" /\ StatusTextVisible)

\* Synced state implies we have synced at least once and show the healthy badge.
SyncedStateIsHealthy ==
    (syncPhase = "synced") => (hasSyncedOnce /\ BadgeState = "healthy")

===============================================================================
