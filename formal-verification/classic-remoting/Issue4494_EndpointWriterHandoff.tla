---- MODULE Issue4494_EndpointWriterHandoff ----
EXTENDS Integers

\* Models apache/pekko main Endpoint.scala:1035-1071 TakeOver / handoff lifecycle bug (#4494):
\* 1. TakeOver overwrites handle = Some(newHandle) and immediately sends TookOver (clearing
\*    EndpointManager.pendingReadHandoffs) BEFORE oldReader stops. If oldReader crashes before
\*    stopping, EndpointWriter stops, postStop() disassociates newHandle, and EndpointManager
\*    sees pendingReadHandoffs empty -> replacement handle is orphaned and lost!
\* 2. FlushAndStop during handoff falls through to unhandled and drops buffered Sends to deadLetters.

VARIABLES
  \* @type: Str;
  writerState,        \* "writing", "handoff", "stopped"
  \* @type: Int;
  writerHandle,       \* 0 = None, 1 = H1, 2 = H2
  \* @type: Bool;
  oldReaderAlive,
  \* @type: Set(Int);
  disassociatedHandles,
  \* @type: Set(Int);
  readerStartedFor,
  \* @type: Int;
  managerPendingHandoff, \* 0 = None, 2 = H2
  \* @type: Int;
  bufferedSends,
  \* @type: Int;
  droppedBufferedSends,
  \* @type: Bool;
  gracefulShutdownRequested

Init ==
  /\ writerState = "writing"
  /\ writerHandle = 1
  /\ oldReaderAlive = TRUE
  /\ disassociatedHandles = {}
  /\ readerStartedFor = {1}
  /\ managerPendingHandoff = 0
  /\ bufferedSends = 0
  /\ droppedBufferedSends = 0
  /\ gracefulShutdownRequested = FALSE

\* EndpointManager receives new inbound H2 and sends TakeOver(H2), EndpointWriter processes TakeOver immediately
TakeOverH2 ==
  /\ writerState = "writing"
  /\ writerHandle = 1
  \* Bug on main: overwrites writerHandle := 2 AND replies TookOver immediately (clearing managerPendingHandoff := 0)!
  /\ disassociatedHandles' = disassociatedHandles \cup {1}
  /\ writerHandle' = 2
  /\ managerPendingHandoff' = 0
  /\ writerState' = "handoff"
  /\ UNCHANGED <<oldReaderAlive, readerStartedFor, bufferedSends, droppedBufferedSends, gracefulShutdownRequested>>

OldReaderStopsNormally ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ oldReaderAlive' = FALSE
  /\ readerStartedFor' = readerStartedFor \cup {writerHandle}
  /\ writerState' = "writing"
  /\ UNCHANGED <<writerHandle, disassociatedHandles, managerPendingHandoff, bufferedSends, droppedBufferedSends, gracefulShutdownRequested>>

\* oldReader throws ShutDownAssociation / EndpointException from a queued event before stopping:
\* EndpointWriter escalates, postStop() disassociates writerHandle (which is already H2!), and
\* EndpointManager.Terminated sees managerPendingHandoff = 0!
OldReaderCrashesInHandoff ==
  /\ writerState = "handoff"
  /\ oldReaderAlive
  /\ oldReaderAlive' = FALSE
  /\ writerState' = "stopped"
  /\ disassociatedHandles' = IF writerHandle /= 0 THEN disassociatedHandles \cup {writerHandle} ELSE disassociatedHandles
  /\ writerHandle' = 0
  \* Manager Terminated handler tries acceptPendingReader:
  /\ IF managerPendingHandoff /= 0
     THEN /\ readerStartedFor' = readerStartedFor \cup {managerPendingHandoff}
          /\ managerPendingHandoff' = 0
     ELSE /\ readerStartedFor' = readerStartedFor
          /\ managerPendingHandoff' = 0
  /\ droppedBufferedSends' = droppedBufferedSends + bufferedSends
  /\ bufferedSends' = 0
  /\ UNCHANGED <<gracefulShutdownRequested>>

EnqueueSendInHandoff ==
  /\ writerState = "handoff"
  /\ bufferedSends < 2
  /\ bufferedSends' = bufferedSends + 1
  /\ UNCHANGED <<writerState, writerHandle, oldReaderAlive, disassociatedHandles, readerStartedFor, managerPendingHandoff, droppedBufferedSends, gracefulShutdownRequested>>

\* Bug 2 on main: FlushAndStop is unhandled in handoff -> context.stop(self) immediately, dropping bufferedSends!
FlushAndStopInHandoff ==
  /\ writerState = "handoff"
  /\ gracefulShutdownRequested' = TRUE
  /\ writerState' = "stopped"
  /\ oldReaderAlive' = FALSE
  /\ disassociatedHandles' = IF writerHandle /= 0 THEN disassociatedHandles \cup {writerHandle} ELSE disassociatedHandles
  /\ writerHandle' = 0
  /\ droppedBufferedSends' = droppedBufferedSends + bufferedSends
  /\ bufferedSends' = 0
  /\ UNCHANGED <<readerStartedFor, managerPendingHandoff>>

Next ==
  \/ TakeOverH2
  \/ OldReaderStopsNormally
  \/ OldReaderCrashesInHandoff
  \/ EnqueueSendInHandoff
  \/ FlushAndStopInHandoff

\* Invariant 1: If H2 took over and no graceful shutdown occurred, H2 must never be disassociated/orphaned
\* and once quiescent (~oldReaderAlive), H2 must have an active EndpointReader!
InvReplacementHandleNeverOrphaned ==
  (~gracefulShutdownRequested /\ (1 \in disassociatedHandles)) =>
    (/\ ~(2 \in disassociatedHandles)
     /\ (~oldReaderAlive => (2 \in readerStartedFor)))

\* Invariant 2: Graceful FlushAndStop must flush buffered sends when oldReader stops normally rather than immediately dropping them.
InvGracefulFlushDoesNotDropInHandoff ==
  (gracefulShutdownRequested /\ ~(1 = 0)) => (droppedBufferedSends = 0)

====
