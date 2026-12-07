------------------------- MODULE AgentReadBoundary -------------------------
(*
 * Formal model for Issue #200 / #193: bounded, read-only AI agent query
 * boundary over NotifdexCore.
 *
 * Models:
 * - Core database state (stored alerts, individual hides, hide-rule matches,
 *   person links, workspace memberships) mutated exclusively by core actions.
 * - Explicit agent opt-in (`agentEnabled`), app allowlist (`grantedApps`),
 *   optional workspace scope (`wsScoped`), and bounded result size (`MaxLimit`).
 * - Agent read queries across all scopes ("inbox", "saved", "followups", "person").
 *
 * Proves:
 * - HiddenNeverLeaksToAgent: individually hidden or rule-hidden alerts never
 *   appear in agent query results across ANY scope (including saved, followups,
 *   and person timelines).
 * - AgentScopeRespected: disabled agents receive {}, results obey grantedApps,
 *   workspace scoping, and Cardinality <= MaxLimit.
 * - ReadOnlyAgentCannotMutateCore: agent read transitions never mutate core DB
 *   or grant policy state.
 *)
EXTENDS Naturals, FiniteSets

CONSTANTS Alert1, Alert2, AppMail, AppMessages, MaxLimit

Alerts == {Alert1, Alert2}
Apps == {AppMail, AppMessages}
Scopes == {"inbox", "saved", "followups", "person"}
Actors == {"init", "core_write", "agent_read"}

AppOf(a) == IF a = Alert1 THEN AppMail ELSE AppMessages

VARIABLES
    stored,             \* Committed observations in SQLite
    individuallyHidden, \* Subset of stored hidden via hidden_observations
    ruleHidden,         \* Subset of Alerts matched by enabled inbox_filters (app/title/body)
    personLinked,       \* Subset of stored linked to the modeled person
    personInWorkspace,  \* BOOLEAN: whether the modeled person belongs to the granted workspace
    agentEnabled,       \* BOOLEAN: explicit opt-in gate for headless agent reads
    grantedApps,        \* Subset of Apps permitted by AgentReadPolicy
    wsScoped,           \* BOOLEAN: whether AgentReadPolicy restricts reads to the granted workspace
    lastQueryResult,    \* Subset of Alerts returned by the most recent agent read
    lastActor           \* Tracks whether the last step was a core write or agent read

vars == <<stored, individuallyHidden, ruleHidden, personLinked, personInWorkspace,
          agentEnabled, grantedApps, wsScoped, lastQueryResult, lastActor>>

Hidden == individuallyHidden \cup (stored \cap ruleHidden)
Visible == stored \ Hidden

InAgentScope(a) ==
    /\ agentEnabled
    /\ a \in stored
    /\ AppOf(a) \in grantedApps
    /\ (~wsScoped \/ (a \in personLinked /\ personInWorkspace))

EligibleForScope(scope) ==
    {a \in Visible :
        /\ InAgentScope(a)
        /\ (scope = "person" => a \in personLinked)}

Init ==
    /\ stored = {}
    /\ individuallyHidden = {}
    /\ ruleHidden = {}
    /\ personLinked = {}
    /\ personInWorkspace = FALSE
    /\ agentEnabled = FALSE
    /\ grantedApps = Apps
    /\ wsScoped = FALSE
    /\ lastQueryResult = {}
    /\ lastActor = "init"

\* --- Core DB mutations (NotifdexApp / CaptureWorker / HybridSync) ---

Capture(a) ==
    /\ a \in Alerts
    /\ a \notin stored
    /\ stored' = stored \cup {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<individuallyHidden, ruleHidden, personLinked, personInWorkspace,
                   agentEnabled, grantedApps, wsScoped, lastQueryResult>>

HideAlert(a) ==
    /\ a \in stored
    /\ a \notin individuallyHidden
    /\ individuallyHidden' = individuallyHidden \cup {a}
    /\ lastQueryResult' = lastQueryResult \ {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, ruleHidden, personLinked, personInWorkspace,
                   agentEnabled, grantedApps, wsScoped>>

RestoreAlert(a) ==
    /\ a \in individuallyHidden
    /\ individuallyHidden' = individuallyHidden \ {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, ruleHidden, personLinked, personInWorkspace,
                   agentEnabled, grantedApps, wsScoped, lastQueryResult>>

ToggleHideRule(a) ==
    /\ a \in Alerts
    /\ ruleHidden' = IF a \in ruleHidden THEN ruleHidden \ {a} ELSE ruleHidden \cup {a}
    /\ lastQueryResult' = IF a \in ruleHidden THEN lastQueryResult ELSE lastQueryResult \ {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, personLinked, personInWorkspace,
                   agentEnabled, grantedApps, wsScoped>>

TogglePersonLink(a) ==
    /\ a \in stored
    /\ personLinked' = IF a \in personLinked THEN personLinked \ {a} ELSE personLinked \cup {a}
    /\ lastQueryResult' = IF a \in personLinked /\ wsScoped THEN lastQueryResult \ {a} ELSE lastQueryResult
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, personInWorkspace,
                   agentEnabled, grantedApps, wsScoped>>

TogglePersonWorkspace ==
    /\ personInWorkspace' = ~personInWorkspace
    /\ lastQueryResult' = IF personInWorkspace /\ wsScoped THEN {} ELSE lastQueryResult
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, personLinked,
                   agentEnabled, grantedApps, wsScoped>>

\* --- User policy configuration ---

SetAgentEnabled(flag) ==
    /\ flag \in BOOLEAN
    /\ flag # agentEnabled
    /\ agentEnabled' = flag
    /\ lastQueryResult' = IF flag THEN lastQueryResult ELSE {}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, personLinked, personInWorkspace,
                   grantedApps, wsScoped>>

SetGrantedApps(apps) ==
    /\ apps \subseteq Apps
    /\ apps # grantedApps
    /\ grantedApps' = apps
    /\ lastQueryResult' = {a \in lastQueryResult : AppOf(a) \in apps}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, personLinked, personInWorkspace,
                   agentEnabled, wsScoped>>

SetWorkspaceScoped(flag) ==
    /\ flag \in BOOLEAN
    /\ flag # wsScoped
    /\ wsScoped' = flag
    /\ lastQueryResult' = IF flag THEN {a \in lastQueryResult : a \in personLinked /\ personInWorkspace} ELSE lastQueryResult
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, personLinked, personInWorkspace,
                   agentEnabled, grantedApps>>

\* --- Headless Read-Only Agent Query ---

AgentQuery(scope, result) ==
    /\ scope \in Scopes
    /\ result \subseteq EligibleForScope(scope)
    /\ Cardinality(result) <= MaxLimit
    /\ lastQueryResult' = result
    /\ lastActor' = "agent_read"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, personLinked, personInWorkspace,
                   agentEnabled, grantedApps, wsScoped>>

Next ==
    \/ \E a \in Alerts : Capture(a)
    \/ \E a \in Alerts : HideAlert(a)
    \/ \E a \in Alerts : RestoreAlert(a)
    \/ \E a \in Alerts : ToggleHideRule(a)
    \/ \E a \in Alerts : TogglePersonLink(a)
    \/ TogglePersonWorkspace
    \/ \E b \in BOOLEAN : SetAgentEnabled(b)
    \/ \E apps \in SUBSET Apps : SetGrantedApps(apps)
    \/ \E b \in BOOLEAN : SetWorkspaceScoped(b)
    \/ \E s \in Scopes, r \in SUBSET Alerts : AgentQuery(s, r)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ stored \subseteq Alerts
    /\ individuallyHidden \subseteq stored
    /\ ruleHidden \subseteq Alerts
    /\ personLinked \subseteq stored
    /\ personInWorkspace \in BOOLEAN
    /\ agentEnabled \in BOOLEAN
    /\ grantedApps \subseteq Apps
    /\ wsScoped \in BOOLEAN
    /\ lastQueryResult \subseteq Alerts
    /\ lastActor \in Actors

\* Safety Invariant 1: Individually hidden or rule-hidden alerts NEVER leak to agent queries.
HiddenNeverLeaksToAgent ==
    lastQueryResult \cap Hidden = {}

\* Safety Invariant 2: Agent query results always respect opt-in enablement, app allowlist,
\* workspace boundary, and MaxLimit bound.
AgentScopeRespected ==
    /\ (~agentEnabled => lastQueryResult = {})
    /\ (\A a \in lastQueryResult : InAgentScope(a))
    /\ Cardinality(lastQueryResult) <= MaxLimit

\* Safety Property 3: Read-only agent queries never mutate core DB or policy state.
ReadOnlyAgentCannotMutateCore == [][
    (lastActor' = "agent_read") =>
        UNCHANGED <<stored, individuallyHidden, ruleHidden, personLinked, personInWorkspace,
                    agentEnabled, grantedApps, wsScoped>>
    ]_vars
=============================================================================
