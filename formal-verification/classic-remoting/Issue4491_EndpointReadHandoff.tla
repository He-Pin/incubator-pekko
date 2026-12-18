----------------- MODULE Issue4491_EndpointReadHandoff -----------------
EXTENDS Integers, Sequences

\* Commands in EndpointWriter.buffer and EndpointReader mailbox:
\* 1 = StopReading, 2 = ResumeReading

VARIABLES
  \* @type: Bool;
  writerHasReader,
  \* @type: Seq(Int);
  writerBuffer,
  \* @type: Seq(Int);
  readerMailbox,
  \* @type: Bool;
  readerReading,
  \* @type: Int;
  passivePhase   \* 0:none, 1:handoffRequested, 2:failedAndResumeSent

Init ==
  /\ writerHasReader = FALSE
  /\ writerBuffer = <<>>
  /\ readerMailbox = <<>>
  /\ readerReading = TRUE
  /\ passivePhase = 0

\* EndpointManager initiates passive read handoff -> EndpointWriter receives StopReading
ReceiveStopReadingAtWriter ==
  /\ passivePhase = 0
  /\ passivePhase' = 1
  /\ IF writerHasReader THEN
       /\ readerMailbox' = Append(readerMailbox, 1)
       /\ UNCHANGED writerBuffer
     ELSE
       /\ writerBuffer' = Append(writerBuffer, 1)
       /\ UNCHANGED readerMailbox
  /\ UNCHANGED <<writerHasReader, readerReading>>

\* Passive connection fails / is aborted -> EndpointManager sends ResumeReading to EndpointWriter
\* BUG in Endpoint.scala:803 & 1061: reader.foreach(_ ! ResumeReading) bypasses writerBuffer!
ReceiveResumeReadingAtWriter_Buggy ==
  /\ passivePhase = 1
  /\ passivePhase' = 2
  /\ IF writerHasReader THEN
       readerMailbox' = Append(readerMailbox, 2)
     ELSE
       readerMailbox' = readerMailbox
  /\ UNCHANGED <<writerHasReader, writerBuffer, readerReading>>

\* EndpointWriter receives Handle(outboundHandle), spawns EndpointReader
WriterSpawnsReader ==
  /\ ~writerHasReader
  /\ writerHasReader' = TRUE
  /\ UNCHANGED <<writerBuffer, readerMailbox, readerReading, passivePhase>>

\* EndpointWriter drains one item from writerBuffer (sendBufferedMessages().delegate)
WriterDrainOne ==
  /\ writerHasReader
  /\ Len(writerBuffer) > 0
  /\ LET cmd == Head(writerBuffer)
     IN /\ writerBuffer' = Tail(writerBuffer)
        /\ readerMailbox' = Append(readerMailbox, cmd)
  /\ UNCHANGED <<writerHasReader, readerReading, passivePhase>>

\* EndpointReader processes next command from its mailbox
ReaderStep ==
  /\ Len(readerMailbox) > 0
  /\ LET cmd == Head(readerMailbox)
     IN /\ readerMailbox' = Tail(readerMailbox)
        /\ readerReading' = (IF cmd = 1 THEN FALSE ELSE TRUE)
  /\ UNCHANGED <<writerHasReader, writerBuffer, passivePhase>>

Next ==
  \/ ReceiveStopReadingAtWriter
  \/ ReceiveResumeReadingAtWriter_Buggy
  \/ WriterSpawnsReader
  \/ WriterDrainOne
  \/ ReaderStep

\* Safety: Once passive handoff failed and ResumeReading was sent, and queues drained with reader alive,
\* outbound EndpointReader MUST NOT remain wedged in notReading!
InvOutboundReaderResumesWhenQuiescent ==
  (passivePhase = 2 /\ writerHasReader /\ Len(writerBuffer) = 0 /\ Len(readerMailbox) = 0)
    => readerReading
=============================================================================
