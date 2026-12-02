------------------------- MODULE PeopleWorkspaces -------------------------
CONSTANTS People, Workspaces, Alerts, Empty

VARIABLES available, members, routes, links, draft, draftOpen, operation
durable == <<available, members, routes, links>>
vars == <<durable, draft, draftOpen, operation>>

Init ==
    /\ available = {}
    /\ members = {}
    /\ routes = [a \in Alerts |-> Empty]
    /\ links = [a \in Alerts |-> Empty]
    /\ draft = {}
    /\ draftOpen = FALSE
    /\ operation = "start"

Create(w) ==
    /\ available' = available \cup {w}
    /\ UNCHANGED <<members, routes, links, draft, draftOpen>>
    /\ operation' = "create"

SetMember(p, w, enabled) ==
    /\ w \in available
    /\ members' = IF enabled THEN members \cup {<<p,w>>} ELSE members \ {<<p,w>>}
    /\ UNCHANGED <<available, routes, links, draft, draftOpen>>
    /\ operation' = "member"

Route(a, w) ==
    /\ w \in available \cup {Empty}
    /\ routes' = [routes EXCEPT ![a] = w]
    /\ UNCHANGED <<available, members, links, draft, draftOpen>>
    /\ operation' = "route"

Link(a, p) ==
    /\ p \in People \cup {Empty}
    /\ links' = [links EXCEPT ![a] = p]
    /\ UNCHANGED <<available, members, routes, draft, draftOpen>>
    /\ operation' = "link"

OpenDraft ==
    /\ ~draftOpen
    /\ draftOpen' = TRUE
    /\ draft' = {}
    /\ UNCHANGED durable
    /\ operation' = "draft"

ToggleDraft(w) ==
    /\ draftOpen
    /\ w \in available
    /\ draft' = IF w \in draft THEN draft \ {w} ELSE draft \cup {w}
    /\ UNCHANGED <<durable, draftOpen>>
    /\ operation' = "draft"

CancelDraft ==
    /\ draftOpen
    /\ draftOpen' = FALSE
    /\ draft' = {}
    /\ UNCHANGED durable
    /\ operation' = "draft"

SaveDraft(p, a) ==
    /\ draftOpen
    /\ members' = members \cup {<<p, w>> : w \in draft}
    /\ links' = IF a # Empty THEN [links EXCEPT ![a] = p] ELSE links
    /\ draftOpen' = FALSE
    /\ draft' = {}
    /\ UNCHANGED <<available, routes>>
    /\ operation' = "save_draft"

FailedWrite ==
    /\ UNCHANGED <<durable, draft, draftOpen>>
    /\ operation' = "failure"

Next ==
    \/ \E w \in Workspaces : Create(w)
    \/ \E p \in People, w \in Workspaces, b \in BOOLEAN : SetMember(p, w, b)
    \/ \E a \in Alerts, w \in Workspaces \cup {Empty} : Route(a, w)
    \/ \E a \in Alerts, p \in People \cup {Empty} : Link(a, p)
    \/ OpenDraft
    \/ \E w \in Workspaces : ToggleDraft(w)
    \/ CancelDraft
    \/ \E p \in People, a \in Alerts \cup {Empty} : SaveDraft(p, a)
    \/ FailedWrite

Spec == Init /\ [][Next]_vars

ValidReferences ==
    /\ available \subseteq Workspaces
    /\ members \subseteq People \X available
    /\ routes \in [Alerts -> available \cup {Empty}]
    /\ links \in [Alerts -> People \cup {Empty}]
    /\ draft \subseteq available
    /\ ~draftOpen => draft = {}

PeopleIn(w) == IF w = Empty THEN People ELSE {p \in People : <<p,w>> \in members}
Timeline(p, w) ==
    IF p \in PeopleIn(w)
    THEN {a \in Alerts : links[a] = p /\ (w = Empty \/ routes[a] \in {w, Empty})}
    ELSE {}

ScopedTimeline ==
    \A w \in Workspaces, p \in People : \A a \in Timeline(p, w) :
        /\ <<p,w>> \in members
        /\ links[a] = p
        /\ routes[a] \in {w, Empty}
        /\ a \in Timeline(p, Empty)

TimelineComplete ==
    \A w \in Workspaces, p \in People, a \in Alerts :
        (<<p,w>> \in members /\ links[a] = p /\ routes[a] \in {w, Empty}) =>
            a \in Timeline(p, w)

CrossPersonWorkspaceIsolation ==
    \A w \in Workspaces \cup {Empty}, p1 \in People, p2 \in People :
        p1 # p2 => Timeline(p1, w) \cap Timeline(p2, w) = {}

IndependentChanges == [][
    /\ available \subseteq available'
    /\ operation' = "member" => UNCHANGED <<routes, links>>
    /\ operation' = "route" => UNCHANGED <<members, links>>
    /\ operation' = "link" => UNCHANGED <<available, members, routes>>
    /\ operation' = "draft" => UNCHANGED durable
    /\ operation' = "save_draft" => UNCHANGED <<available, routes>>
    /\ operation' = "failure" => UNCHANGED durable
    ]_vars
=============================================================================
