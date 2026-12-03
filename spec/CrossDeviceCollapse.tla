------------------------- MODULE CrossDeviceCollapse -------------------------
(*
 * Models cross-device notification collapsing across macOS Accessibility and
 * iPhone Shortcuts when the same logical alert arrives with differently
 * formatted phone-number titles (e.g., compact E.164 "+15555550192" vs
 * formatted NANP "+1 (555) 555-0192" vs bidi-wrapped "+1 (555) 555-0192")
 * and when pre-upgrade rows carry stale un-normalized stored logical keys.
 *)
EXTENDS Naturals, FiniteSets

CONSTANTS MaxObs

Devices == {"mac", "iphone"}
PhoneVariants == {"compact_e164", "formatted_nanp", "bidi_formatted"}
RawTitles == PhoneVariants \cup {"other_number", "display_name"}
Bodies == {"body_a", "body_b"}
TimeBuckets == {0, 1}
KeyModes == {"stale_legacy", "canonical"}

CanonicalTitle(t) ==
    IF t \in PhoneVariants THEN "canonical_phone" ELSE t

\* Projection key is ALWAYS recomputed from immutable alert fields rather than
\* trusting a potentially stale pre-upgrade stored logical_key.
EffectiveKey(o) == <<CanonicalTitle(o.rawTitle), o.body, o.timeBucket>>

VARIABLES obs, nextId, followUp

vars == <<obs, nextId, followUp>>

Init ==
    /\ obs = {}
    /\ nextId = 1
    /\ followUp = {}

Capture(d, rawTitle, body, bucket, keyMode) ==
    /\ nextId <= MaxObs
    /\ d \in Devices
    /\ rawTitle \in RawTitles
    /\ body \in Bodies
    /\ bucket \in TimeBuckets
    /\ keyMode \in KeyModes
    /\ LET newObs == [id |-> nextId,
                      device |-> d,
                      rawTitle |-> rawTitle,
                      body |-> body,
                      timeBucket |-> bucket,
                      storedKeyMode |-> keyMode]
       IN /\ obs' = obs \cup {newObs}
          /\ nextId' = nextId + 1
          /\ UNCHANGED followUp

\* Cross-device twin relation: two observations collapse if and only if they have
\* the same canonical key (canonical title + body + time window) AND come from
\* different capture devices.
AreCrossDeviceTwins(a, b) ==
    /\ a \in obs
    /\ b \in obs
    /\ a.device # b.device
    /\ EffectiveKey(a) = EffectiveKey(b)

TwinIDs(o) ==
    {o.id} \cup {x.id : x \in {y \in obs : AreCrossDeviceTwins(o, y)}}

\* Mirrors CaptureStore.schedule(_:dueAt:) propagating follow-up state to cross-device twins.
ScheduleFollowUp(o) ==
    /\ o \in obs
    /\ o.id \notin followUp
    /\ followUp' = followUp \cup TwinIDs(o)
    /\ UNCHANGED <<obs, nextId>>

\* Mirrors CaptureStore.complete(_:) completing follow-up state across cross-device twins.
CompleteFollowUp(o) ==
    /\ o \in obs
    /\ o.id \in followUp
    /\ followUp' = followUp \ TwinIDs(o)
    /\ UNCHANGED <<obs, nextId>>

Idle ==
    UNCHANGED vars

Next ==
    \/ (\E d \in Devices, t \in RawTitles, b \in Bodies, w \in TimeBuckets, k \in KeyModes :
            Capture(d, t, b, w, k))
    \/ (\E o \in obs : ScheduleFollowUp(o))
    \/ (\E o \in obs : CompleteFollowUp(o))
    \/ Idle

Spec == Init /\ [][Next]_vars

\* Same-device observations with identical key are NEVER collapsed together.
SameDeviceObsForKey(d, k) ==
    {o \in obs : o.device = d /\ EffectiveKey(o) = k}

SameDeviceFollowUpsForKey(d, k) ==
    {o \in obs : o.id \in followUp /\ o.device = d /\ EffectiveKey(o) = k}

\* Number of collapsed inbox items for a given canonical key k:
\* mac and iphone pair off 1-to-1 across devices, leaving max(|mac|, |iphone|) items.
CollapsedCountForKey(k) ==
    LET macCount == Cardinality(SameDeviceObsForKey("mac", k))
        iosCount == Cardinality(SameDeviceObsForKey("iphone", k))
    IN IF macCount >= iosCount THEN macCount ELSE iosCount

\* Number of collapsed Today follow-up items for a given canonical key k.
CollapsedFollowUpCountForKey(k) ==
    LET macCount == Cardinality(SameDeviceFollowUpsForKey("mac", k))
        iosCount == Cardinality(SameDeviceFollowUpsForKey("iphone", k))
    IN IF macCount >= iosCount THEN macCount ELSE iosCount

AllKeys == {EffectiveKey(o) : o \in obs}

TypeOK ==
    /\ nextId \in 1..(MaxObs + 1)
    /\ followUp \subseteq {o.id : o \in obs}
    /\ \A o \in obs :
        /\ o.id \in 1..MaxObs
        /\ o.device \in Devices
        /\ o.rawTitle \in RawTitles
        /\ o.body \in Bodies
        /\ o.timeBucket \in TimeBuckets
        /\ o.storedKeyMode \in KeyModes

\* Invariant 1: Whenever Mac and iPhone capture the same phone-number sender
\* in different formats (e.g. compact E.164 vs formatted NANP) with the same body
\* and window, they MUST be recognized as cross-device twins even if one or both
\* carry a stale pre-upgrade stored logical_key.
CrossDevicePhoneVariantsAlwaysCollapse ==
    \A a \in obs, b \in obs :
        (/\ a.device # b.device
         /\ a.rawTitle \in PhoneVariants
         /\ b.rawTitle \in PhoneVariants
         /\ a.body = b.body
         /\ a.timeBucket = b.timeBucket)
            => AreCrossDeviceTwins(a, b)

\* Invariant 2: Two observations from the same device are NEVER collapsed together.
SameDeviceMessagesNeverCollapse ==
    \A a \in obs, b \in obs :
        (a.device = b.device) => ~AreCrossDeviceTwins(a, b)

\* Invariant 3: Different senders (e.g., other_number or display_name vs phone),
\* different bodies, or different time windows NEVER collapse together.
DistinctAlertsNeverCollapse ==
    \A a \in obs, b \in obs :
        (CanonicalTitle(a.rawTitle) # CanonicalTitle(b.rawTitle)
         \/ a.body # b.body
         \/ a.timeBucket # b.timeBucket)
            => ~AreCrossDeviceTwins(a, b)

\* Invariant 4: For every canonical key present on both devices with 1 observation
\* each, the collapsed projection produces exactly 1 item (never 2).
DualDeviceSingleAlertCollapsesToOne ==
    \A k \in AllKeys :
        (Cardinality(SameDeviceObsForKey("mac", k)) = 1
         /\ Cardinality(SameDeviceObsForKey("iphone", k)) = 1)
            => CollapsedCountForKey(k) = 1

\* Invariant 5: Scheduling a follow-up on a dual-device alert propagates to both
\* raw rows for sync convergence, and the collapsed Today projection ALWAYS shows
\* at most 1 follow-up for that logical alert (never 2).
FollowUpCollapsedNeverDuplicates ==
    \A k \in AllKeys :
        (Cardinality(SameDeviceObsForKey("mac", k)) = 1
         /\ Cardinality(SameDeviceObsForKey("iphone", k)) = 1)
            => CollapsedFollowUpCountForKey(k) <= 1

\* Invariant 6: Collapsed follow-ups for any canonical key never exceed the
\* collapsed inbox count for that key.
CollapsedFollowUpBoundedByInbox ==
    \A k \in AllKeys :
        CollapsedFollowUpCountForKey(k) <= CollapsedCountForKey(k)

\* Temporal property: Raw observations are never deleted by collapsing.
RawEvidencePreserved == [][obs \subseteq obs']_vars
=============================================================================
