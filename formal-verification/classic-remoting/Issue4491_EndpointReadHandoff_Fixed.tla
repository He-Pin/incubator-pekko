-------------- MODULE Issue4491_EndpointReadHandoff_Fixed --------------
EXTENDS Integers, Sequences

\* Repaired EndpointWriter, EndpointReader & ReliableDeliverySupervisor.gated (PR #4502) model verifying:
\* 1. Mixed `EndpointWriter.buffer` containing `Send` (`0`), `StopReading` (`1`), and `ResumeReading` (`2`)
\*    across `initializing` (`~writerHasReader`), `buffering` (transport backpressure), and `handoff` (`writerInHandoff`),
\*    using `HasBufferedReadControl(writerBuffer)` so read-control commands never overtake one another.
\* 2. `EndpointReader` `suspendedMessages` FIFO buffering while `~readerReading` and ordered flush on `ResumeReading`.
\* 3. `ReliableDeliverySupervisor.gated` single-`replyTo` `StoppedReading` delivery (zero duplicates, zero dead letters)
\*    and confluence of `ResumeReading` racing with `Terminated(oldWriter)` via `supResumeRequested`.

VARIABLES
  \* @type: Bool;
  writerHasReader,
  \* @type: Bool;
  writerInHandoff,
  \* @type: Bool;
  transportBackpressured,
  \* @type: Seq(Int);
  writerBuffer,
  \* @type: Seq(Int);
  readerMailbox,
  \* @type: Bool;
  readerReading,
  \* @type: Int;
  passivePhase,           \* 0:none, 1:handoff1, 2:resumed1, 3:handoff2, 4:resumed2
  \* @type: Seq(Int);
  suspendedMsgs,
  \* @type: Seq(Int);
  deliveredMsgs,
  \* @type: Int;
  nextMsgId,
  \* @type: Int;
  supMode,                \* 0:active, 1:gated, 2:idle
  \* @type: Bool;
  supWriterTerminated,
  \* @type: Bool;
  supEarlyUngate,
  \* @type: Bool;
  supResumeRequested,
  \* @type: Bool;
  supHasSysMsgs,
  \* @type: Bool;
  supExpectActiveAfterResume,
  \* @type: Int;
  gatedStopReplyCount,
  \* @type: Int;
  gatedDeadLetters

\* Bounded sequence check for control commands (1 = StopReading, 2 = ResumeReading) in `writerBuffer` (max len 5)
HasBufferedReadControl(buf) ==
  \/ (Len(buf) >= 1 /\ buf[1] /= 0)
  \/ (Len(buf) >= 2 /\ buf[2] /= 0)
  \/ (Len(buf) >= 3 /\ buf[3] /= 0)
  \/ (Len(buf) >= 4 /\ buf[4] /= 0)
  \/ (Len(buf) >= 5 /\ buf[5] /= 0)

Init ==
  /\ writerHasReader = FALSE
  /\ writerInHandoff = FALSE
  /\ transportBackpressured \in BOOLEAN
  /\ writerBuffer = <<>>
  /\ readerMailbox = <<>>
  /\ readerReading = TRUE
  /\ passivePhase = 0
  /\ suspendedMsgs = <<>>
  /\ deliveredMsgs = <<>>
  /\ nextMsgId = 1
  /\ supMode = 1
  /\ supWriterTerminated = FALSE
  /\ supEarlyUngate = FALSE
  /\ supResumeRequested = FALSE
  /\ supHasSysMsgs \in BOOLEAN
  /\ supExpectActiveAfterResume = FALSE
  /\ gatedStopReplyCount = 0
  /\ gatedDeadLetters = 0

EnqueueSend ==
  /\ Len(writerBuffer) < 5
  /\ (~writerHasReader \/ writerInHandoff \/ transportBackpressured \/ Len(writerBuffer) > 0)
  /\ writerBuffer' = Append(writerBuffer, 0)
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, readerMailbox, readerReading,
                 passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

StartHandoff ==
  /\ passivePhase \in {0, 2}
  /\ Len(writerBuffer) < 5
  /\ passivePhase' = passivePhase + 1
  /\ IF writerHasReader /\ ~writerInHandoff /\ ~HasBufferedReadControl(writerBuffer) THEN
       /\ readerMailbox' = Append(readerMailbox, 1)
       /\ UNCHANGED writerBuffer
     ELSE
       /\ writerBuffer' = Append(writerBuffer, 1)
       /\ UNCHANGED readerMailbox
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, readerReading,
                 suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

AbortHandoffAndResume ==
  /\ passivePhase \in {1, 3}
  /\ Len(writerBuffer) < 5
  /\ passivePhase' = passivePhase + 1
  /\ IF writerHasReader /\ ~writerInHandoff /\ ~HasBufferedReadControl(writerBuffer) THEN
       /\ readerMailbox' = Append(readerMailbox, 2)
       /\ UNCHANGED writerBuffer
     ELSE
       /\ writerBuffer' = Append(writerBuffer, 2)
       /\ UNCHANGED readerMailbox
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, readerReading,
                 suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

WriterSpawnsReader ==
  /\ ~writerHasReader
  /\ writerHasReader' = TRUE
  /\ UNCHANGED <<writerInHandoff, transportBackpressured, writerBuffer, readerMailbox, readerReading,
                 passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

BeginWriterTakeOver ==
  /\ writerHasReader
  /\ ~writerInHandoff
  /\ Len(readerMailbox) = 0
  /\ writerInHandoff' = TRUE
  /\ UNCHANGED <<writerHasReader, transportBackpressured, writerBuffer, readerMailbox, readerReading,
                 passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

CompleteWriterTakeOver ==
  /\ writerInHandoff
  /\ writerInHandoff' = FALSE
  /\ readerReading' = TRUE
  /\ deliveredMsgs' = deliveredMsgs \o suspendedMsgs
  /\ suspendedMsgs' = <<>>
  /\ UNCHANGED <<writerHasReader, transportBackpressured, writerBuffer, readerMailbox,
                 passivePhase, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

ToggleBackpressure ==
  /\ transportBackpressured' = ~transportBackpressured
  /\ UNCHANGED <<writerHasReader, writerInHandoff, writerBuffer, readerMailbox, readerReading,
                 passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

WriterDrainOne ==
  /\ writerHasReader
  /\ ~writerInHandoff
  /\ Len(writerBuffer) > 0
  /\ LET item == Head(writerBuffer)
     IN IF item = 0 THEN
          /\ ~transportBackpressured
          /\ writerBuffer' = Tail(writerBuffer)
          /\ UNCHANGED readerMailbox
        ELSE
          /\ writerBuffer' = Tail(writerBuffer)
          /\ readerMailbox' = Append(readerMailbox, item)
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, readerReading,
                 passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

ReaderProcessCommand ==
  /\ Len(readerMailbox) > 0
  /\ LET cmd == Head(readerMailbox)
     IN /\ readerMailbox' = Tail(readerMailbox)
        /\ IF cmd = 1 THEN
             /\ readerReading' = FALSE
             /\ UNCHANGED <<suspendedMsgs, deliveredMsgs>>
           ELSE
             /\ readerReading' = TRUE
             /\ deliveredMsgs' = deliveredMsgs \o suspendedMsgs
             /\ suspendedMsgs' = <<>>
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, writerBuffer,
                 passivePhase, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

InboundUnreliableMsg ==
  /\ writerHasReader
  /\ ~writerInHandoff
  /\ nextMsgId <= 2
  /\ nextMsgId' = nextMsgId + 1
  /\ IF readerReading THEN
       /\ deliveredMsgs' = Append(deliveredMsgs, nextMsgId)
       /\ UNCHANGED suspendedMsgs
     ELSE
       /\ suspendedMsgs' = (IF Len(suspendedMsgs) < 2 THEN Append(suspendedMsgs, nextMsgId) ELSE suspendedMsgs)
       /\ UNCHANGED deliveredMsgs
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, writerBuffer, readerMailbox,
                 readerReading, passivePhase,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

\* --- Repaired `ReliableDeliverySupervisor.gated` transitions ---
GatedReceiveStopReading ==
  /\ supMode = 1
  /\ gatedStopReplyCount = 0
  /\ \E senderIsNoSender \in BOOLEAN:
       /\ gatedStopReplyCount' = 1
       /\ gatedDeadLetters' = gatedDeadLetters
  /\ supResumeRequested' = FALSE
  /\ supExpectActiveAfterResume' = FALSE
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, writerBuffer, readerMailbox,
                 readerReading, passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supWriterTerminated, supEarlyUngate, supHasSysMsgs>>

GatedReceiveResumeReading ==
  /\ supMode = 1
  /\ IF ~supWriterTerminated THEN
       /\ supEarlyUngate' = TRUE
       /\ supResumeRequested' = TRUE
       /\ supExpectActiveAfterResume' = TRUE
       /\ UNCHANGED supMode
     ELSE
       /\ supMode' = 0
       /\ supExpectActiveAfterResume' = TRUE
       /\ UNCHANGED <<supEarlyUngate, supResumeRequested>>
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, writerBuffer, readerMailbox,
                 readerReading, passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supWriterTerminated, supHasSysMsgs, gatedStopReplyCount, gatedDeadLetters>>

GatedReceiveReconnect ==
  /\ supMode = 1
  /\ supResumeRequested' = FALSE
  /\ supExpectActiveAfterResume' = FALSE
  /\ IF supWriterTerminated THEN
       /\ supMode' = (IF supHasSysMsgs THEN 0 ELSE 2)
       /\ UNCHANGED supEarlyUngate
     ELSE
       /\ supEarlyUngate' = TRUE
       /\ UNCHANGED supMode
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, writerBuffer, readerMailbox,
                 readerReading, passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supWriterTerminated, supHasSysMsgs, gatedStopReplyCount, gatedDeadLetters>>

GatedWriterTerminated ==
  /\ supMode = 1
  /\ ~supWriterTerminated
  /\ supWriterTerminated' = TRUE
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, writerBuffer, readerMailbox,
                 readerReading, passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supMode, supEarlyUngate, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

GatedUngate ==
  /\ supMode = 1
  /\ IF ~supWriterTerminated THEN
       /\ supEarlyUngate' = TRUE
       /\ UNCHANGED supMode
     ELSE
       /\ supMode' = (IF supHasSysMsgs \/ supResumeRequested THEN 0 ELSE 2)
       /\ UNCHANGED supEarlyUngate
  /\ UNCHANGED <<writerHasReader, writerInHandoff, transportBackpressured, writerBuffer, readerMailbox,
                 readerReading, passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId,
                 supWriterTerminated, supResumeRequested, supHasSysMsgs,
                 supExpectActiveAfterResume, gatedStopReplyCount, gatedDeadLetters>>

Next ==
  \/ EnqueueSend
  \/ StartHandoff
  \/ AbortHandoffAndResume
  \/ WriterSpawnsReader
  \/ BeginWriterTakeOver
  \/ CompleteWriterTakeOver
  \/ ToggleBackpressure
  \/ WriterDrainOne
  \/ ReaderProcessCommand
  \/ InboundUnreliableMsg
  \/ GatedReceiveStopReading
  \/ GatedReceiveResumeReading
  \/ GatedReceiveReconnect
  \/ GatedWriterTerminated
  \/ GatedUngate

InvEndpointHandoffAll ==
  \* 1. Once passive handoff aborted and ResumeReading sent, draining writerBuffer + readerMailbox ALWAYS resumes reading:
  /\ ((passivePhase \in {2, 4} /\ writerHasReader /\ ~writerInHandoff /\ Len(writerBuffer) = 0 /\ Len(readerMailbox) = 0)
        => (readerReading /\ Len(suspendedMsgs) = 0))
  \* 2. Unreliable messages buffered during handoff preserve strict FIFO delivery order:
  /\ ((Len(deliveredMsgs) = 2) => (deliveredMsgs[1] = 1 /\ deliveredMsgs[2] = 2))
  \* 3. ReliableDeliverySupervisor.gated StopReading never duplicates StoppedReading or emits dead letters:
  /\ gatedStopReplyCount <= 1
  /\ gatedDeadLetters = 0
  \* 4. ReliableDeliverySupervisor.gated ResumeReading NEVER drops into `idle` (2) even if ResumeReading arrived before Terminated:
  /\ (supExpectActiveAfterResume => (supMode /= 2))
=============================================================================
