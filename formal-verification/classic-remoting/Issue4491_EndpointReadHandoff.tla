----------------- MODULE Issue4491_EndpointReadHandoff -----------------
EXTENDS Integers, Sequences

\* Buggy `main` EndpointWriter & ReliableDeliverySupervisor.gated model demonstrating:
\* 1. `EndpointWriter`: `ResumeReading` dropped when `~writerHasReader` (`initializing`) OR overtakes
\*    a `StopReading` queued behind a backpressured `Send` (`0`) in `writerBuffer` (`buffering`).
\* 2. `ReliableDeliverySupervisor.gated`:
\*    (a) `StopReading(w, replyTo)` sends `StoppedReading` to both `replyTo` AND `sender()` (duplicate or dead-letter).
\*    (b) `ResumeReading` arriving while `~supWriterTerminated` only sets `earlyUngate = TRUE`, so once
\*        `Terminated(oldWriter)` + `Ungate` run with an empty `resendBuffer`, the supervisor drops into `idle`
\*        instead of recreating `writer`!

\* Buffer items: 0 = Send, 1 = StopReading, 2 = ResumeReading

VARIABLES
  \* @type: Bool;
  writerHasReader,
  \* @type: Bool;
  transportBackpressured,
  \* @type: Seq(Int);
  writerBuffer,
  \* @type: Seq(Int);
  readerMailbox,
  \* @type: Bool;
  readerReading,
  \* @type: Int;
  passivePhase,           \* 0:none, 1:handoffRequested, 2:failedAndResumeSent
  \* @type: Int;
  supMode,                \* 0:active, 1:gated, 2:idle
  \* @type: Bool;
  supWriterTerminated,
  \* @type: Bool;
  supEarlyUngate,
  \* @type: Bool;
  supResumeSentInGated,
  \* @type: Int;
  gatedStopReplyCount,
  \* @type: Int;
  gatedDeadLetters

Init ==
  /\ writerHasReader = FALSE
  /\ transportBackpressured = TRUE
  /\ writerBuffer = <<>>
  /\ readerMailbox = <<>>
  /\ readerReading = TRUE
  /\ passivePhase = 0
  /\ supMode = 1
  /\ supWriterTerminated = FALSE
  /\ supEarlyUngate = FALSE
  /\ supResumeSentInGated = FALSE
  /\ gatedStopReplyCount = 0
  /\ gatedDeadLetters = 0

EnqueueSendAtWriter ==
  /\ Len(writerBuffer) < 3
  /\ writerBuffer' = Append(writerBuffer, 0)
  /\ UNCHANGED <<writerHasReader, transportBackpressured, readerMailbox, readerReading, passivePhase,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeSentInGated, gatedStopReplyCount, gatedDeadLetters>>

ReceiveStopReadingAtWriter ==
  /\ passivePhase = 0
  /\ passivePhase' = 1
  /\ IF writerHasReader THEN
       /\ readerMailbox' = Append(readerMailbox, 1)
       /\ UNCHANGED writerBuffer
     ELSE
       /\ writerBuffer' = Append(writerBuffer, 1)
       /\ UNCHANGED readerMailbox
  /\ UNCHANGED <<writerHasReader, transportBackpressured, readerReading,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeSentInGated, gatedStopReplyCount, gatedDeadLetters>>

\* BUG in Endpoint.scala:803 & 1061 on `main`: `reader.foreach(_ ! ResumeReading)` bypasses `writerBuffer`!
ReceiveResumeReadingAtWriter_Buggy ==
  /\ passivePhase = 1
  /\ passivePhase' = 2
  /\ IF writerHasReader THEN
       readerMailbox' = Append(readerMailbox, 2)
     ELSE
       readerMailbox' = readerMailbox
  /\ UNCHANGED <<writerHasReader, transportBackpressured, writerBuffer, readerReading,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeSentInGated, gatedStopReplyCount, gatedDeadLetters>>

WriterSpawnsReader ==
  /\ ~writerHasReader
  /\ writerHasReader' = TRUE
  /\ UNCHANGED <<transportBackpressured, writerBuffer, readerMailbox, readerReading, passivePhase,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeSentInGated, gatedStopReplyCount, gatedDeadLetters>>

ClearBackpressure ==
  /\ transportBackpressured
  /\ transportBackpressured' = FALSE
  /\ UNCHANGED <<writerHasReader, writerBuffer, readerMailbox, readerReading, passivePhase,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeSentInGated, gatedStopReplyCount, gatedDeadLetters>>

WriterDrainOne ==
  /\ writerHasReader
  /\ Len(writerBuffer) > 0
  /\ LET item == Head(writerBuffer)
     IN IF item = 0 THEN
          /\ ~transportBackpressured
          /\ writerBuffer' = Tail(writerBuffer)
          /\ UNCHANGED readerMailbox
        ELSE
          /\ writerBuffer' = Tail(writerBuffer)
          /\ readerMailbox' = Append(readerMailbox, item)
  /\ UNCHANGED <<writerHasReader, transportBackpressured, readerReading, passivePhase,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeSentInGated, gatedStopReplyCount, gatedDeadLetters>>

ReaderStep ==
  /\ Len(readerMailbox) > 0
  /\ LET cmd == Head(readerMailbox)
     IN /\ readerMailbox' = Tail(readerMailbox)
        /\ readerReading' = (IF cmd = 1 THEN FALSE ELSE TRUE)
  /\ UNCHANGED <<writerHasReader, transportBackpressured, writerBuffer, passivePhase,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeSentInGated, gatedStopReplyCount, gatedDeadLetters>>

\* BUG in Endpoint.scala:458-460 on `main`: sends to both `replyTo` and `sender()`
GatedStopReading_Buggy ==
  /\ supMode = 1
  /\ gatedStopReplyCount = 0
  /\ \E senderIsNoSender \in BOOLEAN:
       IF senderIsNoSender THEN
         /\ gatedStopReplyCount' = 1
         /\ gatedDeadLetters' = gatedDeadLetters + 1
       ELSE
         /\ gatedStopReplyCount' = 2
         /\ UNCHANGED gatedDeadLetters
  /\ UNCHANGED <<writerHasReader, transportBackpressured, writerBuffer, readerMailbox, readerReading, passivePhase,
                 supMode, supWriterTerminated, supEarlyUngate, supResumeSentInGated>>

\* BUG in Endpoint.scala:450-457 on `main`: ResumeReading before Terminated only sets `earlyUngate = TRUE`
GatedResumeReading_Buggy ==
  /\ supMode = 1
  /\ ~supResumeSentInGated
  /\ supResumeSentInGated' = TRUE
  /\ IF ~supWriterTerminated THEN
       /\ supEarlyUngate' = TRUE
       /\ UNCHANGED supMode
     ELSE
       /\ supMode' = 0
       /\ UNCHANGED supEarlyUngate
  /\ UNCHANGED <<writerHasReader, transportBackpressured, writerBuffer, readerMailbox, readerReading, passivePhase,
                 supWriterTerminated, gatedStopReplyCount, gatedDeadLetters>>

GatedTerminatedAndUngate_Buggy ==
  /\ supMode = 1
  /\ ~supWriterTerminated
  /\ supWriterTerminated' = TRUE
  /\ supMode' = (IF supEarlyUngate THEN 2 ELSE 1) \* resendBuffer empty -> drops to `idle` (2)!
  /\ UNCHANGED <<writerHasReader, transportBackpressured, writerBuffer, readerMailbox, readerReading, passivePhase,
                 supEarlyUngate, supResumeSentInGated, gatedStopReplyCount, gatedDeadLetters>>

Next ==
  \/ EnqueueSendAtWriter
  \/ ReceiveStopReadingAtWriter
  \/ ReceiveResumeReadingAtWriter_Buggy
  \/ WriterSpawnsReader
  \/ ClearBackpressure
  \/ WriterDrainOne
  \/ ReaderStep
  \/ GatedStopReading_Buggy
  \/ GatedResumeReading_Buggy
  \/ GatedTerminatedAndUngate_Buggy

InvOutboundReaderResumesWhenQuiescent ==
  (passivePhase = 2 /\ writerHasReader /\ Len(writerBuffer) = 0 /\ Len(readerMailbox) = 0)
    => readerReading

InvGatedStopReadingSingleReplyNoDeadLetter ==
  /\ gatedStopReplyCount <= 1
  /\ gatedDeadLetters = 0

InvGatedResumeActivatesWriter ==
  (supResumeSentInGated /\ supWriterTerminated) => (supMode = 0)
=============================================================================
