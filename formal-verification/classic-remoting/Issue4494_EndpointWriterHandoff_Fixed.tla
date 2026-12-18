---- MODULE Issue4494_EndpointWriterHandoff_Fixed ----
EXTENDS Integers

\* Models repaired EndpointWriter TakeOver / handoff lifecycle (#4494 split-out PR):
\* 1. TakeOver when reader is None completes immediately without entering handoff.
\* 2. TakeOver when reader is Some(oldReader) stores pendingTakeOver = Some(H2) with
\*    writerHandle = None (0), arms bounded HandoffTimeout (settings.FlushWait), and
\*    defers TookOver until Terminated(oldReader) arrives (after oldReader.postStop() saves
\*    ResendState to receiveBuffers).
\* 3. If oldReader never receives Disassociated from transport, HandoffTimeout calls
\*    context.stop(oldReader), forcing clean postStop()/saveState() and Terminated(oldReader)
\*    so handoff always completes in bounded time.
\* 4. If oldReader crashes during handoff, postStop() does NOT disassociate H2 (writerHandle = 0),
\*    and EndpointManager.Terminated rescues H2 from managerPendingHandoff via acceptPendingReader.
\* 5. FlushAndStop during handoff defers flush until Terminated(oldReader) drains bufferedSends to H2.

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
  forcedStopIssued,
  \* @type: Set(Int);
  disassociatedHandles,
  \* @type: Set(Int);
  readerStartedFor,
  \* @type: Int;
  managerPendingHandoff,
  \* @type: Int;
  bufferedSends,
  \* @type: Int;
  flushedSends,
  \* @type: Int;
  droppedBufferedSends,
  \* @type: Bool;
  flushDeferred,
  \* @type: Bool;
  gracefulShutdownRequested

Init ==
  /\ writerState = "writing"
  /\ writerHandle = 1
  /\ pendingTakeOverHandle = 0
  /\ oldReaderAlive = TRUE
  /\ handoffTimerArmed = FALSE
  /\ forcedStopIssued = FALSE
  /\ disassociatedHandles = {}
  /\ readerStartedFor = {1}
  /\ managerPendingHandoff = 0
  /\ bufferedSends = 0
  /\ flushedSends = 0
  /\ droppedBufferedSends = 0
  /\ flushDeferred = FALSE
  /\ gracefulShutdownRequested = FALSE

TakeOverH2 ==
  /\ writerState = "writing"
  /\ writerHandle = 1
  /\ disassociatedHandles' = disassociatedHandles \cup {1}
  /\ IF oldReaderAlive
     THEN /\ writerHandle' = 0
          /\ pendingTakeOverHandle' = 2
          /\ managerPendingHandoff' = 2
          /\ handoffTimerArmed' = TRUE
          /\ writerState' = "handoff"
          /\ readerStartedFor' = readerStartedFor
     ELSE /\ writerHandle' = 2
          /\ pendingTakeOverHandle' = 0
          /\ managerPendingHandoff' = 0
          /\ handoffTimerArmed' = FALSE
          /\ writerState' = "writing"
          /\ readerStartedFor' = readerStartedFor \cup {2}
  /\ UNCHANGED <<oldReaderAlive, forcedStopIssued, bufferedSends, flushedSends,
                 droppedBufferedSends, flushDeferred, gracefulShutdownRequested>>

TakeOverH3DuringHandoff ==
  /\ writerState = "handoff"
  /\ pendingTakeOverHandle = 2
  /\ ~gracefulShutdownRequested
  /\ disassociatedHandles' = disassociatedHandles \cup {2}
  /\ pendingTakeOverHandle' = 3
  /\ managerPendingHandoff' = 3
  /\ handoffTimerArmed' = TRUE
  /\ UNCHANGED <<writerState, writerHandle, oldReaderAlive, forcedStopIssued,
                 readerStartedFor, bufferedSends, flushedSends,
                 droppedBufferedSends, flushDeferred, gracefulShutdownRequested>>

\* Bounded safety timeout if transport never delivers Disassociated to oldReader:
\* calls context.stop(oldReader), guaranteeing Terminated(oldReader) without crashing writer!
HandoffTimeoutFires ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ handoffTimerArmed
  /\ ~forcedStopIssued
  /\ handoffTimerArmed' = FALSE
  /\ forcedStopIssued' = TRUE
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 disassociatedHandles, readerStartedFor, managerPendingHandoff,
                 bufferedSends, flushedSends, droppedBufferedSends,
                 flushDeferred, gracefulShutdownRequested>>

OldReaderStopsNormally ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ oldReaderAlive' = FALSE
  /\ handoffTimerArmed' = FALSE
  /\ LET h == pendingTakeOverHandle IN
     /\ pendingTakeOverHandle' = 0
     /\ managerPendingHandoff' = 0
     /\ readerStartedFor' = readerStartedFor \cup {h}
     /\ flushedSends' = flushedSends + bufferedSends
     /\ bufferedSends' = 0
     /\ IF flushDeferred
        THEN /\ writerState' = "stopped"
             /\ writerHandle' = 0
             /\ disassociatedHandles' = disassociatedHandles \cup {h}
        ELSE /\ writerState' = "writing"
             /\ writerHandle' = h
             /\ disassociatedHandles' = disassociatedHandles
  /\ UNCHANGED <<forcedStopIssued, droppedBufferedSends, flushDeferred, gracefulShutdownRequested>>

OldReaderCrashesInHandoff ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ ~forcedStopIssued
  /\ ~gracefulShutdownRequested
  /\ oldReaderAlive' = FALSE
  /\ handoffTimerArmed' = FALSE
  /\ writerState' = "stopped"
  /\ pendingTakeOverHandle' = 0
  /\ writerHandle' = 0
  /\ readerStartedFor' = IF managerPendingHandoff /= 0 THEN readerStartedFor \cup {managerPendingHandoff} ELSE readerStartedFor
  /\ managerPendingHandoff' = 0
  /\ disassociatedHandles' = disassociatedHandles
  /\ droppedBufferedSends' = droppedBufferedSends + bufferedSends
  /\ bufferedSends' = 0
  /\ UNCHANGED <<forcedStopIssued, flushedSends, flushDeferred, gracefulShutdownRequested>>

EnqueueSendInHandoff ==
  /\ writerState = "handoff"
  /\ ~flushDeferred
  /\ bufferedSends < 2
  /\ bufferedSends' = bufferedSends + 1
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 handoffTimerArmed, forcedStopIssued, disassociatedHandles,
                 readerStartedFor, managerPendingHandoff, flushedSends,
                 droppedBufferedSends, flushDeferred, gracefulShutdownRequested>>

FlushAndStopInHandoff ==
  /\ writerState = "handoff"
  /\ ~gracefulShutdownRequested
  /\ gracefulShutdownRequested' = TRUE
  /\ IF bufferedSends = 0
     THEN /\ writerState' = "stopped"
          /\ oldReaderAlive' = FALSE
          /\ handoffTimerArmed' = FALSE
          /\ disassociatedHandles' = IF pendingTakeOverHandle /= 0 THEN disassociatedHandles \cup {pendingTakeOverHandle} ELSE disassociatedHandles
          /\ pendingTakeOverHandle' = 0
          /\ managerPendingHandoff' = 0
          /\ flushDeferred' = FALSE
     ELSE /\ flushDeferred' = TRUE
          /\ UNCHANGED <<writerState, oldReaderAlive, handoffTimerArmed,
                         disassociatedHandles, pendingTakeOverHandle, managerPendingHandoff>>
  /\ UNCHANGED <<writerHandle, forcedStopIssued, readerStartedFor,
                 bufferedSends, flushedSends, droppedBufferedSends>>

Quiescent ==
  /\ (writerState = "stopped" \/ (writerState = "writing" /\ ~oldReaderAlive))
  /\ UNCHANGED <<writerState, writerHandle, pendingTakeOverHandle, oldReaderAlive,
                 handoffTimerArmed, forcedStopIssued, disassociatedHandles,
                 readerStartedFor, managerPendingHandoff, bufferedSends,
                 flushedSends, droppedBufferedSends, flushDeferred, gracefulShutdownRequested>>

Next ==
  \/ TakeOverH2
  \/ TakeOverH3DuringHandoff
  \/ HandoffTimeoutFires
  \/ OldReaderStopsNormally
  \/ OldReaderCrashesInHandoff
  \/ EnqueueSendInHandoff
  \/ FlushAndStopInHandoff
  \/ Quiescent

InvReplacementHandleNeverOrphaned ==
  (~gracefulShutdownRequested /\ (1 \in disassociatedHandles)) =>
    LET target == IF (2 \in disassociatedHandles) THEN 3 ELSE 2 IN
    (/\ ~(target \in disassociatedHandles)
     /\ (~oldReaderAlive => (target \in readerStartedFor)))

InvGracefulFlushDoesNotDropInHandoff ==
  gracefulShutdownRequested => (droppedBufferedSends = 0)

\* Every entered handoff has either an armed timeout or an already-issued forced context.stop(oldReader),
\* guaranteeing oldReader cannot remain wedged without a stop signal!
InvHandoffAlwaysBounded ==
  (writerState = "handoff") => (oldReaderAlive /\ (handoffTimerArmed \/ forcedStopIssued))

InvIssue4494WriterHandoffAll ==
  /\ InvReplacementHandleNeverOrphaned
  /\ InvGracefulFlushDoesNotDropInHandoff
  /\ InvHandoffAlwaysBounded

====
