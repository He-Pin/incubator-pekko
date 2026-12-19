---- MODULE Issue4494_TakeOverQuarantineAndFencing_Fixed ----
EXTENDS Integers

\* High-fidelity formal specification of repaired EndpointManager + EndpointRegistry
\* in Apache Pekko Classic Remoting (#4494 / PR #4495 commit 53c930561e) across 3 incarnation
\* UIDs {1, 2, 3} and both UsePassiveConnections \in {TRUE, FALSE}.
\*
\* Includes full modeling of:
\* - Multi-UID refused/explicit-quarantine retention and probe-restore isolation
\* - Unknown-UID Quarantine(address, None) gating before stopQuarantinedInbound
\* - Quarantined GotUid preserving healthy different-UID pending read handoffs
\* - SystemMessage Failed(ro) preemption vs GotUid, TookOver, and acceptPendingReader
\* - Unified GotUid recovery (pendingReadHandoffs + readOnlyReaderResumptions -> Reconnect vs ResumeReading)
\* - Single resumption-owner folding in acceptPendingReader (preserving inboundMessageDispatched)
\* - Token-correlated StopReading acknowledgements (StopReadingAckRef / PendingReadHandoffStopped)
\*   rejecting stale StoppedReading replies from handoffs cancelled by GotUid
\* - Dead writer cleanup on Terminated
\*
\* Written with functional primed-variable RHS expressions so Apalache encodes each
\* protocol transition as a single symbolic transition (enabling fast BMC and
\* 1-step unbounded SMT inductive invariance verification `--init=IndInvIssue4494Manager --inv=IndInvIssue4494Manager --length=1`).

VARIABLES
  \* @type: Bool;
  usePassive,
  \* @type: Set(Int);
  refusedUids,
  \* @type: Set(Int);
  explicitQuarantinedUids,
  \* @type: Set(Int);
  everExplicitQuarantinedUids,
  \* @type: Set(Int);
  emittedQuarantinedEvents,
  \* @type: Bool;
  duplicateQuarantineEvent,
  \* @type: Bool;
  falseQuarantineSignal,
  \* @type: Int;
  quarantinedUidToRestoreVar,
  \* 0 = None, 1 = Pass(w, None), 2 = Pass(w, Some(policyUid)), 3 = Gated, 4 = Quarantined(policyUid)
  \* @type: Int;
  policyTag,
  \* @type: Int;
  policyUid,
  \* @type: Int;
  writableActorId,
  \* @type: Bool;
  writableIsInbound,
  \* @type: Bool;
  writerReadingStopped,
  \* Actor ID currently recorded in EndpointRegistry.writableToAddress (0 if none)
  \* @type: Int;
  registeredWritableId,
  \* @type: Int;
  roUid,
  \* @type: Int;
  roActorId,
  \* Actor ID currently recorded in EndpointRegistry.readonlyToAddress (0 if none)
  \* @type: Int;
  registeredRoId,
  \* @type: Int;
  roDispatchedOwner,
  \* readOnlyReaderResumptions: resumableHolderId -> ResumableReader(resumableWriterId, addr, resumableUid)
  \* @type: Int;
  resumableHolderId,
  \* @type: Int;
  resumableWriterId,
  \* @type: Int;
  resumableUid,
  \* @type: Bool;
  resumableDispatched,
  \* At most one pendingReadHandoffs entry for this address: pendingFromActorId -> pendingHandleUid
  \* @type: Int;
  pendingFromActorId,
  \* @type: Int;
  pendingHandleUid,
  \* @type: Bool;
  pendingDispatchedInherited,
  \* StopReadingAckRef / PendingReadHandoffStopped token correlation
  \* @type: Int;
  pendingReadHandoffToken,
  \* @type: Int;
  staleStoppedReadingToken,
  \* @type: Int;
  nextHandoffToken,
  \* @type: Bool;
  staleStoppedReadingAccepted,
  \* @type: Bool;
  orderingViolation,
  \* Stashed inbound handle waiting on unconfirmed writer
  \* @type: Int;
  stashedUid,
  \* @type: Int;
  stashedForWriterId,
  \* Async stopping actors not yet having delivered Terminated / postStop
  \* @type: Int;
  staleStoppingWritableId,
  \* @type: Bool;
  staleStoppingWritableInbound,
  \* @type: Int;
  staleStoppingRoId,
  \* @type: Int;
  netInboundAssociatedEvents,
  \* @type: Int;
  nextActorId

UIDS == {1, 2, 3}
UID_OR_ZERO == {0, 1, 2, 3}
POLICY_TAGS == {0, 1, 2, 3, 4}

Init ==
  /\ usePassive \in {TRUE, FALSE}
  /\ refusedUids = {}
  /\ explicitQuarantinedUids = {}
  /\ everExplicitQuarantinedUids = {}
  /\ emittedQuarantinedEvents = {}
  /\ duplicateQuarantineEvent = FALSE
  /\ falseQuarantineSignal = FALSE
  /\ quarantinedUidToRestoreVar = 0
  /\ policyTag = 0
  /\ policyUid = 0
  /\ writableActorId = 0
  /\ writableIsInbound = FALSE
  /\ writerReadingStopped = FALSE
  /\ registeredWritableId = 0
  /\ roUid = 0
  /\ roActorId = 0
  /\ registeredRoId = 0
  /\ roDispatchedOwner = 0
  /\ resumableHolderId = 0
  /\ resumableWriterId = 0
  /\ resumableUid = 0
  /\ resumableDispatched = FALSE
  /\ pendingFromActorId = 0
  /\ pendingHandleUid = 0
  /\ pendingDispatchedInherited = FALSE
  /\ pendingReadHandoffToken = 0
  /\ staleStoppedReadingToken = 0
  /\ nextHandoffToken = 1
  /\ staleStoppedReadingAccepted = FALSE
  /\ orderingViolation = FALSE
  /\ stashedUid = 0
  /\ stashedForWriterId = 0
  /\ staleStoppingWritableId = 0
  /\ staleStoppingWritableInbound = FALSE
  /\ staleStoppingRoId = 0
  /\ netInboundAssociatedEvents = 0
  /\ nextActorId = 1

HasConfirmedOtherIncarnation(u) ==
  \/ (policyTag = 2 /\ policyUid /= u)
  \/ (roUid /= 0 /\ roUid /= u)

LiveInboundCount ==
  (IF policyTag \in {1, 2} /\ writableIsInbound THEN 1 ELSE 0)
  + (IF roActorId /= 0 THEN 1 ELSE 0)
  + (IF staleStoppingWritableId /= 0 /\ staleStoppingWritableInbound THEN 1 ELSE 0)
  + (IF staleStoppingRoId /= 0 THEN 1 ELSE 0)

\* 1. Quarantine(address, Some(u))
QuarantineKnownUid(u) ==
  /\ u \in UIDS
  /\ (policyTag = 2 /\ policyUid = u => staleStoppingWritableId = 0)
  /\ (roUid = u => staleStoppingRoId = 0)
  /\ LET alreadyExplicit == u \in explicitQuarantinedUids IN
     LET stopMatchingW == (policyTag = 2 /\ policyUid = u) IN
     LET alreadyQuarU == (policyTag = 4 /\ policyUid = u) IN
     LET hasOtherRo == (roUid /= 0 /\ roUid /= u) IN
     LET keepPassOrRo == (policyTag \in {1, 2}) \/ hasOtherRo IN
     LET stopRo == (roUid = u) IN
     LET dropPending ==
           pendingFromActorId /= 0
             /\ (pendingHandleUid = u
                 \/ (stopRo /\ pendingFromActorId = roActorId)
                 \/ (stopMatchingW /\ pendingFromActorId = writableActorId)) IN
     LET dropResumable ==
           resumableHolderId /= 0
             /\ (resumableUid = u
                 \/ (stopRo /\ resumableHolderId = roActorId)
                 \/ (stopMatchingW /\ resumableWriterId = writableActorId)
                 \/ (pendingHandleUid = u /\ resumableHolderId = pendingFromActorId)) IN
     /\ refusedUids' = refusedUids \cup {u}
     /\ explicitQuarantinedUids' = explicitQuarantinedUids \cup {u}
     /\ everExplicitQuarantinedUids' = everExplicitQuarantinedUids \cup {u}
     /\ emittedQuarantinedEvents' =
          IF alreadyExplicit THEN emittedQuarantinedEvents ELSE emittedQuarantinedEvents \cup {u}
     /\ staleStoppingWritableId' = IF stopMatchingW THEN writableActorId ELSE staleStoppingWritableId
     /\ staleStoppingWritableInbound' = IF stopMatchingW THEN writableIsInbound ELSE staleStoppingWritableInbound
     /\ registeredWritableId' = IF stopMatchingW THEN 0 ELSE registeredWritableId
     /\ writableActorId' = IF stopMatchingW THEN 0 ELSE writableActorId
     /\ writableIsInbound' = IF stopMatchingW THEN FALSE ELSE writableIsInbound
     /\ writerReadingStopped' = IF stopMatchingW THEN FALSE ELSE writerReadingStopped
     /\ policyTag' =
          IF stopMatchingW THEN (IF hasOtherRo THEN 0 ELSE 4)
          ELSE IF alreadyQuarU \/ keepPassOrRo THEN policyTag
          ELSE 4
     /\ policyUid' =
          IF stopMatchingW THEN (IF hasOtherRo THEN 0 ELSE u)
          ELSE IF alreadyQuarU \/ keepPassOrRo THEN policyUid
          ELSE u
     /\ quarantinedUidToRestoreVar' =
          IF stopMatchingW THEN (IF hasOtherRo THEN quarantinedUidToRestoreVar ELSE u)
          ELSE IF alreadyQuarU THEN quarantinedUidToRestoreVar
          ELSE IF keepPassOrRo THEN (IF HasConfirmedOtherIncarnation(u) THEN quarantinedUidToRestoreVar ELSE u)
          ELSE u
     /\ staleStoppingRoId' = IF stopRo THEN roActorId ELSE staleStoppingRoId
     /\ registeredRoId' = IF stopRo THEN 0 ELSE registeredRoId
     /\ roUid' = IF stopRo THEN 0 ELSE roUid
     /\ roActorId' = IF stopRo THEN 0 ELSE roActorId
     /\ roDispatchedOwner' = IF stopRo THEN 0 ELSE roDispatchedOwner
     /\ resumableHolderId' = IF dropResumable THEN 0 ELSE resumableHolderId
     /\ resumableWriterId' = IF dropResumable THEN 0 ELSE resumableWriterId
     /\ resumableUid' = IF dropResumable THEN 0 ELSE resumableUid
     /\ resumableDispatched' = IF dropResumable THEN FALSE ELSE resumableDispatched
     /\ pendingFromActorId' = IF dropPending THEN 0 ELSE pendingFromActorId
     /\ pendingHandleUid' = IF dropPending THEN 0 ELSE pendingHandleUid
     /\ pendingDispatchedInherited' = IF dropPending THEN FALSE ELSE pendingDispatchedInherited
     /\ pendingReadHandoffToken' = IF dropPending THEN 0 ELSE pendingReadHandoffToken
     /\ stashedUid' = IF stashedUid = u THEN 0 ELSE stashedUid
     /\ stashedForWriterId' = IF stashedUid = u THEN 0 ELSE stashedForWriterId
     /\ UNCHANGED <<usePassive, duplicateQuarantineEvent, falseQuarantineSignal,
                    staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                    orderingViolation, netInboundAssociatedEvents, nextActorId>>

\* 2. Quarantine(address, None): gates active Pass BEFORE stopQuarantinedInbound cleans pending handoffs
QuarantineUnknownUid ==
  /\ (policyTag \in {1, 2} => staleStoppingWritableId = 0)
  /\ (roActorId /= 0 => staleStoppingRoId = 0)
  /\ LET hasPass == (policyTag \in {1, 2}) IN
     /\ staleStoppingWritableId' = IF hasPass THEN writableActorId ELSE staleStoppingWritableId
     /\ staleStoppingWritableInbound' = IF hasPass THEN writableIsInbound ELSE staleStoppingWritableInbound
     /\ registeredWritableId' = IF hasPass THEN 0 ELSE registeredWritableId
     /\ policyTag' = IF hasPass THEN 3 ELSE policyTag
     /\ policyUid' = IF hasPass THEN 0 ELSE policyUid
     /\ writableActorId' = 0
     /\ writableIsInbound' = FALSE
     /\ writerReadingStopped' = FALSE
     /\ staleStoppingRoId' = IF roActorId /= 0 THEN roActorId ELSE staleStoppingRoId
     /\ registeredRoId' = 0
     /\ roUid' = 0
     /\ roActorId' = 0
     /\ roDispatchedOwner' = 0
     /\ resumableHolderId' = 0
     /\ resumableWriterId' = 0
     /\ resumableUid' = 0
     /\ resumableDispatched' = FALSE
     /\ pendingFromActorId' = 0
     /\ pendingHandleUid' = 0
     /\ pendingDispatchedInherited' = FALSE
     /\ pendingReadHandoffToken' = 0
     /\ stashedUid' = 0
     /\ stashedForWriterId' = 0
     /\ falseQuarantineSignal' = FALSE
     /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                    emittedQuarantinedEvents, duplicateQuarantineEvent, quarantinedUidToRestoreVar,
                    staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                    orderingViolation, netInboundAssociatedEvents, nextActorId>>

\* 3. Outbound Send creates Pass(probe, None)
OutboundSendCreateProbe ==
  /\ nextActorId <= 10
  /\ policyTag \in {0, 3, 4}
  /\ policyTag' = 1
  /\ policyUid' = 0
  /\ writableActorId' = nextActorId
  /\ writableIsInbound' = FALSE
  /\ writerReadingStopped' = FALSE
  /\ registeredWritableId' = nextActorId
  /\ nextActorId' = nextActorId + 1
  /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                 emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                 quarantinedUidToRestoreVar, roUid, roActorId, registeredRoId,
                 roDispatchedOwner, resumableHolderId, resumableWriterId, resumableUid,
                 resumableDispatched, pendingFromActorId, pendingHandleUid,
                 pendingDispatchedInherited, pendingReadHandoffToken,
                 staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                 orderingViolation, stashedUid, stashedForWriterId,
                 staleStoppingWritableId, staleStoppingWritableInbound, staleStoppingRoId,
                 netInboundAssociatedEvents>>

\* 4. GotUid(u) on active writableActorId (initial handshake OR reconnect after gated)
\*    - When u is refused: preserves healthy different-UID pendingReadHandoffs(writer) for rescue on Terminated.
\*    - When u is healthy: cancels pendingReadHandoffs(writer) (recording cancelled token as stale in-flight),
\*      preserves active same-UID ro ownership, and unifies pending/failed-ro recovery into Reconnect vs ResumeReading.
OutboundGotUid(u) ==
  /\ u \in UIDS
  /\ policyTag \in {1, 2}
  /\ stashedForWriterId = 0
  /\ (u \in refusedUids => staleStoppingWritableId = 0)
  /\ (roUid /= 0 => staleStoppingRoId = 0)
  /\ LET isRefused == (u \in refusedUids) IN
     LET restoreQuar == isRefused /\ (u \in explicitQuarantinedUids) /\ ~(roUid /= 0 /\ roUid /= u) IN
     LET sameRoActive == (~isRefused /\ roActorId /= 0 /\ roUid = u) IN
     LET stopRo == (isRefused /\ roUid = u) \/ (~isRefused /\ roActorId /= 0 /\ roUid /= u) IN
     LET hadPendingW == (~isRefused /\ pendingFromActorId = writableActorId) IN
     LET pendingSameUidDisp == (hadPendingW /\ pendingHandleUid = u /\ pendingDispatchedInherited) IN
     LET priorResForW == (resumableHolderId /= 0 /\ resumableWriterId = writableActorId) IN
     LET fenceOldW == IF ~isRefused /\ policyTag = 2 /\ policyUid /= u THEN {policyUid} ELSE {} IN
     LET fenceOldRo == IF ~isRefused /\ roUid /= 0 /\ roUid /= u THEN {roUid} ELSE {} IN
     LET fenceOldP == IF ~isRefused /\ pendingHandleUid /= 0 /\ pendingHandleUid /= u THEN {pendingHandleUid} ELSE {} IN
     LET keepActiveRoRes ==
           sameRoActive /\ (resumableHolderId = roActorId \/ priorResForW \/ hadPendingW) IN
     LET dropRes ==
           resumableHolderId /= 0
             /\ IF isRefused THEN (resumableUid = u \/ resumableWriterId = writableActorId)
                ELSE ~keepActiveRoRes IN
     LET dropPend ==
           pendingFromActorId /= 0
             /\ IF isRefused THEN (pendingHandleUid = u \/ pendingHandleUid \in refusedUids \/ (stopRo /\ pendingFromActorId = roActorId))
                ELSE (~sameRoActive \/ pendingFromActorId /= roActorId) IN
     LET keepActiveRoDisp ==
           keepActiveRoRes
             /\ (pendingSameUidDisp
                 \/ (resumableHolderId = roActorId /\ resumableDispatched)
                 \/ (priorResForW /\ resumableUid = u /\ resumableDispatched)
                 \/ (roDispatchedOwner = u)) IN
     /\ refusedUids' = refusedUids \cup fenceOldW \cup fenceOldRo \cup fenceOldP
     /\ staleStoppingWritableId' = IF isRefused THEN writableActorId ELSE staleStoppingWritableId
     /\ staleStoppingWritableInbound' = IF isRefused THEN writableIsInbound ELSE staleStoppingWritableInbound
     /\ registeredWritableId' = IF isRefused THEN 0 ELSE registeredWritableId
     /\ policyTag' = IF isRefused THEN (IF restoreQuar THEN 4 ELSE 3) ELSE 2
     /\ policyUid' = IF isRefused THEN (IF restoreQuar THEN u ELSE 0) ELSE u
     /\ quarantinedUidToRestoreVar' =
          IF isRefused THEN (IF restoreQuar THEN u ELSE quarantinedUidToRestoreVar) ELSE 0
     /\ writableActorId' = IF isRefused THEN 0 ELSE writableActorId
     /\ writableIsInbound' = IF isRefused THEN FALSE ELSE writableIsInbound
     /\ writerReadingStopped' =
          IF isRefused THEN FALSE
          ELSE IF keepActiveRoRes THEN TRUE
          ELSE FALSE
     /\ staleStoppingRoId' = IF stopRo THEN roActorId ELSE staleStoppingRoId
     /\ registeredRoId' = IF stopRo THEN 0 ELSE registeredRoId
     /\ roUid' = IF stopRo THEN 0 ELSE roUid
     /\ roActorId' = IF stopRo THEN 0 ELSE roActorId
     /\ roDispatchedOwner' =
          IF stopRo THEN 0
          ELSE IF keepActiveRoDisp THEN u
          ELSE roDispatchedOwner
     /\ resumableHolderId' =
          IF keepActiveRoRes THEN roActorId
          ELSE IF dropRes THEN 0
          ELSE resumableHolderId
     /\ resumableWriterId' =
          IF keepActiveRoRes THEN writableActorId
          ELSE IF dropRes THEN 0
          ELSE resumableWriterId
     /\ resumableUid' =
          IF keepActiveRoRes THEN u
          ELSE IF dropRes THEN 0
          ELSE resumableUid
     /\ resumableDispatched' =
          IF keepActiveRoRes THEN keepActiveRoDisp
          ELSE IF dropRes THEN FALSE
          ELSE resumableDispatched
     /\ pendingFromActorId' = IF dropPend THEN 0 ELSE pendingFromActorId
     /\ pendingHandleUid' = IF dropPend THEN 0 ELSE pendingHandleUid
     /\ pendingDispatchedInherited' = IF dropPend THEN FALSE ELSE pendingDispatchedInherited
     /\ pendingReadHandoffToken' = IF dropPend THEN 0 ELSE pendingReadHandoffToken
     /\ staleStoppedReadingToken' =
          IF hadPendingW /\ pendingReadHandoffToken /= 0 THEN pendingReadHandoffToken
          ELSE staleStoppedReadingToken
     /\ UNCHANGED <<usePassive, explicitQuarantinedUids, everExplicitQuarantinedUids,
                    emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                    nextHandoffToken, staleStoppedReadingAccepted, orderingViolation,
                    stashedUid, stashedForWriterId, netInboundAssociatedEvents, nextActorId>>

\* Common functional inbound acceptance for UID u with idle flag writerIsIdle
InboundStep(u, writerIsIdle, clearStash) ==
  LET rejected == (u \in refusedUids) IN
  LET sameRo == (~rejected /\ roUid /= 0 /\ roUid = u) IN
  LET crossRo == (~rejected /\ ~sameRo /\ roUid /= 0) IN
  LET doStash == (~rejected /\ ~sameRo /\ policyTag = 1 /\ ~writerIsIdle) IN
  LET doStopRead == (~rejected /\ ~sameRo /\ ~doStash /\ policyTag = 2 /\ policyUid = u) IN
  LET doSpawn == (~rejected /\ ~sameRo /\ ~doStash /\ ~doStopRead) IN
  LET fenceStaleP == IF ~rejected /\ pendingHandleUid /= 0 /\ pendingHandleUid /= u THEN {pendingHandleUid} ELSE {} IN
  LET fenceStaleRo == IF crossRo THEN {roUid} ELSE {} IN
  LET stopStaleW == (~rejected /\ policyTag = 2 /\ policyUid /= u) IN
  LET fenceStaleW == IF stopStaleW THEN {policyUid} ELSE {} IN
  LET hasPassAfterFence == (policyTag = 1) IN
  LET spawnWriting == (doSpawn /\ usePassive /\ ~hasPassAfterFence) IN
  LET spawnReadOnly == (doSpawn /\ ~spawnWriting) IN
  LET preservePendingDisp ==
        (doStopRead /\ pendingFromActorId = writableActorId /\ pendingHandleUid = u /\ pendingDispatchedInherited) IN
  LET keepFailedRoRes ==
        (doStopRead /\ resumableHolderId /= 0 /\ resumableHolderId = staleStoppingRoId
         /\ resumableWriterId = writableActorId /\ resumableUid = u) IN
  /\ (doStopRead => nextHandoffToken <= 12)
  /\ refusedUids' = refusedUids \cup fenceStaleP \cup fenceStaleRo \cup fenceStaleW
  /\ staleStoppingWritableId' = IF stopStaleW THEN writableActorId ELSE staleStoppingWritableId
  /\ staleStoppingWritableInbound' = IF stopStaleW THEN writableIsInbound ELSE staleStoppingWritableInbound
  /\ staleStoppingRoId' = IF crossRo THEN roActorId ELSE staleStoppingRoId
  /\ quarantinedUidToRestoreVar' = IF doSpawn THEN 0 ELSE quarantinedUidToRestoreVar
  /\ policyTag' =
       IF spawnWriting THEN 2
       ELSE IF stopStaleW THEN 0
       ELSE IF spawnReadOnly /\ ~hasPassAfterFence THEN 0
       ELSE policyTag
  /\ policyUid' =
       IF spawnWriting THEN u
       ELSE IF stopStaleW \/ (spawnReadOnly /\ ~hasPassAfterFence) THEN 0
       ELSE policyUid
  /\ writableActorId' =
       IF spawnWriting THEN nextActorId
       ELSE IF stopStaleW \/ (spawnReadOnly /\ ~hasPassAfterFence) THEN 0
       ELSE writableActorId
  /\ registeredWritableId' =
       IF spawnWriting THEN nextActorId
       ELSE IF stopStaleW \/ (spawnReadOnly /\ ~hasPassAfterFence) THEN 0
       ELSE registeredWritableId
  /\ writableIsInbound' =
       IF spawnWriting THEN TRUE
       ELSE IF stopStaleW \/ (spawnReadOnly /\ ~hasPassAfterFence) THEN FALSE
       ELSE writableIsInbound
  /\ writerReadingStopped' =
       IF doStopRead THEN TRUE
       ELSE IF spawnWriting \/ stopStaleW \/ (spawnReadOnly /\ ~hasPassAfterFence) THEN FALSE
       ELSE writerReadingStopped
  /\ roUid' =
       IF spawnReadOnly THEN u
       ELSE IF crossRo \/ doStash \/ doStopRead \/ spawnWriting THEN 0
       ELSE roUid
  /\ roActorId' =
       IF spawnReadOnly THEN nextActorId
       ELSE IF crossRo \/ doStash \/ doStopRead \/ spawnWriting THEN 0
       ELSE roActorId
  /\ registeredRoId' =
       IF spawnReadOnly THEN nextActorId
       ELSE IF crossRo \/ doStash \/ doStopRead \/ spawnWriting THEN 0
       ELSE registeredRoId
  /\ roDispatchedOwner' =
       IF spawnReadOnly \/ crossRo \/ doStash \/ doStopRead \/ spawnWriting THEN 0
       ELSE roDispatchedOwner
  /\ resumableHolderId' =
       IF sameRo THEN (IF stopStaleW /\ resumableWriterId = writableActorId THEN 0 ELSE resumableHolderId)
       ELSE IF keepFailedRoRes \/ rejected THEN resumableHolderId
       ELSE 0
  /\ resumableWriterId' =
       IF sameRo THEN (IF stopStaleW /\ resumableWriterId = writableActorId THEN 0 ELSE resumableWriterId)
       ELSE IF keepFailedRoRes \/ rejected THEN resumableWriterId
       ELSE 0
  /\ resumableUid' =
       IF sameRo THEN (IF stopStaleW /\ resumableWriterId = writableActorId THEN 0 ELSE resumableUid)
       ELSE IF keepFailedRoRes \/ rejected THEN resumableUid
       ELSE 0
  /\ resumableDispatched' =
       IF sameRo THEN (IF stopStaleW /\ resumableWriterId = writableActorId THEN FALSE ELSE resumableDispatched)
       ELSE IF keepFailedRoRes \/ rejected THEN resumableDispatched
       ELSE FALSE
  /\ pendingFromActorId' =
       IF sameRo THEN roActorId
       ELSE IF doStopRead THEN writableActorId
       ELSE IF rejected THEN pendingFromActorId
       ELSE 0
  /\ pendingHandleUid' =
       IF sameRo \/ doStopRead THEN u
       ELSE IF rejected THEN pendingHandleUid
       ELSE 0
  /\ pendingDispatchedInherited' =
       IF sameRo THEN (roDispatchedOwner = u)
       ELSE IF doStopRead THEN preservePendingDisp
       ELSE IF rejected THEN pendingDispatchedInherited
       ELSE FALSE
  /\ pendingReadHandoffToken' =
       IF doStopRead THEN nextHandoffToken
       ELSE IF rejected THEN pendingReadHandoffToken
       ELSE 0
  /\ nextHandoffToken' = IF doStopRead THEN nextHandoffToken + 1 ELSE nextHandoffToken
  /\ stashedUid' =
       IF doStash THEN u
       ELSE IF clearStash THEN 0
       ELSE stashedUid
  /\ stashedForWriterId' =
       IF doStash THEN writableActorId
       ELSE IF clearStash THEN 0
       ELSE stashedForWriterId
  /\ netInboundAssociatedEvents' =
       IF doSpawn THEN netInboundAssociatedEvents + 1 ELSE netInboundAssociatedEvents
  /\ nextActorId' =
       IF doSpawn THEN nextActorId + 1 ELSE nextActorId
  /\ UNCHANGED <<usePassive, explicitQuarantinedUids, everExplicitQuarantinedUids,
                 emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                 staleStoppedReadingToken, staleStoppedReadingAccepted, orderingViolation>>

\* 4b. Unstash stashed inbound handle on Idle (writerIsIdle = TRUE) or post-GotUid/Terminated (FALSE)
UnstashInbound(writerIsIdle) ==
  /\ writerIsIdle \in {FALSE, TRUE}
  /\ stashedUid /= 0
  /\ (writerIsIdle => (policyTag = 1 /\ writableActorId = stashedForWriterId))
  /\ (~writerIsIdle => (policyTag /= 1 \/ writableActorId /= stashedForWriterId))
  /\ (policyTag = 2 /\ policyUid /= stashedUid => staleStoppingWritableId = 0)
  /\ (roUid /= 0 /\ roUid /= stashedUid => staleStoppingRoId = 0)
  /\ nextActorId <= 10
  /\ InboundStep(stashedUid, writerIsIdle, TRUE)

\* 5. External InboundAssociation(handle with UID u)
InboundConnect(u) ==
  /\ u \in UIDS
  /\ (policyTag = 1 /\ ~(u \in refusedUids) /\ ~(roUid /= 0 /\ roUid = u) => stashedUid = 0)
  /\ (policyTag = 2 /\ policyUid /= u => staleStoppingWritableId = 0)
  /\ (roUid /= 0 /\ roUid /= u => staleStoppingRoId = 0)
  /\ nextActorId <= 10
  /\ InboundStep(u, FALSE, FALSE)

\* 6a. PendingReadHandoffStopped(writerId, token) or unsolicited StoppedReading(writerId)
\*     Folds any prior resumption owner (including failed ro awaiting Terminated) into new ro2 (single owner!).
CompletePassiveStopReading ==
  /\ pendingFromActorId /= 0
  /\ (pendingFromActorId = writableActorId \/ pendingFromActorId = staleStoppingWritableId)
  /\ (roActorId /= 0 => staleStoppingRoId = 0)
  /\ (pendingHandleUid \in refusedUids /\ policyTag = 2 /\ writableActorId = pendingFromActorId /\ policyUid \in refusedUids => staleStoppingWritableId = 0)
  /\ nextActorId <= 10
  /\ LET writerId == pendingFromActorId IN
     LET isQuar == (pendingHandleUid \in refusedUids) IN
     LET hasLivePass == (policyTag \in {1, 2}) IN
     LET stopQuarWriter == (isQuar /\ policyTag = 2 /\ writableActorId = writerId /\ (policyUid \in refusedUids)) IN
     LET resumeActiveWriter == (isQuar /\ hasLivePass /\ writableActorId = writerId /\ ~stopQuarWriter) IN
     LET promotePassiveW == (~isQuar /\ ~hasLivePass /\ usePassive) IN
     LET spawnRoNoPass == (~isQuar /\ ~hasLivePass /\ ~usePassive) IN
     LET spawnRoWithPass == (~isQuar /\ hasLivePass) IN
     LET bindResumable == (spawnRoWithPass /\ writerId = writableActorId) IN
     LET priorOwnerDispatched ==
           (resumableHolderId /= 0 /\ resumableWriterId = writerId /\ resumableUid = pendingHandleUid /\ resumableDispatched) IN
     LET foldedDisp == (pendingDispatchedInherited \/ priorOwnerDispatched) IN
     /\ pendingFromActorId' = 0
     /\ pendingHandleUid' = 0
     /\ pendingDispatchedInherited' = FALSE
     /\ pendingReadHandoffToken' = 0
     /\ staleStoppingWritableId' = IF stopQuarWriter THEN writerId ELSE staleStoppingWritableId
     /\ staleStoppingWritableInbound' = IF stopQuarWriter THEN writableIsInbound ELSE staleStoppingWritableInbound
     /\ staleStoppingRoId' = IF (~isQuar /\ roActorId /= 0) THEN roActorId ELSE staleStoppingRoId
     /\ quarantinedUidToRestoreVar' = IF ~isQuar THEN 0 ELSE quarantinedUidToRestoreVar
     /\ policyTag' =
          IF stopQuarWriter \/ spawnRoNoPass THEN 0
          ELSE IF promotePassiveW THEN 2
          ELSE policyTag
     /\ policyUid' =
          IF stopQuarWriter \/ spawnRoNoPass THEN 0
          ELSE IF promotePassiveW THEN pendingHandleUid
          ELSE policyUid
     /\ writableActorId' =
          IF stopQuarWriter \/ spawnRoNoPass THEN 0
          ELSE IF promotePassiveW THEN nextActorId
          ELSE writableActorId
     /\ registeredWritableId' =
          IF stopQuarWriter \/ spawnRoNoPass THEN 0
          ELSE IF promotePassiveW THEN nextActorId
          ELSE registeredWritableId
     /\ writableIsInbound' =
          IF stopQuarWriter \/ spawnRoNoPass THEN FALSE
          ELSE IF promotePassiveW THEN TRUE
          ELSE writableIsInbound
     /\ writerReadingStopped' =
          IF stopQuarWriter \/ resumeActiveWriter \/ promotePassiveW \/ spawnRoNoPass THEN FALSE
          ELSE writerReadingStopped
     /\ roUid' =
          IF promotePassiveW THEN 0
          ELSE IF spawnRoNoPass \/ spawnRoWithPass THEN pendingHandleUid
          ELSE roUid
     /\ roActorId' =
          IF promotePassiveW THEN 0
          ELSE IF spawnRoNoPass \/ spawnRoWithPass THEN nextActorId
          ELSE roActorId
     /\ registeredRoId' =
          IF promotePassiveW THEN 0
          ELSE IF spawnRoNoPass \/ spawnRoWithPass THEN nextActorId
          ELSE registeredRoId
     /\ roDispatchedOwner' =
          IF promotePassiveW THEN 0
          ELSE IF spawnRoNoPass \/ spawnRoWithPass THEN (IF foldedDisp THEN pendingHandleUid ELSE 0)
          ELSE roDispatchedOwner
     /\ resumableHolderId' =
          IF bindResumable THEN nextActorId
          ELSE IF ~isQuar THEN 0
          ELSE resumableHolderId
     /\ resumableWriterId' =
          IF bindResumable THEN writerId
          ELSE IF ~isQuar THEN 0
          ELSE resumableWriterId
     /\ resumableUid' =
          IF bindResumable THEN pendingHandleUid
          ELSE IF ~isQuar THEN 0
          ELSE resumableUid
     /\ resumableDispatched' =
          IF bindResumable THEN foldedDisp
          ELSE IF ~isQuar THEN FALSE
          ELSE resumableDispatched
     /\ netInboundAssociatedEvents' =
          IF ~isQuar THEN netInboundAssociatedEvents + 1 ELSE netInboundAssociatedEvents
     /\ nextActorId' =
          IF ~isQuar THEN nextActorId + 1 ELSE nextActorId
     /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                    emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                    staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                    orderingViolation, stashedUid, stashedForWriterId>>

\* 6b. Stale PendingReadHandoffStopped(ep, staleStoppedReadingToken) from a handoff cancelled by GotUid:
\*     Token check rejects it even if a newer h2 is now pending with a fresh token!
StaleStoppedReadingArrives ==
  /\ staleStoppedReadingToken /= 0
  /\ LET matched == (pendingReadHandoffToken /= 0 /\ staleStoppedReadingToken = pendingReadHandoffToken) IN
     /\ staleStoppedReadingToken' = 0
     /\ staleStoppedReadingAccepted' = IF matched THEN TRUE ELSE staleStoppedReadingAccepted
  /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                 emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                 quarantinedUidToRestoreVar, policyTag, policyUid, writableActorId,
                 writableIsInbound, writerReadingStopped, registeredWritableId,
                 roUid, roActorId, registeredRoId, roDispatchedOwner,
                 resumableHolderId, resumableWriterId, resumableUid, resumableDispatched,
                 pendingFromActorId, pendingHandleUid, pendingDispatchedInherited,
                 pendingReadHandoffToken, nextHandoffToken, orderingViolation,
                 stashedUid, stashedForWriterId, staleStoppingWritableId,
                 staleStoppingWritableInbound, staleStoppingRoId,
                 netInboundAssociatedEvents, nextActorId>>

\* 7a. TookOver(roActorId, handle) while roActorId is still registered
CompleteTakeOver ==
  /\ roActorId /= 0
  /\ pendingFromActorId = roActorId
  /\ (pendingHandleUid \in refusedUids => staleStoppingRoId = 0)
  /\ LET isQuar == (pendingHandleUid \in refusedUids) IN
     LET dropRes == (resumableHolderId = roActorId) /\ (isQuar \/ resumableUid /= pendingHandleUid) IN
     /\ pendingFromActorId' = 0
     /\ pendingHandleUid' = 0
     /\ pendingDispatchedInherited' = FALSE
     /\ pendingReadHandoffToken' = 0
     /\ staleStoppingRoId' = IF isQuar THEN roActorId ELSE staleStoppingRoId
     /\ registeredRoId' = IF isQuar THEN 0 ELSE registeredRoId
     /\ roUid' = IF isQuar THEN 0 ELSE pendingHandleUid
     /\ roActorId' = IF isQuar THEN 0 ELSE roActorId
     /\ roDispatchedOwner' =
          IF isQuar THEN 0
          ELSE IF pendingDispatchedInherited THEN pendingHandleUid
          ELSE roDispatchedOwner
     /\ resumableHolderId' = IF dropRes THEN 0 ELSE resumableHolderId
     /\ resumableWriterId' = IF dropRes THEN 0 ELSE resumableWriterId
     /\ resumableUid' = IF dropRes THEN 0 ELSE resumableUid
     /\ resumableDispatched' = IF dropRes THEN FALSE ELSE resumableDispatched
     /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                    emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                    quarantinedUidToRestoreVar, policyTag, policyUid, writableActorId,
                    writableIsInbound, writerReadingStopped, registeredWritableId,
                    staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                    orderingViolation, stashedUid, stashedForWriterId,
                    staleStoppingWritableId, staleStoppingWritableInbound,
                    netInboundAssociatedEvents, nextActorId>>

\* 7b. Late TookOver(staleStoppingRoId, handle) arriving AFTER Failed(ro) preempted it via markAsFailed(ro):
\*     Must clear pendingReadHandoffs WITHOUT resurrecting staleStoppingRoId or wiping quarantinedUidToRestoreVar!
LateTookOverAfterFailedRo ==
  /\ staleStoppingRoId /= 0
  /\ pendingFromActorId = staleStoppingRoId
  /\ pendingFromActorId' = 0
  /\ pendingHandleUid' = 0
  /\ pendingDispatchedInherited' = FALSE
  /\ pendingReadHandoffToken' = 0
  /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                 emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                 quarantinedUidToRestoreVar, policyTag, policyUid, writableActorId,
                 writableIsInbound, writerReadingStopped, registeredWritableId,
                 roUid, roActorId, registeredRoId, roDispatchedOwner,
                 resumableHolderId, resumableWriterId, resumableUid, resumableDispatched,
                 staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                 orderingViolation, stashedUid, stashedForWriterId,
                 staleStoppingWritableId, staleStoppingWritableInbound, staleStoppingRoId,
                 netInboundAssociatedEvents, nextActorId>>

\* 8. Read-only endpoint dispatches user message
RoDispatchMessage ==
  /\ roUid /= 0
  /\ roDispatchedOwner' = roUid
  /\ resumableDispatched' = IF resumableHolderId = roActorId THEN TRUE ELSE resumableDispatched
  /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                 emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                 quarantinedUidToRestoreVar, policyTag, policyUid, writableActorId,
                 writableIsInbound, writerReadingStopped, registeredWritableId,
                 roUid, roActorId, registeredRoId, resumableHolderId,
                 resumableWriterId, resumableUid, pendingFromActorId, pendingHandleUid,
                 pendingDispatchedInherited, pendingReadHandoffToken,
                 staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                 orderingViolation, stashedUid, stashedForWriterId,
                 staleStoppingWritableId, staleStoppingWritableInbound, staleStoppingRoId,
                 netInboundAssociatedEvents, nextActorId>>

\* 9. Supervisor transient failure on active writableActorId
SupervisorWritableTransientFailure ==
  /\ policyTag \in {1, 2}
  /\ staleStoppingWritableId = 0
  /\ LET restoreQ == (policyTag = 1 /\ quarantinedUidToRestoreVar /= 0 /\ roUid = 0) IN
     LET dropRes == (resumableWriterId = writableActorId) IN
     /\ staleStoppingWritableId' = writableActorId
     /\ staleStoppingWritableInbound' = writableIsInbound
     /\ registeredWritableId' = 0
     /\ policyTag' = IF restoreQ THEN 4 ELSE 3
     /\ policyUid' = IF restoreQ THEN quarantinedUidToRestoreVar ELSE 0
     /\ resumableHolderId' = IF dropRes THEN 0 ELSE resumableHolderId
     /\ resumableWriterId' = IF dropRes THEN 0 ELSE resumableWriterId
     /\ resumableUid' = IF dropRes THEN 0 ELSE resumableUid
     /\ resumableDispatched' = IF dropRes THEN FALSE ELSE resumableDispatched
     /\ writableActorId' = 0
     /\ writableIsInbound' = FALSE
     /\ writerReadingStopped' = FALSE
     /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                    emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                    quarantinedUidToRestoreVar, roUid, roActorId, registeredRoId,
                    roDispatchedOwner, pendingFromActorId, pendingHandleUid,
                    pendingDispatchedInherited, pendingReadHandoffToken,
                    staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                    orderingViolation, stashedUid, stashedForWriterId, staleStoppingRoId,
                    netInboundAssociatedEvents, nextActorId>>

\* 10. Supervisor transient failure on active read-only endpoint (SystemMessage Failed(ro) preemption)
SupervisorReadOnlyTransientFailure ==
  /\ roActorId /= 0
  /\ staleStoppingRoId = 0
  /\ staleStoppingRoId' = roActorId
  /\ registeredRoId' = 0
  /\ roUid' = 0
  /\ roActorId' = 0
  /\ roDispatchedOwner' = 0
  /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                 emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                 quarantinedUidToRestoreVar, policyTag, policyUid, writableActorId,
                 writableIsInbound, writerReadingStopped, registeredWritableId,
                 resumableHolderId, resumableWriterId, resumableUid, resumableDispatched,
                 pendingFromActorId, pendingHandleUid, pendingDispatchedInherited,
                 pendingReadHandoffToken, staleStoppedReadingToken, nextHandoffToken,
                 staleStoppedReadingAccepted, orderingViolation,
                 stashedUid, stashedForWriterId, staleStoppingWritableId,
                 staleStoppingWritableInbound, netInboundAssociatedEvents, nextActorId>>

\* 11a. Supervisor HopelessAssociation(Some(u)) from active writable actor
SupervisorActiveHopelessKnown(u) ==
  /\ u \in UIDS
  /\ policyTag \in {1, 2}
  /\ staleStoppingWritableId = 0
  /\ (roUid = u => staleStoppingRoId = 0)
  /\ LET alreadyExplicit == u \in explicitQuarantinedUids IN
     LET hasOtherRo == (roUid /= 0 /\ roUid /= u) IN
     LET stopRo == (roUid = u) IN
     LET dropRes ==
           resumableHolderId /= 0
             /\ (resumableUid = u \/ resumableWriterId = writableActorId \/ (stopRo /\ resumableHolderId = roActorId)) IN
     LET dropPend ==
           pendingFromActorId /= 0
             /\ (pendingHandleUid = u \/ pendingFromActorId = writableActorId \/ (stopRo /\ pendingFromActorId = roActorId)) IN
     /\ refusedUids' = refusedUids \cup {u}
     /\ explicitQuarantinedUids' = explicitQuarantinedUids \cup {u}
     /\ everExplicitQuarantinedUids' = everExplicitQuarantinedUids \cup {u}
     /\ emittedQuarantinedEvents' =
          IF alreadyExplicit THEN emittedQuarantinedEvents ELSE emittedQuarantinedEvents \cup {u}
     /\ staleStoppingWritableId' = writableActorId
     /\ staleStoppingWritableInbound' = writableIsInbound
     /\ registeredWritableId' = 0
     /\ writableActorId' = 0
     /\ writableIsInbound' = FALSE
     /\ writerReadingStopped' = FALSE
     /\ policyTag' = IF hasOtherRo THEN 0 ELSE 4
     /\ policyUid' = IF hasOtherRo THEN 0 ELSE u
     /\ quarantinedUidToRestoreVar' = IF hasOtherRo THEN quarantinedUidToRestoreVar ELSE u
     /\ staleStoppingRoId' = IF stopRo THEN roActorId ELSE staleStoppingRoId
     /\ registeredRoId' = IF stopRo THEN 0 ELSE registeredRoId
     /\ roUid' = IF stopRo THEN 0 ELSE roUid
     /\ roActorId' = IF stopRo THEN 0 ELSE roActorId
     /\ roDispatchedOwner' = IF stopRo THEN 0 ELSE roDispatchedOwner
     /\ resumableHolderId' = IF dropRes THEN 0 ELSE resumableHolderId
     /\ resumableWriterId' = IF dropRes THEN 0 ELSE resumableWriterId
     /\ resumableUid' = IF dropRes THEN 0 ELSE resumableUid
     /\ resumableDispatched' = IF dropRes THEN FALSE ELSE resumableDispatched
     /\ pendingFromActorId' = IF dropPend THEN 0 ELSE pendingFromActorId
     /\ pendingHandleUid' = IF dropPend THEN 0 ELSE pendingHandleUid
     /\ pendingDispatchedInherited' = IF dropPend THEN FALSE ELSE pendingDispatchedInherited
     /\ pendingReadHandoffToken' = IF dropPend THEN 0 ELSE pendingReadHandoffToken
     /\ stashedUid' = IF stashedUid = u THEN 0 ELSE stashedUid
     /\ stashedForWriterId' = IF stashedUid = u THEN 0 ELSE stashedForWriterId
     /\ UNCHANGED <<usePassive, duplicateQuarantineEvent, falseQuarantineSignal,
                    staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                    orderingViolation, netInboundAssociatedEvents, nextActorId>>

\* 11b. Supervisor HopelessAssociation(Some(u)) from already-superseded stopping writable actor
SupervisorStaleHopelessKnown(u) ==
  /\ u \in UIDS
  /\ staleStoppingWritableId /= 0
  /\ ~(policyTag = 2 /\ policyUid = u)
  /\ (roUid = u => staleStoppingRoId = 0)
  /\ LET alreadyExplicit == u \in explicitQuarantinedUids IN
     LET hasOtherRo == (roUid /= 0 /\ roUid /= u) IN
     LET keepPolicy == (policyTag \in {1, 2}) \/ hasOtherRo IN
     LET stopRo == (roUid = u) IN
     LET dropRes == resumableHolderId /= 0 /\ (resumableUid = u \/ (stopRo /\ resumableHolderId = roActorId)) IN
     LET dropPend == pendingFromActorId /= 0 /\ (pendingHandleUid = u \/ (stopRo /\ pendingFromActorId = roActorId)) IN
     /\ refusedUids' = refusedUids \cup {u}
     /\ explicitQuarantinedUids' = explicitQuarantinedUids \cup {u}
     /\ everExplicitQuarantinedUids' = everExplicitQuarantinedUids \cup {u}
     /\ emittedQuarantinedEvents' =
          IF alreadyExplicit THEN emittedQuarantinedEvents ELSE emittedQuarantinedEvents \cup {u}
     /\ policyTag' = IF keepPolicy THEN policyTag ELSE 4
     /\ policyUid' = IF keepPolicy THEN policyUid ELSE u
     /\ quarantinedUidToRestoreVar' =
          IF keepPolicy THEN (IF HasConfirmedOtherIncarnation(u) THEN quarantinedUidToRestoreVar ELSE u)
          ELSE u
     /\ staleStoppingRoId' = IF stopRo THEN roActorId ELSE staleStoppingRoId
     /\ registeredRoId' = IF stopRo THEN 0 ELSE registeredRoId
     /\ roUid' = IF stopRo THEN 0 ELSE roUid
     /\ roActorId' = IF stopRo THEN 0 ELSE roActorId
     /\ roDispatchedOwner' = IF stopRo THEN 0 ELSE roDispatchedOwner
     /\ resumableHolderId' = IF dropRes THEN 0 ELSE resumableHolderId
     /\ resumableWriterId' = IF dropRes THEN 0 ELSE resumableWriterId
     /\ resumableUid' = IF dropRes THEN 0 ELSE resumableUid
     /\ resumableDispatched' = IF dropRes THEN FALSE ELSE resumableDispatched
     /\ pendingFromActorId' = IF dropPend THEN 0 ELSE pendingFromActorId
     /\ pendingHandleUid' = IF dropPend THEN 0 ELSE pendingHandleUid
     /\ pendingDispatchedInherited' = IF dropPend THEN FALSE ELSE pendingDispatchedInherited
     /\ pendingReadHandoffToken' = IF dropPend THEN 0 ELSE pendingReadHandoffToken
     /\ stashedUid' = IF stashedUid = u THEN 0 ELSE stashedUid
     /\ stashedForWriterId' = IF stashedUid = u THEN 0 ELSE stashedForWriterId
     /\ UNCHANGED <<usePassive, duplicateQuarantineEvent, falseQuarantineSignal,
                    writableActorId, writableIsInbound, writerReadingStopped,
                    registeredWritableId, staleStoppedReadingToken, nextHandoffToken,
                    staleStoppedReadingAccepted, orderingViolation, staleStoppingWritableId,
                    staleStoppingWritableInbound, netInboundAssociatedEvents, nextActorId>>

\* 12a. Terminated(staleStoppingWritableId): cleans dead writer references & rescues healthy pending handoff
StoppingWritableTerminated ==
  /\ staleStoppingWritableId /= 0
  /\ (pendingFromActorId = staleStoppingWritableId /\ roActorId /= 0 => staleStoppingRoId = 0)
  /\ nextActorId <= 10
  /\ LET aid == staleStoppingWritableId IN
     LET evAfterStop == IF staleStoppingWritableInbound THEN netInboundAssociatedEvents - 1 ELSE netInboundAssociatedEvents IN
     LET hasPend == (pendingFromActorId = aid) IN
     LET validPend == (hasPend /\ ~(pendingHandleUid \in refusedUids)) IN
     LET hasLivePass == (policyTag \in {1, 2}) IN
     LET promoteW == (validPend /\ ~hasLivePass /\ usePassive) IN
     LET spawnRo == (validPend /\ ~promoteW) IN
     LET dropDeadWriterRes == (resumableWriterId = aid \/ promoteW) IN
     /\ staleStoppingWritableId' = 0
     /\ staleStoppingWritableInbound' = FALSE
     /\ stashedUid' = IF stashedForWriterId = aid THEN 0 ELSE stashedUid
     /\ stashedForWriterId' = IF stashedForWriterId = aid THEN 0 ELSE stashedForWriterId
     /\ pendingFromActorId' = IF hasPend THEN 0 ELSE pendingFromActorId
     /\ pendingHandleUid' = IF hasPend THEN 0 ELSE pendingHandleUid
     /\ pendingDispatchedInherited' = IF hasPend THEN FALSE ELSE pendingDispatchedInherited
     /\ pendingReadHandoffToken' = IF hasPend THEN 0 ELSE pendingReadHandoffToken
     /\ quarantinedUidToRestoreVar' = IF validPend THEN 0 ELSE quarantinedUidToRestoreVar
     /\ netInboundAssociatedEvents' = IF validPend THEN evAfterStop + 1 ELSE evAfterStop
     /\ nextActorId' = IF validPend THEN nextActorId + 1 ELSE nextActorId
     /\ policyTag' =
          IF promoteW THEN 2
          ELSE IF spawnRo /\ ~hasLivePass THEN 0
          ELSE policyTag
     /\ policyUid' =
          IF promoteW THEN pendingHandleUid
          ELSE IF spawnRo /\ ~hasLivePass THEN 0
          ELSE policyUid
     /\ writableActorId' = IF promoteW THEN nextActorId ELSE writableActorId
     /\ registeredWritableId' = IF promoteW THEN nextActorId ELSE registeredWritableId
     /\ writableIsInbound' = IF promoteW THEN TRUE ELSE writableIsInbound
     /\ writerReadingStopped' = IF promoteW THEN FALSE ELSE writerReadingStopped
     /\ staleStoppingRoId' = IF spawnRo /\ roActorId /= 0 THEN roActorId ELSE staleStoppingRoId
     /\ roUid' = IF spawnRo THEN pendingHandleUid ELSE roUid
     /\ roActorId' = IF spawnRo THEN nextActorId ELSE roActorId
     /\ registeredRoId' = IF spawnRo THEN nextActorId ELSE registeredRoId
     /\ roDispatchedOwner' =
          IF spawnRo THEN (IF pendingDispatchedInherited THEN pendingHandleUid ELSE 0)
          ELSE roDispatchedOwner
     /\ resumableHolderId' = IF dropDeadWriterRes THEN 0 ELSE resumableHolderId
     /\ resumableWriterId' = IF dropDeadWriterRes THEN 0 ELSE resumableWriterId
     /\ resumableUid' = IF dropDeadWriterRes THEN 0 ELSE resumableUid
     /\ resumableDispatched' = IF dropDeadWriterRes THEN FALSE ELSE resumableDispatched
     /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                    emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                    staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                    orderingViolation>>

\* 12b. Terminated(staleStoppingRoId)
StoppingRoTerminated ==
  /\ staleStoppingRoId /= 0
  /\ nextActorId <= 10
  /\ LET aid == staleStoppingRoId IN
     LET evAfterStop == netInboundAssociatedEvents - 1 IN
     LET hasPend == (pendingFromActorId = aid) IN
     LET validPend == (hasPend /\ ~(pendingHandleUid \in refusedUids)) IN
     LET quarPend == (hasPend /\ (pendingHandleUid \in refusedUids)) IN
     LET hasLivePass == (policyTag \in {1, 2}) IN
     LET promoteW == (validPend /\ ~hasLivePass /\ usePassive) IN
     LET spawnRo == (validPend /\ ~promoteW) IN
     LET inheritRes == (spawnRo /\ resumableHolderId = aid /\ resumableUid = pendingHandleUid) IN
     LET transferResToActiveRo ==
           (resumableHolderId = aid)
             /\ (quarPend \/ ~hasPend)
             /\ (policyTag = 2 /\ writableActorId = resumableWriterId /\ policyUid = resumableUid)
             /\ (roActorId /= 0 /\ roUid = resumableUid) IN
     LET keepForPendingWriter ==
           (resumableHolderId = aid)
             /\ (quarPend \/ ~hasPend)
             /\ (policyTag = 2 /\ writableActorId = resumableWriterId /\ policyUid = resumableUid)
             /\ (pendingFromActorId = writableActorId /\ pendingHandleUid = resumableUid) IN
     LET resumeOnDeath ==
           (resumableHolderId = aid)
             /\ (quarPend \/ ~hasPend)
             /\ (policyTag = 2 /\ writableActorId = resumableWriterId /\ policyUid = resumableUid)
             /\ ~keepForPendingWriter
             /\ ~transferResToActiveRo IN
     /\ staleStoppingRoId' = IF spawnRo /\ roActorId /= 0 THEN roActorId ELSE 0
     /\ stashedUid' = IF stashedForWriterId = aid THEN 0 ELSE stashedUid
     /\ stashedForWriterId' = IF stashedForWriterId = aid THEN 0 ELSE stashedForWriterId
     /\ pendingFromActorId' = IF hasPend THEN 0 ELSE pendingFromActorId
     /\ pendingHandleUid' = IF hasPend THEN 0 ELSE pendingHandleUid
     /\ pendingDispatchedInherited' =
          IF hasPend THEN FALSE
          ELSE IF keepForPendingWriter /\ resumableDispatched THEN TRUE
          ELSE pendingDispatchedInherited
     /\ pendingReadHandoffToken' = IF hasPend THEN 0 ELSE pendingReadHandoffToken
     /\ quarantinedUidToRestoreVar' = IF validPend THEN 0 ELSE quarantinedUidToRestoreVar
     /\ netInboundAssociatedEvents' = IF validPend THEN evAfterStop + 1 ELSE evAfterStop
     /\ nextActorId' = IF validPend THEN nextActorId + 1 ELSE nextActorId
     /\ policyTag' =
          IF promoteW THEN 2
          ELSE IF spawnRo /\ ~hasLivePass THEN 0
          ELSE policyTag
     /\ policyUid' =
          IF promoteW THEN pendingHandleUid
          ELSE IF spawnRo /\ ~hasLivePass THEN 0
          ELSE policyUid
     /\ writableActorId' = IF promoteW THEN nextActorId ELSE writableActorId
     /\ registeredWritableId' = IF promoteW THEN nextActorId ELSE registeredWritableId
     /\ writableIsInbound' = IF promoteW THEN TRUE ELSE writableIsInbound
     /\ writerReadingStopped' =
          IF promoteW \/ resumeOnDeath THEN FALSE ELSE writerReadingStopped
     /\ roUid' = IF spawnRo THEN pendingHandleUid ELSE roUid
     /\ roActorId' = IF spawnRo THEN nextActorId ELSE roActorId
     /\ registeredRoId' = IF spawnRo THEN nextActorId ELSE registeredRoId
     /\ roDispatchedOwner' =
          IF spawnRo THEN (IF pendingDispatchedInherited \/ (inheritRes /\ resumableDispatched) THEN pendingHandleUid ELSE 0)
          ELSE IF transferResToActiveRo /\ resumableDispatched THEN roUid
          ELSE roDispatchedOwner
     /\ resumableHolderId' =
          IF inheritRes THEN nextActorId
          ELSE IF transferResToActiveRo THEN roActorId
          ELSE IF promoteW \/ resumableHolderId = aid THEN 0
          ELSE resumableHolderId
     /\ resumableWriterId' =
          IF inheritRes \/ transferResToActiveRo THEN resumableWriterId
          ELSE IF promoteW \/ resumableHolderId = aid THEN 0
          ELSE resumableWriterId
     /\ resumableUid' =
          IF inheritRes \/ transferResToActiveRo THEN resumableUid
          ELSE IF promoteW \/ resumableHolderId = aid THEN 0
          ELSE resumableUid
     /\ resumableDispatched' =
          IF inheritRes THEN (resumableDispatched \/ pendingDispatchedInherited)
          ELSE IF transferResToActiveRo THEN (resumableDispatched \/ roDispatchedOwner /= 0)
          ELSE IF promoteW \/ resumableHolderId = aid THEN FALSE
          ELSE resumableDispatched
     /\ UNCHANGED <<usePassive, refusedUids, explicitQuarantinedUids, everExplicitQuarantinedUids,
                    emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                    staleStoppedReadingToken, nextHandoffToken, staleStoppedReadingAccepted,
                    orderingViolation, staleStoppingWritableId, staleStoppingWritableInbound>>

\* 13. Prune expired fenced-only UID while active explicitly quarantined UIDs remain
PruneExpiredFencedUid(u) ==
  /\ u \in UIDS
  /\ u \in refusedUids
  /\ ~(u \in explicitQuarantinedUids)
  /\ refusedUids' = refusedUids \ {u}
  /\ UNCHANGED <<usePassive, explicitQuarantinedUids, everExplicitQuarantinedUids,
                 emittedQuarantinedEvents, duplicateQuarantineEvent, falseQuarantineSignal,
                 quarantinedUidToRestoreVar, policyTag, policyUid, writableActorId,
                 writableIsInbound, writerReadingStopped, registeredWritableId,
                 roUid, roActorId, registeredRoId, roDispatchedOwner,
                 resumableHolderId, resumableWriterId, resumableUid, resumableDispatched,
                 pendingFromActorId, pendingHandleUid, pendingDispatchedInherited,
                 pendingReadHandoffToken, staleStoppedReadingToken, nextHandoffToken,
                 staleStoppedReadingAccepted, orderingViolation,
                 stashedUid, stashedForWriterId, staleStoppingWritableId,
                 staleStoppingWritableInbound, staleStoppingRoId,
                 netInboundAssociatedEvents, nextActorId>>

Next ==
  \/ \E u \in UIDS: QuarantineKnownUid(u)
  \/ QuarantineUnknownUid
  \/ OutboundSendCreateProbe
  \/ \E u \in UIDS: OutboundGotUid(u)
  \/ \E idle \in {FALSE, TRUE}: UnstashInbound(idle)
  \/ \E u \in UIDS: InboundConnect(u)
  \/ CompletePassiveStopReading
  \/ StaleStoppedReadingArrives
  \/ CompleteTakeOver
  \/ LateTookOverAfterFailedRo
  \/ RoDispatchMessage
  \/ SupervisorWritableTransientFailure
  \/ SupervisorReadOnlyTransientFailure
  \/ \E u \in UIDS: SupervisorActiveHopelessKnown(u)
  \/ \E u \in UIDS: SupervisorStaleHopelessKnown(u)
  \/ StoppingWritableTerminated
  \/ StoppingRoTerminated
  \/ \E u \in UIDS: PruneExpiredFencedUid(u)

\* === SAFETY INVARIANTS ===

InvNoQuarantinedUidActive ==
  /\ (policyTag = 2 => ~(policyUid \in refusedUids))
  /\ (roUid /= 0 => ~(roUid \in refusedUids))
  /\ (pendingHandleUid /= 0 => ~(pendingHandleUid \in refusedUids))

InvStrictUidIsolation ==
  /\ ((roUid /= 0 /\ policyTag = 2) => (roUid = policyUid))
  /\ (roUid /= 0 => (roDispatchedOwner = 0 \/ roDispatchedOwner = roUid))
  /\ ((resumableHolderId /= 0 /\ resumableHolderId = roActorId) => (roUid /= 0 /\ resumableUid = roUid))

InvRegistryActorIdConsistency ==
  /\ registeredWritableId = (IF policyTag \in {1, 2} THEN writableActorId ELSE 0)
  /\ registeredRoId = roActorId
  /\ ((policyTag \in {1, 2}) <=> (writableActorId /= 0))
  /\ (policyTag = 2 => policyUid /= 0)
  /\ (policyTag \in {0, 1, 3} => policyUid = 0)
  /\ ((roUid /= 0) <=> (roActorId /= 0))
  /\ (writableActorId /= 0 => writableActorId /= staleStoppingWritableId)
  /\ (roActorId /= 0 => roActorId /= staleStoppingRoId)

InvRefusedUidRetention ==
  explicitQuarantinedUids \subseteq refusedUids

InvNoFalseQuarantineSignal ==
  /\ falseQuarantineSignal = FALSE
  /\ duplicateQuarantineEvent = FALSE
  /\ emittedQuarantinedEvents = everExplicitQuarantinedUids

InvProbeRestoreIsolation ==
  /\ (policyTag = 4 => (policyUid \in explicitQuarantinedUids /\ roUid = 0))
  /\ (quarantinedUidToRestoreVar /= 0 =>
        (/\ quarantinedUidToRestoreVar \in explicitQuarantinedUids
         /\ policyTag /= 2
         /\ roUid = 0))

InvBalancedInboundLifecycleEvents ==
  netInboundAssociatedEvents = LiveInboundCount

InvAtMostOnePendingHandoff ==
  ((pendingFromActorId /= 0) <=> (pendingHandleUid /= 0))

InvNoStaleStoppedReadingAccepted ==
  /\ staleStoppedReadingAccepted = FALSE
  /\ orderingViolation = FALSE
  /\ (pendingReadHandoffToken /= 0 => pendingReadHandoffToken /= staleStoppedReadingToken)

InvOutboundReaderNeverWedged ==
  /\ ((policyTag = 2 /\ writerReadingStopped) =>
        (pendingFromActorId = writableActorId
         \/ (resumableHolderId /= 0
             /\ (resumableHolderId = roActorId \/ resumableHolderId = staleStoppingRoId)
             /\ resumableWriterId = writableActorId
             /\ resumableUid = policyUid)))
  /\ ((roActorId /= 0 /\ resumableHolderId = roActorId /\ resumableWriterId = writableActorId
       /\ policyTag = 2 /\ policyUid = roUid) =>
        writerReadingStopped)

InvIssue4494ManagerAll ==
  /\ InvNoQuarantinedUidActive
  /\ InvStrictUidIsolation
  /\ InvRegistryActorIdConsistency
  /\ InvRefusedUidRetention
  /\ InvNoFalseQuarantineSignal
  /\ InvProbeRestoreIsolation
  /\ InvBalancedInboundLifecycleEvents
  /\ InvAtMostOnePendingHandoff
  /\ InvNoStaleStoppedReadingAccepted
  /\ InvOutboundReaderNeverWedged

\* Structural inductive strengthening for unbounded 1-step SMT inductive proof:
IndInvIssue4494Manager ==
  /\ usePassive \in {TRUE, FALSE}
  /\ refusedUids \in SUBSET UIDS
  /\ explicitQuarantinedUids \in SUBSET UIDS
  /\ everExplicitQuarantinedUids \in SUBSET UIDS
  /\ emittedQuarantinedEvents \in SUBSET UIDS
  /\ duplicateQuarantineEvent \in {FALSE, TRUE}
  /\ falseQuarantineSignal \in {FALSE, TRUE}
  /\ quarantinedUidToRestoreVar \in UID_OR_ZERO
  /\ policyTag \in POLICY_TAGS
  /\ policyUid \in UID_OR_ZERO
  /\ writableActorId \in 0..10
  /\ writableIsInbound \in {FALSE, TRUE}
  /\ writerReadingStopped \in {FALSE, TRUE}
  /\ registeredWritableId \in 0..10
  /\ roUid \in UID_OR_ZERO
  /\ roActorId \in 0..10
  /\ registeredRoId \in 0..10
  /\ roDispatchedOwner \in UID_OR_ZERO
  /\ resumableHolderId \in 0..10
  /\ resumableWriterId \in 0..10
  /\ resumableUid \in UID_OR_ZERO
  /\ resumableDispatched \in {FALSE, TRUE}
  /\ pendingFromActorId \in 0..10
  /\ pendingHandleUid \in UID_OR_ZERO
  /\ pendingDispatchedInherited \in {FALSE, TRUE}
  /\ pendingReadHandoffToken \in 0..12
  /\ staleStoppedReadingToken \in 0..12
  /\ nextHandoffToken \in 1..13
  /\ staleStoppedReadingAccepted \in {FALSE, TRUE}
  /\ orderingViolation \in {FALSE, TRUE}
  /\ stashedUid \in UID_OR_ZERO
  /\ stashedForWriterId \in 0..10
  /\ staleStoppingWritableId \in 0..10
  /\ staleStoppingWritableInbound \in {FALSE, TRUE}
  /\ staleStoppingRoId \in 0..10
  /\ netInboundAssociatedEvents \in 0..4
  /\ nextActorId \in 1..11
  /\ InvIssue4494ManagerAll
  /\ explicitQuarantinedUids = everExplicitQuarantinedUids
  /\ ((stashedUid /= 0) <=> (stashedForWriterId /= 0))
  /\ (stashedForWriterId /= 0 =>
        (stashedForWriterId = writableActorId \/ stashedForWriterId = staleStoppingWritableId))
  /\ (resumableHolderId = 0 => (resumableWriterId = 0 /\ resumableUid = 0 /\ ~resumableDispatched))
  /\ (resumableHolderId /= 0 => (resumableWriterId /= 0 /\ resumableUid /= 0))
  /\ ((pendingFromActorId = writableActorId /\ writableActorId /= 0) => (roActorId = 0 /\ writerReadingStopped))
  /\ ((resumableHolderId /= 0 /\ resumableWriterId = writableActorId) => writerReadingStopped)
  /\ (roUid = 0 => roDispatchedOwner = 0)
  /\ ((policyTag = 2 /\ pendingHandleUid /= 0) => pendingHandleUid = policyUid)
  /\ ((roUid /= 0 /\ pendingHandleUid /= 0) => (pendingFromActorId = roActorId /\ pendingHandleUid = roUid))
  /\ ((stashedForWriterId = writableActorId /\ writableActorId /= 0) => policyTag = 1)
  /\ ((resumableHolderId /= 0 /\ pendingFromActorId /= 0) =>
        (pendingFromActorId = roActorId \/ pendingFromActorId = staleStoppingRoId \/ pendingFromActorId = writableActorId))
  /\ (resumableHolderId /= 0 =>
        ((resumableHolderId = roActorId \/ resumableHolderId = staleStoppingRoId)
         /\ policyTag = 2
         /\ resumableWriterId = writableActorId
         /\ resumableUid = policyUid
         /\ ~(resumableUid \in refusedUids)))
  /\ (~(policyTag \in {1, 2}) => (~writableIsInbound /\ ~writerReadingStopped))
  /\ (staleStoppingWritableId = 0 => ~staleStoppingWritableInbound)
  /\ (pendingFromActorId /= 0 =>
        ((pendingFromActorId = writableActorId /\ policyTag = 2 /\ pendingHandleUid = policyUid)
         \/ (pendingFromActorId = roActorId /\ roActorId /= 0 /\ pendingHandleUid = roUid)
         \/ (pendingFromActorId = staleStoppingWritableId /\ staleStoppingWritableId /= 0)
         \/ (pendingFromActorId = staleStoppingRoId /\ staleStoppingRoId /= 0)))
  /\ (pendingFromActorId = staleStoppingRoId /\ staleStoppingRoId /= 0 /\ resumableHolderId = staleStoppingRoId =>
        pendingHandleUid = resumableUid)
  /\ (pendingReadHandoffToken /= 0 =>
        (pendingFromActorId /= 0
         /\ pendingReadHandoffToken < nextHandoffToken
         /\ (pendingFromActorId = writableActorId \/ pendingFromActorId = staleStoppingWritableId)))
  /\ (staleStoppedReadingToken /= 0 => staleStoppedReadingToken < nextHandoffToken)
  /\ (writableActorId /= 0 =>
        (writableActorId < nextActorId
         /\ writableActorId /= roActorId
         /\ writableActorId /= staleStoppingRoId))
  /\ (roActorId /= 0 =>
        (roActorId < nextActorId
         /\ roActorId /= staleStoppingWritableId))
  /\ (staleStoppingWritableId /= 0 =>
        (staleStoppingWritableId < nextActorId
         /\ staleStoppingWritableId /= staleStoppingRoId))
  /\ (staleStoppingRoId /= 0 => staleStoppingRoId < nextActorId)
  /\ (nextActorId >= 1)

====
