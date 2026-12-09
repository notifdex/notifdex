-------------------------- MODULE AppRecovery --------------------------
EXTENDS Naturals
CONSTANTS Apps, MaxSteps
VARIABLES selected, snapshot, lastWrite, active, paused, steps, action,
          fdaGranted, userActive, mode
vars == <<selected, snapshot, lastWrite, active, paused, steps, action,
          fdaGranted, userActive, mode>>

Init == /\ selected = {} /\ snapshot = {} /\ lastWrite = {}
        /\ active = FALSE /\ paused = FALSE /\ steps = 0 /\ action = "none"
        /\ fdaGranted = FALSE /\ userActive = FALSE /\ mode = "none"

Configure == \E apps \in SUBSET Apps :
    /\ selected' = apps /\ lastWrite' = {} /\ active' = FALSE
    /\ action' = "none" /\ mode' = "none"
    /\ UNCHANGED <<snapshot, paused, steps, fdaGranted, userActive>>

Observe == \E apps \in SUBSET Apps :
    /\ snapshot' = apps
    /\ UNCHANGED <<selected, lastWrite, active, paused, steps, action, fdaGranted, userActive, mode>>

ToggleFDA ==
    /\ ~active
    /\ fdaGranted' = ~fdaGranted
    /\ UNCHANGED <<selected, snapshot, lastWrite, active, paused, steps, action, userActive, mode>>

ToggleUserActive ==
    /\ userActive' = ~userActive
    /\ UNCHANGED <<selected, snapshot, lastWrite, active, paused, steps, action, fdaGranted, mode>>

Persist == /\ ~paused /\ lastWrite' = snapshot \cap selected
           /\ UNCHANGED <<selected, snapshot, active, paused, steps, action, fdaGranted, userActive, mode>>

Pause == /\ paused' = ~paused /\ active' = FALSE /\ action' = "none" /\ mode' = "none"
         /\ lastWrite' = {} /\ UNCHANGED <<selected, snapshot, steps, fdaGranted, userActive>>

\* Path 1: Silent read-only usernoted DB recovery when Full Disk Access is granted.
\* Runs in one bounded read step without ever opening or clicking Notification Center.
StartSilent == /\ ~active /\ ~paused /\ selected # {} /\ fdaGranted
               /\ active' = TRUE /\ steps' = 0 /\ action' = "read-db" /\ mode' = "silent_db"
               /\ UNCHANGED <<selected, snapshot, lastWrite, paused, fdaGranted, userActive>>

FinishSilent == /\ active /\ mode = "silent_db"
                /\ lastWrite' = snapshot \cap selected
                /\ active' = FALSE /\ action' = "none" /\ mode' = "none"
                /\ UNCHANGED <<selected, snapshot, paused, steps, fdaGranted, userActive>>

\* Path 2: Visual Accessibility recovery fallback when FDA is not granted.
\* Automatic visual triggers wait until the user is idle (~userActive).
StartVisual == /\ ~active /\ ~paused /\ selected # {} /\ ~fdaGranted /\ ~userActive
               /\ active' = TRUE /\ steps' = 0 /\ action' = "clock" /\ mode' = "visual_ax"
               /\ UNCHANGED <<selected, snapshot, lastWrite, paused, fdaGranted, userActive>>

StepVisual == /\ active /\ mode = "visual_ax" /\ steps < MaxSteps /\ ~userActive
              /\ steps' = steps + 1 /\ action' \in {"expand-stack", "scroll"}
              /\ active' = (steps' < MaxSteps)
              /\ mode' = IF steps' < MaxSteps THEN "visual_ax" ELSE "none"
              /\ UNCHANGED <<selected, snapshot, lastWrite, paused, fdaGranted, userActive>>

AbortVisualOnUserInput == /\ active /\ mode = "visual_ax" /\ userActive
                          /\ active' = FALSE /\ action' = "none" /\ mode' = "none"
                          /\ UNCHANGED <<selected, snapshot, lastWrite, paused, steps, fdaGranted, userActive>>

ProgressVisual == StepVisual \/ AbortVisualOnUserInput

Stop == /\ active /\ active' = FALSE /\ action' = "none" /\ mode' = "none"
        /\ UNCHANGED <<selected, snapshot, lastWrite, paused, steps, fdaGranted, userActive>>

Next == Configure \/ Observe \/ ToggleFDA \/ ToggleUserActive \/ Persist \/ Pause
        \/ StartSilent \/ FinishSilent
        \/ StartVisual \/ ProgressVisual
        \/ Stop

Spec == Init /\ [][Next]_vars /\ WF_vars(FinishSilent) /\ WF_vars(ProgressVisual)

TypeOK == /\ selected \subseteq Apps /\ snapshot \subseteq Apps
          /\ lastWrite \subseteq Apps /\ active \in BOOLEAN /\ paused \in BOOLEAN
          /\ steps \in 0..MaxSteps
          /\ fdaGranted \in BOOLEAN /\ userActive \in BOOLEAN
          /\ mode \in {"none", "silent_db", "visual_ax"}

OnlyEnabledPersist == lastWrite \subseteq selected
PausedStopsRecovery == paused => ~active
PausedStopsWrites == paused => lastWrite = {}
RecoveryNeedsSelection == active => selected # {}
OnlySafeRecoveryActions == action \in {"none", "read-db", "clock", "expand-stack", "scroll"}
SilentModeNeverTouchesUI == (mode = "silent_db") => action \notin {"clock", "expand-stack", "scroll"}
RecoveryTerminates == active ~> ~active
=============================================================================
