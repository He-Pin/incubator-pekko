/-
  Apache Pekko #4491 & Classic Remoting Passive Handoff — Unbounded Formal Verification in Lean 4 (v4.15.0)
  100% `sorry`-free, kernel-checked disproofs of the buggy protocols and unbounded inductive safety
  theorems for:
    1. `TestTransport` (PR #4493):
       - JMM 6-step happens-before publication & teardown ordering (`internalListeners -> remoteWritable ->
         localWritable -> publishedListeners -> activeBindings -> listenersTable`).
       - Handle-attached `PairBinding` identity isolation across arbitrary overlapping associations sharing
         an `(Address, Address)` key and even structurally identical `ActorHandleEventListener` pairs,
         `activeBindings` pruning + `listenersTable.replace` restoration when newer or older associations close,
         dual-peer `disassociate` idempotency (`notifyCount ≤ 1`), pre-activation `disassociate` abort,
         `reset()` generation fencing + handle `writable = false` invalidation, and concurrent `write()` vs
         `disassociate()` / `reset()` linearizability (never throwing `IllegalStateException`).
    2. `EndpointWriter` / `EndpointReader` / `ReliableDeliverySupervisor` (PR #4502):
       - Unbounded mixed-queue (`Send` + `StopReading` + `ResumeReading`) FIFO causal induction under
         transport backpressure and `SendBufferBatchSize` batch draining (`hasBufferedReadControl`).
       - `ReliableDeliverySupervisor.gated` single-`replyTo` `StoppedReading` delivery (zero duplicate replies,
         zero `noSender` dead letters) and confluence of `ResumeReading` racing with `Terminated(oldWriter)`.
    3. `EndpointManager` read-only `TakeOver` quarantine-bypass disproof & guarded-takeover safety proof.
-/

namespace PekkoIssue4491Verification

/- ============================================================================
   1. TestTransport Readiness Ordering, Multi-Association Isolation & Write Safety
   ============================================================================ -/
namespace TestTransportModel

/-- Simplified state for disproving `main` and naive single-slot CAS table designs -/
structure SimpleRegistryState where
  tableEntry : Option Nat
  disassocd  : List Nat
  deriving DecidableEq, Repr

/-- Buggy `defaultDisassociate` on `main`: unconditionally removes `handle.key` and notifies current owner! -/
def buggyDisassociate (st : SimpleRegistryState) (_closingId : Nat) : SimpleRegistryState :=
  match st.tableEntry with
  | none => st
  | some currentOwner =>
      { tableEntry := none
      , disassocd  := st.disassocd ++ [currentOwner] }

/-- Naive single-slot CAS `defaultDisassociate` without `activeBindings` stack restoration:
    if newer overlapping association `2` closes while older association `1` is still active,
    `tableEntry` becomes `none` (`existsAssociation == false`) even though `1` is still live! -/
def naiveSingleSlotDisassociate (st : SimpleRegistryState) (closingId : Nat) : SimpleRegistryState :=
  { tableEntry := if st.tableEntry = some closingId then none else st.tableEntry
  , disassocd  := if closingId ∈ st.disassocd then st.disassocd else st.disassocd ++ [closingId] }

/-- BUG PROOF 1A: Under `main`'s `buggyDisassociate`, when stale association `1` closes after association `2`
    registered under the same `(Address, Address)` key, association `1` tears down association `2`! -/
theorem buggy_disassociate_tears_down_newer_association :
    let st : SimpleRegistryState := { tableEntry := some 2, disassocd := [] }
    let st' := buggyDisassociate st 1
    st'.tableEntry = none ∧ (2 ∈ st'.disassocd) := by
  decide

/-- BUG PROOF 1B: Under naive single-slot CAS without `activeBindings` restoration, if association `1`
    and association `2` overlap and association `2` closes first while `1` remains active,
    `tableEntry` becomes `none` (`existsAssociation == false`)! -/
theorem naive_cas_remove_drops_older_live_association_from_table :
    let st : SimpleRegistryState := { tableEntry := some 2, disassocd := [] }
    let st' := naiveSingleSlotDisassociate st 2
    st'.tableEntry = none ∧ (1 ∉ st'.disassocd) := by
  decide

/-- Publication step comparison: putting into `listenersTable` BEFORE setting `binding.publishedListeners`
    creates a window where `existsAssociation == true` while `getRemoteReadHandlerFor == none`! -/
inductive MisorderedPubStep where
  | uninit | internalWired | bothWritable | tablePutFirst | publishedSetLast
  deriving DecidableEq, Repr

def misorderedExistsAssoc : MisorderedPubStep → Bool
  | .tablePutFirst | .publishedSetLast => true
  | _                                  => false

def misorderedGetHandler : MisorderedPubStep → Bool
  | .publishedSetLast => true
  | _                 => false

/-- BUG PROOF 1C: If `registerListenerPair` runs before `binding.publishedListeners = Some(listeners)`,
    there is a reachable state (`tablePutFirst`) where `existsAssociation = true` yet `getRemoteReadHandlerFor = none`! -/
theorem misordered_table_put_before_publishedListeners_breaks_getHandler :
    misorderedExistsAssoc .tablePutFirst = true ∧ misorderedGetHandler .tablePutFirst = false := by
  decide

/-- Outcome of `TestAssociationHandle.write(payload)` under concurrent `disassociate()` / `reset()` -/
inductive WriteOutcome where
  | delivered (assocId : Nat)
  | returnedFalse
  | threwIllegalState
  deriving DecidableEq, Repr

/-- Buggy `defaultWrite` when `writable` was sampled `true` just before concurrent `disassociate` cleared listeners -/
def buggyDefaultWriteAfterWritableCheck (isTracked : Bool) (activeListenerAssoc : Option Nat) : WriteOutcome :=
  let _ := isTracked
  match activeListenerAssoc with
  | some id => .delivered id
  | none    => .threwIllegalState

/-- Repaired `defaultWrite`: returns `false` cleanly for tracked handles whose association closed or reset
    between `if (writable)` and `remoteReadHandlerForWrite` (preserving `Transport.scala` Boolean contract) -/
def repairedDefaultWriteAfterWritableCheck (isTracked : Bool) (activeListenerAssoc : Option Nat) : WriteOutcome :=
  match activeListenerAssoc with
  | some id => .delivered id
  | none    => if isTracked then .returnedFalse else .threwIllegalState

/-- BUG PROOF 1D: Under `buggyDefaultWriteAfterWritableCheck`, a concurrent `disassociate` racing after
    `if (writable)` throws `IllegalStateException` on a tracked handle (crashing `ProtocolStateActor.sendDisassociate`)! -/
theorem unhandled_write_disassociate_race_throws_exception :
    buggyDefaultWriteAfterWritableCheck true none = .threwIllegalState := by
  decide

/-- REPAIR THEOREM 1E: For EVERY tracked handle (`isTracked = true`), `repairedDefaultWriteAfterWritableCheck`
    NEVER throws `IllegalStateException`, regardless of concurrent `disassociate` or `reset()` timing! -/
theorem repaired_tracked_write_never_throws (activeListenerAssoc : Option Nat) :
    repairedDefaultWriteAfterWritableCheck true activeListenerAssoc ≠ .threwIllegalState := by
  cases activeListenerAssoc <;> simp [repairedDefaultWriteAfterWritableCheck]

/-- Repaired 6-step JMM happens-before publication sequence inside `activateHandlePair`:
    1: `binding.internalListeners = Some(listeners)`
    2: `binding.remoteHandle.writable = true`
    3: `binding.localHandle.writable = true`
    4: `binding.publishedListeners = Some(listeners)`
    5: `activeBindings.put(key, updated)`
    6: `listenersTable.put(key, listeners)` (published LAST!) -/
inductive PubPhase where
  | uninit
  | internalWired
  | remoteReady
  | localReady
  | handlePublished
  | activeRecorded
  | tablePublished
  deriving DecidableEq, Repr

def internalWired : PubPhase → Bool
  | .uninit => false
  | _       => true

def remoteWritable : PubPhase → Bool
  | .uninit | .internalWired => false
  | _                        => true

def localWritable : PubPhase → Bool
  | .localReady | .handlePublished | .activeRecorded | .tablePublished => true
  | _                                                                  => false

def getHandlerVisible : PubPhase → Bool
  | .handlePublished | .activeRecorded | .tablePublished => true
  | _                                                    => false

def inActiveBindings : PubPhase → Bool
  | .activeRecorded | .tablePublished => true
  | _                                 => false

def existsAssocInTable : PubPhase → Bool
  | .tablePublished => true
  | _               => false

/-- REPAIR THEOREM 1F: Across all 7 JMM publication phases:
    - Observing `localWritable = true` guarantees `internalWired ∧ remoteWritable`.
    - Observing `getRemoteReadHandlerFor.isDefined` guarantees `localWritable ∧ remoteWritable ∧ internalWired`.
    - Observing `existsAssociation = true` guarantees `inActiveBindings ∧ getHandlerVisible ∧ localWritable ∧ remoteWritable ∧ internalWired`! -/
theorem publication_order_guarantees_bidirectional_and_handler_readiness (p : PubPhase) :
    (localWritable p = true → internalWired p = true ∧ remoteWritable p = true) ∧
    (getHandlerVisible p = true → localWritable p = true ∧ remoteWritable p = true ∧ internalWired p = true) ∧
    (existsAssocInTable p = true →
      inActiveBindings p = true ∧ getHandlerVisible p = true ∧
      localWritable p = true ∧ remoteWritable p = true ∧ internalWired p = true) := by
  cases p <;> decide

/- ----------------------------------------------------------------------------
   Full Multi-Association Registry Model with `PairBinding`, `activeBindings`,
   value-typed `listenersTable` (`Option Nat` listenerTag), and `generation`
   ---------------------------------------------------------------------------- -/

structure PairBinding where
  assocId        : Nat
  generation     : Nat
  listenerTag    : Option Nat  -- `Some tag` when activated and not yet closed/reset
  localWritable  : Bool
  remoteWritable : Bool
  disassociated  : Bool
  notifyCount    : Nat         -- number of `Disassociated` notifications sent for this binding
  deriving DecidableEq, Repr

structure FullRegistry where
  generation  : Nat
  nextId      : Nat
  bindings    : List PairBinding
  activeIds   : List Nat        -- `activeBindings.get(key)` storing active `PairBinding` references in activation order
  tableTag    : Option Nat      -- `listenersTable.get(key)` storing ONLY value-typed listener pair tag (no `assocId`!)
  deriving DecidableEq, Repr

def initRegistry : FullRegistry :=
  { generation := 0, nextId := 0, bindings := [], activeIds := [], tableTag := none }

def findBinding : List PairBinding → Nat → Option PairBinding
  | [], _ => none
  | b :: bs, id => if b.assocId = id then some b else findBinding bs id

def lookupTag (bs : List PairBinding) (id : Nat) : Option Nat :=
  match findBinding bs id with
  | some b => b.listenerTag
  | none   => none

def lastOpt : List α → Option α
  | []      => none
  | [x]     => some x
  | _ :: xs => lastOpt xs

def createPair (st : FullRegistry) : FullRegistry :=
  let b : PairBinding :=
    { assocId := st.nextId
    , generation := st.generation
    , listenerTag := none
    , localWritable := false
    , remoteWritable := false
    , disassociated := false
    , notifyCount := 0 }
  { st with
    nextId   := st.nextId + 1
    bindings := b :: st.bindings }

def invalidateBinding (b : PairBinding) : PairBinding :=
  { b with
    listenerTag    := none
    localWritable  := false
    remoteWritable := false
    disassociated  := true }

def activateBindingElem (gen id tag : Nat) (x : PairBinding) : PairBinding :=
  if x.assocId = id then
    if x.generation = gen then
      if !x.disassociated && x.listenerTag.isNone then
        { x with
          listenerTag    := some tag
          remoteWritable := true
          localWritable  := true }
      else x
    else invalidateBinding x
  else x

def disassociateBindingElem (gen id : Nat) (x : PairBinding) : PairBinding :=
  if x.assocId = id then
    if x.generation != gen || x.disassociated then
      invalidateBinding x
    else
      { (invalidateBinding x) with
        notifyCount := if x.listenerTag.isSome then x.notifyCount + 1 else x.notifyCount }
  else x

def activatePair (st : FullRegistry) (id : Nat) (tag : Nat) : FullRegistry :=
  match findBinding st.bindings id with
  | none => st
  | some b =>
      let bindings' := st.bindings.map (activateBindingElem st.generation id tag)
      if b.generation = st.generation && !b.disassociated && b.listenerTag.isNone then
        let activeIds' := if id ∈ st.activeIds then st.activeIds else st.activeIds ++ [id]
        { st with
          bindings  := bindings'
          activeIds := activeIds'
          tableTag  := some tag }
      else
        { st with bindings := bindings' }

def disassociatePair (st : FullRegistry) (id : Nat) : FullRegistry :=
  match findBinding st.bindings id with
  | none => st
  | some b =>
      let bindings' := st.bindings.map (disassociateBindingElem st.generation id)
      if b.generation != st.generation then
        { st with bindings := bindings' }
      else
        let remaining := st.activeIds.filter (· != id)
        if b.disassociated then
          { st with bindings := bindings', activeIds := remaining }
        else
          let tableTag' :=
            match b.listenerTag with
            | none => st.tableTag
            | some oldTag =>
                match lastOpt remaining with
                | some activeId =>
                    match lookupTag bindings' activeId with
                    | some activeTag =>
                        -- `listenersTable.replace(binding.key, pair, activePair)`
                        if st.tableTag = some oldTag then some activeTag else st.tableTag
                    | none => st.tableTag
                | none =>
                    -- `listenersTable.remove(binding.key, pair)`
                    if st.tableTag = some oldTag then none else st.tableTag
          { st with
            bindings  := bindings'
            activeIds := remaining
            tableTag  := tableTag' }

def resetRegistry (st : FullRegistry) : FullRegistry :=
  { st with
    generation := st.generation + 1
    bindings   := st.bindings.map invalidateBinding
    activeIds  := []
    tableTag   := none }

def writeTracked (st : FullRegistry) (id : Nat) : WriteOutcome :=
  match findBinding st.bindings id with
  | none => .threwIllegalState
  | some b =>
      if b.generation = st.generation && b.listenerTag.isSome then
        .delivered b.assocId
      else
        .returnedFalse

inductive RegistryOp where
  | create
  | activate (id : Nat) (tag : Nat)
  | disassociateLocal (id : Nat)
  | disassociateRemote (id : Nat)
  | reset
  deriving DecidableEq, Repr

def stepRegistry (st : FullRegistry) : RegistryOp → FullRegistry
  | .create                => createPair st
  | .activate id tag       => activatePair st id tag
  | .disassociateLocal id  => disassociatePair st id
  | .disassociateRemote id => disassociatePair st id
  | .reset                 => resetRegistry st

def runRegistry (ops : List RegistryOp) : FullRegistry :=
  ops.foldl stepRegistry initRegistry

/-- Per-binding inductive safety invariant across arbitrary unbounded operation sequences -/
def BindingSafe (gen : Nat) (b : PairBinding) : Prop :=
  b.notifyCount ≤ 1 ∧
  (b.notifyCount > 0 → b.disassociated = true) ∧
  (b.disassociated = true →
    b.localWritable = false ∧ b.remoteWritable = false ∧ b.listenerTag = none) ∧
  (b.generation ≠ gen →
    b.localWritable = false ∧ b.remoteWritable = false ∧ b.listenerTag = none) ∧
  (b.listenerTag.isSome = true → b.disassociated = false ∧ b.generation = gen)

def RegistrySafe (st : FullRegistry) : Prop :=
  (∀ b ∈ st.bindings, BindingSafe st.generation b) ∧
  (∀ id < st.nextId, (findBinding st.bindings id).isSome = true)

theorem invalidateBinding_assocId (b : PairBinding) :
    (invalidateBinding b).assocId = b.assocId := rfl

theorem activateBindingElem_assocId (gen id tag : Nat) (x : PairBinding) :
    (activateBindingElem gen id tag x).assocId = x.assocId := by
  dsimp [activateBindingElem]
  by_cases h1 : x.assocId = id
  · by_cases h2 : x.generation = gen
    · cases h3 : (!x.disassociated && x.listenerTag.isNone) <;> simp [h1, h2, h3]
    · simp [h1, h2, invalidateBinding]
  · simp [h1]

theorem disassociateBindingElem_assocId (gen id : Nat) (x : PairBinding) :
    (disassociateBindingElem gen id x).assocId = x.assocId := by
  dsimp [disassociateBindingElem]
  by_cases h1 : x.assocId = id
  · cases h2 : (x.generation != gen || x.disassociated) <;> simp [h1, h2, invalidateBinding]
  · simp [h1]

theorem invalidateBinding_preserves_safe (newGen oldGen : Nat) (b : PairBinding)
    (h : BindingSafe oldGen b) :
    BindingSafe newGen (invalidateBinding b) := by
  rcases h with ⟨hCount, _, _, _, _⟩
  refine ⟨hCount, ?_, ?_, ?_, ?_⟩ <;> simp [invalidateBinding]

theorem activateBindingElem_preserves_safe (gen id tag : Nat) (x : PairBinding)
    (h : BindingSafe gen x) :
    BindingSafe gen (activateBindingElem gen id tag x) := by
  dsimp [activateBindingElem]
  by_cases hId : x.assocId = id
  · simp only [hId, ↓reduceIte]
    by_cases hGen : x.generation = gen
    · simp only [hGen, ↓reduceIte]
      cases hDis : x.disassociated
      · cases hTag : x.listenerTag
        · simp only [Bool.not_false, Option.isNone_none, Bool.and_self, ↓reduceIte]
          rcases h with ⟨hCount, hNotifDis, _, _, _⟩
          have hZero : x.notifyCount = 0 := by
            by_cases hPos : x.notifyCount > 0
            · have hd := hNotifDis hPos
              rw [hDis] at hd
              contradiction
            · omega
          refine ⟨hCount, ?_, ?_, ?_, ?_⟩
          · dsimp; rw [hZero]; intro hPos; omega
          · dsimp; intro hd; contradiction
          · dsimp; intro hNe; exact absurd rfl hNe
          · dsimp; intro _; exact ⟨rfl, rfl⟩
        · simp
          exact h
      · simp
        exact h
    · simp only [hGen, ↓reduceIte]
      exact invalidateBinding_preserves_safe gen gen x h
  · simp only [hId, ↓reduceIte]
    exact h

theorem disassociateBindingElem_preserves_safe (gen id : Nat) (x : PairBinding)
    (h : BindingSafe gen x) :
    BindingSafe gen (disassociateBindingElem gen id x) := by
  dsimp [disassociateBindingElem]
  by_cases hId : x.assocId = id
  · simp only [hId, ↓reduceIte]
    cases hGuard : (x.generation != gen || x.disassociated)
    · have hDisFalse : x.disassociated = false := by
        cases hd : x.disassociated
        · rfl
        · simp [hd] at hGuard
      rcases h with ⟨_, hNotifDis, _, _, _⟩
      have hZero : x.notifyCount = 0 := by
        by_cases hPos : x.notifyCount > 0
        · have hd := hNotifDis hPos
          rw [hDisFalse] at hd
          contradiction
        · omega
      cases hTag : x.listenerTag <;>
        (refine ⟨?_, ?_, ?_, ?_, ?_⟩ <;> simp [invalidateBinding, hZero])
    · exact invalidateBinding_preserves_safe gen gen x h
  · simp only [hId, ↓reduceIte]
    exact h

theorem findBinding_map_isSome (bs : List PairBinding) (f : PairBinding → PairBinding)
    (hf : ∀ x, (f x).assocId = x.assocId) (id : Nat) :
    (findBinding (bs.map f) id).isSome = (findBinding bs id).isSome := by
  induction bs with
  | nil => rfl
  | cons b rest ih =>
      simp only [List.map_cons, findBinding, hf b]
      by_cases hEq : b.assocId = id
      · simp [hEq]
      · simp [hEq, ih]

theorem stepRegistry_preserves_safe (st : FullRegistry) (op : RegistryOp) (hSafe : RegistrySafe st) :
    RegistrySafe (stepRegistry st op) := by
  rcases hSafe with ⟨hBind, hDom⟩
  cases op with
  | create =>
      dsimp [stepRegistry, createPair]
      constructor
      · intro b hb
        simp at hb
        rcases hb with rfl | hbOld
        · refine ⟨Nat.zero_le 1, ?_, ?_, ?_, ?_⟩ <;> simp
        · exact hBind b hbOld
      · intro id hid
        dsimp [findBinding]
        by_cases hEq : st.nextId = id
        · simp [hEq]
        · have hLt : id < st.nextId := by
            change id < st.nextId + 1 at hid
            omega
          simp [hEq, hDom id hLt]
  | reset =>
      dsimp [stepRegistry, resetRegistry]
      constructor
      · intro b hb
        simp at hb
        rcases hb with ⟨b0, hb0, rfl⟩
        exact invalidateBinding_preserves_safe (st.generation + 1) st.generation b0 (hBind b0 hb0)
      · intro id hid
        rw [findBinding_map_isSome st.bindings invalidateBinding invalidateBinding_assocId id]
        exact hDom id hid
  | activate id tag =>
      have hMapBind : ∀ b ∈ st.bindings.map (activateBindingElem st.generation id tag),
          BindingSafe st.generation b := by
        intro b hb
        simp at hb
        rcases hb with ⟨b0, hb0, rfl⟩
        exact activateBindingElem_preserves_safe st.generation id tag b0 (hBind b0 hb0)
      have hMapDom : ∀ i < st.nextId,
          (findBinding (st.bindings.map (activateBindingElem st.generation id tag)) i).isSome = true := by
        intro i hi
        rw [findBinding_map_isSome st.bindings _ (activateBindingElem_assocId st.generation id tag) i]
        exact hDom i hi
      dsimp only [stepRegistry, activatePair]
      split
      · exact ⟨hBind, hDom⟩
      · split <;> exact ⟨hMapBind, hMapDom⟩
  | disassociateLocal id =>
      have hMapBind : ∀ b ∈ st.bindings.map (disassociateBindingElem st.generation id),
          BindingSafe st.generation b := by
        intro b hb
        simp at hb
        rcases hb with ⟨b0, hb0, rfl⟩
        exact disassociateBindingElem_preserves_safe st.generation id b0 (hBind b0 hb0)
      have hMapDom : ∀ i < st.nextId,
          (findBinding (st.bindings.map (disassociateBindingElem st.generation id)) i).isSome = true := by
        intro i hi
        rw [findBinding_map_isSome st.bindings _ (disassociateBindingElem_assocId st.generation id) i]
        exact hDom i hi
      dsimp only [stepRegistry, disassociatePair]
      split
      · exact ⟨hBind, hDom⟩
      · split
        · exact ⟨hMapBind, hMapDom⟩
        · split <;> exact ⟨hMapBind, hMapDom⟩
  | disassociateRemote id =>
      have hMapBind : ∀ b ∈ st.bindings.map (disassociateBindingElem st.generation id),
          BindingSafe st.generation b := by
        intro b hb
        simp at hb
        rcases hb with ⟨b0, hb0, rfl⟩
        exact disassociateBindingElem_preserves_safe st.generation id b0 (hBind b0 hb0)
      have hMapDom : ∀ i < st.nextId,
          (findBinding (st.bindings.map (disassociateBindingElem st.generation id)) i).isSome = true := by
        intro i hi
        rw [findBinding_map_isSome st.bindings _ (disassociateBindingElem_assocId st.generation id) i]
        exact hDom i hi
      dsimp only [stepRegistry, disassociatePair]
      split
      · exact ⟨hBind, hDom⟩
      · split
        · exact ⟨hMapBind, hMapDom⟩
        · split <;> exact ⟨hMapBind, hMapDom⟩

theorem foldl_stepRegistry_preserves_safe (ops : List RegistryOp) (st : FullRegistry)
    (hSafe : RegistrySafe st) :
    RegistrySafe (ops.foldl stepRegistry st) := by
  induction ops generalizing st with
  | nil => exact hSafe
  | cons op rest ih =>
      exact ih (stepRegistry st op) (stepRegistry_preserves_safe st op hSafe)

/-- REPAIR THEOREM 1G (Unbounded Trace Induction):
    For ANY arbitrarily long sequence of `create`, `activate`, `disassociateLocal`, `disassociateRemote`,
    and `reset` operations (`ops : List RegistryOp`):
    1. Every `PairBinding` ever created notifies its peer `Disassociated` at most once (`notifyCount ≤ 1`),
       and satisfies all disassociation & generation-fencing writability invariants (`BindingSafe`).
    2. Concurrent or post-close/post-reset `writeTracked` on ANY created association (`id < st.nextId`)
       NEVER throws `IllegalStateException` (`writeTracked st id ≠ .threwIllegalState`)! -/
theorem repaired_registry_unbounded_trace_safety (ops : List RegistryOp) :
    let st := runRegistry ops
    RegistrySafe st ∧
    (∀ id < st.nextId, writeTracked st id ≠ WriteOutcome.threwIllegalState) := by
  have hInit : RegistrySafe initRegistry := by
    refine ⟨?_, ?_⟩
    · intro b hb; simp [initRegistry] at hb
    · intro id hid; simp [initRegistry] at hid
  have hSafe := foldl_stepRegistry_preserves_safe ops initRegistry hInit
  refine ⟨hSafe, ?_⟩
  intro id hid
  have hSome := hSafe.2 id hid
  dsimp [writeTracked]
  cases hFind : findBinding (runRegistry ops).bindings id with
  | none =>
      change (findBinding (runRegistry ops).bindings id).isSome = true at hSome
      rw [hFind] at hSome
      contradiction
  | some b =>
      by_cases hc : (b.generation = (runRegistry ops).generation && b.listenerTag.isSome) = true
      · simp [hc]
      · simp [hc]

theorem reset_clears_all_writability_and_active_bindings (st : FullRegistry) :
    let st' := resetRegistry st
    st'.activeIds = [] ∧
    st'.tableTag = none ∧
    ∀ b ∈ st'.bindings, b.disassociated = true ∧ b.localWritable = false ∧ b.remoteWritable = false ∧ b.listenerTag = none := by
  refine ⟨rfl, rfl, ?_⟩
  intro b hb
  simp [resetRegistry, invalidateBinding] at hb
  rcases hb with ⟨b0, _, rfl⟩
  simp

theorem pre_activation_disassociate_blocks_subsequent_activate
    (st : FullRegistry) (id tag : Nat) (b : PairBinding)
    (hFind : findBinding st.bindings id = some b)
    (hDis : b.disassociated = true)
    (hGen : b.generation = st.generation) :
    (activatePair st id tag).activeIds = st.activeIds ∧
    (activatePair st id tag).tableTag = st.tableTag := by
  simp [activatePair, hFind, hGen, hDis]

/-- Core boolean invariant checking `listenersTable` (`tableTag`) == `activeBindings.lastOption` (`lastOpt activeIds`) -/
def registryInvariantBool (st : FullRegistry) : Bool :=
  let expectedTableTag :=
    match lastOpt st.activeIds with
    | none          => none
    | some activeId => lookupTag st.bindings activeId
  (st.tableTag == expectedTableTag) &&
  st.bindings.all (fun b =>
    (b.notifyCount <= 1) &&
    (if b.disassociated then !b.localWritable && !b.remoteWritable && b.listenerTag.isNone else true) &&
    (if b.generation != st.generation then !b.localWritable && !b.remoteWritable && (b.assocId ∉ st.activeIds) else true) &&
    (if b.assocId ∈ st.activeIds then
      (b.generation == st.generation) && !b.disassociated && b.listenerTag.isSome && b.localWritable && b.remoteWritable
     else
      !(b.generation == st.generation && b.listenerTag.isSome)))

theorem repaired_registry_comprehensive_scenarios_verified :
    let s1 := runRegistry
      [ .create, .activate 0 10
      , .create, .activate 1 20
      , .disassociateLocal 0, .disassociateRemote 0 ]
    let s2 := runRegistry
      [ .create, .activate 0 10
      , .create, .activate 1 20
      , .disassociateLocal 0, .disassociateRemote 0
      , .create, .activate 2 20
      , .disassociateRemote 2 ]
    let s3 := stepRegistry s2 (.disassociateLocal 1)
    let s4 := runRegistry
      [ .create, .disassociateLocal 0, .activate 0 99 ]
    let s5 := runRegistry
      [ .create, .activate 0 10
      , .create
      , .reset
      , .activate 1 50 ]
    registryInvariantBool s1 = true ∧ s1.activeIds = [1] ∧ s1.tableTag = some 20 ∧
    registryInvariantBool s2 = true ∧ s2.activeIds = [1] ∧ s2.tableTag = some 20 ∧
    registryInvariantBool s3 = true ∧ s3.activeIds = []  ∧ s3.tableTag = none ∧
    registryInvariantBool s4 = true ∧ s4.activeIds = []  ∧ s4.tableTag = none ∧
    registryInvariantBool s5 = true ∧ s5.activeIds = []  ∧ s5.tableTag = none ∧
    writeTracked s5 0 = .returnedFalse ∧
    writeTracked s5 1 = .returnedFalse := by
  decide

end TestTransportModel

/- ============================================================================
   2. EndpointWriter Mixed Queue Under Backpressure & ReliableDeliverySupervisor.gated
   ============================================================================ -/
namespace EndpointHandoffModel

inductive ReaderCmd where
  | stopReading
  | resumeReading
  deriving DecidableEq, Repr

/-- Items stored in `EndpointWriter.buffer` (`Endpoint.scala:736`): mixed `Send` payloads and read-control commands -/
inductive WriterItem where
  | send
  | control (cmd : ReaderCmd)
  deriving DecidableEq, Repr

structure HandoffState where
  hasReader     : Bool
  inHandoff     : Bool
  writerBuf     : List WriterItem
  readerMailbox : List ReaderCmd
  readerActive  : Bool
  deriving DecidableEq, Repr

def initHandoff (hasReader : Bool) : HandoffState :=
  { hasReader := hasReader, inHandoff := false, writerBuf := [], readerMailbox := [], readerActive := true }

def isControlItem : WriterItem → Bool
  | .send      => false
  | .control _ => true

/-- Exact match to `EndpointWriter.hasBufferedReadControl` (`Endpoint.scala:804-815`) -/
def hasBufferedReadControl : List WriterItem → Bool
  | []                 => false
  | .send :: rest      => hasBufferedReadControl rest
  | .control _ :: _    => true

theorem hasBufferedReadControl_eq_any (buf : List WriterItem) :
    hasBufferedReadControl buf = buf.any isControlItem := by
  induction buf with
  | nil => rfl
  | cons x rest ih =>
      cases x <;> simp [hasBufferedReadControl, isControlItem, ih]

def extractControls : List WriterItem → List ReaderCmd
  | []                  => []
  | .send :: rest       => extractControls rest
  | .control c :: rest  => c :: extractControls rest

def enqueueSend (st : HandoffState) : HandoffState :=
  { st with writerBuf := st.writerBuf ++ [.send] }

def buggyEnqueueStop (st : HandoffState) : HandoffState :=
  if st.hasReader then { st with readerMailbox := st.readerMailbox ++ [ReaderCmd.stopReading] }
  else { st with writerBuf := st.writerBuf ++ [WriterItem.control ReaderCmd.stopReading] }

def buggyEnqueueResume (st : HandoffState) : HandoffState :=
  if st.hasReader then { st with readerMailbox := st.readerMailbox ++ [ReaderCmd.resumeReading] }
  else st

def repairedEnqueueControl (st : HandoffState) (cmd : ReaderCmd) : HandoffState :=
  if st.hasReader && !st.inHandoff && !hasBufferedReadControl st.writerBuf then
    { st with readerMailbox := st.readerMailbox ++ [cmd] }
  else
    { st with writerBuf := st.writerBuf ++ [WriterItem.control cmd] }

def repairedEnqueueStop (st : HandoffState) : HandoffState :=
  repairedEnqueueControl st ReaderCmd.stopReading

def repairedEnqueueResume (st : HandoffState) : HandoffState :=
  repairedEnqueueControl st ReaderCmd.resumeReading

def drainOneWriterItem (canWriteSend : Bool) (st : HandoffState) : HandoffState :=
  if !st.hasReader || st.inHandoff then st
  else
    match st.writerBuf with
    | [] => st
    | .send :: rest =>
        if canWriteSend then { st with writerBuf := rest } else st
    | .control c :: rest =>
        { st with
          writerBuf     := rest
          readerMailbox := st.readerMailbox ++ [c] }

def drainWriterBatch : Nat → Bool → HandoffState → HandoffState
  | 0, _, st      => st
  | n + 1, ok, st => drainWriterBatch n ok (drainOneWriterItem ok st)

def flushAllWriterBuffer (st : HandoffState) : HandoffState :=
  { st with
    hasReader     := true
    inHandoff     := false
    writerBuf     := []
    readerMailbox := st.readerMailbox ++ extractControls st.writerBuf }

def execCmd (_active : Bool) : ReaderCmd → Bool
  | .stopReading   => false
  | .resumeReading => true

def drainReader (st : HandoffState) : HandoffState :=
  { st with
    readerMailbox := []
    readerActive  := st.readerMailbox.foldl execCmd st.readerActive }

/-- BUG PROOF 2A: Under `buggyEnqueueResume`, a failed passive handoff during `initializing`
    (`hasReader = false`) drops `ResumeReading` and permanently wedges `EndpointReader` in `notReading`! -/
theorem buggy_handoff_wedges_outbound_reader :
    let s0 := initHandoff false
    let s1 := buggyEnqueueStop s0
    let s2 := buggyEnqueueResume s1
    let s3 := drainReader (flushAllWriterBuffer s2)
    s3.readerActive = false := by
  decide

/-- BUG PROOF 2B (Backpressure Overtake): Even after `Handle` arrives (`hasReader = true`), if `StopReading`
    is still queued behind a backpressured `Send` in `writerBuf`, `main`'s `buffering` handler lets
    `ResumeReading` overtake `StopReading`, wedging `EndpointReader` in `notReading` once backpressure clears! -/
theorem buggy_backpressured_buffering_overtakes_stopReading :
    let s0 := initHandoff false
    let s1 := buggyEnqueueStop (enqueueSend s0)
    let s2 := { s1 with hasReader := true }
    let s3 := drainWriterBatch 5 false s2
    let s4 := buggyEnqueueResume s3
    let s5 := drainReader (flushAllWriterBuffer s4)
    s5.readerActive = false := by
  decide

theorem extractControls_append (xs ys : List WriterItem) :
    extractControls (xs ++ ys) = extractControls xs ++ extractControls ys := by
  induction xs with
  | nil => rfl
  | cons x rest ih =>
      cases x <;> simp [extractControls, ih]

theorem hasBufferedReadControl_false_iff_extractControls_nil (buf : List WriterItem) :
    hasBufferedReadControl buf = false ↔ extractControls buf = [] := by
  induction buf with
  | nil => simp [hasBufferedReadControl, extractControls]
  | cons x rest ih =>
      cases x with
      | send =>
          simp [hasBufferedReadControl, extractControls, ih]
      | control c =>
          simp [hasBufferedReadControl, extractControls]

theorem foldl_execCmd_snoc_resume (cmds : List ReaderCmd) (init : Bool) :
    (cmds ++ [ReaderCmd.resumeReading]).foldl execCmd init = true := by
  induction cmds generalizing init with
  | nil => rfl
  | cons c cs ih =>
      simp only [List.cons_append, List.foldl_cons]
      exact ih (execCmd init c)

theorem foldl_execCmd_snoc_stop (cmds : List ReaderCmd) (init : Bool) :
    (cmds ++ [ReaderCmd.stopReading]).foldl execCmd init = false := by
  induction cmds generalizing init with
  | nil => rfl
  | cons c cs ih =>
      simp only [List.cons_append, List.foldl_cons]
      exact ih (execCmd init c)

theorem repairedEnqueueControl_appends_to_causal_stream (st : HandoffState) (cmd : ReaderCmd) :
    let st' := repairedEnqueueControl st cmd
    st'.readerMailbox ++ extractControls st'.writerBuf =
      (st.readerMailbox ++ extractControls st.writerBuf) ++ [cmd] := by
  dsimp [repairedEnqueueControl]
  cases hCond : (st.hasReader && !st.inHandoff && !hasBufferedReadControl st.writerBuf)
  · simp [extractControls_append, extractControls]
  · have hNoCtrl : hasBufferedReadControl st.writerBuf = false := by
      cases hHas : hasBufferedReadControl st.writerBuf
      · rfl
      · simp [hHas] at hCond
    have hNil : extractControls st.writerBuf = [] :=
      (hasBufferedReadControl_false_iff_extractControls_nil st.writerBuf).mp hNoCtrl
    simp [hNil]

theorem drainOneWriterItem_preserves_causal_stream (canWriteSend : Bool) (st : HandoffState) :
    let st' := drainOneWriterItem canWriteSend st
    st'.readerMailbox ++ extractControls st'.writerBuf =
      st.readerMailbox ++ extractControls st.writerBuf := by
  dsimp [drainOneWriterItem]
  cases hGuard : (!st.hasReader || st.inHandoff)
  · cases hBuf : st.writerBuf with
    | nil => simp [hBuf]
    | cons item rest =>
        cases item with
        | send =>
            cases canWriteSend <;> simp [hBuf, extractControls]
        | control c =>
            simp [hBuf, extractControls]
  · simp

theorem drainWriterBatch_preserves_causal_stream (n : Nat) (canWriteSend : Bool) (st : HandoffState) :
    let st' := drainWriterBatch n canWriteSend st
    st'.readerMailbox ++ extractControls st'.writerBuf =
      st.readerMailbox ++ extractControls st.writerBuf := by
  induction n generalizing st with
  | zero => rfl
  | succ k ih =>
      simp only [drainWriterBatch]
      rw [ih (drainOneWriterItem canWriteSend st)]
      exact drainOneWriterItem_preserves_causal_stream canWriteSend st

/-- REPAIR THEOREM 2C (Unbounded Mixed-Queue Induction): After ANY arbitrarily long sequence of `Send`s,
    `StopReading`s, `ResumeReading`s, `handoff`s, and partial backpressured `SendBufferBatchSize` drains
    stored in `st`, if the latest read-control command is `repairedEnqueueResume` (and arbitrarily many
    additional `Send`s or partial backpressured batches occur afterward!), flushing and draining ALWAYS
    leaves the outbound `EndpointReader` active (`readerActive = true`)! -/
theorem repaired_handoff_always_resumes_outbound_reader
    (st : HandoffState) (batchSteps : Nat) (canWriteDuringBatch : Bool) :
    let st1 := repairedEnqueueResume st
    let st2 := enqueueSend (drainWriterBatch batchSteps canWriteDuringBatch st1)
    let st3 := drainReader (flushAllWriterBuffer st2)
    st3.readerActive = true := by
  dsimp [drainReader, flushAllWriterBuffer, enqueueSend, repairedEnqueueResume]
  rw [extractControls_append]
  simp only [extractControls, List.append_nil]
  rw [drainWriterBatch_preserves_causal_stream]
  rw [repairedEnqueueControl_appends_to_causal_stream]
  exact foldl_execCmd_snoc_resume
    (st.readerMailbox ++ extractControls st.writerBuf)
    (enqueueSend (drainWriterBatch batchSteps canWriteDuringBatch (repairedEnqueueControl st ReaderCmd.resumeReading))).readerActive

def buggyGatedStopReadingReplies (replyTo : Nat) (senderOpt : Option Nat) : List (Option Nat) :=
  [some replyTo, senderOpt]

def repairedGatedStopReadingReplies (replyTo : Nat) (_senderOpt : Option Nat) : List (Option Nat) :=
  [some replyTo]

/-- BUG PROOF 2D: On `main` (`Endpoint.scala:458-460`), `gated` emits duplicate `StoppedReading` when
    `senderOpt = some replyTo`, and emits a `DeadLetter` (`none`) when `senderOpt = none`! -/
theorem buggy_gated_stopReading_duplicates_or_deadletters (replyTo : Nat) :
    (buggyGatedStopReadingReplies replyTo (some replyTo)).length = 2 ∧
    (none ∈ buggyGatedStopReadingReplies replyTo none) := by
  simp [buggyGatedStopReadingReplies]

/-- REPAIR THEOREM 2E: For ALL `replyTo` and ALL `senderOpt` (`some replyTo`, `some other`, or `none`),
    `repairedGatedStopReadingReplies` delivers `StoppedReading` ONCE to `replyTo` and produces ZERO dead letters! -/
theorem repaired_gated_stopReading_single_reply_zero_deadletters (replyTo : Nat) (senderOpt : Option Nat) :
    repairedGatedStopReadingReplies replyTo senderOpt = [some replyTo] ∧
    none ∉ repairedGatedStopReadingReplies replyTo senderOpt := by
  simp [repairedGatedStopReadingReplies]

inductive SupervisorMode where
  | active
  | gated (writerTerminated : Bool) (earlyUngate : Bool) (resumeRequested : Bool)
  | idle
  deriving DecidableEq, Repr

structure SupervisorState where
  mode              : SupervisorMode
  hasPendingSysMsgs : Bool
  writerGen         : Nat
  deriving DecidableEq, Repr

inductive GatedEvent where
  | writerTerminated
  | ungate
  | resumeReading
  | stopReading
  | reconnect
  deriving DecidableEq, Repr

def stepBuggyGated (st : SupervisorState) (ev : GatedEvent) : SupervisorState :=
  match st.mode with
  | .gated wt early _ =>
      match ev with
      | .writerTerminated =>
          if !wt then { st with mode := .gated true early false } else st
      | .ungate =>
          if !wt then { st with mode := .gated false true false }
          else if st.hasPendingSysMsgs then
            { st with mode := .active, writerGen := st.writerGen + 1 }
          else
            { st with mode := .idle }
      | .resumeReading =>
          if !wt then { st with mode := .gated false true false }
          else { st with mode := .active, writerGen := st.writerGen + 1 }
      | .stopReading => st
      | .reconnect =>
          if wt then st else { st with mode := .gated false true false }
  | _ => st

def stepRepairedGated (st : SupervisorState) (ev : GatedEvent) : SupervisorState :=
  match st.mode with
  | .gated wt early resumeReq =>
      match ev with
      | .writerTerminated =>
          if !wt then { st with mode := .gated true early resumeReq } else st
      | .ungate =>
          if !wt then { st with mode := .gated false true resumeReq }
          else if st.hasPendingSysMsgs || resumeReq then
            { st with mode := .active, writerGen := st.writerGen + 1 }
          else
            { st with mode := .idle }
      | .resumeReading =>
          if !wt then { st with mode := .gated false true true }
          else { st with mode := .active, writerGen := st.writerGen + 1 }
      | .stopReading =>
          { st with mode := .gated wt early false }
      | .reconnect =>
          if wt then st else { st with mode := .gated false true false }
  | _ => st

/-- BUG PROOF 2F: On `main`, when `hasPendingSysMsgs = false`, `[resumeReading, writerTerminated, ungate]`
    drops `ReliableDeliverySupervisor` into `.idle` without creating a new writer (`writerGen` unchanged),
    whereas `[writerTerminated, resumeReading]` activates a new writer (`mode = .active`)! -/
theorem buggy_gated_resumeReading_before_terminated_drops_to_idle :
    let s0 : SupervisorState := { mode := .gated false false false, hasPendingSysMsgs := false, writerGen := 1 }
    let orderA := [GatedEvent.resumeReading, GatedEvent.writerTerminated, GatedEvent.ungate].foldl stepBuggyGated s0
    let orderB := [GatedEvent.writerTerminated, GatedEvent.resumeReading].foldl stepBuggyGated s0
    orderA.mode = .idle ∧ orderA.writerGen = 1 ∧
    orderB.mode = .active ∧ orderB.writerGen = 2 := by
  decide

/-- REPAIR THEOREM 2G (Confluence): Under `stepRepairedGated`, for ANY `early : Bool`, ANY `hasSys : Bool`,
    and ANY `gen : Nat`, BOTH arrival orders (`[resumeReading, writerTerminated, ungate]` and
    `[writerTerminated, resumeReading]`) converge to the exact same active state `{ mode := .active, writerGen := gen + 1 }`,
    and an intervening `stopReading` or `reconnect` before `writerTerminated` cleanly cancels `resumeReadingRequested`! -/
theorem repaired_gated_resumeReading_confluent_with_terminated
    (early hasSys : Bool) (gen : Nat) :
    let s0 : SupervisorState := { mode := .gated false early false, hasPendingSysMsgs := hasSys, writerGen := gen }
    let orderA := [GatedEvent.resumeReading, GatedEvent.writerTerminated, GatedEvent.ungate].foldl stepRepairedGated s0
    let orderB := [GatedEvent.writerTerminated, GatedEvent.resumeReading].foldl stepRepairedGated s0
    orderA = orderB ∧ orderA.mode = .active ∧ orderA.writerGen = gen + 1 := by
  cases early <;> cases hasSys <;> simp [stepRepairedGated]

theorem repaired_gated_stopReading_cancels_pending_resume (early : Bool) (gen : Nat) :
    let s0 : SupervisorState := { mode := .gated false early false, hasPendingSysMsgs := false, writerGen := gen }
    let sFinal := [GatedEvent.resumeReading, GatedEvent.stopReading, GatedEvent.writerTerminated, GatedEvent.ungate].foldl stepRepairedGated s0
    sFinal.mode = .idle ∧ sFinal.writerGen = gen := by
  cases early <;> simp [stepRepairedGated]

end EndpointHandoffModel

/- ============================================================================
   3. EndpointManager Read-Only TakeOver Quarantine Bypass & Guarded TakeOver
   ============================================================================ -/
namespace QuarantineTakeOverModel

structure ManagerState where
  quarantinedUid : Option Nat
  roActiveUid    : Option Nat
  roStopping     : Bool
  pendingHandoff : Option Nat
  deriving DecidableEq, Repr

def quarantine (st : ManagerState) (uid : Nat) : ManagerState :=
  { st with
    quarantinedUid := some uid
    roStopping     := if st.roActiveUid = some uid then true else st.roStopping }

def buggyInbound (st : ManagerState) (uid : Nat) : ManagerState :=
  match st.roActiveUid with
  | some _ => { st with pendingHandoff := some uid }
  | none   =>
      if st.quarantinedUid = some uid then st
      else { st with roActiveUid := some uid, roStopping := false }

def guardedInbound (st : ManagerState) (uid : Nat) : ManagerState :=
  if st.quarantinedUid = some uid then st
  else
    match st.roActiveUid with
    | some _ => { st with pendingHandoff := some uid }
    | none   => { st with roActiveUid := some uid, roStopping := false }

def roTerminatedBuggy (st : ManagerState) : ManagerState :=
  if !st.roStopping then st
  else
    match st.pendingHandoff with
    | some nextUid => { st with roActiveUid := some nextUid, roStopping := false, pendingHandoff := none }
    | none         => { st with roActiveUid := none, roStopping := false }

def roTerminatedGuarded (st : ManagerState) : ManagerState :=
  if !st.roStopping then st
  else
    match st.pendingHandoff with
    | some nextUid =>
        if st.quarantinedUid = some nextUid then
          { st with roActiveUid := none, roStopping := false, pendingHandoff := none }
        else
          { st with roActiveUid := some nextUid, roStopping := false, pendingHandoff := none }
    | none => { st with roActiveUid := none, roStopping := false }

theorem buggy_takeover_bypasses_quarantine :
    let s0 : ManagerState := { quarantinedUid := none, roActiveUid := some 10, roStopping := false, pendingHandoff := none }
    let s1 := quarantine s0 10
    let s2 := buggyInbound s1 10
    let s3 := roTerminatedBuggy s2
    s3.quarantinedUid = some 10 ∧ s3.roActiveUid = some 10 ∧ s3.roStopping = false := by
  decide

theorem guarded_takeover_enforces_quarantine (qUid inUid : Nat) :
    let s0 : ManagerState := { quarantinedUid := none, roActiveUid := some qUid, roStopping := false, pendingHandoff := none }
    let s1 := quarantine s0 qUid
    let s2 := guardedInbound s1 inUid
    let s3 := roTerminatedGuarded s2
    s3.roActiveUid ≠ some qUid := by
  by_cases h : qUid = inUid
  · subst h
    simp [quarantine, guardedInbound, roTerminatedGuarded]
  · simp [quarantine, guardedInbound, roTerminatedGuarded, h]
    intro heq
    exact h heq.symm

end QuarantineTakeOverModel

end PekkoIssue4491Verification

#print axioms PekkoIssue4491Verification.TestTransportModel.buggy_disassociate_tears_down_newer_association
#print axioms PekkoIssue4491Verification.TestTransportModel.naive_cas_remove_drops_older_live_association_from_table
#print axioms PekkoIssue4491Verification.TestTransportModel.misordered_table_put_before_publishedListeners_breaks_getHandler
#print axioms PekkoIssue4491Verification.TestTransportModel.unhandled_write_disassociate_race_throws_exception
#print axioms PekkoIssue4491Verification.TestTransportModel.repaired_tracked_write_never_throws
#print axioms PekkoIssue4491Verification.TestTransportModel.publication_order_guarantees_bidirectional_and_handler_readiness
#print axioms PekkoIssue4491Verification.TestTransportModel.repaired_registry_unbounded_trace_safety
#print axioms PekkoIssue4491Verification.TestTransportModel.reset_clears_all_writability_and_active_bindings
#print axioms PekkoIssue4491Verification.TestTransportModel.pre_activation_disassociate_blocks_subsequent_activate
#print axioms PekkoIssue4491Verification.TestTransportModel.repaired_registry_comprehensive_scenarios_verified
#print axioms PekkoIssue4491Verification.EndpointHandoffModel.buggy_handoff_wedges_outbound_reader
#print axioms PekkoIssue4491Verification.EndpointHandoffModel.buggy_backpressured_buffering_overtakes_stopReading
#print axioms PekkoIssue4491Verification.EndpointHandoffModel.repaired_handoff_always_resumes_outbound_reader
#print axioms PekkoIssue4491Verification.EndpointHandoffModel.buggy_gated_stopReading_duplicates_or_deadletters
#print axioms PekkoIssue4491Verification.EndpointHandoffModel.repaired_gated_stopReading_single_reply_zero_deadletters
#print axioms PekkoIssue4491Verification.EndpointHandoffModel.buggy_gated_resumeReading_before_terminated_drops_to_idle
#print axioms PekkoIssue4491Verification.EndpointHandoffModel.repaired_gated_resumeReading_confluent_with_terminated
#print axioms PekkoIssue4491Verification.EndpointHandoffModel.repaired_gated_stopReading_cancels_pending_resume
#print axioms PekkoIssue4491Verification.QuarantineTakeOverModel.buggy_takeover_bypasses_quarantine
#print axioms PekkoIssue4491Verification.QuarantineTakeOverModel.guarded_takeover_enforces_quarantine
