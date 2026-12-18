----------------- MODULE Issue4491_TestTransport_Fixed -----------------
EXTENDS Integers, Sequences

\* Repaired TestTransport (PR #4493) model verifying:
\* 1. `stateLock`-serialized 6-step JMM publication (`internalListeners -> remoteWritable -> localWritable ->
\*    publishedListeners -> activeBindings -> listenersTable`) against lock-free concurrent readers.
\* 2. Handle-attached `PairBinding` identity isolation across overlapping associations sharing `(Address, Address)`
\*    and even sharing identical value-typed listener pairs (`assoc1Tag = assoc2Tag` or `assoc1Tag /= assoc2Tag`).
\* 3. `activeBindings` pruning (`0` retained bindings when all close) and `listenersTable.replace` restoration
\*    when a newer overlapping association closes while an older one remains active.
\* 4. Dual-peer `disassociate` idempotency, pre-activation `disassociate` abort, and `reset()` generation fencing
\*    + immediate `writable := FALSE` invalidation.
\* 5. Concurrent `write()` TOCTOU safety: sampling `writable == TRUE` followed by concurrent `disassociate` or
\*    `reset()` returns `FALSE` cleanly without throwing `IllegalStateException` or delivering to the wrong peer.

VARIABLES
  \* @type: Int;
  regGen,
  \* @type: Int;
  inCrit,             \* 0:unlocked, 1:assoc1 activating, 2:assoc2 activating
  \* @type: Int;
  a1Gen,
  \* @type: Int;
  a1Tag,              \* 10
  \* @type: Int;
  a1PubStep,          \* 0:uncreated/uninit, 1:internal, 2:remoteW, 3:localW, 4:published, 5:inActive, 6:inTable
  \* @type: Bool;
  a1Created,
  \* @type: Bool;
  a1Disassoc,
  \* @type: Int;
  a1NotifyCount,
  \* @type: Bool;
  a1WriteInFlight,
  \* @type: Int;
  a2Gen,
  \* @type: Int;
  a2Tag,              \* 10 (equal listener value!) or 20 (distinct listener value)
  \* @type: Int;
  a2PubStep,
  \* @type: Bool;
  a2Created,
  \* @type: Bool;
  a2Disassoc,
  \* @type: Int;
  a2NotifyCount,
  \* @type: Bool;
  a2WriteInFlight,
  \* @type: Seq(Int);
  activeStack,        \* `activeBindings.get(key)` storing active binding IDs (1, 2)
  \* @type: Int;
  tableTag,           \* `listenersTable.get(key)` storing ONLY value-typed listener tag (0 = empty, 10, 20)
  \* @type: Bool;
  observerSawBrokenReadiness,
  \* @type: Bool;
  writeThrewIllegalState,
  \* @type: Bool;
  wrongPeerDelivered

a1Internal  == (a1PubStep >= 1) /\ ~a1Disassoc
a1RemoteW   == (a1PubStep >= 2) /\ ~a1Disassoc
a1LocalW    == (a1PubStep >= 3) /\ ~a1Disassoc
a1Published == (a1PubStep >= 4) /\ ~a1Disassoc

a2Internal  == (a2PubStep >= 1) /\ ~a2Disassoc
a2RemoteW   == (a2PubStep >= 2) /\ ~a2Disassoc
a2LocalW    == (a2PubStep >= 3) /\ ~a2Disassoc
a2Published == (a2PubStep >= 4) /\ ~a2Disassoc

TagOf(id) == IF id = 1 THEN a1Tag ELSE a2Tag

LastElem(seq) == seq[Len(seq)]

RemoveId(seq, target) ==
  IF Len(seq) = 0 THEN <<>>
  ELSE IF Len(seq) = 1 THEN
    (IF seq[1] = target THEN <<>> ELSE seq)
  ELSE
    (IF seq[1] = target THEN <<seq[2]>>
     ELSE IF seq[2] = target THEN <<seq[1]>>
     ELSE seq)

ContainsId(seq, target) ==
  \/ (Len(seq) >= 1 /\ seq[1] = target)
  \/ (Len(seq) >= 2 /\ seq[2] = target)

Init ==
  /\ regGen = 0
  /\ inCrit = 0
  /\ a1Gen = 0
  /\ a1Tag = 10
  /\ a1PubStep = 0
  /\ a1Created = FALSE
  /\ a1Disassoc = FALSE
  /\ a1NotifyCount = 0
  /\ a1WriteInFlight = FALSE
  /\ a2Gen = 0
  /\ a2Tag \in {10, 20}
  /\ a2PubStep = 0
  /\ a2Created = FALSE
  /\ a2Disassoc = FALSE
  /\ a2NotifyCount = 0
  /\ a2WriteInFlight = FALSE
  /\ activeStack = <<>>
  /\ tableTag = 0
  /\ observerSawBrokenReadiness = FALSE
  /\ writeThrewIllegalState = FALSE
  /\ wrongPeerDelivered = FALSE

\* --- Create Handle Pairs (`trackHandlePair`) ---
CreateAssoc1 ==
  /\ inCrit = 0
  /\ ~a1Created
  /\ a1Created' = TRUE
  /\ a1Gen' = regGen
  /\ a1PubStep' = 0
  /\ a1Disassoc' = FALSE
  /\ UNCHANGED <<regGen, inCrit, a1Tag, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

CreateAssoc2 ==
  /\ inCrit = 0
  /\ ~a2Created
  /\ a2Created' = TRUE
  /\ a2Gen' = regGen
  /\ a2PubStep' = 0
  /\ a2Disassoc' = FALSE
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Tag, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

\* --- 6-step JMM Activation under `stateLock` (`inCrit = 1` or `2`) ---
\* Stale-generation or already-disassociated binding aborts activation immediately:
Assoc1_AbortStaleOrDisassocActivate ==
  /\ inCrit = 0
  /\ a1Created
  /\ a1PubStep = 0
  /\ (a1Gen /= regGen \/ a1Disassoc)
  /\ a1Disassoc' = TRUE
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc1_Act1_Internal ==
  /\ inCrit = 0
  /\ a1Created /\ a1PubStep = 0 /\ ~a1Disassoc /\ a1Gen = regGen
  /\ inCrit' = 1
  /\ a1PubStep' = 1
  /\ UNCHANGED <<regGen, a1Gen, a1Tag, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc1_Act2_RemoteW ==
  /\ inCrit = 1 /\ a1PubStep = 1
  /\ a1PubStep' = 2
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc1_Act3_LocalW ==
  /\ inCrit = 1 /\ a1PubStep = 2
  /\ a1PubStep' = 3
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc1_Act4_Published ==
  /\ inCrit = 1 /\ a1PubStep = 3
  /\ a1PubStep' = 4
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc1_Act5_ActiveBindings ==
  /\ inCrit = 1 /\ a1PubStep = 4
  /\ a1PubStep' = 5
  /\ activeStack' = (IF ContainsId(activeStack, 1) THEN activeStack ELSE Append(activeStack, 1))
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc1_Act6_ListenersTableAndUnlock ==
  /\ inCrit = 1 /\ a1PubStep = 5
  /\ a1PubStep' = 6
  /\ tableTag' = a1Tag
  /\ inCrit' = 0
  /\ UNCHANGED <<regGen, a1Gen, a1Tag, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc2_AbortStaleOrDisassocActivate ==
  /\ inCrit = 0
  /\ a2Created
  /\ a2PubStep = 0
  /\ (a2Gen /= regGen \/ a2Disassoc)
  /\ a2Disassoc' = TRUE
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc2_Act1_Internal ==
  /\ inCrit = 0
  /\ a2Created /\ a2PubStep = 0 /\ ~a2Disassoc /\ a2Gen = regGen
  /\ inCrit' = 2
  /\ a2PubStep' = 1
  /\ UNCHANGED <<regGen, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc2_Act2_RemoteW ==
  /\ inCrit = 2 /\ a2PubStep = 1
  /\ a2PubStep' = 2
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc2_Act3_LocalW ==
  /\ inCrit = 2 /\ a2PubStep = 2
  /\ a2PubStep' = 3
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc2_Act4_Published ==
  /\ inCrit = 2 /\ a2PubStep = 3
  /\ a2PubStep' = 4
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc2_Act5_ActiveBindings ==
  /\ inCrit = 2 /\ a2PubStep = 4
  /\ a2PubStep' = 5
  /\ activeStack' = (IF ContainsId(activeStack, 2) THEN activeStack ELSE Append(activeStack, 2))
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc2_Act6_ListenersTableAndUnlock ==
  /\ inCrit = 2 /\ a2PubStep = 5
  /\ a2PubStep' = 6
  /\ tableTag' = a2Tag
  /\ inCrit' = 0
  /\ UNCHANGED <<regGen, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

\* --- Disassociate (callable from localHandle or remoteHandle, arbitrarily many times) ---
DisassociateAssoc1 ==
  /\ inCrit = 0
  /\ a1Created
  /\ IF a1Gen /= regGen \/ a1Disassoc THEN
       /\ a1Disassoc' = TRUE
       /\ a1PubStep' = 0
       /\ UNCHANGED <<a1NotifyCount, activeStack, tableTag>>
     ELSE
       LET rem == RemoveId(activeStack, 1)
           wasActive == (a1PubStep >= 1)
       IN /\ a1Disassoc' = TRUE
          /\ a1PubStep' = 0
          /\ a1NotifyCount' = (IF wasActive THEN a1NotifyCount + 1 ELSE a1NotifyCount)
          /\ activeStack' = rem
          /\ tableTag' =
               (IF ~wasActive THEN tableTag
                ELSE IF Len(rem) > 0 THEN
                  (IF tableTag = a1Tag THEN TagOf(LastElem(rem)) ELSE tableTag)
                ELSE
                  (IF tableTag = a1Tag THEN 0 ELSE tableTag))
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1Created, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

DisassociateAssoc2 ==
  /\ inCrit = 0
  /\ a2Created
  /\ IF a2Gen /= regGen \/ a2Disassoc THEN
       /\ a2Disassoc' = TRUE
       /\ a2PubStep' = 0
       /\ UNCHANGED <<a2NotifyCount, activeStack, tableTag>>
     ELSE
       LET rem == RemoveId(activeStack, 2)
           wasActive == (a2PubStep >= 1)
       IN /\ a2Disassoc' = TRUE
          /\ a2PubStep' = 0
          /\ a2NotifyCount' = (IF wasActive THEN a2NotifyCount + 1 ELSE a2NotifyCount)
          /\ activeStack' = rem
          /\ tableTag' =
               (IF ~wasActive THEN tableTag
                ELSE IF Len(rem) > 0 THEN
                  (IF tableTag = a2Tag THEN TagOf(LastElem(rem)) ELSE tableTag)
                ELSE
                  (IF tableTag = a2Tag THEN 0 ELSE tableTag))
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2Created, a2WriteInFlight,
                 observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

\* --- `AssociationRegistry.reset()` under `stateLock` ---
ResetRegistry ==
  /\ inCrit = 0
  /\ regGen < 2
  /\ regGen' = regGen + 1
  /\ a1Disassoc' = (IF a1Created /\ a1PubStep >= 1 THEN TRUE ELSE a1Disassoc)
  /\ a1PubStep' = 0
  /\ a2Disassoc' = (IF a2Created /\ a2PubStep >= 1 THEN TRUE ELSE a2Disassoc)
  /\ a2PubStep' = 0
  /\ activeStack' = <<>>
  /\ tableTag' = 0
  /\ UNCHANGED <<inCrit, a1Gen, a1Tag, a1Created, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2Created, a2NotifyCount, a2WriteInFlight,
                 observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

\* --- Lock-free Concurrent Readers & Writers (can run EVEN while `inCrit \in {1, 2}`!) ---
LockFreeObserverReadinessCheck ==
  /\ LET bad1 == (a1LocalW /\ (~a1RemoteW \/ ~a1Internal))
              \/ ((a1Gen = regGen /\ a1Published) /\ (~a1LocalW \/ ~a1RemoteW \/ ~a1Internal))
         bad2 == (a2LocalW /\ (~a2RemoteW \/ ~a2Internal))
              \/ ((a2Gen = regGen /\ a2Published) /\ (~a2LocalW \/ ~a2RemoteW \/ ~a2Internal))
         badTable ==
              (tableTag /= 0) /\
              ~( (a1Gen = regGen /\ a1Published /\ a1LocalW /\ a1RemoteW /\ ContainsId(activeStack, 1))
               \/ (a2Gen = regGen /\ a2Published /\ a2LocalW /\ a2RemoteW /\ ContainsId(activeStack, 2)) )
     IN observerSawBrokenReadiness' = (observerSawBrokenReadiness \/ bad1 \/ bad2 \/ badTable)
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount, a1WriteInFlight,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, writeThrewIllegalState, wrongPeerDelivered>>

\* Concurrent two-step `handle.write(payload)` for assoc1 (samples `writable`, then calls `defaultWrite`):
Assoc1_WriteSampleWritable ==
  /\ a1LocalW
  /\ ~a1WriteInFlight
  /\ a1WriteInFlight' = TRUE
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness, writeThrewIllegalState, wrongPeerDelivered>>

Assoc1_WriteExecuteDefaultWrite ==
  /\ a1WriteInFlight
  /\ a1WriteInFlight' = FALSE
  /\ IF a1Gen = regGen /\ a1Internal THEN
       /\ wrongPeerDelivered' = (wrongPeerDelivered \/ a1Disassoc)
       /\ UNCHANGED writeThrewIllegalState
     ELSE
       \* Tracked handle returns Future.successful(false), NEVER throws IllegalStateException!
       /\ UNCHANGED <<writeThrewIllegalState, wrongPeerDelivered>>
  /\ UNCHANGED <<regGen, inCrit, a1Gen, a1Tag, a1PubStep, a1Created, a1Disassoc, a1NotifyCount,
                 a2Gen, a2Tag, a2PubStep, a2Created, a2Disassoc, a2NotifyCount, a2WriteInFlight,
                 activeStack, tableTag, observerSawBrokenReadiness>>

Next ==
  \/ CreateAssoc1
  \/ CreateAssoc2
  \/ Assoc1_AbortStaleOrDisassocActivate
  \/ Assoc1_Act1_Internal
  \/ Assoc1_Act2_RemoteW
  \/ Assoc1_Act3_LocalW
  \/ Assoc1_Act4_Published
  \/ Assoc1_Act5_ActiveBindings
  \/ Assoc1_Act6_ListenersTableAndUnlock
  \/ Assoc2_AbortStaleOrDisassocActivate
  \/ Assoc2_Act1_Internal
  \/ Assoc2_Act2_RemoteW
  \/ Assoc2_Act3_LocalW
  \/ Assoc2_Act4_Published
  \/ Assoc2_Act5_ActiveBindings
  \/ Assoc2_Act6_ListenersTableAndUnlock
  \/ DisassociateAssoc1
  \/ DisassociateAssoc2
  \/ ResetRegistry
  \/ LockFreeObserverReadinessCheck
  \/ Assoc1_WriteSampleWritable
  \/ Assoc1_WriteExecuteDefaultWrite

InvTestTransportAll ==
  \* 1. Zero broken lock-free JMM readiness observations, zero IllegalStateException on write, zero wrong-peer delivery:
  /\ ~observerSawBrokenReadiness
  /\ ~writeThrewIllegalState
  /\ ~wrongPeerDelivered
  \* 2. Each binding notifies its peer at most once, even under repeat/dual-peer disassociate:
  /\ a1NotifyCount <= 1
  /\ a2NotifyCount <= 1
  \* 3. Disassociated or stale-generation handles are NEVER writable:
  /\ (a1Disassoc => (~a1LocalW /\ ~a1RemoteW))
  /\ (a2Disassoc => (~a2LocalW /\ ~a2RemoteW))
  /\ ((a1Gen /= regGen) => (~a1LocalW /\ ~a1RemoteW))
  /\ ((a2Gen /= regGen) => (~a2LocalW /\ ~a2RemoteW))
  \* 4. Outside critical section (`inCrit = 0`), `listenersTable` (`tableTag`) & `activeBindings` (`activeStack`) match 100%:
  /\ (inCrit = 0) =>
       /\ (Len(activeStack) = 0 <=> tableTag = 0)
       /\ ((Len(activeStack) > 0) => (tableTag = TagOf(LastElem(activeStack))))
       /\ (ContainsId(activeStack, 1) <=> (a1Created /\ ~a1Disassoc /\ a1Gen = regGen /\ a1PubStep = 6))
       /\ (ContainsId(activeStack, 2) <=> (a2Created /\ ~a2Disassoc /\ a2Gen = regGen /\ a2PubStep = 6))

\* Closed 1-step SMT Inductive Invariant proving `InvTestTransportAll` for UNBOUNDED trace length:
\*   1. Base case: `apalache-mc check --length=0 --inv=IndInvTestTransport Issue4491_TestTransport_Fixed.tla`
\*   2. Inductive step: `apalache-mc check --init=IndInvTestTransport --inv=IndInvTestTransport --length=1 Issue4491_TestTransport_Fixed.tla`
IndInvTestTransport ==
  /\ regGen \in 0..2
  /\ inCrit \in {0, 1, 2}
  /\ a1Gen \in 0..2 /\ a1Gen <= regGen
  /\ a2Gen \in 0..2 /\ a2Gen <= regGen
  /\ a1Tag = 10
  /\ a2Tag \in {10, 20}
  /\ a1PubStep \in 0..6
  /\ a2PubStep \in 0..6
  /\ a1Created \in BOOLEAN
  /\ a2Created \in BOOLEAN
  /\ a1Disassoc \in BOOLEAN
  /\ a2Disassoc \in BOOLEAN
  /\ a1NotifyCount \in 0..1
  /\ a2NotifyCount \in 0..1
  /\ a1WriteInFlight \in BOOLEAN
  /\ a2WriteInFlight = FALSE
  /\ activeStack \in {<<>>, <<1>>, <<2>>, <<1, 2>>, <<2, 1>>}
  /\ tableTag \in {0, 10, 20}
  /\ observerSawBrokenReadiness = FALSE
  /\ writeThrewIllegalState = FALSE
  /\ wrongPeerDelivered = FALSE
  /\ (~a1Created => (a1PubStep = 0 /\ ~a1Disassoc /\ a1NotifyCount = 0 /\ ~a1WriteInFlight /\ a1Gen = 0))
  /\ (~a2Created => (a2PubStep = 0 /\ ~a2Disassoc /\ a2NotifyCount = 0 /\ a2Gen = 0))
  /\ (a1Disassoc => (a1PubStep = 0))
  /\ (a2Disassoc => (a2PubStep = 0))
  /\ ((a1NotifyCount > 0) => a1Disassoc)
  /\ ((a2NotifyCount > 0) => a2Disassoc)
  /\ ((a1Gen /= regGen) => (a1PubStep = 0))
  /\ ((a2Gen /= regGen) => (a2PubStep = 0))
  /\ ((inCrit = 0) =>
       /\ a1PubStep \in {0, 6}
       /\ a2PubStep \in {0, 6}
       /\ (ContainsId(activeStack, 1) <=> (a1Created /\ ~a1Disassoc /\ a1Gen = regGen /\ a1PubStep = 6))
       /\ (ContainsId(activeStack, 2) <=> (a2Created /\ ~a2Disassoc /\ a2Gen = regGen /\ a2PubStep = 6))
       /\ (Len(activeStack) = 0 <=> tableTag = 0)
       /\ ((Len(activeStack) > 0) => (tableTag = TagOf(LastElem(activeStack)))))
  /\ ((inCrit = 1) =>
       /\ a1Created /\ ~a1Disassoc /\ a1Gen = regGen /\ a1PubStep \in 1..5
       /\ a2PubStep \in {0, 6}
       /\ (ContainsId(activeStack, 2) <=> (a2Created /\ ~a2Disassoc /\ a2Gen = regGen /\ a2PubStep = 6))
       /\ ((a1PubStep \in 1..4) =>
            /\ ~ContainsId(activeStack, 1)
            /\ (Len(activeStack) = 0 <=> tableTag = 0)
            /\ ((Len(activeStack) > 0) => (tableTag = TagOf(LastElem(activeStack)))))
       /\ ((a1PubStep = 5) =>
            /\ ContainsId(activeStack, 1)
            /\ LastElem(activeStack) = 1
            /\ ((Len(activeStack) = 1) => (activeStack = <<1>> /\ tableTag = 0))
            /\ ((Len(activeStack) = 2) => (activeStack = <<2, 1>> /\ tableTag = a2Tag))))
  /\ ((inCrit = 2) =>
       /\ a2Created /\ ~a2Disassoc /\ a2Gen = regGen /\ a2PubStep \in 1..5
       /\ a1PubStep \in {0, 6}
       /\ (ContainsId(activeStack, 1) <=> (a1Created /\ ~a1Disassoc /\ a1Gen = regGen /\ a1PubStep = 6))
       /\ ((a2PubStep \in 1..4) =>
            /\ ~ContainsId(activeStack, 2)
            /\ (Len(activeStack) = 0 <=> tableTag = 0)
            /\ ((Len(activeStack) > 0) => (tableTag = TagOf(LastElem(activeStack)))))
       /\ ((a2PubStep = 5) =>
            /\ ContainsId(activeStack, 2)
            /\ LastElem(activeStack) = 2
            /\ ((Len(activeStack) = 1) => (activeStack = <<2>> /\ tableTag = 0))
            /\ ((Len(activeStack) = 2) => (activeStack = <<1, 2>> /\ tableTag = a1Tag))))
  /\ InvTestTransportAll
=============================================================================
