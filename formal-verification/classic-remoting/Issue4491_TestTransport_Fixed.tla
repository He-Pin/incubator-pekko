----------------- MODULE Issue4491_TestTransport_Fixed -----------------
EXTENDS Integers

VARIABLES
  \* @type: Int;
  assoc1Step,     \* 0:none, 1:peerWired, 2:remoteW, 3:localW, 4:tableReg, 5:closing, 6:closed
  \* @type: Int;
  assoc2Step,     \* 0:none, 1:peerWired, 2:remoteW, 3:localW, 4:tableReg
  \* @type: Int;
  tableOwner,     \* 0:empty, 1:assoc1, 2:assoc2
  \* @type: Bool;
  assoc1PeerAlive,
  \* @type: Bool;
  assoc2PeerAlive,
  \* @type: Bool;
  assoc2SpuriousDisassoc,
  \* @type: Bool;
  handshakeDropped

Init ==
  /\ assoc1Step = 0
  /\ assoc2Step = 0
  /\ tableOwner = 0
  /\ assoc1PeerAlive = FALSE
  /\ assoc2PeerAlive = FALSE
  /\ assoc2SpuriousDisassoc = FALSE
  /\ handshakeDropped = FALSE

\* Repaired publication order: wire peer -> remoteHandle.writable -> localHandle.writable -> registerListenerPair
Assoc1_WirePeers ==
  /\ assoc1Step = 0
  /\ assoc1Step' = 1
  /\ assoc1PeerAlive' = TRUE
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc1_SetRemoteWritable ==
  /\ assoc1Step = 1
  /\ assoc1Step' = 2
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc1_SetLocalWritable ==
  /\ assoc1Step = 2
  /\ assoc1Step' = 3
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc1_RegisterTable ==
  /\ assoc1Step = 3
  /\ assoc1Step' = 4
  /\ tableOwner' = 1
  /\ UNCHANGED <<assoc2Step, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc1_BeginClose ==
  /\ assoc1Step = 4
  /\ assoc1Step' = 5
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

\* Repaired defaultDisassociate: per-handle peer notification + conditional CAS remove(key, pair1)
Assoc1_FinishDisassociate ==
  /\ assoc1Step = 5
  /\ assoc1Step' = 6
  /\ assoc1PeerAlive' = FALSE
  /\ tableOwner' = (IF tableOwner = 1 THEN 0 ELSE tableOwner)
  /\ UNCHANGED <<assoc2Step, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc2_WirePeers ==
  /\ assoc1Step \in {5, 6}
  /\ assoc2Step = 0
  /\ assoc2Step' = 1
  /\ assoc2PeerAlive' = TRUE
  /\ UNCHANGED <<assoc1Step, tableOwner, assoc1PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc2_SetRemoteWritable ==
  /\ assoc2Step = 1
  /\ assoc2Step' = 2
  /\ UNCHANGED <<assoc1Step, tableOwner, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc2_SetLocalWritable ==
  /\ assoc2Step = 2
  /\ assoc2Step' = 3
  /\ UNCHANGED <<assoc1Step, tableOwner, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc2_RegisterTable ==
  /\ assoc2Step = 3
  /\ assoc2Step' = 4
  /\ tableOwner' = 2
  /\ UNCHANGED <<assoc1Step, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc, handshakeDropped>>

CallerWriteWhenLocalWritable ==
  /\ assoc2Step >= 3
  /\ handshakeDropped' = (handshakeDropped \/ ~assoc2PeerAlive \/ (assoc2Step < 2))
  /\ UNCHANGED <<assoc1Step, assoc2Step, tableOwner, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc>>

CallerWriteAfterGetHandler ==
  /\ tableOwner = 2
  /\ handshakeDropped' = (handshakeDropped \/ ~assoc2PeerAlive \/ (assoc2Step < 3))
  /\ UNCHANGED <<assoc1Step, assoc2Step, tableOwner, assoc1PeerAlive, assoc2PeerAlive, assoc2SpuriousDisassoc>>

Next ==
  \/ Assoc1_WirePeers
  \/ Assoc1_SetRemoteWritable
  \/ Assoc1_SetLocalWritable
  \/ Assoc1_RegisterTable
  \/ Assoc1_BeginClose
  \/ Assoc1_FinishDisassociate
  \/ Assoc2_WirePeers
  \/ Assoc2_SetRemoteWritable
  \/ Assoc2_SetLocalWritable
  \/ Assoc2_RegisterTable
  \/ CallerWriteWhenLocalWritable
  \/ CallerWriteAfterGetHandler

InvTestTransportAll ==
  /\ ((tableOwner = 1) => (assoc1Step >= 4 /\ assoc1PeerAlive))
  /\ ((tableOwner = 2) => (assoc2Step = 4 /\ assoc2PeerAlive))
  /\ ((assoc2Step >= 3) => (assoc2Step >= 2 /\ assoc2PeerAlive))
  /\ ((assoc2Step = 4) => (tableOwner = 2 /\ assoc2PeerAlive))
  /\ ~assoc2SpuriousDisassoc
  /\ ~handshakeDropped
=============================================================================
