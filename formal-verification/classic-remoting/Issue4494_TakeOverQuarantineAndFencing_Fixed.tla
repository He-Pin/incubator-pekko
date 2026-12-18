---- MODULE Issue4494_TakeOverQuarantineAndFencing_Fixed ----
EXTENDS Integers

\* Models repaired EndpointManager + EndpointRegistry (#4494 / PR #4495):
\* 1. Quarantine(Some(u)) eagerly unregisters matching endpoints; Quarantine(None) gates
\*    without sending a false Disassociate(Quarantined) signal on pendingReadHandoffs.
\* 2. handleInboundAssociation checks isQuarantined FIRST; acceptPendingReader and
\*    completePendingReaderTakeOver re-check isQuarantined.
\* 3. Same-UID TakeOver (roUid = u) keeps the existing read-only EndpointWriter alive
\*    (emitting NO unbalanced extra AssociatedEvent) and stops/fences any mismatched
\*    writable endpoint via registerWritableEndpointRefuseUid.
\* 4. Cross-UID inbound (roUid /= u) tears down stale roUid (emitting DisassociatedEvent),
\*    fences stale UIDs via registerWritableEndpointRefuseUid without clobbering policy,
\*    and spawns a fresh endpoint (emitting matching AssociatedEvent).
\* 5. EndpointRegistry.unregisterEndpoint checks the exact ActorRef ID before removing
\*    addressToWritable / addressToReadonly so a late Terminated(oldActor) never evicts
\*    a newly registered replacement endpoint.

VARIABLES
  \* @type: Set(Int);
  refusedUids,
  \* @type: Int;
  writableUid,
  \* @type: Int;
  writableActorId,
  \* @type: Int;
  staleStoppingWritableId,
  \* @type: Int;
  roUid,
  \* @type: Int;
  roActorId,
  \* @type: Int;
  staleStoppingRoId,
  \* @type: Int;
  roDispatchedOwner,
  \* @type: Int;
  pendingHandoffUid,
  \* @type: Int;
  pendingDispatchedOwner,
  \* @type: Int;
  nextActorId,
  \* @type: Int;
  netInboundAssociatedEvents,
  \* @type: Bool;
  falseQuarantineSignal

UIDS == {1, 2}

Init ==
  /\ refusedUids = {}
  /\ writableUid = 1
  /\ writableActorId = 1
  /\ staleStoppingWritableId = 0
  /\ roUid = 1
  /\ roActorId = 2
  /\ staleStoppingRoId = 0
  /\ roDispatchedOwner = 1
  /\ pendingHandoffUid = 0
  /\ pendingDispatchedOwner = 0
  /\ nextActorId = 3
  /\ netInboundAssociatedEvents = 1
  /\ falseQuarantineSignal = FALSE

QuarantineKnownUid(u) ==
  /\ u \in UIDS
  /\ refusedUids' = refusedUids \cup {u}
  /\ IF writableUid = u
     THEN /\ staleStoppingWritableId' = writableActorId
          /\ writableUid' = 0
          /\ writableActorId' = 0
     ELSE /\ UNCHANGED <<writableUid, writableActorId, staleStoppingWritableId>>
  /\ IF roUid = u
     THEN /\ staleStoppingRoId' = roActorId
          /\ roUid' = 0
          /\ roActorId' = 0
          /\ roDispatchedOwner' = 0
          /\ netInboundAssociatedEvents' = netInboundAssociatedEvents - 1
     ELSE /\ UNCHANGED <<roUid, roActorId, staleStoppingRoId, roDispatchedOwner, netInboundAssociatedEvents>>
  /\ IF pendingHandoffUid = u \/ roUid = u
     THEN /\ pendingHandoffUid' = 0
          /\ pendingDispatchedOwner' = 0
     ELSE /\ UNCHANGED <<pendingHandoffUid, pendingDispatchedOwner>>
  /\ UNCHANGED <<nextActorId, falseQuarantineSignal>>

\* Quarantine(address, None): unknown UID -> gates only, MUST NOT send Disassociate(Quarantined)!
QuarantineUnknownUid ==
  /\ staleStoppingWritableId' = IF writableActorId /= 0 THEN writableActorId ELSE staleStoppingWritableId
  /\ writableUid' = 0
  /\ writableActorId' = 0
  /\ IF roUid /= 0
     THEN /\ staleStoppingRoId' = roActorId
          /\ roUid' = 0
          /\ roActorId' = 0
          /\ roDispatchedOwner' = 0
          /\ netInboundAssociatedEvents' = netInboundAssociatedEvents - 1
     ELSE /\ UNCHANGED <<roUid, roActorId, staleStoppingRoId, roDispatchedOwner, netInboundAssociatedEvents>>
  /\ pendingHandoffUid' = 0
  /\ pendingDispatchedOwner' = 0
  \* Disassociates pending handle with Unknown reason, never AssociationHandle.Quarantined:
  /\ falseQuarantineSignal' = FALSE
  /\ UNCHANGED <<refusedUids, nextActorId>>

InboundConnect(u) ==
  /\ u \in UIDS
  /\ nextActorId < 8
  /\ IF u \in refusedUids
     THEN UNCHANGED <<refusedUids, writableUid, writableActorId, staleStoppingWritableId,
                      roUid, roActorId, staleStoppingRoId, roDispatchedOwner,
                      pendingHandoffUid, pendingDispatchedOwner, nextActorId,
                      netInboundAssociatedEvents, falseQuarantineSignal>>
     ELSE IF roUid /= 0 /\ roUid = u
          THEN \* Same-UID TakeOver: actor stays alive, no extra AssociatedEvent yet or on completion;
               \* if writableUid /= u, fence stale writable endpoint via registerWritableEndpointRefuseUid.
               /\ pendingHandoffUid' = u
               /\ pendingDispatchedOwner' = roDispatchedOwner
               /\ IF writableUid /= 0 /\ writableUid /= u
                  THEN /\ refusedUids' = refusedUids \cup {writableUid}
                       /\ staleStoppingWritableId' = writableActorId
                       /\ writableUid' = 0
                       /\ writableActorId' = 0
                  ELSE /\ UNCHANGED <<refusedUids, writableUid, writableActorId, staleStoppingWritableId>>
               /\ UNCHANGED <<roUid, roActorId, staleStoppingRoId, roDispatchedOwner,
                              nextActorId, netInboundAssociatedEvents, falseQuarantineSignal>>
          ELSE \* Either roUid = 0 OR cross-UID (roUid /= u):
               LET r1 == IF roUid /= 0 THEN refusedUids \cup {roUid} ELSE refusedUids IN
               LET evAfterStop == IF roUid /= 0 THEN netInboundAssociatedEvents - 1 ELSE netInboundAssociatedEvents IN
               /\ staleStoppingRoId' = IF roUid /= 0 THEN roActorId ELSE staleStoppingRoId
               /\ IF writableUid /= 0 /\ writableUid /= u
                  THEN /\ refusedUids' = r1 \cup {writableUid}
                       /\ staleStoppingWritableId' = writableActorId
                       /\ writableUid' = u
                       /\ writableActorId' = nextActorId
                       /\ nextActorId' = nextActorId + 1
                       /\ roUid' = 0
                       /\ roActorId' = 0
                       /\ roDispatchedOwner' = 0
                       /\ netInboundAssociatedEvents' = evAfterStop
                  ELSE IF writableUid = u
                       THEN \* Passive read handoff to new read-only endpoint for u:
                            /\ refusedUids' = r1
                            /\ UNCHANGED <<writableUid, writableActorId, staleStoppingWritableId>>
                            /\ roUid' = u
                            /\ roActorId' = nextActorId
                            /\ nextActorId' = nextActorId + 1
                            /\ roDispatchedOwner' = u
                            /\ netInboundAssociatedEvents' = evAfterStop + 1
                       ELSE \* No writable endpoint -> passive writable endpoint created for u:
                            /\ refusedUids' = r1
                            /\ UNCHANGED <<staleStoppingWritableId>>
                            /\ writableUid' = u
                            /\ writableActorId' = nextActorId
                            /\ nextActorId' = nextActorId + 1
                            /\ roUid' = 0
                            /\ roActorId' = 0
                            /\ roDispatchedOwner' = 0
                            /\ netInboundAssociatedEvents' = evAfterStop
               /\ pendingHandoffUid' = 0
               /\ pendingDispatchedOwner' = 0
               /\ UNCHANGED <<falseQuarantineSignal>>

CompleteTakeOver ==
  /\ roUid /= 0
  /\ pendingHandoffUid /= 0
  /\ IF pendingHandoffUid \in refusedUids
     THEN /\ staleStoppingRoId' = roActorId
          /\ roUid' = 0
          /\ roActorId' = 0
          /\ roDispatchedOwner' = 0
          /\ pendingHandoffUid' = 0
          /\ pendingDispatchedOwner' = 0
          /\ netInboundAssociatedEvents' = netInboundAssociatedEvents - 1
     ELSE \* Same EndpointWriter stays alive: NO extra AssociatedEvent emitted!
          /\ roUid' = pendingHandoffUid
          /\ roDispatchedOwner' = pendingDispatchedOwner
          /\ pendingHandoffUid' = 0
          /\ pendingDispatchedOwner' = 0
          /\ UNCHANGED <<roActorId, staleStoppingRoId, netInboundAssociatedEvents>>
  /\ UNCHANGED <<refusedUids, writableUid, writableActorId, staleStoppingWritableId,
                 nextActorId, falseQuarantineSignal>>

\* Late Terminated(oldWritable) arrives after a replacement writable endpoint may already be registered!
LateWritableTerminated ==
  /\ staleStoppingWritableId /= 0
  /\ staleStoppingWritableId' = 0
  \* Fixed EndpointRegistry.unregisterEndpoint only removes addressToWritable if Pass(endpoint, _) matches:
  /\ IF writableActorId = staleStoppingWritableId
     THEN /\ writableUid' = 0
          /\ writableActorId' = 0
     ELSE /\ UNCHANGED <<writableUid, writableActorId>>
  /\ UNCHANGED <<refusedUids, roUid, roActorId, staleStoppingRoId, roDispatchedOwner,
                 pendingHandoffUid, pendingDispatchedOwner, nextActorId,
                 netInboundAssociatedEvents, falseQuarantineSignal>>

\* Late Terminated(oldRo) arrives after a replacement read-only endpoint may already be registered!
LateRoTerminated ==
  /\ staleStoppingRoId /= 0
  /\ staleStoppingRoId' = 0
  \* Fixed EndpointRegistry.unregisterEndpoint only removes addressToReadonly if (endpoint, _) matches:
  /\ IF roActorId = staleStoppingRoId
     THEN /\ roUid' = 0
          /\ roActorId' = 0
          /\ roDispatchedOwner' = 0
          /\ netInboundAssociatedEvents' = netInboundAssociatedEvents - 1
     ELSE /\ UNCHANGED <<roUid, roActorId, roDispatchedOwner, netInboundAssociatedEvents>>
  /\ UNCHANGED <<refusedUids, writableUid, writableActorId, staleStoppingWritableId,
                 pendingHandoffUid, pendingDispatchedOwner, nextActorId, falseQuarantineSignal>>

Next ==
  \/ \E u \in UIDS: QuarantineKnownUid(u)
  \/ QuarantineUnknownUid
  \/ \E u \in UIDS: InboundConnect(u)
  \/ CompleteTakeOver
  \/ LateWritableTerminated
  \/ LateRoTerminated

InvNoQuarantinedUidActive ==
  /\ (roUid /= 0 => ~(roUid \in refusedUids))
  /\ (writableUid /= 0 => ~(writableUid \in refusedUids))
  /\ (pendingHandoffUid /= 0 => ~(pendingHandoffUid \in refusedUids))

InvStrictUidIsolation ==
  (roUid /= 0) =>
    (/\ roDispatchedOwner = roUid
     /\ (writableUid /= 0 => writableUid = roUid))

InvBalancedInboundLifecycleEvents ==
  netInboundAssociatedEvents = (IF roUid /= 0 THEN 1 ELSE 0)

InvNoFalseQuarantineSignal ==
  falseQuarantineSignal = FALSE

InvRegistryActorIdConsistency ==
  /\ ((roUid /= 0) <=> (roActorId /= 0))
  /\ ((writableUid /= 0) <=> (writableActorId /= 0))

InvIssue4494ManagerAll ==
  /\ InvNoQuarantinedUidActive
  /\ InvStrictUidIsolation
  /\ InvBalancedInboundLifecycleEvents
  /\ InvNoFalseQuarantineSignal
  /\ InvRegistryActorIdConsistency

====
