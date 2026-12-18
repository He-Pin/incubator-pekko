-------------- MODULE Issue4491_EndpointReadHandoff_Fixed --------------
EXTENDS Integers, Sequences

\* Commands: 1 = StopReading, 2 = ResumeReading

VARIABLES
  \* @type: Bool;
  writerHasReader,
  \* @type: Seq(Int);
  writerBuffer,
  \* @type: Int;
  pendingBufferedStops,
  \* @type: Seq(Int);
  readerMailbox,
  \* @type: Bool;
  readerReading,
  \* @type: Int;
  passivePhase,   \* 0:none, 1:handoff1, 2:resumed1, 3:handoff2, 4:resumed2
  \* @type: Seq(Int);
  suspendedMsgs,
  \* @type: Seq(Int);
  deliveredMsgs,
  \* @type: Int;
  nextMsgId

Init ==
  /\ writerHasReader = FALSE
  /\ writerBuffer = <<>>
  /\ pendingBufferedStops = 0
  /\ readerMailbox = <<>>
  /\ readerReading = TRUE
  /\ passivePhase = 0
  /\ suspendedMsgs = <<>>
  /\ deliveredMsgs = <<>>
  /\ nextMsgId = 1

StartHandoff ==
  /\ passivePhase \in {0, 2}
  /\ passivePhase' = passivePhase + 1
  /\ IF writerHasReader /\ pendingBufferedStops = 0 THEN
       /\ readerMailbox' = Append(readerMailbox, 1)
       /\ UNCHANGED <<writerBuffer, pendingBufferedStops>>
     ELSE
       /\ writerBuffer' = Append(writerBuffer, 1)
       /\ pendingBufferedStops' = pendingBufferedStops + 1
       /\ UNCHANGED readerMailbox
  /\ UNCHANGED <<writerHasReader, readerReading, suspendedMsgs, deliveredMsgs, nextMsgId>>

\* Repaired forwardOrBufferResumeReading: buffer ResumeReading whenever reader is absent
\* OR a StopReading is still queued in writerBuffer!
AbortHandoffAndResume ==
  /\ passivePhase \in {1, 3}
  /\ passivePhase' = passivePhase + 1
  /\ IF writerHasReader /\ pendingBufferedStops = 0 THEN
       /\ readerMailbox' = Append(readerMailbox, 2)
       /\ UNCHANGED writerBuffer
     ELSE
       /\ writerBuffer' = Append(writerBuffer, 2)
       /\ UNCHANGED readerMailbox
  /\ UNCHANGED <<writerHasReader, pendingBufferedStops, readerReading, suspendedMsgs, deliveredMsgs, nextMsgId>>

WriterSpawnsReader ==
  /\ ~writerHasReader
  /\ writerHasReader' = TRUE
  /\ UNCHANGED <<writerBuffer, pendingBufferedStops, readerMailbox, readerReading, passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId>>

WriterDrainOne ==
  /\ writerHasReader
  /\ Len(writerBuffer) > 0
  /\ LET cmd == Head(writerBuffer)
     IN /\ writerBuffer' = Tail(writerBuffer)
        /\ pendingBufferedStops' = (IF cmd = 1 THEN pendingBufferedStops - 1 ELSE pendingBufferedStops)
        /\ readerMailbox' = Append(readerMailbox, cmd)
  /\ UNCHANGED <<writerHasReader, readerReading, passivePhase, suspendedMsgs, deliveredMsgs, nextMsgId>>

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
  /\ UNCHANGED <<writerHasReader, writerBuffer, pendingBufferedStops, passivePhase, nextMsgId>>

InboundUnreliableMsg ==
  /\ writerHasReader
  /\ nextMsgId <= 2
  /\ nextMsgId' = nextMsgId + 1
  /\ IF readerReading THEN
       /\ deliveredMsgs' = Append(deliveredMsgs, nextMsgId)
       /\ UNCHANGED suspendedMsgs
     ELSE
       /\ suspendedMsgs' = (IF Len(suspendedMsgs) < 2 THEN Append(suspendedMsgs, nextMsgId) ELSE suspendedMsgs)
       /\ UNCHANGED deliveredMsgs
  /\ UNCHANGED <<writerHasReader, writerBuffer, pendingBufferedStops, readerMailbox, readerReading, passivePhase>>

Next ==
  \/ StartHandoff
  \/ AbortHandoffAndResume
  \/ WriterSpawnsReader
  \/ WriterDrainOne
  \/ ReaderProcessCommand
  \/ InboundUnreliableMsg

InvEndpointHandoffAll ==
  /\ ((passivePhase \in {2, 4} /\ writerHasReader /\ Len(writerBuffer) = 0 /\ Len(readerMailbox) = 0)
        => (readerReading /\ Len(suspendedMsgs) = 0))
  /\ ((Len(deliveredMsgs) = 2) => (deliveredMsgs[1] = 1 /\ deliveredMsgs[2] = 2))
=============================================================================
