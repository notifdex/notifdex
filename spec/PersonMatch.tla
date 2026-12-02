--------------------------- MODULE PersonMatch ---------------------------
EXTENDS TLC
CONSTANTS Alerts, People, SameTitleAndApp
VARIABLES seen, manual, rule, eligible, handle

vars == <<seen, manual, rule, eligible, handle>>
None == "none"
Skip == "skip"

Init ==
    /\ seen = {}
    /\ manual = [a \in Alerts |-> None]
    /\ rule = None
    /\ eligible = {}
    /\ handle = None

Capture(a) ==
    /\ a \notin seen
    /\ seen' = seen \cup {a}
    /\ eligible' = IF rule # None THEN eligible \cup {a} ELSE eligible
    /\ UNCHANGED <<manual, rule, handle>>

NoConflictFor(p) ==
    \A a \in seen \intersect SameTitleAndApp : manual[a] \notin People \/ manual[a] = p

\* Observation-anchored rule confirmation, with optional opt-in to also save the observed title as a handle.
Confirm(p, backfill, saveHandle) ==
    /\ rule = None
    /\ (\E a \in seen \intersect SameTitleAndApp : manual[a] = p)
    /\ NoConflictFor(p)
    /\ (~saveHandle \/ handle \in {None, p})
    /\ rule' = p
    /\ eligible' = IF backfill THEN seen ELSE {}
    /\ handle' = IF saveHandle THEN p ELSE handle
    /\ UNCHANGED <<seen, manual>>

\* Explicit opt-in to save a handle on a person card, optionally also creating a future-only matching rule.
AddHandle(p, createRule) ==
    /\ handle \in {None, p}
    /\ IF createRule
       THEN /\ rule = None
            /\ NoConflictFor(p)
            /\ rule' = p
            /\ eligible' = {}
       ELSE UNCHANGED <<rule, eligible>>
    /\ handle' = p
    /\ UNCHANGED <<seen, manual>>

\* Explicit opt-in to create a future-only matching rule from an existing saved handle.
AddRuleFromHandle(p) ==
    /\ handle = p
    /\ rule = None
    /\ NoConflictFor(p)
    /\ rule' = p
    /\ eligible' = {}
    /\ UNCHANGED <<seen, manual, handle>>

\* Explicit one-click "Save as handle" from an active matching rule.
SaveHandleFromRule ==
    /\ rule \in People
    /\ handle = None
    /\ handle' = rule
    /\ UNCHANGED <<seen, manual, rule, eligible>>

\* Removing a matching rule leaves saved handles and manual links intact.
Remove ==
    /\ rule # None
    /\ rule' = None
    /\ eligible' = {}
    /\ UNCHANGED <<seen, manual, handle>>

\* Removing a saved handle leaves matching rules and manual links intact.
RemoveHandle ==
    /\ handle # None
    /\ handle' = None
    /\ UNCHANGED <<seen, manual, rule, eligible>>

SetManual(a, p) ==
    /\ a \in seen
    /\ manual' = [manual EXCEPT ![a] = p]
    /\ UNCHANGED <<seen, rule, eligible, handle>>

HasConflict ==
    \E a \in seen \intersect SameTitleAndApp : manual[a] \in People /\ manual[a] # rule

Resolved(a) ==
    IF manual[a] = Skip THEN None
    ELSE IF manual[a] # None THEN manual[a]
    ELSE IF a \in eligible \intersect SameTitleAndApp /\ ~HasConflict THEN rule ELSE None

Next ==
    \/ \E a \in Alerts : Capture(a)
    \/ \E p \in People, b \in BOOLEAN, sh \in BOOLEAN : Confirm(p, b, sh)
    \/ \E p \in People, cr \in BOOLEAN : AddHandle(p, cr)
    \/ \E p \in People : AddRuleFromHandle(p)
    \/ SaveHandleFromRule
    \/ Remove
    \/ RemoveHandle
    \/ \E a \in Alerts, p \in People \cup {Skip} : SetManual(a, p)

Spec == Init /\ [][Next]_vars
TypeOK ==
    /\ seen \subseteq Alerts
    /\ manual \in [Alerts -> People \cup {None, Skip}]
    /\ rule \in People \cup {None}
    /\ handle \in People \cup {None}
    /\ eligible \subseteq seen
    /\ rule = None => eligible = {}

ExplicitChoiceWins ==
    \A a \in seen :
        /\ manual[a] \in People => Resolved(a) = manual[a]
        /\ manual[a] = Skip => Resolved(a) = None

OnlyEligibleMatches ==
    \A a \in seen :
        manual[a] = None /\ Resolved(a) # None =>
            a \in SameTitleAndApp \intersect eligible /\ Resolved(a) = rule /\ ~HasConflict

HandleNeverAutoLinksAlone ==
    rule = None =>
        \A a \in seen : manual[a] = None => Resolved(a) = None
===========================================================================
