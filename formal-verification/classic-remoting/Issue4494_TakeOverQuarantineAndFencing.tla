---- MODULE Issue4494_TakeOverQuarantineAndFencing ----
EXTENDS Integers

\* Models apache/pekko main Remoting.scala EndpointManager + EndpointRegistry bugs (#4494):
\* 1. Read-only TakeOver quarantine bypass: Quarantine stops roEndpoint asynchronously without
\*    unregistering it; handleInboundAssociation matches readOnlyEndpointFor BEFORE isQuarantined,
\*    reviving quarantined UID via pendingReadHandoffs / acceptPendingReader.
\* 2. Single-slot refuseUid overwrite: fencing a newer stale UID (uid2 -> uid3) overwrites an
\*    earlier non-expired quarantined UID (uid1) in single-slot addressToRefuseUid.
\* 3. Dual-incarnation split-brain: cross-UID TakeOver or outbound GotUid(newUid) leaves a stale
\*    read-only or writable endpoint of a different UID active (roUid /= writableUid).
\* 4. Registry clobbering / bijection break: late Terminated(oldActor) evicts a live replacement
\*    endpoint, and keepQuarantinedOr on a read-only failure clobbers a live Pass(probe, None).

VARIABLES
  \* @type: Int;
  singleSlotRefuseUid,
  \* @type: Set(Int);
  trueQuarantinedUids,
  \* @type: Int;
  policyTag,          \* 0 = None, 1 = Pass(probe, None), 2 = Pass(ep, Some(writableUid)), 4 = Quarantined
  \* @type: Int;
  writableUid,
  \* @type: Int;
  writableActorId,
  \* @type: Int;
  registeredWritableId,
  \* @type: Int;
  staleStoppingWritableId,
  \* @type: Int;
  roUid,
  \* @type: Int;
  roActorId,
  \* @type: Bool;
  roStopping,
  \* @type: Int;
  roDispatchedOwner,
  \* @type: Int;
  pendingHandoffUid,
  \* @type: Int;
  pendingDispatchedOwner,
  \* @type: Int;
  nextActorId

UIDS == {1, 2, 3}

Init ==
  /\ singleSlotRefuseUid = 0
  /\ trueQuarantinedUids = {}
  /\ policyTag = 2
  /\ writableUid = 1
  /\ writableActorId = 1
  /\ registeredWritableId = 1
  /\ staleStoppingWritableId = 0
  /\ roUid = 1
  /\ roActorId = 2
  /\ roStopping = FALSE
  /\ roDispatchedOwner = 1
  /\ pendingHandoffUid = 0
  /\ pendingDispatchedOwner = 0
  /\ nextActorId = 3

\* Buggy Quarantine(addr, Some(u)) on main: single-slot refuseUid, async stop of roEndpoint without unregister!
QuarantineUid(u) ==
  /\ u \in UIDS
  /\ singleSlotRefuseUid' = u
  /\ trueQuarantinedUids' = trueQuarantinedUids \cup {u}
  /\ IF policyTag = 2 /\ writableUid = u
     THEN /\ staleStoppingWritableId' = writableActorId
          /\ policyTag' = 4
          /\ writableUid' = u
          /\ writableActorId' = 0
          /\ registeredWritableId' = 0
     ELSE UNCHANGED <<staleStoppingWritableId, policyTag, writableUid, writableActorId, registeredWritableId>>
  /\ roStopping' = IF roUid = u THEN TRUE ELSE roStopping
  /\ UNCHANGED <<roUid, roActorId, roDispatchedOwner>>
  /\ pendingHandoffUid' = IF pendingHandoffUid = u THEN 0 ELSE pendingHandoffUid
  /\ pendingDispatchedOwner' = IF pendingHandoffUid = u THEN 0 ELSE pendingDispatchedOwner
  /\ UNCHANGED <<nextActorId>>

\* Buggy InboundConnect(u) on main: matches readOnlyEndpointFor BEFORE isQuarantined, single-slot refuseUid!
InboundConnect(u) ==
  /\ u \in UIDS
  /\ nextActorId <= 8
  /\ IF roUid /= 0
     THEN /\ pendingHandoffUid' = u
          /\ pendingDispatchedOwner' = IF roDispatchedOwner /= 0 THEN roDispatchedOwner ELSE u
          /\ UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, policyTag, writableUid,
                         writableActorId, registeredWritableId, staleStoppingWritableId,
                         roUid, roActorId, roStopping, roDispatchedOwner, nextActorId>>
     ELSE IF u = singleSlotRefuseUid
          THEN UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, policyTag, writableUid,
                           writableActorId, registeredWritableId, staleStoppingWritableId,
                           roUid, roActorId, roStopping, roDispatchedOwner,
                           pendingHandoffUid, pendingDispatchedOwner, nextActorId>>
          ELSE IF policyTag = 2 /\ writableUid /= u
               THEN \* Single-slot fence overwrites singleSlotRefuseUid!
                    /\ singleSlotRefuseUid' = writableUid
                    /\ staleStoppingWritableId' = writableActorId
                    /\ policyTag' = 2
                    /\ writableUid' = u
                    /\ writableActorId' = nextActorId
                    /\ registeredWritableId' = nextActorId
                    /\ nextActorId' = nextActorId + 1
                    /\ roUid' = 0
                    /\ roActorId' = 0
                    /\ roStopping' = FALSE
                    /\ roDispatchedOwner' = 0
                    /\ pendingHandoffUid' = 0
                    /\ pendingDispatchedOwner' = 0
                    /\ UNCHANGED <<trueQuarantinedUids>>
               ELSE /\ roUid' = u
                    /\ roActorId' = nextActorId
                    /\ nextActorId' = nextActorId + 1
                    /\ roStopping' = FALSE
                    /\ roDispatchedOwner' = u
                    /\ UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, policyTag,
                                   writableUid, writableActorId, registeredWritableId,
                                   staleStoppingWritableId, pendingHandoffUid, pendingDispatchedOwner>>

\* Outbound Send creating Pass(probe, None)
OutboundSendProbe ==
  /\ nextActorId <= 8
  /\ policyTag \in {0, 4}
  /\ policyTag' = 1
  /\ writableUid' = 0
  /\ writableActorId' = nextActorId
  /\ registeredWritableId' = nextActorId
  /\ nextActorId' = nextActorId + 1
  /\ UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, staleStoppingWritableId,
                 roUid, roActorId, roStopping, roDispatchedOwner,
                 pendingHandoffUid, pendingDispatchedOwner>>

\* Buggy GotUid(u): updates writableUid without tearing down mismatched roUid!
BuggyGotUid(u) ==
  /\ u \in UIDS
  /\ policyTag \in {1, 2}
  /\ u /= singleSlotRefuseUid
  /\ policyTag' = 2
  /\ writableUid' = u
  /\ UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, writableActorId, registeredWritableId,
                 staleStoppingWritableId, roUid, roActorId, roStopping, roDispatchedOwner,
                 pendingHandoffUid, pendingDispatchedOwner, nextActorId>>

\* Buggy keepQuarantinedOr on read-only failure: clobbers Pass(probe, None) leaving registeredWritableId orphaned!
BuggyRoFailureKeepQuarantined ==
  /\ roUid /= 0
  /\ singleSlotRefuseUid /= 0
  /\ roUid' = 0
  /\ roActorId' = 0
  /\ roStopping' = FALSE
  /\ roDispatchedOwner' = 0
  /\ policyTag' = 4
  /\ writableUid' = singleSlotRefuseUid
  /\ writableActorId' = 0
  \* Bug: registeredWritableId (writableToAddress) still holds the live probe actor!
  /\ UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, registeredWritableId,
                 staleStoppingWritableId, pendingHandoffUid, pendingDispatchedOwner, nextActorId>>

\* Buggy late Terminated(oldWritable) on main: unguarded unregisterEndpoint wipes replacement addressToWritable!
BuggyLateWritableTerminated ==
  /\ staleStoppingWritableId /= 0
  /\ staleStoppingWritableId' = 0
  /\ policyTag' = IF policyTag \in {1, 2} THEN 0 ELSE policyTag
  /\ writableUid' = IF policyTag \in {1, 2} THEN 0 ELSE writableUid
  /\ writableActorId' = 0
  /\ UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, registeredWritableId,
                 roUid, roActorId, roStopping, roDispatchedOwner,
                 pendingHandoffUid, pendingDispatchedOwner, nextActorId>>

CompleteTakeOver ==
  /\ roUid /= 0
  /\ ~roStopping
  /\ pendingHandoffUid /= 0
  /\ roUid' = pendingHandoffUid
  /\ roDispatchedOwner' = pendingDispatchedOwner
  /\ pendingHandoffUid' = 0
  /\ pendingDispatchedOwner' = 0
  /\ UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, policyTag, writableUid,
                 writableActorId, registeredWritableId, staleStoppingWritableId,
                 roActorId, roStopping, nextActorId>>

RoTerminated ==
  /\ roStopping
  /\ roUid' = IF pendingHandoffUid /= 0 THEN pendingHandoffUid ELSE 0
  /\ roActorId' = IF pendingHandoffUid /= 0 THEN nextActorId ELSE 0
  /\ nextActorId' = IF pendingHandoffUid /= 0 THEN nextActorId + 1 ELSE nextActorId
  /\ roDispatchedOwner' = IF pendingHandoffUid /= 0 THEN pendingDispatchedOwner ELSE 0
  /\ roStopping' = FALSE
  /\ pendingHandoffUid' = 0
  /\ pendingDispatchedOwner' = 0
  /\ UNCHANGED <<singleSlotRefuseUid, trueQuarantinedUids, policyTag, writableUid,
                 writableActorId, registeredWritableId, staleStoppingWritableId>>

Next ==
  \/ \E u \in UIDS: QuarantineUid(u)
  \/ \E u \in UIDS: InboundConnect(u)
  \/ OutboundSendProbe
  \/ \E u \in UIDS: BuggyGotUid(u)
  \/ BuggyRoFailureKeepQuarantined
  \/ BuggyLateWritableTerminated
  \/ CompleteTakeOver
  \/ RoTerminated

InvNoQuarantinedUidActive ==
  /\ ((roUid /= 0 /\ ~roStopping) => ~(roUid \in trueQuarantinedUids))
  /\ ((policyTag = 2) => ~(writableUid \in trueQuarantinedUids))

InvStrictUidIsolation ==
  (roUid /= 0 /\ ~roStopping) =>
    (/\ roDispatchedOwner = roUid
     /\ (policyTag = 2 => writableUid = roUid))

InvRegistryActorIdConsistency ==
  /\ registeredWritableId = (IF policyTag \in {1, 2} THEN writableActorId ELSE 0)
  /\ ((policyTag \in {1, 2}) <=> (writableActorId /= 0))

====
