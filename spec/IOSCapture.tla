----------------------------- MODULE IOSCapture -----------------------------
EXTENDS FiniteSets

CONSTANTS Apps, Events, NoEvent, EvEmpty, AppX, AppGmail, EvX, EvGmail

AppOf(e) == IF e = EvX THEN AppX ELSE AppGmail

Results == {"none", "captured", "duplicate", "spooled", "skipped", "failed"}

VARIABLES selectedApps, configuredAutomations, verifiedApps, paused,
          inFlight, stored, spooled, acknowledged, lastResult, lastThrewError

vars == <<selectedApps, configuredAutomations, verifiedApps, paused,
          inFlight, stored, spooled, acknowledged, lastResult, lastThrewError>>

Init ==
    /\ selectedApps = {AppX}
    /\ configuredAutomations = {}
    /\ verifiedApps = {}
    /\ paused = FALSE
    /\ inFlight = NoEvent
    /\ stored = {}
    /\ spooled = {}
    /\ acknowledged = {}
    /\ lastResult = "none"
    /\ lastThrewError = FALSE

\* User toggles an app inside Notifdex iOS.
\* Selecting an app never configures or verifies an Apple Shortcuts automation.
ToggleSelectedApp(a) ==
    /\ a \in Apps
    /\ selectedApps' = IF a \in selectedApps
                       THEN selectedApps \ {a}
                       ELSE selectedApps \cup {a}
    /\ UNCHANGED <<configuredAutomations, verifiedApps, paused, inFlight,
                   stored, spooled, acknowledged, lastResult, lastThrewError>>

\* User toggles global capture pause inside Notifdex iOS.
SetPaused(b) ==
    /\ b \in BOOLEAN
    /\ b # paused
    /\ paused' = b
    /\ UNCHANGED <<selectedApps, configuredAutomations, verifiedApps,
                   inFlight, stored, spooled, acknowledged, lastResult, lastThrewError>>

\* External user action in Apple's Shortcuts app (unobservable by Notifdex).
ConfigureAutomation(a) ==
    /\ a \in Apps
    /\ a \notin configuredAutomations
    /\ configuredAutomations' = configuredAutomations \cup {a}
    /\ UNCHANGED <<selectedApps, verifiedApps, paused, inFlight,
                   stored, spooled, acknowledged, lastResult, lastThrewError>>

DisableAutomation(a) ==
    /\ a \in configuredAutomations
    /\ configuredAutomations' = configuredAutomations \ {a}
    /\ UNCHANGED <<selectedApps, verifiedApps, paused, inFlight,
                   stored, spooled, acknowledged, lastResult, lastThrewError>>

\* Shortcuts invokes CaptureNotificationIntent for an app whose automation is enabled.
ShortcutInvoke(e) ==
    /\ e \in Events
    /\ inFlight = NoEvent
    /\ AppOf(e) \in configuredAutomations
    /\ inFlight' = e
    /\ verifiedApps' = verifiedApps \cup {AppOf(e)}
    /\ UNCHANGED <<selectedApps, configuredAutomations, paused,
                   stored, spooled, acknowledged, lastResult, lastThrewError>>

\* Shortcuts invokes CaptureNotificationIntent with a missing or blank App field.
\* Must never fail parameter binding or fabricate app verification.
ShortcutInvokeEmpty ==
    /\ inFlight = NoEvent
    /\ inFlight' = EvEmpty
    /\ UNCHANGED <<selectedApps, configuredAutomations, verifiedApps, paused,
                   stored, spooled, acknowledged, lastResult, lastThrewError>>

\* App Intent checks payload validity, in-app pause, and per-app allowlist before writing to SQLite.
\* Disabled apps, unconfigured apps, paused capture, and empty payloads skip silently without throwing.
IntentSkip ==
    /\ inFlight # NoEvent
    /\ (inFlight = EvEmpty \/ paused \/ AppOf(inFlight) \notin selectedApps)
    /\ inFlight' = NoEvent
    /\ lastResult' = "skipped"
    /\ lastThrewError' = FALSE
    /\ UNCHANGED <<selectedApps, configuredAutomations, verifiedApps,
                   paused, stored, spooled, acknowledged>>

\* App Intent commits a brand-new notification durably to SQLite without throwing.
IntentCommitNew ==
    /\ inFlight # NoEvent
    /\ inFlight # EvEmpty
    /\ ~paused
    /\ AppOf(inFlight) \in selectedApps
    /\ inFlight \notin stored
    /\ stored' = stored \cup {inFlight}
    /\ spooled' = spooled \ {inFlight}
    /\ acknowledged' = acknowledged \cup {inFlight}
    /\ inFlight' = NoEvent
    /\ lastResult' = "captured"
    /\ lastThrewError' = FALSE
    /\ UNCHANGED <<selectedApps, configuredAutomations, verifiedApps, paused>>

\* Duplicate delivery / retry of an already stored notification is idempotent and non-throwing.
IntentCommitDuplicate ==
    /\ inFlight # NoEvent
    /\ inFlight # EvEmpty
    /\ ~paused
    /\ AppOf(inFlight) \in selectedApps
    /\ inFlight \in stored
    /\ acknowledged' = acknowledged \cup {inFlight}
    /\ inFlight' = NoEvent
    /\ lastResult' = "duplicate"
    /\ lastThrewError' = FALSE
    /\ UNCHANGED <<selectedApps, configuredAutomations, verifiedApps, paused, stored, spooled>>

\* Transient SQLITE_BUSY exhaustion fallback: durably append payload to pending-ingest spool
\* without throwing to Shortcuts, to be drained into SQLite on the next capture or app foreground.
IntentSpoolOnBusy ==
    /\ inFlight # NoEvent
    /\ inFlight # EvEmpty
    /\ ~paused
    /\ AppOf(inFlight) \in selectedApps
    /\ inFlight \notin stored
    /\ spooled' = spooled \cup {inFlight}
    /\ acknowledged' = acknowledged \cup {inFlight}
    /\ inFlight' = NoEvent
    /\ lastResult' = "spooled"
    /\ lastThrewError' = FALSE
    /\ UNCHANGED <<selectedApps, configuredAutomations, verifiedApps, paused, stored>>

\* Next capture or app foreground drains a spooled entry idempotently into SQLite.
DrainSpool(e) ==
    /\ e \in spooled
    /\ stored' = stored \cup {e}
    /\ spooled' = spooled \ {e}
    /\ UNCHANGED <<selectedApps, configuredAutomations, verifiedApps, paused,
                   inFlight, acknowledged, lastResult, lastThrewError>>

\* Unrecoverable storage write failure (e.g., locked filesystem / spool write failure):
\* nothing is stored or spooled, the event is never acknowledged, and only this path throws.
IntentCommitFail ==
    /\ inFlight # NoEvent
    /\ inFlight # EvEmpty
    /\ ~paused
    /\ AppOf(inFlight) \in selectedApps
    /\ inFlight \notin stored
    /\ inFlight' = NoEvent
    /\ lastResult' = "failed"
    /\ lastThrewError' = TRUE
    /\ UNCHANGED <<selectedApps, configuredAutomations, verifiedApps,
                   paused, stored, spooled, acknowledged>>

Next ==
    \/ \E a \in Apps : ToggleSelectedApp(a)
    \/ \E b \in BOOLEAN : SetPaused(b)
    \/ \E a \in Apps : ConfigureAutomation(a)
    \/ \E a \in Apps : DisableAutomation(a)
    \/ \E e \in Events : ShortcutInvoke(e)
    \/ ShortcutInvokeEmpty
    \/ IntentSkip
    \/ IntentCommitNew
    \/ IntentCommitDuplicate
    \/ IntentSpoolOnBusy
    \/ \E e \in Events : DrainSpool(e)
    \/ IntentCommitFail

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ selectedApps \subseteq Apps
    /\ configuredAutomations \subseteq Apps
    /\ verifiedApps \subseteq Apps
    /\ paused \in BOOLEAN
    /\ inFlight \in Events \cup {NoEvent, EvEmpty}
    /\ stored \subseteq Events
    /\ spooled \subseteq Events
    /\ acknowledged \subseteq Events
    /\ lastResult \in Results
    /\ lastThrewError \in BOOLEAN

\* Never claim a notification was captured unless it was durably committed to SQLite or the fallback spool.
AcknowledgedIsDurable == acknowledged \subseteq (stored \cup spooled)

\* Stored or spooled observations only ever belong to apps that actually delivered via Shortcuts.
StoredImpliesVerifiedApp ==
    \A e \in (stored \cup spooled) : e # EvEmpty /\ AppOf(e) \in verifiedApps

\* Only genuine unrecoverable storage/I/O failures throw an error back to Apple Shortcuts.
OnlyStorageFailureThrows ==
    lastThrewError <=> (lastResult = "failed")

\* Committed or spooled observations never vanish when apps are toggled, paused, disabled, or drained.
DurableNeverDisappears == [][
    (stored \cup spooled) \subseteq (stored' \cup spooled')
    /\ stored \subseteq stored'
    ]_vars

\* Skipped or failed intent executions never mutate committed storage or spool,
\* and skipped executions never throw an error to Apple Shortcuts.
SkipAndFailNeverWrite == [][
    ((inFlight # NoEvent /\ inFlight' = NoEvent /\ lastResult' \in {"skipped", "failed"})
        => (stored' = stored /\ spooled' = spooled /\ acknowledged' = acknowledged))
    /\ ((inFlight # NoEvent /\ inFlight' = NoEvent /\ (inFlight = EvEmpty \/ paused \/ AppOf(inFlight) \notin selectedApps))
        => (stored' = stored /\ spooled' = spooled /\ lastResult' = "skipped" /\ ~lastThrewError'))
    ]_vars

\* Toggling app selections in Notifdex never fabricates Shortcuts verification.
ToggleNeverFabricatesVerification == [][
    (selectedApps' # selectedApps) => (verifiedApps' = verifiedApps /\ stored' = stored /\ spooled' = spooled)
    ]_vars
=============================================================================
