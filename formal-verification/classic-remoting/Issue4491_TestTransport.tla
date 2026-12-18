-------------------- MODULE Issue4491_TestTransport --------------------
EXTENDS Integers

VARIABLES
  \* @type: Int;
  assoc1Step,     \* 0:none, 1:registered, 2:localW, 3:bothW, 4:closing, 5:closed
  \* @type: Int;
  assoc2Step,     \* 0:none, 1:registered, 2:localW, 3:bothW
  \* @type: Int;
  tableOwner,     \* 0:empty, 1:assoc1, 2:assoc2 (keyed only by (Address, Address)!)
  \* @type: Bool;
  assoc2SpuriousDisassoc,
  \* @type: Bool;
  handshakeDropped

Init ==
  /\ assoc1Step = 0
  /\ assoc2Step = 0
  /\ tableOwner = 0
  /\ assoc2SpuriousDisassoc = FALSE
  /\ handshakeDropped = FALSE

\* TestTransport.defaultAssociate lines 85-87 for assoc 1:
Assoc1_RegisterTable ==
  /\ assoc1Step = 0
  /\ assoc1Step' = 1
  /\ tableOwner' = 1
  /\ UNCHANGED <<assoc2Step, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc1_SetLocalWritable ==
  /\ assoc1Step = 1
  /\ assoc1Step' = 2
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc1_SetRemoteWritable ==
  /\ assoc1Step = 2
  /\ assoc1Step' = 3
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc1_BeginClose ==
  /\ assoc1Step = 3
  /\ assoc1Step' = 4
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc2SpuriousDisassoc, handshakeDropped>>

\* TestTransport.defaultDisassociate line 149: registry.deregisterAssociation(handle.key)
Assoc1_FinishDisassociate ==
  /\ assoc1Step = 4
  /\ assoc1Step' = 5
  /\ assoc2SpuriousDisassoc' = (assoc2SpuriousDisassoc \/ (tableOwner = 2))
  /\ tableOwner' = 0
  /\ UNCHANGED <<assoc2Step, handshakeDropped>>

\* Second passive association (e.g. RemotingSpec:837 or TakeOver) sharing key (remoteAddr, localAddr)
Assoc2_RegisterTable ==
  /\ assoc1Step \in {4, 5}
  /\ assoc2Step = 0
  /\ assoc2Step' = 1
  /\ tableOwner' = 2
  /\ UNCHANGED <<assoc1Step, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc2_SetLocalWritable ==
  /\ assoc2Step = 1
  /\ assoc2Step' = 2
  /\ UNCHANGED <<assoc1Step, tableOwner, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc2_SetRemoteWritable ==
  /\ assoc2Step = 2
  /\ assoc2Step' = 3
  /\ UNCHANGED <<assoc1Step, tableOwner, assoc2SpuriousDisassoc, handshakeDropped>>

\* Legacy caller waiting on getRemoteReadHandlerFor(h).get then calling h.write(Associate)
CallerWriteAfterGetHandler ==
  /\ tableOwner = 2
  /\ handshakeDropped' = (handshakeDropped \/ (assoc2Step < 2))
  /\ UNCHANGED <<assoc1Step, assoc2Step, tableOwner, assoc2SpuriousDisassoc>>

Next ==
  \/ Assoc1_RegisterTable
  \/ Assoc1_SetLocalWritable
  \/ Assoc1_SetRemoteWritable
  \/ Assoc1_BeginClose
  \/ Assoc1_FinishDisassociate
  \/ Assoc2_RegisterTable
  \/ Assoc2_SetLocalWritable
  \/ Assoc2_SetRemoteWritable
  \/ CallerWriteAfterGetHandler

\* Safety 1: Whenever getRemoteReadHandlerFor is visible for assoc2, both handles are writable
InvGetHandlerImpliesBothWritable ==
  (tableOwner = 2) => (assoc2Step = 3)

\* Safety 2: Disassociating assoc1 never tears down assoc2 or corrupts its table entry
InvOldDisassociatePreservesNewAssociation ==
  /\ ~assoc2SpuriousDisassoc
  /\ ((assoc2Step >= 1) => (tableOwner = 2))
=============================================================================
