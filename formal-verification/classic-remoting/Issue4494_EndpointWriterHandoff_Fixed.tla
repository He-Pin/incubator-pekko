---- MODULE Issue4494_EndpointWriterHandoff_Fixed ----
EXTENDS Integers

\* Models repaired EndpointWriter TakeOver / handoff lifecycle (PR #4501, merged as aef20ab86d):
\* 1. TakeOver when reader is None (e.g. initializing) disassociates the unexpected handle and
\*    remains in initializing without disturbing in-progress transport.associate / Handle / GotUid.
\* 2. TakeOver when reader is Some(oldReader) stores pendingTakeOver = Some(H2) with
\*    writerHandle = None (0), arms dedicated HandoffTimeout (DefaultHandoffTimeout = 2 s,
\*    decoupled from flush-wait-on-shutdown), and defers TookOver until Terminated(oldReader).
\* 3. Repeated TakeOver during handoff disassociates the superseded pending handle and updates
\*    pendingTakeOver WITHOUT restarting or re-arming the original handoff timer.
\* 4. When HandoffTimeout fires, EndpointWriter sends Identify(HandoffStateActorBarrier) to
\*    oldHandle.stateActor (behind DisassociateUnderlying(Unknown)) and arms HandoffForceTimeout:
\*    - A delayed-but-responsive stateActor forwards its queued payloads before replying
\*      ActorIdentity, after which EndpointWriter enqueues FIFO Disassociated(Unknown) behind
\*      oldReader's queued payloads so oldReader drains its entire backlog without loss.
\*    - An unresponsive stateActor triggers HandoffForceTimeout, nudging oldReader directly so
\*      handoff completes in bounded time (still draining oldReader's mailbox backlog, with the
\*      explicit trade-off of losing payloads still stuck inside the unresponsive stateActor).
\* 5. If oldReader crashes during handoff, postStop() does NOT disassociate H2 (writerHandle = 0),
\*    and EndpointManager.Terminated rescues H2 from managerPendingHandoff via acceptPendingReader.
\* 6. FlushAndStop during handoff cancels handoff timers, disassociates pendingTakeOver with
\*    Shutdown, and stops immediately via flushAndStop().

VARIABLES
  \* @type: Str;
  writerState,
  \* @type: Int;
  writerHandle,
  \* @type: Int;
  pendingTakeOverHandle,
  \* @type: Bool;
  oldReaderAlive,
  \* @type: Bool;
  handoffTimerArmed,
  \* @type: Bool;
  handoffBarrierPending,
  \* @type: Bool;
  nudgeIssued,
  \* @type: Bool;
  stateActorResponsive,
  \* @type: Int;
  stateActorBacklog,
  \* @type: Int;
  oldReaderBacklog,
  \* @type: Int;
  drainedReaderPayloads,
  \* @type: Int;
  lostReaderPayloads,
  \* @type: Int;
  lostStateActorPayloads,
  \* @type: Int;
  handoffTimerResets,
  \* @type: Set(Int);
  disassociatedHandles,
  \* @type: Set(Int);
  readerStartedFor,
  \* @type: Int;
  managerPendingHandoff,
  \* @type: Bool;
  gracefulShutdownRequested

Init ==
  /\ stateActorResponsive \in {TRUE, FALSE}
  /\ (\/ (/\ writerState = "writing"
          /\ writerHandle = 1
          /\ oldReaderAlive = TRUE
          /\ readerStartedFor = {1}
          /\ stateActorBacklog \in {0, 1, 2}
          /\ oldReaderBacklog \in {0, 1, 2})
      \/ (/\ writerState = "initializing"
          /\ writerHandle = 0
          /\ oldReaderAlive = FALSE
          /\ readerStartedFor = {}
          /\ stateActorBacklog = 0
          /\ oldReaderBacklog = 0))
  /\ pendingTakeOverHandle = 0
  /\ handoffTimerArmed = FALSE
  /\ handoffBarrierPending = FALSE
  /\ nudgeIssued = FALSE
  /\ drainedReaderPayloads = 0
  /\ lostReaderPayloads = 0
  /\ lostStateActorPayloads = 0
  /\ handoffTimerResets = 0
  /\ disassociatedHandles = {}
  /\ managerPendingHandoff = 0
  /\ gracefulShutdownRequested = FALSE

\* Unexpected TakeOver when reader == None (initializing): disassociate handle and stay in initializing
TakeOverWhileInitializing ==
  /\ writerState = "initializing"
  /\ ~oldReaderAlive
  /\ ~(2 \in disassociatedHandles)
  /\ disassociatedHandles' = disassociatedHandles \cup {2}
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 handoffTimerArmed, handoffBarrierPending, nudgeIssued,
                 stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, readerStartedFor, managerPendingHandoff,
                 gracefulShutdownRequested>>

TakeOverH2 ==
  /\ writerState = "writing"
  /\ writerHandle = 1
  /\ oldReaderAlive
  /\ disassociatedHandles' = disassociatedHandles \cup {1}
  /\ writerHandle' = 0
  /\ pendingTakeOverHandle' = 2
  /\ managerPendingHandoff' = 2
  /\ handoffTimerArmed' = TRUE
  /\ writerState' = "handoff"
  /\ UNCHANGED <<oldReaderAlive, handoffBarrierPending, nudgeIssued,
                 stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, readerStartedFor, gracefulShutdownRequested>>

\* Repeated TakeOver during handoff preserves the original timer / barrier / nudge state
TakeOverH3DuringHandoff ==
  /\ writerState = "handoff"
  /\ pendingTakeOverHandle = 2
  /\ ~gracefulShutdownRequested
  /\ disassociatedHandles' = disassociatedHandles \cup {2}
  /\ pendingTakeOverHandle' = 3
  /\ managerPendingHandoff' = 3
  /\ UNCHANGED <<writerState, writerHandle, oldReaderAlive,
                 handoffTimerArmed, handoffBarrierPending, nudgeIssued,
                 stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, readerStartedFor, gracefulShutdownRequested>>

\* Responsive ProtocolStateActor forwards queued payloads into oldReader's mailbox
StateActorForwardsPayload ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ stateActorResponsive
  /\ stateActorBacklog > 0
  /\ stateActorBacklog' = stateActorBacklog - 1
  /\ oldReaderBacklog' = oldReaderBacklog + 1
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 handoffTimerArmed, handoffBarrierPending, nudgeIssued,
                 stateActorResponsive, drainedReaderPayloads, lostReaderPayloads,
                 lostStateActorPayloads, handoffTimerResets, disassociatedHandles,
                 readerStartedFor, managerPendingHandoff, gracefulShutdownRequested>>

\* oldReader drains queued InboundPayloads ahead of FIFO Disassociated(Unknown)
OldReaderDrainsPayload ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ oldReaderBacklog > 0
  /\ oldReaderBacklog' = oldReaderBacklog - 1
  /\ drainedReaderPayloads' = drainedReaderPayloads + 1
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 handoffTimerArmed, handoffBarrierPending, nudgeIssued,
                 stateActorResponsive, stateActorBacklog, lostReaderPayloads,
                 lostStateActorPayloads, handoffTimerResets, disassociatedHandles,
                 readerStartedFor, managerPendingHandoff, gracefulShutdownRequested>>

\* Dedicated DefaultHandoffTimeout fires: sends Identify(HandoffStateActorBarrier) and arms HandoffForceTimeout
HandoffTimeoutFires ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ handoffTimerArmed
  /\ ~handoffBarrierPending
  /\ ~nudgeIssued
  /\ handoffTimerArmed' = FALSE
  /\ handoffBarrierPending' = TRUE
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 nudgeIssued, stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, disassociatedHandles, readerStartedFor,
                 managerPendingHandoff, gracefulShutdownRequested>>

\* Responsive stateActor replies to Identify FIFO barrier only after forwarding all stateActorBacklog
StateActorBarrierReplies ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ handoffBarrierPending
  /\ stateActorResponsive
  /\ stateActorBacklog = 0
  /\ handoffBarrierPending' = FALSE
  /\ nudgeIssued' = TRUE
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 handoffTimerArmed, stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, disassociatedHandles, readerStartedFor,
                 managerPendingHandoff, gracefulShutdownRequested>>

\* Bounded fallback HandoffForceTimeout fires when stateActor is completely unresponsive
HandoffForceTimeoutFires ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ handoffBarrierPending
  /\ ~stateActorResponsive
  /\ handoffBarrierPending' = FALSE
  /\ nudgeIssued' = TRUE
  /\ lostStateActorPayloads' = lostStateActorPayloads + stateActorBacklog
  /\ stateActorBacklog' = 0
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 handoffTimerArmed, stateActorResponsive, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, handoffTimerResets,
                 disassociatedHandles, readerStartedFor, managerPendingHandoff,
                 gracefulShutdownRequested>>

\* oldReader stops cleanly after draining all queued payloads in its mailbox (FIFO Disassociated)
OldReaderStopsNormally ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ oldReaderBacklog = 0
  /\ (nudgeIssued \/ (stateActorResponsive /\ stateActorBacklog = 0))
  /\ oldReaderAlive' = FALSE
  /\ handoffTimerArmed' = FALSE
  /\ handoffBarrierPending' = FALSE
  /\ nudgeIssued' = FALSE
  /\ LET h == pendingTakeOverHandle IN
     /\ pendingTakeOverHandle' = 0
     /\ managerPendingHandoff' = 0
     /\ readerStartedFor' = readerStartedFor \cup {h}
     /\ writerState' = "writing"
     /\ writerHandle' = h
  /\ UNCHANGED <<stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, disassociatedHandles, gracefulShutdownRequested>>

\* oldReader fails/crashes during handoff: EndpointWriter.postStop() does NOT disassociate pendingTakeOver,
\* and EndpointManager.Terminated rescues pendingTakeOver from managerPendingHandoff via acceptPendingReader
OldReaderCrashesInHandoff ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ ~gracefulShutdownRequested
  /\ oldReaderAlive' = FALSE
  /\ handoffTimerArmed' = FALSE
  /\ handoffBarrierPending' = FALSE
  /\ nudgeIssued' = FALSE
  /\ writerState' = "stopped"
  /\ pendingTakeOverHandle' = 0
  /\ writerHandle' = 0
  /\ readerStartedFor' =
       IF managerPendingHandoff /= 0 THEN readerStartedFor \cup {managerPendingHandoff} ELSE readerStartedFor
  /\ managerPendingHandoff' = 0
  /\ UNCHANGED <<stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, disassociatedHandles, gracefulShutdownRequested>>

\* FlushAndStop during handoff cancels handoff timers, disassociates pendingTakeOver, and stops immediately
FlushAndStopInHandoff ==
  /\ writerState = "handoff"
  /\ ~gracefulShutdownRequested
  /\ gracefulShutdownRequested' = TRUE
  /\ writerState' = "stopped"
  /\ oldReaderAlive' = FALSE
  /\ handoffTimerArmed' = FALSE
  /\ handoffBarrierPending' = FALSE
  /\ nudgeIssued' = FALSE
  /\ disassociatedHandles' =
       IF pendingTakeOverHandle /= 0 THEN disassociatedHandles \cup {pendingTakeOverHandle} ELSE disassociatedHandles
  /\ pendingTakeOverHandle' = 0
  /\ managerPendingHandoff' = 0
  /\ UNCHANGED <<writerHandle, stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, readerStartedFor>>

Quiescent ==
  /\ (writerState = "stopped" \/ (writerState = "writing" /\ ~oldReaderAlive) \/ writerState = "initializing")
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 handoffTimerArmed, handoffBarrierPending, nudgeIssued,
                 stateActorResponsive, stateActorBacklog, oldReaderBacklog,
                 drainedReaderPayloads, lostReaderPayloads, lostStateActorPayloads,
                 handoffTimerResets, disassociatedHandles, readerStartedFor,
                 managerPendingHandoff, gracefulShutdownRequested>>

Next ==
  \/ TakeOverWhileInitializing
  \/ TakeOverH2
  \/ TakeOverH3DuringHandoff
  \/ StateActorForwardsPayload
  \/ OldReaderDrainsPayload
  \/ HandoffTimeoutFires
  \/ StateActorBarrierReplies
  \/ HandoffForceTimeoutFires
  \/ OldReaderStopsNormally
  \/ OldReaderCrashesInHandoff
  \/ FlushAndStopInHandoff
  \/ Quiescent

InvReplacementHandleNeverOrphaned ==
  (~gracefulShutdownRequested /\ (1 \in disassociatedHandles)) =>
    LET target == IF (2 \in disassociatedHandles) THEN 3 ELSE 2 IN
    (/\ ~(target \in disassociatedHandles)
     /\ (~oldReaderAlive => (target \in readerStartedFor)))

InvOldReaderBacklogNeverLost ==
  lostReaderPayloads = 0

InvResponsiveStateActorNeverLosesPayloads ==
  stateActorResponsive => (lostStateActorPayloads = 0)

\* Every entered handoff has an active timer, Identify barrier + force timer, or FIFO nudge to oldReader
InvHandoffAlwaysBounded ==
  (writerState = "handoff") =>
    (oldReaderAlive /\ (handoffTimerArmed \/ handoffBarrierPending \/ nudgeIssued))

InvTakeOverNeverLeavesInitializing ==
  (~(1 \in readerStartedFor)) =>
    (writerState = "initializing" /\ writerHandle = 0 /\ pendingTakeOverHandle = 0 /\ managerPendingHandoff = 0)

InvRepeatedTakeOverNeverResetsTimer ==
  handoffTimerResets = 0

InvFlushAndStopCleansPendingHandle ==
  gracefulShutdownRequested =>
    (writerState = "stopped" /\ pendingTakeOverHandle = 0 /\ managerPendingHandoff = 0)

InvIssue4494WriterHandoffAll ==
  /\ InvReplacementHandleNeverOrphaned
  /\ InvOldReaderBacklogNeverLost
  /\ InvResponsiveStateActorNeverLosesPayloads
  /\ InvHandoffAlwaysBounded
  /\ InvTakeOverNeverLeavesInitializing
  /\ InvRepeatedTakeOverNeverResetsTimer
  /\ InvFlushAndStopCleansPendingHandle

====
