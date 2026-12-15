------------------------- MODULE AgentReadBoundary -------------------------
(*
 * Formal model for Issues #200 / #193 / #302 / #317: bounded, read-only AI agent
 * query boundary over NotifdexCore with default-deny app allowlist, bounded
 * lookback window, fail-closed egress filter, and separate local-only audit sink.
 *
 * Models:
 * - Core database state (stored alerts, individual hides, hide-rule matches,
 *   person links, workspace memberships) mutated exclusively by core actions.
 * - Explicit agent opt-in (`agentEnabled`), default-deny app allowlist
 *   (`grantedApps = {}` on Init), bounded lookback (`lookbackBounded`),
 *   optional workspace scope (`wsScoped`), and bounded result size (`MaxLimit`).
 * - Fail-closed egress filter (`egressBlocked`: OTP/2FA, financial, blocked words).
 * - Separate local-only audit sink (`auditCount`) incremented by agent queries
 *   without mutating core DB or policy state.
 *
 * Proves:
 * - HiddenNeverLeaksToAgent: individually hidden or rule-hidden alerts never
 *   appear in agent query results across ANY scope.
 * - EgressBlockedNeverLeaks: fail-closed egress-blocked alerts never appear in
 *   agent query results across ANY scope.
 * - AgentScopeRespected: disabled agents receive {}, default-deny empty allowlist
 *   receives {}, results obey grantedApps, lookback window, workspace scoping,
 *   and Cardinality <= MaxLimit.
 * - ReadOnlyAgentCannotMutateCore: agent read transitions never mutate core DB
 *   or grant policy state (only lastQueryResult, lastActor, and auditCount).
 *)
EXTENDS Naturals, FiniteSets

CONSTANTS Alert1, Alert2, AppMail, AppMessages, MaxLimit

Alerts == {Alert1, Alert2}
Apps == {AppMail, AppMessages}
Scopes == {"inbox", "saved", "followups", "person"}
Actors == {"init", "core_write", "agent_read"}

AppOf(a) == IF a = Alert1 THEN AppMail ELSE AppMessages
\* Model Alert1 as recent (within lookback window) and Alert2 as outside window when bounded.
InLookbackWindow(a) == a = Alert1

VARIABLES
    stored,             \* Committed observations in SQLite
    individuallyHidden, \* Subset of stored hidden via hidden_observations
    ruleHidden,         \* Subset of Alerts matched by enabled inbox_filters (app/title/body)
    egressBlocked,      \* Subset of Alerts blocked by fail-closed egress filter (OTP/financial/keywords)
    personLinked,       \* Subset of stored linked to the modeled person
    personInWorkspace,  \* BOOLEAN: whether the modeled person belongs to the granted workspace
    agentEnabled,       \* BOOLEAN: explicit opt-in gate for headless agent reads
    grantedApps,        \* Subset of Apps permitted by AgentReadPolicy (default-deny: {} on Init)
    lookbackBounded,    \* BOOLEAN: whether AgentReadPolicy enforces a finite lookback window
    wsScoped,           \* BOOLEAN: whether AgentReadPolicy restricts reads to the granted workspace
    lastQueryResult,    \* Subset of Alerts returned by the most recent agent read
    auditCount,         \* Bounded counter of local-only mcp-audit.db writes (0..2)
    lastActor           \* Tracks whether the last step was a core write or agent read

vars == <<stored, individuallyHidden, ruleHidden, egressBlocked, personLinked,
          personInWorkspace, agentEnabled, grantedApps, lookbackBounded, wsScoped,
          lastQueryResult, auditCount, lastActor>>

coreVars == <<stored, individuallyHidden, ruleHidden, egressBlocked, personLinked,
              personInWorkspace, agentEnabled, grantedApps, lookbackBounded, wsScoped>>

Hidden == individuallyHidden \cup (stored \cap ruleHidden)
Visible == (stored \ Hidden) \ egressBlocked

InAgentScope(a) ==
    /\ agentEnabled
    /\ a \in stored
    /\ AppOf(a) \in grantedApps
    /\ (~lookbackBounded \/ InLookbackWindow(a))
    /\ (~wsScoped \/ (a \in personLinked /\ personInWorkspace))

EligibleForScope(scope) ==
    {a \in Visible :
        /\ InAgentScope(a)
        /\ (scope = "person" => a \in personLinked)}

Init ==
    /\ stored = {}
    /\ individuallyHidden = {}
    /\ ruleHidden = {}
    /\ egressBlocked = {}
    /\ personLinked = {}
    /\ personInWorkspace = FALSE
    /\ agentEnabled = FALSE
    /\ grantedApps = {}
    /\ lookbackBounded = TRUE
    /\ wsScoped = FALSE
    /\ lastQueryResult = {}
    /\ auditCount = 0
    /\ lastActor = "init"

\* --- Core DB mutations (NotifdexApp / CaptureWorker / HybridSync) ---

Capture(a) ==
    /\ a \in Alerts
    /\ a \notin stored
    /\ stored' = stored \cup {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<individuallyHidden, ruleHidden, egressBlocked, personLinked,
                   personInWorkspace, agentEnabled, grantedApps, lookbackBounded,
                   wsScoped, lastQueryResult, auditCount>>

HideAlert(a) ==
    /\ a \in stored
    /\ a \notin individuallyHidden
    /\ individuallyHidden' = individuallyHidden \cup {a}
    /\ lastQueryResult' = lastQueryResult \ {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, ruleHidden, egressBlocked, personLinked, personInWorkspace,
                   agentEnabled, grantedApps, lookbackBounded, wsScoped, auditCount>>

RestoreAlert(a) ==
    /\ a \in individuallyHidden
    /\ individuallyHidden' = individuallyHidden \ {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, ruleHidden, egressBlocked, personLinked, personInWorkspace,
                   agentEnabled, grantedApps, lookbackBounded, wsScoped,
                   lastQueryResult, auditCount>>

ToggleHideRule(a) ==
    /\ a \in Alerts
    /\ ruleHidden' = IF a \in ruleHidden THEN ruleHidden \ {a} ELSE ruleHidden \cup {a}
    /\ lastQueryResult' = IF a \in ruleHidden THEN lastQueryResult ELSE lastQueryResult \ {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, egressBlocked, personLinked,
                   personInWorkspace, agentEnabled, grantedApps, lookbackBounded,
                   wsScoped, auditCount>>

ToggleEgressBlock(a) ==
    /\ a \in Alerts
    /\ egressBlocked' = IF a \in egressBlocked THEN egressBlocked \ {a} ELSE egressBlocked \cup {a}
    /\ lastQueryResult' = IF a \in egressBlocked THEN lastQueryResult ELSE lastQueryResult \ {a}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, personLinked,
                   personInWorkspace, agentEnabled, grantedApps, lookbackBounded,
                   wsScoped, auditCount>>

TogglePersonLink(a) ==
    /\ a \in stored
    /\ personLinked' = IF a \in personLinked THEN personLinked \ {a} ELSE personLinked \cup {a}
    /\ lastQueryResult' = IF a \in personLinked /\ wsScoped THEN lastQueryResult \ {a} ELSE lastQueryResult
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, egressBlocked,
                   personInWorkspace, agentEnabled, grantedApps, lookbackBounded,
                   wsScoped, auditCount>>

TogglePersonWorkspace ==
    /\ personInWorkspace' = ~personInWorkspace
    /\ lastQueryResult' = IF personInWorkspace /\ wsScoped THEN {} ELSE lastQueryResult
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, egressBlocked, personLinked,
                   agentEnabled, grantedApps, lookbackBounded, wsScoped, auditCount>>

\* --- User policy configuration ---

SetAgentEnabled(flag) ==
    /\ flag \in BOOLEAN
    /\ flag # agentEnabled
    /\ agentEnabled' = flag
    /\ lastQueryResult' = IF flag THEN lastQueryResult ELSE {}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, egressBlocked, personLinked,
                   personInWorkspace, grantedApps, lookbackBounded, wsScoped, auditCount>>

SetGrantedApps(apps) ==
    /\ apps \subseteq Apps
    /\ apps # grantedApps
    /\ grantedApps' = apps
    /\ lastQueryResult' = {a \in lastQueryResult : AppOf(a) \in apps}
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, egressBlocked, personLinked,
                   personInWorkspace, agentEnabled, lookbackBounded, wsScoped, auditCount>>

SetLookbackBounded(flag) ==
    /\ flag \in BOOLEAN
    /\ flag # lookbackBounded
    /\ lookbackBounded' = flag
    /\ lastQueryResult' = IF flag THEN {a \in lastQueryResult : InLookbackWindow(a)} ELSE lastQueryResult
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, egressBlocked, personLinked,
                   personInWorkspace, agentEnabled, grantedApps, wsScoped, auditCount>>

SetWorkspaceScoped(flag) ==
    /\ flag \in BOOLEAN
    /\ flag # wsScoped
    /\ wsScoped' = flag
    /\ lastQueryResult' = IF flag THEN {a \in lastQueryResult : a \in personLinked /\ personInWorkspace} ELSE lastQueryResult
    /\ lastActor' = "core_write"
    /\ UNCHANGED <<stored, individuallyHidden, ruleHidden, egressBlocked, personLinked,
                   personInWorkspace, agentEnabled, grantedApps, lookbackBounded, auditCount>>

\* --- Headless Read-Only Agent Query (writes only to separate local audit sink) ---

AgentQuery(scope, result) ==
    /\ scope \in Scopes
    /\ result \subseteq EligibleForScope(scope)
    /\ Cardinality(result) <= MaxLimit
    /\ lastQueryResult' = result
    /\ auditCount' = IF auditCount < 2 THEN auditCount + 1 ELSE 2
    /\ lastActor' = "agent_read"
    /\ UNCHANGED coreVars

Next ==
    \/ \E a \in Alerts : Capture(a)
    \/ \E a \in Alerts : HideAlert(a)
    \/ \E a \in Alerts : RestoreAlert(a)
    \/ \E a \in Alerts : ToggleHideRule(a)
    \/ \E a \in Alerts : ToggleEgressBlock(a)
    \/ \E a \in Alerts : TogglePersonLink(a)
    \/ TogglePersonWorkspace
    \/ \E b \in BOOLEAN : SetAgentEnabled(b)
    \/ \E apps \in SUBSET Apps : SetGrantedApps(apps)
    \/ \E b \in BOOLEAN : SetLookbackBounded(b)
    \/ \E b \in BOOLEAN : SetWorkspaceScoped(b)
    \/ \E s \in Scopes, r \in SUBSET Alerts : AgentQuery(s, r)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ stored \subseteq Alerts
    /\ individuallyHidden \subseteq stored
    /\ ruleHidden \subseteq Alerts
    /\ egressBlocked \subseteq Alerts
    /\ personLinked \subseteq stored
    /\ personInWorkspace \in BOOLEAN
    /\ agentEnabled \in BOOLEAN
    /\ grantedApps \subseteq Apps
    /\ lookbackBounded \in BOOLEAN
    /\ wsScoped \in BOOLEAN
    /\ lastQueryResult \subseteq Alerts
    /\ auditCount \in 0..2
    /\ lastActor \in Actors

\* Safety Invariant 1: Individually hidden or rule-hidden alerts NEVER leak to agent queries.
HiddenNeverLeaksToAgent ==
    lastQueryResult \cap Hidden = {}

\* Safety Invariant 2: Fail-closed egress-blocked alerts NEVER leak to agent queries.
EgressBlockedNeverLeaks ==
    lastQueryResult \cap egressBlocked = {}

\* Safety Invariant 3: Agent query results always respect opt-in enablement, default-deny
\* app allowlist, bounded lookback window, workspace boundary, and MaxLimit bound.
AgentScopeRespected ==
    /\ (~agentEnabled => lastQueryResult = {})
    /\ (\A a \in lastQueryResult : InAgentScope(a))
    /\ Cardinality(lastQueryResult) <= MaxLimit

\* Safety Property 4: Read-only agent queries never mutate core DB or policy state.
ReadOnlyAgentCannotMutateCore == [][
    (lastActor' = "agent_read") => UNCHANGED coreVars
    ]_vars
=============================================================================
