-------------------- MODULE Issue4491_TestTransport --------------------
EXTENDS Integers

\* Buggy `main` TestTransport model demonstrating three distinct concurrency bugs:
\* 1. `registerListenerPair` runs before `localHandle.writable` and `remoteHandle.writable` are both TRUE.
\* 2. `defaultDisassociate` calls `deregisterAssociation(handle.key)` unconditionally, tearing down a newer
\*    overlapping association sharing the same `(Address, Address)` key.
\* 3. `TestAssociationHandle.write` checks `if (writable)` outside any lock and `defaultWrite` fails with
\*    `IllegalStateException("No association present")` if concurrent `disassociate` ran in between.

VARIABLES
  \* @type: Int;
  assoc1Step,     \* 0:none, 1:registered, 2:localW, 3:bothW, 4:closing, 5:closed
  \* @type: Int;
  assoc2Step,     \* 0:none, 1:registered, 2:localW, 3:bothW
  \* @type: Int;
  tableOwner,     \* 0:empty, 1:assoc1, 2:assoc2 (keyed only by (Address, Address)!)
  \* @type: Bool;
  assoc1WriteChecked, \* Thread sampled `writable == TRUE` and entered `transport.write`
  \* @type: Bool;
  assoc2SpuriousDisassoc,
  \* @type: Bool;
  handshakeDropped,
  \* @type: Bool;
  writeThrewIllegalState

Init ==
  /\ assoc1Step = 0
  /\ assoc2Step = 0
  /\ tableOwner = 0
  /\ assoc1WriteChecked = FALSE
  /\ assoc2SpuriousDisassoc = FALSE
  /\ handshakeDropped = FALSE
  /\ writeThrewIllegalState = FALSE

Assoc1_RegisterTable ==
  /\ assoc1Step = 0
  /\ assoc1Step' = 1
  /\ tableOwner' = 1
  /\ UNCHANGED <<assoc2Step, assoc1WriteChecked, assoc2SpuriousDisassoc, handshakeDropped, writeThrewIllegalState>>

Assoc1_SetLocalWritable ==
  /\ assoc1Step = 1
  /\ assoc1Step' = 2
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc1WriteChecked, assoc2SpuriousDisassoc, handshakeDropped, writeThrewIllegalState>>

Assoc1_SetRemoteWritable ==
  /\ assoc1Step = 2
  /\ assoc1Step' = 3
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc1WriteChecked, assoc2SpuriousDisassoc, handshakeDropped, writeThrewIllegalState>>

Assoc1_WriteSampleWritable ==
  /\ assoc1Step \in {2, 3, 4}
  /\ ~assoc1WriteChecked
  /\ assoc1WriteChecked' = TRUE
  /\ UNCHANGED <<assoc1Step, assoc2Step, tableOwner, assoc2SpuriousDisassoc, handshakeDropped, writeThrewIllegalState>>

Assoc1_WriteExecuteDefaultWrite ==
  /\ assoc1WriteChecked
  /\ assoc1WriteChecked' = FALSE
  /\ writeThrewIllegalState' = (writeThrewIllegalState \/ (tableOwner = 0))
  /\ UNCHANGED <<assoc1Step, assoc2Step, tableOwner, assoc2SpuriousDisassoc, handshakeDropped>>

Assoc1_BeginClose ==
  /\ assoc1Step = 3
  /\ assoc1Step' = 4
  /\ UNCHANGED <<assoc2Step, tableOwner, assoc1WriteChecked, assoc2SpuriousDisassoc, handshakeDropped, writeThrewIllegalState>>

Assoc1_FinishDisassociate ==
  /\ assoc1Step = 4
  /\ assoc1Step' = 5
  /\ assoc2SpuriousDisassoc' = (assoc2SpuriousDisassoc \/ (tableOwner = 2))
  /\ tableOwner' = 0
  /\ UNCHANGED <<assoc2Step, assoc1WriteChecked, handshakeDropped, writeThrewIllegalState>>

Assoc2_RegisterTable ==
  /\ assoc1Step \in {4, 5}
  /\ assoc2Step = 0
  /\ assoc2Step' = 1
  /\ tableOwner' = 2
  /\ UNCHANGED <<assoc1Step, assoc1WriteChecked, assoc2SpuriousDisassoc, handshakeDropped, writeThrewIllegalState>>

Assoc2_SetLocalWritable ==
  /\ assoc2Step = 1
  /\ assoc2Step' = 2
  /\ UNCHANGED <<assoc1Step, tableOwner, assoc1WriteChecked, assoc2SpuriousDisassoc, handshakeDropped, writeThrewIllegalState>>

Assoc2_SetRemoteWritable ==
  /\ assoc2Step = 2
  /\ assoc2Step' = 3
  /\ UNCHANGED <<assoc1Step, tableOwner, assoc1WriteChecked, assoc2SpuriousDisassoc, handshakeDropped, writeThrewIllegalState>>

CallerWriteAfterGetHandler ==
  /\ tableOwner = 2
  /\ handshakeDropped' = (handshakeDropped \/ (assoc2Step < 2))
  /\ UNCHANGED <<assoc1Step, assoc2Step, tableOwner, assoc1WriteChecked, assoc2SpuriousDisassoc, writeThrewIllegalState>>

Next ==
  \/ Assoc1_RegisterTable
  \/ Assoc1_SetLocalWritable
  \/ Assoc1_SetRemoteWritable
  \/ Assoc1_WriteSampleWritable
  \/ Assoc1_WriteExecuteDefaultWrite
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

\* Safety 3: Concurrent write() racing with disassociate() never throws IllegalStateException
InvWriteNeverThrowsIllegalState ==
  ~writeThrewIllegalState
=============================================================================
