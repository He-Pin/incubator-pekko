/-
  Formal Verification of Apache Pekko Issue #4494:
  1. PR #4495: `EndpointManager` & `EndpointRegistry` read-only `TakeOver` quarantine enforcement,
     consistent `registerWritableEndpointRefuseUid` stale-UID fencing, balanced `AssociatedEvent` /
     `DisassociatedEvent` lifecycle, unknown-UID `Quarantine(None)` gating safety, and actor-identity
     guarded `unregisterEndpoint` against late `Terminated` eviction (`Remoting.scala`).
  2. Split-out PR: `EndpointWriter` deferred `TookOver`, bounded `HandoffTimeout` (`context.stop`),
     `reader.isEmpty` fast-path, and `FlushAndStop` drain during `handoff` (`Endpoint.scala`).

  Mechanized in Lean 4.15.0 (zero `sorry` / custom axioms, `-DwarningAsError=true`).
-/

namespace PekkoIssue4494Verification

/- ============================================================================
   1. EndpointRegistry Actor-Identity Guarded Unregister Model
   ============================================================================ -/
namespace RegistryLateTerminatedModel

structure RegState where
  writableSlot : Option (Nat × Option Nat) -- (actorId, uidOpt)
  writableMap  : List Nat                  -- actorIds currently in writableToAddress
  roSlot       : Option (Nat × Nat)        -- (actorId, uid)
  roMap        : List Nat                  -- actorIds currently in readonlyToAddress
  tombstone    : Bool
  deriving DecidableEq, Repr

/-- Buggy `main` `unregisterEndpoint(actorId)`:
    When `actorId ∈ writableMap` and `!tombstone`, unconditionally clears `writableSlot := none`,
    even if `writableSlot` already holds a NEWER `Pass(newActorId, _)`! -/
def buggyUnregisterWritable (st : RegState) (actorId : Nat) : RegState :=
  if st.writableMap.contains actorId then
    { st with
      writableSlot := if st.tombstone then st.writableSlot else none
      writableMap  := st.writableMap.erase actorId }
  else st

/-- Repaired `unregisterEndpoint(actorId)`:
    Only clears `writableSlot` when `writableSlot` still points to `actorId`! -/
def repairedUnregisterWritable (st : RegState) (actorId : Nat) : RegState :=
  if st.writableMap.contains actorId then
    let nextSlot :=
      match st.writableSlot with
      | some (curId, uidOpt) => if curId == actorId then none else some (curId, uidOpt)
      | none => none
    { st with
      writableSlot := nextSlot
      writableMap  := st.writableMap.erase actorId }
  else st

/-- Repaired `unregisterEndpoint(actorId)` for read-only endpoints:
    Only clears `roSlot` when `roSlot` still points to `actorId`! -/
def repairedUnregisterRo (st : RegState) (actorId : Nat) : RegState :=
  if st.roMap.contains actorId then
    let nextSlot :=
      match st.roSlot with
      | some (curId, uid) => if curId == actorId then none else some (curId, uid)
      | none => none
    { st with
      roSlot := nextSlot
      roMap  := st.roMap.erase actorId }
  else st

/-- COUNTEREXAMPLE: On `main`, `hopeless`/`GotUid` marks address quarantined (leaving `actorId = 1` in
    `writableToAddress`), a new `Send` registers `actorId = 2` (`tombstone = false`), and late
    `Terminated(1)` calls `unregisterEndpoint(1)` -> EVICTS live `actorId = 2`! -/
theorem buggy_late_terminated_evicts_replacement_writable :
    let stAfterReplacement : RegState :=
      { writableSlot := some (2, some 22)
        writableMap  := [2, 1]
        roSlot       := none
        roMap        := []
        tombstone    := false }
    (buggyUnregisterWritable stAfterReplacement 1).writableSlot = none := by
  decide

/-- REPAIR THEOREM 1A: For ANY `oldId ≠ newId`, late `repairedUnregisterWritable` for `oldId`
    NEVER evicts `writableSlot = some (newId, uidOpt)`! -/
theorem repaired_late_terminated_preserves_replacement_writable
    (st : RegState) (oldId newId : Nat) (uidOpt : Option Nat)
    (hSlot : st.writableSlot = some (newId, uidOpt))
    (hNe : newId ≠ oldId) :
    (repairedUnregisterWritable st oldId).writableSlot = some (newId, uidOpt) := by
  dsimp [repairedUnregisterWritable]
  by_cases hm : st.writableMap.contains oldId = true
  · simp only [hm, ↓reduceIte, hSlot]
    have hBeq : (newId == oldId) = false := beq_false_of_ne hNe
    simp [hBeq]
  · have hmf : st.writableMap.contains oldId = false := Bool.eq_false_iff.mpr hm
    simp only [hmf, Bool.false_eq_true, ↓reduceIte, hSlot]

/-- REPAIR THEOREM 1B: For ANY `oldId ≠ newId`, late `repairedUnregisterRo` for `oldId`
    NEVER evicts `roSlot = some (newId, uid)`! -/
theorem repaired_late_terminated_preserves_replacement_ro
    (st : RegState) (oldId newId uid : Nat)
    (hSlot : st.roSlot = some (newId, uid))
    (hNe : newId ≠ oldId) :
    (repairedUnregisterRo st oldId).roSlot = some (newId, uid) := by
  dsimp [repairedUnregisterRo]
  by_cases hm : st.roMap.contains oldId = true
  · simp only [hm, ↓reduceIte, hSlot]
    have hBeq : (newId == oldId) = false := beq_false_of_ne hNe
    simp [hBeq]
  · have hmf : st.roMap.contains oldId = false := Bool.eq_false_iff.mpr hm
    simp only [hmf, Bool.false_eq_true, ↓reduceIte, hSlot]

end RegistryLateTerminatedModel

/- ============================================================================
   2. EndpointManager Quarantine, Stale-UID Fencing & Lifecycle Balance Model
   ============================================================================ -/
namespace ManagerTakeOverModel

structure ManagerState where
  refused       : List Nat
  writableUid   : Option Nat
  roUid         : Option Nat
  roStopping    : Bool
  roDispOwner   : Option Nat
  pendingUid    : Option Nat
  pendingDisp   : Option Nat
  netInboundEvs : Int        -- AssociatedEvent(inbound=true) minus DisassociatedEvent(inbound=true)
  falseQSignal  : Bool       -- true iff Quarantine(None) falsely sent Disassociate(Quarantined)
  deriving DecidableEq, Repr

inductive Event where
  | quarantineKnown (uid : Nat)
  | quarantineUnknown
  | inboundConnect (uid : Nat)
  | completeTakeOver
  | roTerminated
  deriving DecidableEq, Repr

def isQuarantined (st : ManagerState) (u : Nat) : Bool :=
  st.refused.contains u

def addRefused (qs : List Nat) (u : Nat) : List Nat :=
  if qs.contains u then qs else u :: qs

theorem mem_addRefused (qs : List Nat) (a x : Nat) :
    x ∈ addRefused qs a ↔ (x = a ∨ x ∈ qs) := by
  dsimp [addRefused]
  by_cases h : qs.contains a = true
  · simp only [h, ↓reduceIte]
    have ha : a ∈ qs := List.mem_of_elem_eq_true h
    constructor
    · intro hx; exact Or.inr hx
    · intro hOr; cases hOr with
      | inl hEq => subst hEq; exact ha
      | inr hx  => exact hx
  · have hf : qs.contains a = false := Bool.eq_false_iff.mpr h
    rw [hf]
    simp

/-- Repaired `#4494` / PR `#4495` `EndpointManager` transition (`Remoting.scala`). -/
def stepRepaired (st : ManagerState) (ev : Event) : ManagerState :=
  match ev with
  | Event.quarantineKnown u =>
      let dropRo := st.roUid == some u
      let dropPending := dropRo || (st.pendingUid == some u)
      { refused       := addRefused st.refused u
        writableUid   := if st.writableUid == some u then none else st.writableUid
        roUid         := if dropRo then none else st.roUid
        roStopping    := if dropRo then false else st.roStopping
        roDispOwner   := if dropRo then none else st.roDispOwner
        pendingUid    := if dropPending then none else st.pendingUid
        pendingDisp   := if dropPending then none else st.pendingDisp
        netInboundEvs := if dropRo then st.netInboundEvs - 1 else st.netInboundEvs
        falseQSignal  := st.falseQSignal }
  | Event.quarantineUnknown =>
      let dropRo := st.roUid.isSome
      { refused       := st.refused
        writableUid   := none
        roUid         := none
        roStopping    := false
        roDispOwner   := none
        pendingUid    := none
        pendingDisp   := none
        netInboundEvs := if dropRo then st.netInboundEvs - 1 else st.netInboundEvs
        falseQSignal  := st.falseQSignal }
  | Event.inboundConnect u =>
      if isQuarantined st u then st
      else
        match st.roUid with
        | some ru =>
            if ru == u then
              -- Same-UID TakeOver: fences any mismatched writableUid via registerWritableEndpointRefuseUid,
              -- keeps existing read-only EndpointWriter alive (netInboundEvs unchanged).
              let nextRefused :=
                match st.writableUid with
                | some wu => if wu == u then st.refused else addRefused st.refused wu
                | none    => st.refused
              let nextWritable :=
                match st.writableUid with
                | some wu => if wu == u then some wu else none
                | none    => none
              { st with
                refused     := nextRefused
                writableUid := nextWritable
                pendingUid  := some u
                pendingDisp := st.roDispOwner }
            else
              -- Cross-UID inbound: tear down stale roUid (-1 DisassociatedEvent), fence staleRoUid
              -- via registerWritableEndpointRefuseUid, and delegate to acceptInboundWithoutReadOnly.
              let r1 := addRefused st.refused ru
              let evAfterStop := st.netInboundEvs - 1
              match st.writableUid with
              | some wu =>
                  if wu == u then
                    { refused       := r1
                      writableUid   := some u
                      roUid         := some u
                      roStopping    := false
                      roDispOwner   := some u
                      pendingUid    := none
                      pendingDisp   := none
                      netInboundEvs := evAfterStop + 1
                      falseQSignal  := st.falseQSignal }
                  else
                    { refused       := addRefused r1 wu
                      writableUid   := some u
                      roUid         := none
                      roStopping    := false
                      roDispOwner   := none
                      pendingUid    := none
                      pendingDisp   := none
                      netInboundEvs := evAfterStop
                      falseQSignal  := st.falseQSignal }
              | none =>
                  { refused       := r1
                    writableUid   := some u
                    roUid         := none
                    roStopping    := false
                    roDispOwner   := none
                    pendingUid    := none
                    pendingDisp   := none
                    netInboundEvs := evAfterStop
                    falseQSignal  := st.falseQSignal }
        | none =>
            match st.writableUid with
            | some wu =>
                if wu == u then
                  { st with
                    roUid         := some u
                    roStopping    := false
                    roDispOwner   := some u
                    pendingUid    := none
                    pendingDisp   := none
                    netInboundEvs := st.netInboundEvs + 1 }
                else
                  { refused       := addRefused st.refused wu
                    writableUid   := some u
                    roUid         := none
                    roStopping    := false
                    roDispOwner   := none
                    pendingUid    := none
                    pendingDisp   := none
                    netInboundEvs := st.netInboundEvs
                    falseQSignal  := st.falseQSignal }
            | none =>
                { st with
                  writableUid := some u
                  roUid       := none
                  roStopping  := false
                  roDispOwner := none
                  pendingUid  := none
                  pendingDisp := none }
  | Event.completeTakeOver =>
      match st.roUid, st.roStopping, st.pendingUid with
      | some _, false, some pu =>
          if isQuarantined st pu then
            -- Quarantined while TakeOver in flight: stop read-only endpoint (-1 DisassociatedEvent)
            { st with
              roUid         := none
              roDispOwner   := none
              pendingUid    := none
              pendingDisp   := none
              netInboundEvs := st.netInboundEvs - 1 }
          else
            -- Same EndpointWriter stays alive: NO extra AssociatedEvent emitted!
            { st with
              roUid       := some pu
              roDispOwner := st.pendingDisp
              pendingUid  := none
              pendingDisp := none }
      | _, _, _ => st
  | Event.roTerminated =>
      if !st.roStopping then st
      else
        let evAfterStop := if st.roUid.isSome then st.netInboundEvs - 1 else st.netInboundEvs
        match st.pendingUid with
        | some pu =>
            if isQuarantined st pu then
              { st with
                roUid         := none
                roDispOwner   := none
                roStopping    := false
                pendingUid    := none
                pendingDisp   := none
                netInboundEvs := evAfterStop }
            else
              { st with
                roUid         := some pu
                roDispOwner   := st.pendingDisp
                roStopping    := false
                pendingUid    := none
                pendingDisp   := none
                netInboundEvs := evAfterStop + 1 }
        | none =>
            { st with
              roUid         := none
              roDispOwner   := none
              roStopping    := false
              pendingUid    := none
              pendingDisp   := none
              netInboundEvs := evAfterStop }

def initState : ManagerState :=
  { refused       := []
    writableUid   := some 1
    roUid         := some 1
    roStopping    := false
    roDispOwner   := some 1
    pendingUid    := none
    pendingDisp   := none
    netInboundEvs := 1
    falseQSignal  := false }

def expectedInboundEvs (ro : Option Nat) : Int :=
  match ro with
  | some _ => 1
  | none   => 0

def ValidState (st : ManagerState) : Prop :=
  (∀ u, st.roUid = some u → u ∉ st.refused) ∧
  (∀ u, st.writableUid = some u → u ∉ st.refused) ∧
  (∀ u, st.pendingUid = some u → u ∉ st.refused) ∧
  (∀ u, st.roUid = some u → st.roDispOwner = some u) ∧
  (∀ u, st.pendingUid = some u → st.pendingDisp = some u) ∧
  (∀ u, st.pendingUid = some u → st.roUid = some u) ∧
  (∀ ru wu, st.roUid = some ru → st.writableUid = some wu → ru = wu) ∧
  (st.netInboundEvs = expectedInboundEvs st.roUid) ∧
  (st.falseQSignal = false)

theorem initState_valid : ValidState initState := by
  dsimp [ValidState, initState, expectedInboundEvs]
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, rfl, rfl⟩
  · intro u _; simp
  · intro u _; simp
  · intro u hu; contradiction
  · intro u hu; exact hu
  · intro u hu; contradiction
  · intro u hu; contradiction
  · intro ru wu hru hwu; injection hru with h1; injection hwu with h2; rw [← h1, ← h2]

theorem not_mem_of_not_isQuarantined (st : ManagerState) (u : Nat) (h : ¬isQuarantined st u = true) :
    u ∉ st.refused := by
  dsimp [isQuarantined] at h
  intro hm
  exact h (List.elem_eq_true_of_mem hm)

theorem stepRepaired_preserves_valid (st : ManagerState) (ev : Event) (hv : ValidState st) :
    ValidState (stepRepaired st ev) := by
  rcases hv with ⟨hRoQ, hWrQ, hPeQ, hRoD, hPeD, hPeRo, hSame, hEvs, hNoFalseQ⟩
  cases ev with
  | quarantineKnown q =>
      dsimp [stepRepaired, ValidState]
      refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
      · intro u hu
        by_cases hd : (st.roUid == some q) = true
        · simp [hd] at hu
        · simp [hd] at hu
          rw [mem_addRefused]
          intro hOr
          cases hOr with
          | inl hEq => subst hEq; exact hd (beq_iff_eq.mpr hu)
          | inr hm  => exact hRoQ u hu hm
      · intro u hu
        by_cases hd : (st.writableUid == some q) = true
        · simp [hd] at hu
        · simp [hd] at hu
          rw [mem_addRefused]
          intro hOr
          cases hOr with
          | inl hEq => subst hEq; exact hd (beq_iff_eq.mpr hu)
          | inr hm  => exact hWrQ u hu hm
      · intro u hu
        by_cases hd : (st.roUid == some q || (st.pendingUid == some q)) = true
        · simp [hd] at hu
        · simp [hd] at hu
          rw [mem_addRefused]
          intro hOr
          cases hOr with
          | inl hEq =>
              subst hEq
              have hp : (st.pendingUid == some u) = true := beq_iff_eq.mpr hu
              have hor : (st.roUid == some u || (st.pendingUid == some u)) = true := by simp [hp]
              exact hd hor
          | inr hm => exact hPeQ u hu hm
      · intro u hu
        by_cases hd : (st.roUid == some q) = true
        · simp [hd] at hu
        · simp [hd] at hu ⊢; exact hRoD u hu
      · intro u hu
        by_cases hd : (st.roUid == some q || (st.pendingUid == some q)) = true
        · simp [hd] at hu
        · simp [hd] at hu ⊢; exact hPeD u hu
      · intro u hu
        by_cases hd1 : (st.roUid == some q) = true
        · simp [hd1] at hu
        · by_cases hd2 : (st.pendingUid == some q) = true
          · simp [hd1, hd2] at hu
          · simp [hd1, hd2] at hu ⊢; exact hPeRo u hu
      · intro ru wu hru hwu
        by_cases hd1 : (st.roUid == some q) = true
        · simp [hd1] at hru
        · by_cases hd2 : (st.writableUid == some q) = true
          · simp [hd2] at hwu
          · simp [hd1] at hru; simp [hd2] at hwu; exact hSame ru wu hru hwu
      · by_cases hd : (st.roUid == some q) = true
        · have hEqRo : st.roUid = some q := LawfulBEq.eq_of_beq hd
          simp [hd, hEvs, hEqRo, expectedInboundEvs]
        · simp [hd, hEvs]
  | quarantineUnknown =>
      dsimp [stepRepaired, ValidState]
      refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
      · intro u hu; contradiction
      · intro u hu; contradiction
      · intro u hu; contradiction
      · intro u hu; contradiction
      · intro u hu; contradiction
      · intro u hu; contradiction
      · intro ru _ hru _; contradiction
      · cases hro : st.roUid with
        | none    => simp [hEvs, hro, expectedInboundEvs]
        | some ru => simp [hEvs, hro, expectedInboundEvs]
  | inboundConnect u =>
      dsimp [stepRepaired]
      by_cases hq : isQuarantined st u = true
      · simp [hq]
        exact ⟨hRoQ, hWrQ, hPeQ, hRoD, hPeD, hPeRo, hSame, hEvs, hNoFalseQ⟩
      · have hNotMem : u ∉ st.refused := not_mem_of_not_isQuarantined st u hq
        simp only [hq, ↓reduceIte]
        cases hro : st.roUid with
        | some ru =>
            dsimp
            by_cases hru : (ru == u) = true
            · simp only [hru, ↓reduceIte]
              have hEq : ru = u := LawfulBEq.eq_of_beq hru
              cases hwr : st.writableUid with
              | none =>
                  dsimp [ValidState]
                  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                  · intro x hx; exact hRoQ x (hro.trans hx)
                  · intro x hx; contradiction
                  · intro x hx; injection hx with hx'; subst hx'; exact hNotMem
                  · intro x hx; exact hRoD x (hro.trans hx)
                  · intro x hx; injection hx with hx'; subst hx'; subst hEq; exact hRoD ru hro
                  · intro x hx; injection hx with hx'; subst hx'; exact congrArg some hEq
                  · intro _ _ _ hb; contradiction
                  · rw [hEvs, hro]
              | some wu =>
                  dsimp
                  by_cases hwu : (wu == u) = true
                  · simp only [hwu, ↓reduceIte]
                    dsimp [ValidState]
                    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                    · intro x hx; exact hRoQ x (hro.trans hx)
                    · intro x hx; exact hWrQ x (hwr.trans hx)
                    · intro x hx; injection hx with hx'; subst hx'; exact hNotMem
                    · intro x hx; exact hRoD x (hro.trans hx)
                    · intro x hx; injection hx with hx'; subst hx'; subst hEq; exact hRoD ru hro
                    · intro x hx; injection hx with hx'; subst hx'; exact congrArg some hEq
                    · intro a b ha hb; exact hSame a b (hro.trans ha) (hwr.trans hb)
                    · rw [hEvs, hro]
                  · simp only [hwu, ↓reduceIte]
                    have hNeWu : u ≠ wu := fun h => hwu (beq_iff_eq.mpr h.symm)
                    dsimp [ValidState]
                    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                    · intro x hx; injection hx with hx'; subst hx'
                      rw [mem_addRefused]; intro hOr
                      cases hOr with
                      | inl hEqW => subst hEqW; exact hNeWu hEq.symm
                      | inr hm   => exact hRoQ ru hro hm
                    · intro x hx; contradiction
                    · intro x hx; injection hx with hx'; subst hx'
                      rw [mem_addRefused]; intro hOr; exact hOr.elim hNeWu hNotMem
                    · intro x hx; exact hRoD x (hro.trans hx)
                    · intro x hx; injection hx with hx'; subst hx'; subst hEq; exact hRoD ru hro
                    · intro x hx; injection hx with hx'; subst hx'; exact congrArg some hEq
                    · intro _ _ _ hb; contradiction
                    · rw [hEvs, hro]
            · simp only [hru, ↓reduceIte]
              have hNeRu : u ≠ ru := fun h => hru (beq_iff_eq.mpr h.symm)
              have hEv1 : st.netInboundEvs = 1 := by rw [hEvs, hro]; rfl
              cases hwr : st.writableUid with
              | some wu =>
                  dsimp
                  by_cases hwu : (wu == u) = true
                  · simp only [hwu, ↓reduceIte]
                    dsimp [ValidState]
                    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                    · intro x hx; injection hx with hx'; subst hx'
                      rw [mem_addRefused]; intro hOr; exact hOr.elim hNeRu hNotMem
                    · intro x hx; injection hx with hx'; subst hx'
                      rw [mem_addRefused]; intro hOr; exact hOr.elim hNeRu hNotMem
                    · intro x hx; contradiction
                    · intro x hx; exact hx
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a b ha hb; injection ha with ha'; injection hb with hb'; rw [← ha', ← hb']
                    · rw [hEv1]; rfl
                  · simp only [hwu, ↓reduceIte]
                    have hNeWu : u ≠ wu := fun h => hwu (beq_iff_eq.mpr h.symm)
                    dsimp [ValidState]
                    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                    · intro x hx; contradiction
                    · intro x hx; injection hx with hx'; subst hx'
                      rw [mem_addRefused, mem_addRefused]
                      intro hOr
                      cases hOr with
                      | inl h1 => exact hNeWu h1
                      | inr h2 => exact h2.elim hNeRu hNotMem
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a _ ha _; contradiction
                    · rw [hEv1]; rfl
              | none =>
                  dsimp [ValidState]
                  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                  · intro x hx; contradiction
                  · intro x hx; injection hx with hx'; subst hx'
                    rw [mem_addRefused]; intro hOr; exact hOr.elim hNeRu hNotMem
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro a _ ha _; contradiction
                  · rw [hEv1]; rfl
        | none =>
            have hEv0 : st.netInboundEvs = 0 := by rw [hEvs, hro]; rfl
            dsimp
            cases hwr : st.writableUid with
            | some wu =>
                dsimp
                by_cases hwu : (wu == u) = true
                · simp only [hwu, ↓reduceIte]
                  have hEqW : wu = u := LawfulBEq.eq_of_beq hwu
                  dsimp [ValidState]
                  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                  · intro x hx; injection hx with hx'; subst hx'; exact hNotMem
                  · intro x hx; exact hWrQ x (hwr.trans hx)
                  · intro x hx; contradiction
                  · intro x hx; exact hx
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro a b ha hb; injection ha with ha'; injection hb with hb'; rw [← ha', ← hb', hEqW]
                  · rw [hEv0]; rfl
                · simp only [hwu, ↓reduceIte]
                  have hNeWu : u ≠ wu := fun h => hwu (beq_iff_eq.mpr h.symm)
                  dsimp [ValidState]
                  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                  · intro x hx; contradiction
                  · intro x hx; injection hx with hx'; subst hx'
                    rw [mem_addRefused]; intro hOr; exact hOr.elim hNeWu hNotMem
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro a _ ha _; contradiction
                  · rw [hEv0]; rfl
            | none =>
                dsimp [ValidState]
                refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                · intro x hx; contradiction
                · intro x hx; injection hx with hx'; subst hx'; exact hNotMem
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro a _ ha _; contradiction
                · rw [hEv0]; rfl
  | completeTakeOver =>
      dsimp [stepRepaired]
      cases hro : st.roUid with
      | none => exact ⟨hRoQ, hWrQ, hPeQ, hRoD, hPeD, hPeRo, hSame, hEvs, hNoFalseQ⟩
      | some ru =>
          cases hst : st.roStopping with
          | true => exact ⟨hRoQ, hWrQ, hPeQ, hRoD, hPeD, hPeRo, hSame, hEvs, hNoFalseQ⟩
          | false =>
              cases hpe : st.pendingUid with
              | none => exact ⟨hRoQ, hWrQ, hPeQ, hRoD, hPeD, hPeRo, hSame, hEvs, hNoFalseQ⟩
              | some pu =>
                  have hEv1 : st.netInboundEvs = 1 := by rw [hEvs, hro]; rfl
                  dsimp
                  by_cases hq : isQuarantined st pu = true
                  · simp only [hq, ↓reduceIte]
                    dsimp [ValidState]
                    refine ⟨?_, hWrQ, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a _ ha _; contradiction
                    · rw [hEv1]; rfl
                  · simp only [hq, ↓reduceIte]
                    have hro_pu : st.roUid = some pu := hPeRo pu hpe
                    dsimp [ValidState]
                    refine ⟨?_, hWrQ, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                    · intro x hx; injection hx with hx'; subst hx'; exact hPeQ pu hpe
                    · intro x hx; contradiction
                    · intro x hx; injection hx with hx'; subst hx'; exact hPeD pu hpe
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a b ha hb; injection ha with ha'; subst ha'; exact hSame pu b hro_pu hb
                    · rw [hEv1]; rfl
  | roTerminated =>
      dsimp [stepRepaired]
      cases hst : st.roStopping with
      | false =>
          dsimp
          exact ⟨hRoQ, hWrQ, hPeQ, hRoD, hPeD, hPeRo, hSame, hEvs, hNoFalseQ⟩
      | true =>
          dsimp
          cases hpe : st.pendingUid with
          | none =>
              dsimp [ValidState]
              refine ⟨?_, hWrQ, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
              · intro x hx; contradiction
              · intro x hx; contradiction
              · intro x hx; contradiction
              · intro x hx; contradiction
              · intro x hx; contradiction
              · intro a _ ha _; contradiction
              · cases hro : st.roUid with
                | none    => simp [hEvs, hro, expectedInboundEvs]
                | some ru => simp [hEvs, hro, expectedInboundEvs]
          | some pu =>
              have hro_pu : st.roUid = some pu := hPeRo pu hpe
              dsimp
              by_cases hq : isQuarantined st pu = true
              · simp only [hq, ↓reduceIte]
                dsimp [ValidState]
                refine ⟨?_, hWrQ, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro a _ ha _; contradiction
                · simp [hEvs, hro_pu, expectedInboundEvs]
              · simp only [hq, ↓reduceIte]
                dsimp [ValidState]
                refine ⟨?_, hWrQ, ?_, ?_, ?_, ?_, ?_, ?_, hNoFalseQ⟩
                · intro x hx; injection hx with hx'; subst hx'; exact hPeQ pu hpe
                · intro x hx; contradiction
                · intro x hx; injection hx with hx'; subst hx'; exact hPeD pu hpe
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro a b ha hb; injection ha with ha'; subst ha'; exact hSame pu b hro_pu hb
                · simp [hEvs, hro_pu, expectedInboundEvs]

/-- REPAIR THEOREM 2 (Unbounded Trace Induction): Across ANY arbitrarily long sequence of
    `Quarantine(Some(u))`, `Quarantine(None)`, `InboundConnect(u)`, `CompleteTakeOver`, and
    `RoTerminated` events, repaired `EndpointManager` preserves all 9 safety invariants, including
    strict UID isolation, zero false quarantine signals, and exact 1-to-1 `AssociatedEvent` /
    `DisassociatedEvent` lifecycle balance! -/
theorem repaired_manager_preserves_all_safety_invariants (trace : List Event) :
    ValidState (trace.foldl stepRepaired initState) := by
  have hGen : ∀ (evs : List Event) (s : ManagerState), ValidState s → ValidState (evs.foldl stepRepaired s) := by
    intro evs
    induction evs with
    | nil => intro s hs; exact hs
    | cons e es ih =>
        intro s hs
        exact ih (stepRepaired s e) (stepRepaired_preserves_valid s e hs)
  exact hGen trace initState initState_valid

end ManagerTakeOverModel

/- ============================================================================
   3. EndpointWriter Deferred TookOver, Identify FIFO Barrier & Bounded HandoffTimeout (PR #4501)
   ============================================================================ -/
namespace EndpointWriterHandoffModel

inductive WriterPhase where
  | initializing
  | writing
  | handoff
  | stopped
  deriving DecidableEq, Repr

structure HandoffModelState where
  phase                : WriterPhase
  writerHandle         : Option Nat
  pendingTakeOver      : Option Nat
  managerPending       : Option Nat
  readerAlive          : Bool
  timerArmed           : Bool
  barrierPending       : Bool
  nudgeIssued          : Bool
  timerResets          : Nat
  stateActorBacklog    : Nat
  oldReaderBacklog     : Nat
  drainedReaderPayloads : Nat
  lostReaderPayloads   : Nat
  lostStatePayloads    : Nat
  disassociated        : List Nat
  readerActiveFor      : List Nat
  deriving DecidableEq, Repr

def initWriting (s r : Nat) : HandoffModelState :=
  { phase                 := .writing
    writerHandle          := some 1
    pendingTakeOver       := none
    managerPending        := none
    readerAlive           := true
    timerArmed            := false
    barrierPending        := false
    nudgeIssued           := false
    timerResets           := 0
    stateActorBacklog     := s
    oldReaderBacklog      := r
    drainedReaderPayloads := 0
    lostReaderPayloads    := 0
    lostStatePayloads     := 0
    disassociated         := []
    readerActiveFor       := [1] }

def initInitializing : HandoffModelState :=
  { phase                 := .initializing
    writerHandle          := none
    pendingTakeOver       := none
    managerPending        := none
    readerAlive           := false
    timerArmed            := false
    barrierPending        := false
    nudgeIssued           := false
    timerResets           := 0
    stateActorBacklog     := 0
    oldReaderBacklog      := 0
    drainedReaderPayloads := 0
    lostReaderPayloads    := 0
    lostStatePayloads     := 0
    disassociated         := []
    readerActiveFor       := [] }

/-- Buggy pre-fix `HandoffTimeout` called `context.stop(oldReader)`, immediately discarding
    any queued `oldReaderBacklog` payloads in `oldReader`'s mailbox. -/
def buggyContextStopTimeout (st : HandoffModelState) : HandoffModelState :=
  { st with
    readerAlive        := false
    timerArmed         := false
    lostReaderPayloads := st.lostReaderPayloads + st.oldReaderBacklog
    oldReaderBacklog   := 0 }

/-- Repaired PR #4501 `TakeOver(h)`:
    - In `initializing` (`reader == None`): disassociates unexpected `h` and stays in `initializing`.
    - In `writing` (`reader == Some(oldReader)`): disassociates old handle, clears `writerHandle`,
      records `pendingTakeOver = some h`, arms dedicated `DefaultHandoffTimeout`, enters `handoff`.
    - In `handoff` (repeated `TakeOver`): disassociates superseded pending handle, updates
      `pendingTakeOver = some h`, and PRESERVES original `timerArmed` / `barrierPending` / `nudgeIssued`. -/
def repairedTakeOver (st : HandoffModelState) (h : Nat) : HandoffModelState :=
  match st.phase with
  | .initializing =>
      { st with disassociated := h :: st.disassociated }
  | .writing =>
      let dis1 := match st.writerHandle with | some old => old :: st.disassociated | none => st.disassociated
      { st with
        phase           := .handoff
        writerHandle    := none
        pendingTakeOver := some h
        managerPending  := some h
        timerArmed      := true
        disassociated   := dis1 }
  | .handoff =>
      let dis1 := match st.pendingTakeOver with | some prev => prev :: st.disassociated | none => st.disassociated
      { st with
        pendingTakeOver := some h
        managerPending  := some h
        disassociated   := dis1 }
  | .stopped => st

/-- `HandoffTimeout` fires: sends `Identify(HandoffStateActorBarrier)` to `oldHandle.stateActor`
    and arms `HandoffForceTimeout` (`barrierPending = true`). -/
def handoffTimeout (st : HandoffModelState) : HandoffModelState :=
  if st.phase == .handoff && st.readerAlive && st.timerArmed then
    { st with timerArmed := false, barrierPending := true }
  else st

/-- Responsive `ProtocolStateActor` finishes forwarding all `stateActorBacklog` payloads into
    `oldReader`'s mailbox before replying to `Identify(HandoffStateActorBarrier)`, at which point
    `EndpointWriter` enqueues FIFO `Disassociated(Unknown)` at the tail of `oldReader`'s mailbox. -/
def stateActorBarrierReplies (st : HandoffModelState) : HandoffModelState :=
  if st.phase == .handoff && st.barrierPending then
    { st with
      barrierPending    := false
      nudgeIssued       := true
      oldReaderBacklog  := st.oldReaderBacklog + st.stateActorBacklog
      stateActorBacklog := 0 }
  else st

/-- Bounded fallback `HandoffForceTimeout`: if `stateActor` is completely unresponsive, nudge
    `oldReader` directly via FIFO `Disassociated(Unknown)` so handoff completes in bounded time
    (preserving `oldReaderBacklog`, trading off payloads stuck inside the unresponsive `stateActor`). -/
def handoffForceTimeout (st : HandoffModelState) : HandoffModelState :=
  if st.phase == .handoff && st.barrierPending then
    { st with
      barrierPending    := false
      nudgeIssued       := true
      lostStatePayloads := st.lostStatePayloads + st.stateActorBacklog
      stateActorBacklog := 0 }
  else st

/-- Because `Disassociated(Unknown)` is sent to `oldReader`'s FIFO mailbox tail, `oldReader`
    drains ALL `oldReaderBacklog` payloads before stopping and letting `EndpointWriter` activate `h`. -/
def oldReaderDrainsAndStops (st : HandoffModelState) : HandoffModelState :=
  match st.pendingTakeOver with
  | some h =>
      { st with
        phase                 := .writing
        writerHandle          := some h
        pendingTakeOver       := none
        managerPending        := none
        readerAlive           := true
        timerArmed            := false
        barrierPending        := false
        nudgeIssued           := false
        drainedReaderPayloads := st.drainedReaderPayloads + st.oldReaderBacklog
        oldReaderBacklog      := 0
        readerActiveFor       := h :: st.readerActiveFor }
  | none => st

def oldReaderCrash (st : HandoffModelState) : HandoffModelState :=
  let dis := match st.writerHandle with | some cur => cur :: st.disassociated | none => st.disassociated
  let rescued := match st.managerPending with | some p => p :: st.readerActiveFor | none => st.readerActiveFor
  { st with
    phase           := .stopped
    writerHandle    := none
    pendingTakeOver := none
    managerPending  := none
    readerAlive     := false
    timerArmed      := false
    barrierPending  := false
    nudgeIssued     := false
    disassociated   := dis
    readerActiveFor := rescued }

/-- Repaired PR #4501 `FlushAndStop` during `handoff`: cancels handoff timers, disassociates
    `pendingTakeOver` with `Shutdown`, and stops immediately. -/
def flushAndStopInHandoff (st : HandoffModelState) : HandoffModelState :=
  if st.phase == .handoff then
    let dis := match st.pendingTakeOver with | some p => p :: st.disassociated | none => st.disassociated
    { st with
      phase           := .stopped
      writerHandle    := none
      pendingTakeOver := none
      managerPending  := none
      readerAlive     := false
      timerArmed      := false
      barrierPending  := false
      nudgeIssued     := false
      disassociated   := dis }
  else st

/-- DISPROOF 3A: Pre-fix `context.stop(oldReader)` on `HandoffTimeout` loses queued payloads in `oldReader`. -/
theorem buggy_context_stop_on_timeout_drops_reader_backlog :
    let s1 := repairedTakeOver (initWriting 0 200) 2
    let s2 := buggyContextStopTimeout s1
    s2.lostReaderPayloads = 200 ∧ s2.drainedReaderPayloads = 0 := by
  decide

/-- REPAIR THEOREM 3B (Responsive `stateActor` + FIFO `Disassociated` backlog preservation):
    For ANY `s` queued payloads in `ProtocolStateActor` and `r` queued payloads in `oldReader`,
    `HandoffTimeout` → `Identify` barrier reply → FIFO `Disassociated(Unknown)` drains ALL `r + s`
    payloads with ZERO loss, activates replacement handle `2`, and never disassociates `2`! -/
theorem repaired_handoff_timeout_barrier_drains_state_and_reader_backlogs (s r : Nat) :
    let s1 := repairedTakeOver (initWriting s r) 2
    let s2 := handoffTimeout s1
    let s3 := stateActorBarrierReplies s2
    let s4 := oldReaderDrainsAndStops s3
    s2.barrierPending = true ∧
    s3.nudgeIssued = true ∧
    s4.phase = .writing ∧
    s4.writerHandle = some 2 ∧
    2 ∈ s4.readerActiveFor ∧
    2 ∉ s4.disassociated ∧
    s4.drainedReaderPayloads = r + s ∧
    s4.lostReaderPayloads = 0 ∧
    s4.lostStatePayloads = 0 := by
  dsimp [repairedTakeOver, handoffTimeout, stateActorBarrierReplies, oldReaderDrainsAndStops, initWriting]
  simp

/-- REPAIR THEOREM 3C (Unresponsive `stateActor` bounded fallback):
    If `stateActor` is completely unresponsive, `HandoffForceTimeout` still completes handoff in
    bounded time, activates replacement handle `2`, and drains ALL `r` payloads already in
    `oldReader`'s mailbox with ZERO `lostReaderPayloads` (explicitly trading off only `s`). -/
theorem repaired_handoff_force_timeout_completes_and_drains_reader_backlog (s r : Nat) :
    let s1 := repairedTakeOver (initWriting s r) 2
    let s2 := handoffTimeout s1
    let s3 := handoffForceTimeout s2
    let s4 := oldReaderDrainsAndStops s3
    s4.phase = .writing ∧
    s4.writerHandle = some 2 ∧
    2 ∈ s4.readerActiveFor ∧
    s4.drainedReaderPayloads = r ∧
    s4.lostReaderPayloads = 0 ∧
    s4.lostStatePayloads = s := by
  dsimp [repairedTakeOver, handoffTimeout, handoffForceTimeout, oldReaderDrainsAndStops, initWriting]
  simp

/-- REPAIR THEOREM 3D: `TakeOver` arriving while `initializing` (`reader == None`) disassociates the
    unexpected handle and stays in `initializing` without disturbing `transport.associate` / `GotUid`. -/
theorem repaired_takeover_in_initializing_stays_initializing :
    let s1 := repairedTakeOver initInitializing 2
    s1.phase = .initializing ∧
    s1.writerHandle = none ∧
    s1.pendingTakeOver = none ∧
    2 ∈ s1.disassociated ∧
    2 ∉ s1.readerActiveFor := by
  decide

/-- REPAIR THEOREM 3E: Repeated `TakeOver` during `handoff` disassociates the superseded pending handle
    and preserves the original handoff timer / barrier state without resetting or re-arming it. -/
theorem repaired_repeated_takeover_preserves_original_timer :
    let s1 := repairedTakeOver (initWriting 0 0) 2
    let s2 := handoffTimeout s1
    let s3 := repairedTakeOver s2 3
    s3.phase = .handoff ∧
    s3.pendingTakeOver = some 3 ∧
    2 ∈ s3.disassociated ∧
    3 ∉ s3.disassociated ∧
    s3.timerArmed = false ∧
    s3.barrierPending = true ∧
    s3.timerResets = 0 := by
  decide

/-- REPAIR THEOREM 3F: `FlushAndStop` during `handoff` cancels timers, disassociates `pendingTakeOver`,
    and stops immediately. -/
theorem repaired_flush_and_stop_in_handoff_disassociates_and_stops_immediately :
    let s1 := repairedTakeOver (initWriting 0 0) 2
    let s2 := flushAndStopInHandoff s1
    s2.phase = .stopped ∧
    s2.pendingTakeOver = none ∧
    s2.timerArmed = false ∧
    s2.barrierPending = false ∧
    2 ∈ s2.disassociated := by
  decide

/-- REPAIR THEOREM 3G: If `oldReader` crashes during `handoff`, replacement handle `2` is never
    disassociated by `EndpointWriter.postStop` and is rescued by `EndpointManager`! -/
theorem crash_during_handoff_rescues_replacement_handle :
    let s1 := repairedTakeOver (initWriting 0 0) 2
    let s2 := oldReaderCrash s1
    2 ∈ s2.readerActiveFor ∧ 2 ∉ s2.disassociated := by
  decide

end EndpointWriterHandoffModel

/- ============================================================================
   4. Multi-UID Refusal Retention, Registry Bijection & Probe-Restore Isolation
   ============================================================================ -/
namespace MultiUidRegistryAndProbeRestoreModel

inductive Policy where
  | pass (actorId : Nat) (uidOpt : Option Nat)
  | gated (deadline : Nat)
  | quarantined (uid : Nat) (deadline : Nat)
  deriving DecidableEq, Repr

structure FullRegistry where
  policy          : Option Policy
  writableActor   : Option Nat          -- actor recorded in writableToAddress
  roSlot          : Option (Nat × Nat)  -- (actorId, uid) in addressToReadonly
  roActor         : Option Nat          -- actor recorded in readonlyToAddress
  refused         : List (Nat × Nat)    -- (uid, deadline) in addressToRefusedUids
  explicitQuar    : List (Nat × Nat)    -- (uid, deadline) in addressToQuarantinedUids
  quarToRestore   : Option (Nat × Nat)  -- (uid, deadline) in addressToQuarantinedUid
  deriving DecidableEq, Repr

def emptyRegistry : FullRegistry :=
  { policy        := none
    writableActor := none
    roSlot        := none
    roActor       := none
    refused       := []
    explicitQuar  := []
    quarToRestore := none }

def upsertDeadline (xs : List (Nat × Nat)) (u d : Nat) : List (Nat × Nat) :=
  (u, d) :: xs.filter (fun p => p.1 != u)

def hasUid (xs : List (Nat × Nat)) (u : Nat) : Bool :=
  xs.any (fun p => p.1 == u)

def isRefused (reg : FullRegistry) (u : Nat) : Bool :=
  match reg.policy with
  | some (Policy.quarantined qu _) => if qu == u then true else hasUid reg.refused u
  | _ => hasUid reg.refused u

def isExplicitlyQuarantined (reg : FullRegistry) (u : Nat) : Bool :=
  match reg.policy with
  | some (Policy.quarantined qu _) => if qu == u then true else hasUid reg.explicitQuar u
  | _ => hasUid reg.explicitQuar u

def quarantinedUidToRestore (reg : FullRegistry) : Option Nat :=
  match reg.policy with
  | some (Policy.quarantined u _) => some u
  | some (Policy.pass _ (some _)) => none
  | _ =>
      if reg.roSlot.isSome then none
      else reg.quarToRestore.map Prod.fst

/-- Buggy single-slot `addressToRefuseUid` model: fencing a stale UID overwrites earlier quarantined UID. -/
def buggySingleSlotFence (_refuseSlot : Option Nat) (staleUid : Nat) : Option Nat :=
  some staleUid

/-- DISPROOF 4A: Under single-slot `addressToRefuseUid`, quarantining `uid1 = 42` and subsequently
    fencing stale `uid2 = 43` on restart to `uid3 = 44` overwrites `42`, allowing `42` to bypass quarantine! -/
theorem single_slot_refuseUid_overwrites_active_quarantine :
    let afterQ1 := some 42
    let afterFence2 := buggySingleSlotFence afterQ1 43
    afterFence2 ≠ some 42 := by
  decide

/-- Buggy `71fb77dda1` `keepQuarantinedOr` when called from a failing READ-ONLY `EndpointWriter`
    (`failedActor = 10`) while a live outbound probe `Pass(20, none)` is registered in `policy`! -/
def buggyKeepQuarantinedOrOnFailure (reg : FullRegistry) (failedActor : Nat) (d : Nat) : FullRegistry :=
  match quarantinedUidToRestore { reg with roSlot := none } with
  | some qUid =>
      let wAct := if reg.writableActor == some failedActor then none else reg.writableActor
      let rAct := if reg.roActor == some failedActor then none else reg.roActor
      let rSlot := match reg.roSlot with
        | some (id, u) => if id == failedActor then none else some (id, u)
        | none => none
      { reg with
        policy        := some (Policy.quarantined qUid d)
        writableActor := wAct
        roSlot        := rSlot
        roActor       := rAct
        refused       := upsertDeadline reg.refused qUid d
        explicitQuar  := upsertDeadline reg.explicitQuar qUid d
        quarToRestore := some (qUid, d) }
  | none => reg

/-- DISPROOF 4B: `71fb77dda1`'s unguarded `keepQuarantinedOr` triggered by read-only failure (`actor 10`)
    clobbers `Pass(20, none)` in `policy` while leaving `writableActor = some 20` orphaned in `writableToAddress`! -/
theorem buggy_keepQuarantinedOr_on_ro_failure_orphans_live_probe :
    let reg : FullRegistry :=
      { policy        := some (Policy.pass 20 none)
        writableActor := some 20
        roSlot        := some (10, 1)
        roActor       := some 10
        refused       := [(1, 100)]
        explicitQuar  := [(1, 100)]
        quarToRestore := some (1, 100) }
    let after := buggyKeepQuarantinedOrOnFailure reg 10 200
    after.policy = some (Policy.quarantined 1 200) ∧ after.writableActor = some 20 := by
  decide

/-- Repaired registry operations preserving strict bijection & probe-restore isolation. -/
def regFenceStaleUid (reg : FullRegistry) (u d : Nat) : FullRegistry :=
  { reg with refused := upsertDeadline reg.refused u d }

def regMarkUidAsQuarantined (reg : FullRegistry) (u d : Nat) : FullRegistry :=
  let hasConfirmedOther :=
    (match reg.policy with | some (Policy.pass _ (some wu)) => wu != u | _ => false) ||
    (match reg.roSlot with | some (_, ru) => ru != u | none => false)
  { reg with
    refused       := upsertDeadline reg.refused u d
    explicitQuar  := upsertDeadline reg.explicitQuar u d
    quarToRestore := if hasConfirmedOther then reg.quarToRestore else some (u, d) }

def regMarkAsQuarantined (reg : FullRegistry) (u d : Nat) : FullRegistry :=
  let base := regMarkUidAsQuarantined reg u d
  { base with
    policy        := some (Policy.quarantined u d)
    writableActor := none
    quarToRestore := some (u, d) }

def regRegisterWritable (reg : FullRegistry) (actorId : Nat) (uidOpt : Option Nat) : FullRegistry :=
  match reg.policy with
  | some (Policy.pass _ _) => reg
  | _ =>
      { reg with
        policy        := some (Policy.pass actorId uidOpt)
        writableActor := some actorId
        quarToRestore := if uidOpt.isSome then none else reg.quarToRestore }

def regRegisterWritableUid (reg : FullRegistry) (u : Nat) : FullRegistry :=
  match reg.policy with
  | some (Policy.pass ep _) =>
      { reg with
        policy        := some (Policy.pass ep (some u))
        writableActor := some ep
        quarToRestore := none }
  | _ => reg

def regRegisterReadOnly (reg : FullRegistry) (actorId u : Nat) : FullRegistry :=
  { reg with
    roSlot        := some (actorId, u)
    roActor       := some actorId
    quarToRestore := none }

def regRemovePolicy (reg : FullRegistry) : FullRegistry :=
  { reg with
    policy        := none
    writableActor := none
    quarToRestore := none }

def regUnregister (reg : FullRegistry) (actorId : Nat) : FullRegistry :=
  if reg.writableActor == some actorId then
    let nextPol :=
      match reg.policy with
      | some (Policy.pass ep uidOpt) => if ep == actorId then none else some (Policy.pass ep uidOpt)
      | other => other
    { reg with policy := nextPol, writableActor := none }
  else if reg.roActor == some actorId then
    let nextRo :=
      match reg.roSlot with
      | some (ep, u) => if ep == actorId then none else some (ep, u)
      | none => none
    { reg with roSlot := nextRo, roActor := none }
  else reg

def regMarkFailed (reg : FullRegistry) (actorId d : Nat) : FullRegistry :=
  if reg.writableActor == some actorId then
    let nextPol :=
      match reg.policy with
      | some (Policy.quarantined u qd) => some (Policy.quarantined u qd)
      | some (Policy.pass ep uidOpt) =>
          if ep == actorId then some (Policy.gated d) else some (Policy.pass ep uidOpt)
      | some (Policy.gated gd) => some (Policy.gated gd)
      | none => some (Policy.gated d)
    { reg with policy := nextPol, writableActor := none }
  else if reg.roActor == some actorId then
    let nextRo :=
      match reg.roSlot with
      | some (ep, u) => if ep == actorId then none else some (ep, u)
      | none => none
    { reg with roSlot := nextRo, roActor := none }
  else reg

/-- Repaired `keepQuarantinedOr(remoteAddress, failedEndpoint)`:
    ONLY restores `Quarantined` when `failedActor` IS the active unconfirmed probe `Pass(failedActor, none)`
    (and no confirmed `roSlot` is active), or `policy` is already `Quarantined`! -/
def repairedKeepQuarantinedOrFailure (reg : FullRegistry) (failedActor d : Nat) : FullRegistry :=
  match reg.policy with
  | some (Policy.pass ep none) =>
      if ep == failedActor then
        match quarantinedUidToRestore reg with
        | some qUid => regMarkAsQuarantined (regUnregister reg failedActor) qUid d
        | none      => regMarkFailed reg failedActor d
      else
        regMarkFailed reg failedActor d
  | some (Policy.quarantined _ _) =>
      regUnregister reg failedActor
  | _ =>
      regMarkFailed reg failedActor d

/-- Repaired `HopelessAssociation(Some(u))` from `failedActor`: never clobbers a live different `Pass` or `roSlot`! -/
def repairedHopelessKnown (reg : FullRegistry) (failedActor u d : Nat) : FullRegistry :=
  let reg0 := regUnregister reg failedActor
  let reg1 :=
    match reg0.roSlot with
    | some (_, ru) => if ru == u then { reg0 with roSlot := none, roActor := none } else reg0
    | none => reg0
  let hasOtherRo := match reg1.roSlot with | some (_, ru) => ru != u | none => false
  match reg1.policy with
  | some (Policy.pass _ (some curU)) =>
      if curU == u then
        let cleaned := { reg1 with policy := none, writableActor := none }
        if hasOtherRo then regMarkUidAsQuarantined cleaned u d
        else regMarkAsQuarantined cleaned u d
      else
        regMarkUidAsQuarantined reg1 u d
  | some (Policy.pass _ none) =>
      regMarkUidAsQuarantined reg1 u d
  | _ =>
      if hasOtherRo then regMarkUidAsQuarantined reg1 u d
      else regMarkAsQuarantined reg1 u d

def regPrune (reg : FullRegistry) (now : Nat) : FullRegistry :=
  let nextPol :=
    match reg.policy with
    | some (Policy.gated d) => if now < d then some (Policy.gated d) else none
    | some (Policy.quarantined u d) => if now < d then some (Policy.quarantined u d) else none
    | other => other
  let nextRef := reg.refused.filter (fun p => decide (now < p.2))
  let nextExp := reg.explicitQuar.filter (fun p => decide (now < p.2))
  let nextQRest :=
    match reg.quarToRestore with
    | some (u, d) => if now < d then some (u, d) else none
    | none => none
  { reg with
    policy        := nextPol
    refused       := nextRef
    explicitQuar  := nextExp
    quarToRestore := nextQRest }

/-- REPAIR THEOREM 4A (Multi-UID Retention Across Fencing & Prune):
    For ALL `qUid ≠ fencedUid` and ALL timestamps `fDeadline ≤ now < qDeadline`, fencing `fencedUid`
    and pruning at `now` removes expired `fencedUid` while strictly retaining `qUid` as both refused
    (`isRefused = true`) and explicitly quarantined (`isExplicitlyQuarantined = true`)! -/
theorem repaired_multi_uid_retains_quarantine_across_fencing_and_prune
    (qUid fencedUid now qDeadline fDeadline : Nat)
    (hNe : qUid ≠ fencedUid)
    (hActive : now < qDeadline)
    (hExpired : ¬ (now < fDeadline)) :
    let r1 := regMarkAsQuarantined emptyRegistry qUid qDeadline
    let r2 := regRegisterWritable r1 1 (some 999)
    let r3 := regFenceStaleUid r2 fencedUid fDeadline
    let r4 := regPrune r3 now
    isRefused r4 qUid = true ∧
    isExplicitlyQuarantined r4 qUid = true ∧
    isRefused r4 fencedUid = false := by
  dsimp [emptyRegistry, regMarkAsQuarantined, regMarkUidAsQuarantined,
         regRegisterWritable, regFenceStaleUid, regPrune,
         isRefused, isExplicitlyQuarantined, upsertDeadline, hasUid]
  have hBne : (qUid != fencedUid) = true := bne_iff_ne.mpr hNe
  have hBeqFalse : (fencedUid == qUid) = false := beq_false_of_ne (Ne.symm hNe)
  have hActDec : decide (now < qDeadline) = true := decide_eq_true hActive
  have hExpDec : decide (now < fDeadline) = false := decide_eq_false hExpired
  simp [List.filter, hBne, hBeqFalse, hActDec, hExpDec, hNe]

/-- REPAIR THEOREM 4B (Fencing Never Arms Probe-Restore):
    Stale-UID fencing (`regFenceStaleUid`) never sets `quarantinedUidToRestore`, so a subsequent
    transient failure on an outbound probe enters `Gated` backoff rather than `Quarantined`! -/
theorem repaired_fencing_never_arms_probe_restore (staleUid probeId d1 d2 : Nat) :
    let r1 := regFenceStaleUid emptyRegistry staleUid d1
    let r2 := regRegisterWritable r1 probeId none
    let r3 := repairedKeepQuarantinedOrFailure r2 probeId d2
    quarantinedUidToRestore r2 = none ∧ r3.policy = some (Policy.gated d2) := by
  dsimp [emptyRegistry, regFenceStaleUid, regRegisterWritable,
         repairedKeepQuarantinedOrFailure, quarantinedUidToRestore, regMarkFailed]
  simp

/-- Structural bijection invariant of `FullRegistry`. -/
def RegBijection (reg : FullRegistry) : Prop :=
  (reg.writableActor = match reg.policy with | some (Policy.pass ep _) => some ep | _ => none) ∧
  (reg.roActor = reg.roSlot.map Prod.fst)

inductive RegOp where
  | registerWritable (actorId : Nat) (uidOpt : Option Nat)
  | registerWritableUid (u : Nat)
  | registerReadOnly (actorId u : Nat)
  | unregister (actorId : Nat)
  | markFailed (actorId d : Nat)
  | markQuarantined (u d : Nat)
  | markUidQuarantined (u d : Nat)
  | fenceStale (u d : Nat)
  | removePolicy
  | keepQuarantinedOrFail (failedActor d : Nat)
  | hopelessKnown (failedActor u d : Nat)
  | prune (now : Nat)
  deriving DecidableEq, Repr

def applyRegOp (reg : FullRegistry) (op : RegOp) : FullRegistry :=
  match op with
  | RegOp.registerWritable a uo     => regRegisterWritable reg a uo
  | RegOp.registerWritableUid u     => regRegisterWritableUid reg u
  | RegOp.registerReadOnly a u      => regRegisterReadOnly reg a u
  | RegOp.unregister a              => regUnregister reg a
  | RegOp.markFailed a d            => regMarkFailed reg a d
  | RegOp.markQuarantined u d       => regMarkAsQuarantined reg u d
  | RegOp.markUidQuarantined u d    => regMarkUidAsQuarantined reg u d
  | RegOp.fenceStale u d            => regFenceStaleUid reg u d
  | RegOp.removePolicy              => regRemovePolicy reg
  | RegOp.keepQuarantinedOrFail a d => repairedKeepQuarantinedOrFailure reg a d
  | RegOp.hopelessKnown a u d       => repairedHopelessKnown reg a u d
  | RegOp.prune now                 => regPrune reg now

theorem regUnregister_preserves_bijection (reg : FullRegistry) (a : Nat) (h : RegBijection reg) :
    RegBijection (regUnregister reg a) := by
  rcases h with ⟨hw, hr⟩
  dsimp [regUnregister]
  by_cases hwa : (reg.writableActor == some a) = true
  · simp only [hwa, ↓reduceIte]
    have hEqW : reg.writableActor = some a := eq_of_beq hwa
    rw [hw] at hEqW
    cases hp : reg.policy with
    | none => rw [hp] at hEqW; contradiction
    | some p =>
        cases p with
        | gated _ => rw [hp] at hEqW; contradiction
        | quarantined _ _ => rw [hp] at hEqW; contradiction
        | pass ep uo =>
            rw [hp] at hEqW
            injection hEqW with hep
            subst hep
            simp [RegBijection, hr]
  · have hwaf : (reg.writableActor == some a) = false := Bool.eq_false_iff.mpr hwa
    simp only [hwaf, Bool.false_eq_true, ↓reduceIte]
    by_cases hra : (reg.roActor == some a) = true
    · simp only [hra, ↓reduceIte]
      have hEqR : reg.roActor = some a := eq_of_beq hra
      rw [hr] at hEqR
      cases hrs : reg.roSlot with
      | none => rw [hrs] at hEqR; contradiction
      | some pr =>
          rcases pr with ⟨ep, u⟩
          rw [hrs] at hEqR
          dsimp at hEqR
          injection hEqR with hep
          subst hep
          simp [RegBijection, hw]
    · have hraf : (reg.roActor == some a) = false := Bool.eq_false_iff.mpr hra
      simp only [hraf, Bool.false_eq_true, ↓reduceIte]
      exact ⟨hw, hr⟩

theorem regMarkFailed_preserves_bijection (reg : FullRegistry) (a d : Nat) (h : RegBijection reg) :
    RegBijection (regMarkFailed reg a d) := by
  rcases h with ⟨hw, hr⟩
  dsimp [regMarkFailed]
  by_cases hwa : (reg.writableActor == some a) = true
  · simp only [hwa, ↓reduceIte]
    have hEqW : reg.writableActor = some a := eq_of_beq hwa
    rw [hw] at hEqW
    cases hp : reg.policy with
    | none => rw [hp] at hEqW; contradiction
    | some p =>
        cases p with
        | gated _ => rw [hp] at hEqW; contradiction
        | quarantined _ _ => rw [hp] at hEqW; contradiction
        | pass ep uo =>
            rw [hp] at hEqW
            injection hEqW with hep
            subst hep
            simp [RegBijection, hr]
  · have hwaf : (reg.writableActor == some a) = false := Bool.eq_false_iff.mpr hwa
    simp only [hwaf, Bool.false_eq_true, ↓reduceIte]
    by_cases hra : (reg.roActor == some a) = true
    · simp only [hra, ↓reduceIte]
      have hEqR : reg.roActor = some a := eq_of_beq hra
      rw [hr] at hEqR
      cases hrs : reg.roSlot with
      | none => rw [hrs] at hEqR; contradiction
      | some pr =>
          rcases pr with ⟨ep, u⟩
          rw [hrs] at hEqR
          dsimp at hEqR
          injection hEqR with hep
          subst hep
          simp [RegBijection, hw]
    · have hraf : (reg.roActor == some a) = false := Bool.eq_false_iff.mpr hra
      simp only [hraf, Bool.false_eq_true, ↓reduceIte]
      exact ⟨hw, hr⟩

theorem repairedHopelessKnown_step2_preserves_bijection (reg1 : FullRegistry) (u d : Nat) (h1 : RegBijection reg1) :
    RegBijection (
      let hasOtherRo := match reg1.roSlot with | some (_, ru) => ru != u | none => false
      match reg1.policy with
      | some (Policy.pass _ (some curU)) =>
          if curU == u then
            let cleaned := { reg1 with policy := none, writableActor := none }
            if hasOtherRo then regMarkUidAsQuarantined cleaned u d
            else regMarkAsQuarantined cleaned u d
          else
            regMarkUidAsQuarantined reg1 u d
      | some (Policy.pass _ none) =>
          regMarkUidAsQuarantined reg1 u d
      | _ =>
          if hasOtherRo then regMarkUidAsQuarantined reg1 u d
          else regMarkAsQuarantined reg1 u d) := by
  rcases h1 with ⟨hw1, hr1⟩
  dsimp only []
  cases hp1 : reg1.policy with
  | none =>
      by_cases ho : (match reg1.roSlot with | some (_, ru) => ru != u | none => false) = true
      · rw [hp1] at hw1
        simp only [ho, ↓reduceIte]
        dsimp [regMarkUidAsQuarantined, RegBijection]
        rw [hp1]
        exact ⟨hw1, hr1⟩
      · have hof : (match reg1.roSlot with | some (_, ru) => ru != u | none => false) = false := Bool.eq_false_iff.mpr ho
        simp only [hof, Bool.false_eq_true, ↓reduceIte]
        dsimp [regMarkAsQuarantined, regMarkUidAsQuarantined, RegBijection]
        exact ⟨rfl, hr1⟩
  | some p1 =>
      cases p1 with
      | gated _ =>
          by_cases ho : (match reg1.roSlot with | some (_, ru) => ru != u | none => false) = true
          · rw [hp1] at hw1
            simp only [ho, ↓reduceIte]
            dsimp [regMarkUidAsQuarantined, RegBijection]
            rw [hp1]
            exact ⟨hw1, hr1⟩
          · have hof : (match reg1.roSlot with | some (_, ru) => ru != u | none => false) = false := Bool.eq_false_iff.mpr ho
            simp only [hof, Bool.false_eq_true, ↓reduceIte]
            dsimp [regMarkAsQuarantined, regMarkUidAsQuarantined, RegBijection]
            exact ⟨rfl, hr1⟩
      | quarantined _ _ =>
          by_cases ho : (match reg1.roSlot with | some (_, ru) => ru != u | none => false) = true
          · rw [hp1] at hw1
            simp only [ho, ↓reduceIte]
            dsimp [regMarkUidAsQuarantined, RegBijection]
            rw [hp1]
            exact ⟨hw1, hr1⟩
          · have hof : (match reg1.roSlot with | some (_, ru) => ru != u | none => false) = false := Bool.eq_false_iff.mpr ho
            simp only [hof, Bool.false_eq_true, ↓reduceIte]
            dsimp [regMarkAsQuarantined, regMarkUidAsQuarantined, RegBijection]
            exact ⟨rfl, hr1⟩
      | pass curEp curUo =>
          cases curUo with
          | none =>
              dsimp [regMarkUidAsQuarantined, RegBijection]
              rw [hp1] at hw1 ⊢
              exact ⟨hw1, hr1⟩
          | some curU =>
              by_cases hcu : (curU == u) = true
              · simp only [hcu, ↓reduceIte]
                by_cases ho : (match reg1.roSlot with | some (_, ru) => ru != u | none => false) = true
                · simp only [ho, ↓reduceIte]
                  dsimp [regMarkUidAsQuarantined, RegBijection]
                  exact ⟨rfl, hr1⟩
                · have hof : (match reg1.roSlot with | some (_, ru) => ru != u | none => false) = false := Bool.eq_false_iff.mpr ho
                  simp only [hof, Bool.false_eq_true, ↓reduceIte]
                  dsimp [regMarkAsQuarantined, regMarkUidAsQuarantined, RegBijection]
                  exact ⟨rfl, hr1⟩
              · have hcuf : (curU == u) = false := Bool.eq_false_iff.mpr hcu
                simp only [hcuf, Bool.false_eq_true, ↓reduceIte]
                dsimp [regMarkUidAsQuarantined, RegBijection]
                rw [hp1] at hw1 ⊢
                exact ⟨hw1, hr1⟩

theorem repairedHopelessKnown_step1_preserves_bijection (reg0 : FullRegistry) (u : Nat) (h0 : RegBijection reg0) :
    RegBijection (match reg0.roSlot with
      | some (_, ru) => if ru == u then { reg0 with roSlot := none, roActor := none } else reg0
      | none => reg0) := by
  rcases h0 with ⟨hw0, hr0⟩
  cases hrs : reg0.roSlot with
  | none =>
      rw [hrs] at hr0
      exact ⟨hw0, by simpa [hrs] using hr0⟩
  | some pr =>
      rcases pr with ⟨rep, ru⟩
      by_cases hru : (ru == u) = true
      · simp only [hru, ↓reduceIte]
        exact ⟨hw0, rfl⟩
      · have hruf : (ru == u) = false := Bool.eq_false_iff.mpr hru
        simp only [hruf, Bool.false_eq_true, ↓reduceIte]
        rw [hrs] at hr0
        exact ⟨hw0, by simpa [hrs] using hr0⟩

theorem applyRegOp_preserves_bijection (reg : FullRegistry) (op : RegOp) (h : RegBijection reg) :
    RegBijection (applyRegOp reg op) := by
  rcases h with ⟨hw, hr⟩
  cases op with
  | registerWritable a uo =>
      dsimp [applyRegOp, regRegisterWritable]
      cases hp : reg.policy with
      | none => simp [RegBijection, hr]
      | some p =>
          cases p with
          | pass ep curUo =>
              rw [hp] at hw
              simp [RegBijection, hp, hw, hr]
          | gated _ => simp [RegBijection, hr]
          | quarantined _ _ => simp [RegBijection, hr]
  | registerWritableUid u =>
      dsimp [applyRegOp, regRegisterWritableUid]
      cases hp : reg.policy with
      | none =>
          rw [hp] at hw
          simp [RegBijection, hp, hw, hr]
      | some p =>
          cases p with
          | pass ep _ => simp [RegBijection, hr]
          | gated _ =>
              rw [hp] at hw
              simp [RegBijection, hp, hw, hr]
          | quarantined _ _ =>
              rw [hp] at hw
              simp [RegBijection, hp, hw, hr]
  | registerReadOnly a u =>
      dsimp [applyRegOp, regRegisterReadOnly]
      exact ⟨hw, rfl⟩
  | unregister a =>
      exact regUnregister_preserves_bijection reg a ⟨hw, hr⟩
  | markFailed a d =>
      exact regMarkFailed_preserves_bijection reg a d ⟨hw, hr⟩
  | markQuarantined u d =>
      dsimp [applyRegOp, regMarkAsQuarantined, regMarkUidAsQuarantined]
      exact ⟨rfl, hr⟩
  | markUidQuarantined u d =>
      dsimp [applyRegOp, regMarkUidAsQuarantined]
      exact ⟨hw, hr⟩
  | fenceStale u d =>
      dsimp [applyRegOp, regFenceStaleUid]
      exact ⟨hw, hr⟩
  | removePolicy =>
      dsimp [applyRegOp, regRemovePolicy]
      exact ⟨rfl, hr⟩
  | keepQuarantinedOrFail a d =>
      dsimp [applyRegOp, repairedKeepQuarantinedOrFailure]
      cases hp : reg.policy with
      | none =>
          have h1 := regMarkFailed_preserves_bijection reg a d ⟨hw, hr⟩
          simpa [hp] using h1
      | some p =>
          cases p with
          | gated gd =>
              have h1 := regMarkFailed_preserves_bijection reg a d ⟨hw, hr⟩
              simpa [hp] using h1
          | quarantined qu qd =>
              exact regUnregister_preserves_bijection reg a ⟨hw, hr⟩
          | pass ep uo =>
              cases uo with
              | some u =>
                  exact regMarkFailed_preserves_bijection reg a d ⟨hw, hr⟩
              | none =>
                  by_cases hea : (ep == a) = true
                  · simp only [hea, ↓reduceIte]
                    cases hq : quarantinedUidToRestore reg with
                    | none => exact regMarkFailed_preserves_bijection reg a d ⟨hw, hr⟩
                    | some qu =>
                        have hUn := regUnregister_preserves_bijection reg a ⟨hw, hr⟩
                        rcases hUn with ⟨_, hrUn⟩
                        dsimp [regMarkAsQuarantined, regMarkUidAsQuarantined]
                        exact ⟨rfl, hrUn⟩
                  · have heaf : (ep == a) = false := Bool.eq_false_iff.mpr hea
                    simp only [heaf, Bool.false_eq_true, ↓reduceIte]
                    exact regMarkFailed_preserves_bijection reg a d ⟨hw, hr⟩
  | hopelessKnown a u d =>
      dsimp [applyRegOp, repairedHopelessKnown]
      have h0 := regUnregister_preserves_bijection reg a ⟨hw, hr⟩
      have h1 := repairedHopelessKnown_step1_preserves_bijection (regUnregister reg a) u h0
      exact repairedHopelessKnown_step2_preserves_bijection _ u d h1
  | prune now =>
      dsimp [applyRegOp, regPrune]
      cases hp : reg.policy with
      | none => rw [hp] at hw; exact ⟨hw, hr⟩
      | some p =>
          cases p with
          | pass ep uo => rw [hp] at hw; exact ⟨hw, hr⟩
          | gated d =>
              rw [hp] at hw
              by_cases hlt : now < d <;> simp [hlt, RegBijection, hw, hr]
          | quarantined u d =>
              rw [hp] at hw
              by_cases hlt : now < d <;> simp [hlt, RegBijection, hw, hr]

/-- REPAIR THEOREM 4C (Unbounded Registry Bijection Trace Theorem):
    Across ANY finite sequence of registry & failure operations (`registerWritable`, `registerWritableUid`,
    `registerReadOnly`, `unregister`, `markFailed`, `markQuarantined`, `markUidQuarantined`, `fenceStale`,
    `removePolicy`, `keepQuarantinedOrFail`, `hopelessKnown`, `prune`), `writableToAddress` and
    `readonlyToAddress` remain in exact 1-to-1 bijection with `addressToWritable` and `addressToReadonly`
    (zero orphaned live actors)! -/
theorem repaired_registry_trace_preserves_bijection (ops : List RegOp) :
    RegBijection (ops.foldl applyRegOp emptyRegistry) := by
  have hGen : ∀ (xs : List RegOp) (r : FullRegistry), RegBijection r → RegBijection (xs.foldl applyRegOp r) := by
    intro xs
    induction xs with
    | nil => intro r hr; exact hr
    | cons op rest ih =>
        intro r hr
        exact ih (applyRegOp r op) (applyRegOp_preserves_bijection r op hr)
  exact hGen ops emptyRegistry ⟨rfl, rfl⟩

end MultiUidRegistryAndProbeRestoreModel

/- ============================================================================
   5. Full Async Handoff, `GotUid` Split-Brain Prevention & Resumption Conservation
   ============================================================================ -/
namespace AsyncHandoffAndGotUidIsolationModel

structure AsyncState where
  usePassive           : Bool
  refused              : List Nat
  writableProbe        : Bool        -- true iff Pass(w, None) is active
  writableUid          : Option Nat  -- Some wu iff Pass(w, Some(wu)) is active
  writerReadingStopped : Bool        -- true iff active confirmed writer is paused in notReading
  roUid                : Option Nat  -- Some ru iff active roEp(ru) is in addressToReadonly
  pendingFromWriter    : Option Nat  -- pendingReadHandoffs(writer) handle UID
  pendingFromRo        : Option Nat  -- pendingReadHandoffs(ro or stoppingRo) handle UID
  resumableOnActiveRo  : Bool        -- active roEp holds ResumableReader for active writer
  resumableOnStopping  : Bool        -- stopping roEp awaiting Terminated holds ResumableReader for active writer
  deriving DecidableEq, Repr

def addRef (xs : List Nat) (u : Nat) : List Nat :=
  if xs.contains u then xs else u :: xs

theorem mem_addRef (xs : List Nat) (a x : Nat) :
    x ∈ addRef xs a ↔ (x = a ∨ x ∈ xs) := by
  dsimp [addRef]
  by_cases h : xs.contains a = true
  · simp only [h, ↓reduceIte]
    have ha : a ∈ xs := List.mem_of_elem_eq_true h
    constructor
    · intro hx; exact Or.inr hx
    · intro hOr; cases hOr with | inl hEq => subst hEq; exact ha | inr hx => exact hx
  · have hf : xs.contains a = false := Bool.eq_false_iff.mpr h
    rw [hf]; simp

/-- DISPROOF 5A (`GotUid` Dual-Incarnation Split-Brain in `71fb77dda1`):
    When `roUid = some 1` (`UsePassiveConnections = false`) and an outbound probe receives `GotUid(2)`,
    `71fb77dda1` updates `writableUid := some 2` without tearing down or fencing `roUid = some 1`! -/
def buggyGotUid71fb (st : AsyncState) (u : Nat) : AsyncState :=
  if (st.writableProbe || st.writableUid.isSome) && !st.refused.contains u then
    { st with writableProbe := false, writableUid := some u }
  else st

theorem buggy_gotUid_creates_dual_incarnation_split_brain :
    let s0 : AsyncState :=
      { usePassive := false, refused := [], writableProbe := true, writableUid := none,
        writerReadingStopped := false, roUid := some 1, pendingFromWriter := none,
        pendingFromRo := none, resumableOnActiveRo := false, resumableOnStopping := false }
    let s1 := buggyGotUid71fb s0 2
    s1.roUid = some 1 ∧ s1.writableUid = some 2 := by
  decide

/-- DISPROOF 5B (6-Step Zombie-Revival via `pendingReadHandoffs(stoppingRo)` in `71fb77dda1`):
    `ro1(uid=1)` has `TakeOver(uid=1)` (`pendingFromRo = some 1`), `ro1` fails in `supervisorStrategy`
    (`roUid := none`, leaving `pendingFromRo = some 1`), `InboundConnect(2)` registers `roUid := some 2`
    without clearing `pendingFromRo` or fencing `1`, and `Terminated(ro1)` revives `roUid := some 1`! -/
def buggyRoFailThenCrossInboundThenTerminated (u1 u2 : Nat) : AsyncState :=
  let sWithPendingTakeOver : AsyncState :=
    { usePassive := false, refused := [], writableProbe := false, writableUid := none,
      writerReadingStopped := false, roUid := some u1, pendingFromWriter := none,
      pendingFromRo := some u1, resumableOnActiveRo := false, resumableOnStopping := false }
  let sAfterFail := { sWithPendingTakeOver with roUid := none }
  let sAfterUid2 := { sAfterFail with roUid := some u2 }
  match sAfterUid2.pendingFromRo with
  | some pu =>
      if sAfterUid2.refused.contains pu then { sAfterUid2 with pendingFromRo := none }
      else { sAfterUid2 with roUid := some pu, pendingFromRo := none }
  | none => sAfterUid2

theorem buggy_ro_supervisor_failure_pending_handoff_revives_stale_uid :
    (buggyRoFailThenCrossInboundThenTerminated 1 2).roUid = some 1 := by
  decide

/-- DISPROOF 5C (`resumeReadingIfNeeded` Token Drop Wedge):
    If `Terminated(oldRo)` skips `ResumeReading` because a replacement `ro2` is already active,
    but drops `ResumableReader` without transferring it to `ro2`, then when `ro2` later terminates,
    `writerReadingStopped` remains permanently wedged at `true`! -/
theorem buggy_resumeReadingIfNeeded_drops_resumable_token_wedge :
    let sBeforeOldRoTerminated : AsyncState :=
      { usePassive := true, refused := [], writableProbe := false, writableUid := some 1,
        writerReadingStopped := true, roUid := some 1, pendingFromWriter := none,
        pendingFromRo := none, resumableOnActiveRo := false, resumableOnStopping := true }
    let sAfterOldRoTerminated := { sBeforeOldRoTerminated with resumableOnStopping := false }
    let sAfterNewRoTerminated := { sAfterOldRoTerminated with roUid := none }
    sAfterNewRoTerminated.writableUid = some 1 ∧
    sAfterNewRoTerminated.roUid = none ∧
    sAfterNewRoTerminated.writerReadingStopped = true := by
  decide

inductive AsyncEvent where
  | quarantineKnown (u : Nat)
  | quarantineUnknown
  | outboundSendProbe
  | outboundGotUid (u : Nat)
  | inboundConnect (u : Nat)
  | completeStopReading
  | completeTakeOver
  | writableTransientFail
  | roSupervisorFail
  | stoppingRoTerminated
  deriving DecidableEq, Repr

def initAsync (usePassive : Bool) : AsyncState :=
  { usePassive           := usePassive
    refused              := []
    writableProbe        := false
    writableUid          := none
    writerReadingStopped := false
    roUid                := none
    pendingFromWriter    := none
    pendingFromRo        := none
    resumableOnActiveRo  := false
    resumableOnStopping  := false }

def fenceOptMismatch (ref : List Nat) (opt : Option Nat) (target : Nat) : List Nat :=
  match opt with
  | some oldU => if oldU == target then ref else addRef ref oldU
  | none => ref

def stepAsync (st : AsyncState) (ev : AsyncEvent) : AsyncState :=
  match ev with
  | AsyncEvent.quarantineKnown u =>
      let ref1 := addRef st.refused u
      let stopW := st.writableUid == some u
      let stopRo := st.roUid == some u
      let dropPW := stopW || (st.pendingFromWriter == some u)
      let dropPR := stopRo || (st.pendingFromRo == some u)
      { st with
        refused              := ref1
        writableUid          := if stopW then none else st.writableUid
        writerReadingStopped := if stopW then false else (if dropPW && !st.resumableOnActiveRo && !st.resumableOnStopping then false else st.writerReadingStopped)
        roUid                := if stopRo then none else st.roUid
        pendingFromWriter    := if dropPW then none else st.pendingFromWriter
        pendingFromRo        := if dropPR then none else st.pendingFromRo
        resumableOnActiveRo  := if stopW || stopRo then false else st.resumableOnActiveRo
        resumableOnStopping  := if stopW || dropPR then false else (if stopRo then false else st.resumableOnStopping) }
  | AsyncEvent.quarantineUnknown =>
      { st with
        writableProbe        := false
        writableUid          := none
        writerReadingStopped := false
        roUid                := none
        pendingFromWriter    := none
        pendingFromRo        := none
        resumableOnActiveRo  := false
        resumableOnStopping  := false }
  | AsyncEvent.outboundSendProbe =>
      if !st.writableProbe && st.writableUid.isNone then
        { st with writableProbe := true, writerReadingStopped := false }
      else st
  | AsyncEvent.outboundGotUid u =>
      if !(st.writableProbe || st.writableUid.isSome) then st
      else if st.refused.contains u then
        let stopRo := st.roUid == some u
        { st with
          writableProbe        := false
          writableUid          := none
          writerReadingStopped := false
          roUid                := if stopRo then none else st.roUid
          pendingFromWriter    := none
          pendingFromRo        := if stopRo || st.pendingFromRo == some u then none else st.pendingFromRo
          resumableOnActiveRo  := false
          resumableOnStopping  := false }
      else
        let r1 := fenceOptMismatch st.refused st.writableUid u
        let r2 := fenceOptMismatch r1 st.roUid u
        let r3 := fenceOptMismatch r2 st.pendingFromWriter u
        let r4 := fenceOptMismatch r3 st.pendingFromRo u
        let keepRo := st.roUid == some u
        let keepPR := st.pendingFromRo == some u
        { st with
          refused              := r4
          writableProbe        := false
          writableUid          := some u
          writerReadingStopped := false
          roUid                := if keepRo then st.roUid else none
          pendingFromWriter    := none
          pendingFromRo        := if keepPR then st.pendingFromRo else none
          resumableOnActiveRo  := false
          resumableOnStopping  := false }
  | AsyncEvent.inboundConnect u =>
      if st.refused.contains u then st
      else
        let r1 := fenceOptMismatch st.refused st.pendingFromWriter u
        let r2 := fenceOptMismatch r1 st.pendingFromRo u
        match st.roUid with
        | some ru =>
            if ru == u then
              let r3 := fenceOptMismatch r2 st.writableUid u
              let keepW := st.writableUid == some u
              { st with
                refused              := r3
                writableUid          := if keepW then st.writableUid else none
                writerReadingStopped := if keepW then st.writerReadingStopped else false
                pendingFromWriter    := none
                pendingFromRo        := some u
                resumableOnActiveRo  := if keepW then st.resumableOnActiveRo else false
                resumableOnStopping  := if keepW then st.resumableOnStopping else false }
            else
              let r3 := addRef r2 ru
              match st.writableUid with
              | some wu =>
                  if wu == u then
                    { st with
                      refused              := r3
                      roUid                := none
                      writerReadingStopped := true
                      pendingFromWriter    := some u
                      pendingFromRo        := none
                      resumableOnActiveRo  := false
                      resumableOnStopping  := false }
                  else
                    let r4 := addRef r3 wu
                    if st.usePassive then
                      { st with
                        refused              := r4
                        writableProbe        := false
                        writableUid          := some u
                        writerReadingStopped := false
                        roUid                := none
                        pendingFromWriter    := none
                        pendingFromRo        := none
                        resumableOnActiveRo  := false
                        resumableOnStopping  := false }
                    else
                      { st with
                        refused              := r4
                        writableProbe        := false
                        writableUid          := none
                        writerReadingStopped := false
                        roUid                := some u
                        pendingFromWriter    := none
                        pendingFromRo        := none
                        resumableOnActiveRo  := false
                        resumableOnStopping  := false }
              | none =>
                  if st.writableProbe then
                    { st with
                      refused             := r3
                      roUid               := some u
                      pendingFromWriter   := none
                      pendingFromRo       := none
                      resumableOnActiveRo := false
                      resumableOnStopping := false }
                  else if st.usePassive then
                    { st with
                      refused              := r3
                      writableUid          := some u
                      writerReadingStopped := false
                      roUid                := none
                      pendingFromWriter    := none
                      pendingFromRo        := none
                      resumableOnActiveRo  := false
                      resumableOnStopping  := false }
                  else
                    { st with
                      refused             := r3
                      roUid               := some u
                      pendingFromWriter   := none
                      pendingFromRo       := none
                      resumableOnActiveRo := false
                      resumableOnStopping := false }
        | none =>
            match st.writableUid with
            | some wu =>
                if wu == u then
                  { st with
                    refused              := r2
                    writerReadingStopped := true
                    pendingFromWriter    := some u
                    pendingFromRo        := none
                    resumableOnActiveRo  := false
                    resumableOnStopping  := false }
                else
                  let r3 := addRef r2 wu
                  if st.usePassive then
                    { st with
                      refused              := r3
                      writableUid          := some u
                      writerReadingStopped := false
                      pendingFromWriter    := none
                      pendingFromRo        := none
                      resumableOnActiveRo  := false
                      resumableOnStopping  := false }
                  else
                    { st with
                      refused              := r3
                      writableUid          := none
                      writerReadingStopped := false
                      roUid                := some u
                      pendingFromWriter    := none
                      pendingFromRo        := none
                      resumableOnActiveRo  := false
                      resumableOnStopping  := false }
            | none =>
                if st.writableProbe then
                  { st with
                    refused             := r2
                    roUid               := some u
                    pendingFromWriter   := none
                    pendingFromRo       := none
                    resumableOnActiveRo := false
                    resumableOnStopping := false }
                else if st.usePassive then
                  { st with
                    refused              := r2
                    writableUid          := some u
                    writerReadingStopped := false
                    pendingFromWriter    := none
                    pendingFromRo        := none
                    resumableOnActiveRo  := false
                    resumableOnStopping  := false }
                else
                  { st with
                    refused             := r2
                    roUid               := some u
                    pendingFromWriter   := none
                    pendingFromRo       := none
                    resumableOnActiveRo := false
                    resumableOnStopping := false }
  | AsyncEvent.completeStopReading =>
      match st.pendingFromWriter with
      | none => st
      | some pu =>
          if st.refused.contains pu then
            let stopW := match st.writableUid with | some wu => st.refused.contains wu | none => false
            { st with
              writableUid          := if stopW then none else st.writableUid
              writerReadingStopped := false
              pendingFromWriter    := none }
          else if !st.writableProbe && st.writableUid.isNone then
            if st.usePassive then
              { st with
                writableUid          := some pu
                writerReadingStopped := false
                roUid                := none
                pendingFromWriter    := none
                resumableOnActiveRo  := false
                resumableOnStopping  := false }
            else
              { st with
                roUid               := some pu
                pendingFromWriter   := none
                resumableOnActiveRo := false
                resumableOnStopping := false }
          else
            let bindRes := st.writableUid == some pu
            { st with
              roUid               := some pu
              pendingFromWriter   := none
              resumableOnActiveRo := bindRes
              resumableOnStopping := if bindRes then false else st.resumableOnStopping }
  | AsyncEvent.completeTakeOver =>
      match st.roUid, st.pendingFromRo with
      | some _, some pu =>
          if st.refused.contains pu then
            { st with
              roUid                := none
              pendingFromRo        := none
              writerReadingStopped := if st.resumableOnActiveRo && !st.resumableOnStopping then false else st.writerReadingStopped
              resumableOnActiveRo  := false }
          else
            { st with
              roUid         := some pu
              pendingFromRo := none }
      | _, _ => st
  | AsyncEvent.writableTransientFail =>
      { st with
        writableProbe        := false
        writableUid          := none
        writerReadingStopped := false
        pendingFromWriter    := none
        resumableOnActiveRo  := false
        resumableOnStopping  := false }
  | AsyncEvent.roSupervisorFail =>
      if st.roUid.isNone then st
      else
        { st with
          roUid               := none
          resumableOnActiveRo := false
          resumableOnStopping := st.resumableOnActiveRo || st.resumableOnStopping }
  | AsyncEvent.stoppingRoTerminated =>
      match st.pendingFromRo with
      | some pu =>
          if st.roUid.isSome then st
          else if st.refused.contains pu then
            let wake := st.resumableOnStopping && st.writableUid.isSome && st.pendingFromWriter.isNone
            { st with
              pendingFromRo        := none
              writerReadingStopped := if wake then false else st.writerReadingStopped
              resumableOnStopping  := false }
          else if !st.writableProbe && st.writableUid.isNone && st.usePassive then
            { st with
              writableUid          := some pu
              writerReadingStopped := false
              pendingFromRo        := none
              resumableOnActiveRo  := false
              resumableOnStopping  := false }
          else
            let inherit := st.resumableOnStopping && (st.writableUid == some pu)
            { st with
              roUid                := some pu
              pendingFromRo        := none
              writerReadingStopped := if st.resumableOnStopping && !inherit then false else st.writerReadingStopped
              resumableOnActiveRo  := inherit
              resumableOnStopping  := false }
      | none =>
          if !st.resumableOnStopping then st
          else if st.roUid.isSome && st.roUid == st.writableUid then
            { st with
              resumableOnActiveRo := true
              resumableOnStopping := false }
          else if st.pendingFromWriter.isSome && st.pendingFromWriter == st.writableUid then
            { st with resumableOnStopping := false }
          else
            { st with
              writerReadingStopped := false
              resumableOnStopping  := false }

def ValidAsync (st : AsyncState) : Prop :=
  (∀ u, st.writableUid = some u → u ∉ st.refused) ∧
  (∀ u, st.roUid = some u → u ∉ st.refused) ∧
  (∀ u, st.pendingFromWriter = some u → u ∉ st.refused) ∧
  (∀ u, st.pendingFromRo = some u → u ∉ st.refused) ∧
  (∀ ru wu, st.roUid = some ru → st.writableUid = some wu → ru = wu) ∧
  (∀ pu wu, st.pendingFromWriter = some pu → st.writableUid = some wu → pu = wu) ∧
  (∀ pu, st.pendingFromWriter = some pu → st.writableUid = some pu ∧ st.roUid = none ∧ st.writerReadingStopped = true) ∧
  (∀ pu ru, st.pendingFromRo = some pu → st.roUid = some ru → pu = ru) ∧
  (∀ pu wu, st.pendingFromRo = some pu → st.writableUid = some wu → pu = wu) ∧
  (st.pendingFromWriter = none ∨ st.pendingFromRo = none) ∧
  (st.writableProbe = true → st.writableUid = none ∧ st.writerReadingStopped = false) ∧
  (st.writableUid = none → st.writerReadingStopped = false ∧ st.resumableOnActiveRo = false ∧ st.resumableOnStopping = false) ∧
  (st.resumableOnActiveRo = true → st.roUid.isSome ∧ st.roUid = st.writableUid ∧ st.writerReadingStopped = true) ∧
  (st.resumableOnStopping = true → st.writableUid.isSome ∧ st.writerReadingStopped = true) ∧
  (st.writerReadingStopped = true →
    st.pendingFromWriter = st.writableUid ∨ st.resumableOnActiveRo = true ∨ st.resumableOnStopping = true)

theorem initAsync_valid (usePassive : Bool) : ValidAsync (initAsync usePassive) := by
  dsimp [ValidAsync, initAsync]
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
  all_goals intros; try contradiction
  · exact ⟨rfl, rfl, rfl⟩

theorem not_mem_of_contains_false {xs : List Nat} {u : Nat} (h : xs.contains u = false) : u ∉ xs := by
  intro hm
  have hc : xs.contains u = true := List.elem_eq_true_of_mem hm
  rw [hc] at h
  contradiction

theorem not_mem_fenceOptMismatch {ref : List Nat} {opt : Option Nat} {u : Nat}
    (hu : u ∉ ref) : u ∉ fenceOptMismatch ref opt u := by
  dsimp [fenceOptMismatch]
  cases opt with
  | none => exact hu
  | some oldU =>
      by_cases hEq : (oldU == u) = true
      · simp [hEq, hu]
      · have hEqF : (oldU == u) = false := Bool.eq_false_iff.mpr hEq
        have hNe : u ≠ oldU := fun h => by subst h; simp at hEqF
        simp only [hEqF, Bool.false_eq_true, ↓reduceIte]
        intro hm
        rw [mem_addRef] at hm
        cases hm with
        | inl h1 => exact hNe h1
        | inr h2 => exact hu h2

theorem stepAsync_preserves_valid (st : AsyncState) (ev : AsyncEvent) (hv : ValidAsync st) :
    ValidAsync (stepAsync st ev) := by
  rcases hv with ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
  cases ev with
  | quarantineKnown u =>
      dsimp [stepAsync]
      have hWQ' : ∀ x, (if st.writableUid == some u then none else st.writableUid) = some x → x ∉ addRef st.refused u := by
        intro x hx
        by_cases hwu : (st.writableUid == some u) = true
        · simp [hwu] at hx
        · have hwuf : (st.writableUid == some u) = false := Bool.eq_false_iff.mpr hwu
          simp [hwuf] at hx
          intro hm; rw [mem_addRef] at hm
          cases hm with
          | inl hEq => subst hEq; rw [hx] at hwuf; simp at hwuf
          | inr hIn => exact hWQ x hx hIn
      have hRQ' : ∀ x, (if st.roUid == some u then none else st.roUid) = some x → x ∉ addRef st.refused u := by
        intro x hx
        by_cases hru : (st.roUid == some u) = true
        · simp [hru] at hx
        · have hruf : (st.roUid == some u) = false := Bool.eq_false_iff.mpr hru
          simp [hruf] at hx
          intro hm; rw [mem_addRef] at hm
          cases hm with
          | inl hEq => subst hEq; rw [hx] at hruf; simp at hruf
          | inr hIn => exact hRQ x hx hIn
      have hPWQ' : ∀ x, (if (st.writableUid == some u) || (st.pendingFromWriter == some u) then none else st.pendingFromWriter) = some x → x ∉ addRef st.refused u := by
        intro x hx
        by_cases hc : ((st.writableUid == some u) || (st.pendingFromWriter == some u)) = true
        · simp [hc] at hx
        · have hcf : ((st.writableUid == some u) || (st.pendingFromWriter == some u)) = false := Bool.eq_false_iff.mpr hc
          simp [hcf] at hx
          rcases Bool.or_eq_false_iff.mp hcf with ⟨_, hpf⟩
          intro hm; rw [mem_addRef] at hm
          cases hm with
          | inl hEq => subst hEq; rw [hx] at hpf; simp at hpf
          | inr hIn => exact hPWQ x hx hIn
      have hPRQ' : ∀ x, (if (st.roUid == some u) || (st.pendingFromRo == some u) then none else st.pendingFromRo) = some x → x ∉ addRef st.refused u := by
        intro x hx
        by_cases hc : ((st.roUid == some u) || (st.pendingFromRo == some u)) = true
        · simp [hc] at hx
        · have hcf : ((st.roUid == some u) || (st.pendingFromRo == some u)) = false := Bool.eq_false_iff.mpr hc
          simp [hcf] at hx
          rcases Bool.or_eq_false_iff.mp hcf with ⟨_, hpf⟩
          intro hm; rw [mem_addRef] at hm
          cases hm with
          | inl hEq => subst hEq; rw [hx] at hpf; simp at hpf
          | inr hIn => exact hPRQ x hx hIn
      by_cases hsw : (st.writableUid == some u) = true
      · have hwuEq : st.writableUid = some u := eq_of_beq hsw
        have hProbeF : st.writableProbe = false := by
          by_cases hp : st.writableProbe = true
          · have ⟨hn, _⟩ := hProbe hp; rw [hwuEq] at hn; contradiction
          · exact Bool.eq_false_iff.mpr hp
        simp only [hsw, Bool.true_or, ↓reduceIte]
        dsimp only [ValidAsync]
        refine ⟨?_, hRQ', ?_, hPRQ', ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
        · intro x hx; contradiction
        · intro x hx; contradiction
        · intro ru wu _ hwu; contradiction
        · intro pu wu hpu _; contradiction
        · intro pu hpu; contradiction
        · intro pu ru hpu hru
          by_cases hsr : (st.roUid == some u) = true
          · simp [hsr] at hru
          · have hsrf : (st.roUid == some u) = false := Bool.eq_false_iff.mpr hsr
            simp [hsrf] at hru
            by_cases hpr : (st.pendingFromRo == some u) = true
            · simp [hsrf, hpr] at hpu
            · have hprf : (st.pendingFromRo == some u) = false := Bool.eq_false_iff.mpr hpr
              simp [hsrf, hprf] at hpu
              exact hPRIsoR pu ru hpu hru
        · intro pu wu _ hwu; contradiction
        · intro hp; rw [hProbeF] at hp; contradiction
        · intro _; exact ⟨rfl, rfl, rfl⟩
        · intro h; contradiction
        · intro h; contradiction
        · intro h; contradiction
      · have hswf : (st.writableUid == some u) = false := Bool.eq_false_iff.mpr hsw
        cases hwOpt : st.writableUid with
        | none =>
            rcases hNoW hwOpt with ⟨hStopF, hResAF, hResSF⟩
            have hPWF : st.pendingFromWriter = none := by
              cases hpw : st.pendingFromWriter with
              | none => rfl
              | some pu => have ⟨hw', _, _⟩ := hPWStrong pu hpw; rw [hwOpt] at hw'; contradiction
            have hNoneNe : (none == some u) = false := by rw [← hwOpt]; exact hswf
            simp only [hwOpt, hNoneNe, hStopF, hResAF, hResSF, hPWF, Bool.false_or, Bool.or_self, Bool.false_and, Bool.false_eq_true, ↓reduceIte, ite_self]
            dsimp only [ValidAsync]
            refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
            · intro x hx; simp at hx
            · simpa [hwOpt, hswf] using hRQ'
            · intro x hx; simp at hx
            · simpa [hwOpt, hswf] using hPRQ'
            · intro ru wu _ hwu; simp at hwu
            · intro pu wu hpu _; simp at hpu
            · intro pu hpu; simp at hpu
            · intro pu ru hpu hru
              by_cases hsr : (st.roUid == some u) = true
              · simp [hsr] at hru
              · have hsrf : (st.roUid == some u) = false := Bool.eq_false_iff.mpr hsr
                simp [hsrf] at hru
                by_cases hpr : (st.pendingFromRo == some u) = true
                · simp [hsrf, hpr] at hpu
                · have hprf : (st.pendingFromRo == some u) = false := Bool.eq_false_iff.mpr hpr
                  simp [hsrf, hprf] at hpu
                  exact hPRIsoR pu ru hpu hru
            · intro pu wu _ hwu; simp at hwu
            · intro _; refine ⟨by simp, by simp⟩
            · intro _; refine ⟨by simp, rfl, by simp⟩
            · intro h; contradiction
            · intro h; simp at h
            · intro h; simp at h
        | some wu =>
            have hwuNe : wu ≠ u := by
              intro hEq; subst hEq; rw [hwOpt] at hswf; simp at hswf
            have hsrf : (st.roUid == some u) = false := by
              by_cases hsr : (st.roUid == some u) = true
              · have hruEq : st.roUid = some u := eq_of_beq hsr
                have := hIso u wu hruEq hwOpt
                exact absurd this.symm hwuNe
              · exact Bool.eq_false_iff.mpr hsr
            have hpwf : (st.pendingFromWriter == some u) = false := by
              by_cases hpw : (st.pendingFromWriter == some u) = true
              · have hpuEq : st.pendingFromWriter = some u := eq_of_beq hpw
                have := hPWIso u wu hpuEq hwOpt
                exact absurd this.symm hwuNe
              · exact Bool.eq_false_iff.mpr hpw
            have hprf : (st.pendingFromRo == some u) = false := by
              by_cases hpr : (st.pendingFromRo == some u) = true
              · have hpuEq : st.pendingFromRo = some u := eq_of_beq hpr
                have := hPRIsoW u wu hpuEq hwOpt
                exact absurd this.symm hwuNe
              · exact Bool.eq_false_iff.mpr hpr
            have hProbeF : st.writableProbe = false := by
              by_cases hp : st.writableProbe = true
              · have ⟨hn, _⟩ := hProbe hp; rw [hwOpt] at hn; contradiction
              · exact Bool.eq_false_iff.mpr hp
            have hsw' : (some wu == some u) = false := by rw [← hwOpt]; exact hswf
            simp only [hwOpt, hsw', hsrf, hpwf, hprf, Bool.or_self, Bool.false_and, Bool.false_eq_true, ↓reduceIte]; dsimp only [ValidAsync]
            refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, hOneP, ?_, ?_, ?_, ?_, ?_⟩
            · simpa [hwOpt, hsw'] using hWQ'
            · simpa [hsrf] using hRQ'
            · simpa [hwOpt, hsw', hpwf] using hPWQ'
            · simpa [hsrf, hprf] using hPRQ'
            · simpa [hwOpt] using hIso
            · simpa [hwOpt] using hPWIso
            · simpa [hwOpt] using hPWStrong
            · exact hPRIsoR
            · simpa [hwOpt] using hPRIsoW
            · intro hp; rw [hProbeF] at hp; contradiction
            · intro h; contradiction
            · rw [hwOpt] at hResA; exact hResA
            · rw [hwOpt] at hResS; exact hResS
            · rw [hwOpt] at hNoWedge; exact hNoWedge
  | quarantineUnknown =>
      dsimp [stepAsync, ValidAsync]
      refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
      all_goals intros; try contradiction
      · exact ⟨rfl, rfl, rfl⟩
  | outboundSendProbe =>
      dsimp [stepAsync]
      by_cases hc : (!st.writableProbe && st.writableUid.isNone) = true
      · have hc' := hc; simp only [Bool.and_eq_true] at hc'; rcases hc' with ⟨_, hwNoneB⟩
        have hwNone : st.writableUid = none := Option.isNone_iff_eq_none.mp hwNoneB
        rcases hNoW hwNone with ⟨_, hRA, hRS⟩
        have hPWNone : st.pendingFromWriter = none := by
          cases hpw : st.pendingFromWriter with
          | none => rfl
          | some pu => have ⟨hw', _, _⟩ := hPWStrong pu hpw; rw [hwNone] at hw'; contradiction
        simp only [hc, ↓reduceIte]; simp only [hwNone, hRA, hRS, hPWNone]; dsimp only [ValidAsync]
        refine ⟨?_, hRQ, ?_, hPRQ, ?_, ?_, ?_, hPRIsoR, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
        all_goals intros; try contradiction
        · exact ⟨rfl, rfl⟩
        · exact ⟨rfl, rfl, rfl⟩
      · have hcf : (!st.writableProbe && st.writableUid.isNone) = false := Bool.eq_false_iff.mpr hc
        simp only [hcf, Bool.false_eq_true, ↓reduceIte]
        exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
  | outboundGotUid u =>
      dsimp [stepAsync]
      by_cases hAct : (st.writableProbe || st.writableUid.isSome) = true
      · simp only [hAct, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
        by_cases hRef : st.refused.contains u = true
        · simp only [hRef, ↓reduceIte]; dsimp only [ValidAsync]
          refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
          · intro x hx; contradiction
          · intro x hx
            by_cases hru : (st.roUid == some u) = true
            · simp [hru] at hx
            · have hruf : (st.roUid == some u) = false := Bool.eq_false_iff.mpr hru
              simp [hruf] at hx
              exact hRQ x hx
          · intro x hx; contradiction
          · intro x hx
            by_cases hc : ((st.roUid == some u) || (st.pendingFromRo == some u)) = true
            · simp [hc] at hx
            · have hcf : ((st.roUid == some u) || (st.pendingFromRo == some u)) = false := Bool.eq_false_iff.mpr hc
              simp [hcf] at hx
              exact hPRQ x hx
          · intro ru wu _ hwu; contradiction
          · intro pu wu hpu _; contradiction
          · intro pu hpu; contradiction
          · intro pu ru hpu hru
            by_cases hsr : (st.roUid == some u) = true
            · simp [hsr] at hru
            · have hsrf : (st.roUid == some u) = false := Bool.eq_false_iff.mpr hsr
              simp [hsrf] at hru
              by_cases hpr : (st.pendingFromRo == some u) = true
              · simp [hsrf, hpr] at hpu
              · have hprf : (st.pendingFromRo == some u) = false := Bool.eq_false_iff.mpr hpr
                simp [hsrf, hprf] at hpu
                exact hPRIsoR pu ru hpu hru
          · intro pu wu _ hwu; contradiction
          · intro h; contradiction
          · intro _; exact ⟨rfl, rfl, rfl⟩
          · intro h; contradiction
          · intro h; contradiction
          · intro h; contradiction
        · have hRefF : st.refused.contains u = false := Bool.eq_false_iff.mpr hRef
          have huNotIn : u ∉ st.refused := not_mem_of_contains_false hRefF
          have huNotIn4 : u ∉ fenceOptMismatch (fenceOptMismatch (fenceOptMismatch (fenceOptMismatch st.refused st.writableUid u) st.roUid u) st.pendingFromWriter u) st.pendingFromRo u :=
            not_mem_fenceOptMismatch (not_mem_fenceOptMismatch (not_mem_fenceOptMismatch (not_mem_fenceOptMismatch huNotIn)))
          simp only [hRefF, Bool.false_eq_true, ↓reduceIte]; dsimp only [ValidAsync]
          refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
          · intro x hx; injection hx with hx'; subst hx'; exact huNotIn4
          · intro x hx
            by_cases hkr : (st.roUid == some u) = true
            · simp [hkr] at hx
              have hruEq : st.roUid = some u := eq_of_beq hkr
              rw [hruEq] at hx; injection hx with hx'; subst hx'; exact huNotIn4
            · have hkrf : (st.roUid == some u) = false := Bool.eq_false_iff.mpr hkr
              simp [hkrf] at hx
          · intro x hx; contradiction
          · intro x hx
            by_cases hkp : (st.pendingFromRo == some u) = true
            · simp [hkp] at hx
              have hpuEq : st.pendingFromRo = some u := eq_of_beq hkp
              rw [hpuEq] at hx; injection hx with hx'; subst hx'; exact huNotIn4
            · have hkpf : (st.pendingFromRo == some u) = false := Bool.eq_false_iff.mpr hkp
              simp [hkpf] at hx
          · intro ru wu hru hwu
            injection hwu with hwu'; subst hwu'
            by_cases hkr : (st.roUid == some u) = true
            · simp [hkr] at hru
              have hruEq : st.roUid = some u := eq_of_beq hkr
              rw [hruEq] at hru; injection hru with hru'; exact hru'.symm
            · have hkrf : (st.roUid == some u) = false := Bool.eq_false_iff.mpr hkr
              simp [hkrf] at hru
          · intro pu wu hpu _; contradiction
          · intro pu hpu; contradiction
          · intro pu ru hpu hru
            by_cases hkr : (st.roUid == some u) = true
            · simp [hkr] at hru
              have hruEq : st.roUid = some u := eq_of_beq hkr
              rw [hruEq] at hru; injection hru with hru'
              by_cases hkp : (st.pendingFromRo == some u) = true
              · simp [hkp] at hpu
                have hpuEq : st.pendingFromRo = some u := eq_of_beq hkp
                rw [hpuEq] at hpu; injection hpu with hpu'
                exact hpu'.symm.trans hru'
              · have hkpf : (st.pendingFromRo == some u) = false := Bool.eq_false_iff.mpr hkp
                simp [hkpf] at hpu
            · have hkrf : (st.roUid == some u) = false := Bool.eq_false_iff.mpr hkr
              simp [hkrf] at hru
          · intro pu wu hpu hwu
            injection hwu with hwu'
            by_cases hkp : (st.pendingFromRo == some u) = true
            · simp [hkp] at hpu
              have hpuEq : st.pendingFromRo = some u := eq_of_beq hkp
              rw [hpuEq] at hpu; injection hpu with hpu'
              exact hpu'.symm.trans hwu'
            · have hkpf : (st.pendingFromRo == some u) = false := Bool.eq_false_iff.mpr hkp
              simp [hkpf] at hpu
          · intro h; contradiction
          · intro h; contradiction
          · intro h; contradiction
          · intro h; contradiction
          · intro h; contradiction
      · have hActF : (st.writableProbe || st.writableUid.isSome) = false := Bool.eq_false_iff.mpr hAct
        simp only [hActF, Bool.not_false, ↓reduceIte]
        exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
  | inboundConnect u =>
      dsimp [stepAsync]
      by_cases hRef : st.refused.contains u = true
      · simp only [hRef, ↓reduceIte]
        exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
      · have hRefF : st.refused.contains u = false := Bool.eq_false_iff.mpr hRef
        have huNotIn : u ∉ st.refused := not_mem_of_contains_false hRefF
        have huNotIn2 : u ∉ fenceOptMismatch (fenceOptMismatch st.refused st.pendingFromWriter u) st.pendingFromRo u :=
          not_mem_fenceOptMismatch (not_mem_fenceOptMismatch huNotIn)
        simp only [hRefF, Bool.false_eq_true, ↓reduceIte]
        cases hRo : st.roUid with
        | some ru =>
            by_cases hSameR : (ru == u) = true
            · have hruEq : ru = u := eq_of_beq hSameR
              subst hruEq
              simp only [beq_self_eq_true, ↓reduceIte]
              have huNotIn3 : ru ∉ fenceOptMismatch (fenceOptMismatch (fenceOptMismatch st.refused st.pendingFromWriter ru) st.pendingFromRo ru) st.writableUid ru :=
                not_mem_fenceOptMismatch huNotIn2
              by_cases hkw : (st.writableUid == some ru) = true
              · have hwuEq : st.writableUid = some ru := eq_of_beq hkw
                have hProbeF : st.writableProbe = false := by
                  by_cases hp : st.writableProbe = true
                  · have ⟨hn, _⟩ := hProbe hp; rw [hwuEq] at hn; contradiction
                  · exact Bool.eq_false_iff.mpr hp
                have hPWF : st.pendingFromWriter = none := by
                  cases hpw : st.pendingFromWriter with
                  | none => rfl
                  | some pu => have ⟨_, hrn, _⟩ := hPWStrong pu hpw; rw [hRo] at hrn; contradiction
                rw [hwuEq] at huNotIn3
                simp only [hwuEq, hRo, beq_self_eq_true, ↓reduceIte]
                dsimp only [ValidAsync]
                refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                · intro x hx; contradiction
                · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                · intro a b ha hb; injection ha with ha'; injection hb with hb'; exact ha'.symm.trans hb'
                · intro pu wu hpu _; contradiction
                · intro pu hpu; contradiction
                · intro a b ha hb; injection ha with ha'; injection hb with hb'; exact ha'.symm.trans hb'
                · intro a b ha hb; injection ha with ha'; injection hb with hb'; exact ha'.symm.trans hb'
                · intro hp; rw [hProbeF] at hp; contradiction
                · intro h; contradiction
                · intro hra
                  have ⟨_, _, hst⟩ := hResA hra
                  exact ⟨rfl, rfl, hst⟩
                · intro hrs
                  have ⟨_, hst⟩ := hResS hrs
                  exact ⟨rfl, hst⟩
                · intro hst
                  rcases hNoWedge hst with hpw | hra | hrs
                  · rw [hPWF, hwuEq] at hpw; contradiction
                  · exact Or.inr (Or.inl hra)
                  · exact Or.inr (Or.inr hrs)
              · have hkwf : (st.writableUid == some ru) = false := Bool.eq_false_iff.mpr hkw
                simp only [hkwf, Bool.false_eq_true, ↓reduceIte, hRo]; dsimp only [ValidAsync]
                refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                · intro x hx; contradiction
                · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                · intro x hx; contradiction
                · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                · intro a b _ hb; contradiction
                · intro a b ha _; contradiction
                · intro a ha; contradiction
                · intro a b ha hb; injection ha with ha'; injection hb with hb'; exact ha'.symm.trans hb'
                · intro a b _ hb; contradiction
                · intro _; exact ⟨rfl, rfl⟩
                · intro _; exact ⟨rfl, rfl, rfl⟩
                · intro h; contradiction
                · intro h; contradiction
                · intro h; contradiction
            · have hSameRF : (ru == u) = false := Bool.eq_false_iff.mpr hSameR
              have hruNe : u ≠ ru := fun h => by subst h; simp at hSameRF
              have huNotIn3 : u ∉ addRef (fenceOptMismatch (fenceOptMismatch st.refused st.pendingFromWriter u) st.pendingFromRo u) ru := by
                intro hm; rw [mem_addRef] at hm
                cases hm with | inl h1 => exact hruNe h1 | inr h2 => exact huNotIn2 h2
              simp only [hSameRF, Bool.false_eq_true, ↓reduceIte]
              cases hW : st.writableUid with
              | some wu =>
                  have hProbeF : st.writableProbe = false := by
                    by_cases hp : st.writableProbe = true
                    · have ⟨hn, _⟩ := hProbe hp; rw [hW] at hn; contradiction
                    · exact Bool.eq_false_iff.mpr hp
                  by_cases hwuU : (wu == u) = true
                  · have hwuEq : wu = u := eq_of_beq hwuU
                    subst hwuEq
                    simp only [beq_self_eq_true, ↓reduceIte, hW]; dsimp only [ValidAsync]
                    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inr rfl, ?_, ?_, ?_, ?_, ?_⟩
                    · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                    · intro x hx; contradiction
                    · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                    · intro x hx; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha hb; injection ha with ha'; injection hb with hb'; exact ha'.symm.trans hb'
                    · intro a ha; injection ha with ha'; subst ha'; exact ⟨rfl, rfl, rfl⟩
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro hp; rw [hProbeF] at hp; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro _; exact Or.inl rfl
                  · have hwuUF : (wu == u) = false := Bool.eq_false_iff.mpr hwuU
                    have hwuNe : u ≠ wu := fun h => by subst h; simp at hwuUF
                    have huNotIn4 : u ∉ addRef (addRef (fenceOptMismatch (fenceOptMismatch st.refused st.pendingFromWriter u) st.pendingFromRo u) ru) wu := by
                      intro hm; rw [mem_addRef] at hm
                      cases hm with | inl h1 => exact hwuNe h1 | inr h2 => exact huNotIn3 h2
                    simp only [hwuUF, Bool.false_eq_true, ↓reduceIte]
                    cases hPass : st.usePassive <;> (simp only [Bool.false_eq_true, ↓reduceIte]; dsimp only [ValidAsync])
                    · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                      · intro x hx; contradiction
                      · intro x hx; injection hx with hx'; subst hx'; exact huNotIn4
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro a b _ hb; contradiction
                      · intro a b ha _; contradiction
                      · intro a ha; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro h; contradiction
                      · intro _; exact ⟨rfl, rfl, rfl⟩
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                    · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                      · intro x hx; injection hx with hx'; subst hx'; exact huNotIn4
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro a ha; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
              | none =>
                  rcases hNoW hW with ⟨hStopF, _, _⟩
                  by_cases hPr : st.writableProbe = true
                  · simp only [hPr, ↓reduceIte, hW, hStopF]; dsimp only [ValidAsync]
                    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                    · intro x hx; contradiction
                    · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a b _ hb; contradiction
                    · intro a b ha _; contradiction
                    · intro a ha; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro _; exact ⟨rfl, rfl⟩
                    · intro _; exact ⟨rfl, rfl, rfl⟩
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                  · have hPrF : st.writableProbe = false := Bool.eq_false_iff.mpr hPr
                    simp only [hPrF, Bool.false_eq_true, ↓reduceIte]
                    cases hPass : st.usePassive <;> (simp only [Bool.false_eq_true, ↓reduceIte, hW, hStopF, hPrF]; dsimp only [ValidAsync])
                    · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                      · intro x hx; contradiction
                      · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro a b _ hb; contradiction
                      · intro a b ha _; contradiction
                      · intro a ha; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro h; contradiction
                      · intro _; exact ⟨rfl, rfl, rfl⟩
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                    · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                      · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro a ha; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
        | none =>
            cases hW : st.writableUid with
            | some wu =>
                have hProbeF : st.writableProbe = false := by
                  by_cases hp : st.writableProbe = true
                  · have ⟨hn, _⟩ := hProbe hp; rw [hW] at hn; contradiction
                  · exact Bool.eq_false_iff.mpr hp
                by_cases hwuU : (wu == u) = true
                · have hwuEq : wu = u := eq_of_beq hwuU
                  subst hwuEq
                  simp only [beq_self_eq_true, ↓reduceIte, hW, hRo, hProbeF]; dsimp only [ValidAsync]
                  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inr rfl, ?_, ?_, ?_, ?_, ?_⟩
                  · intro x hx; injection hx with hx'; subst hx'; exact huNotIn2
                  · intro x hx; contradiction
                  · intro x hx; injection hx with hx'; subst hx'; exact huNotIn2
                  · intro x hx; contradiction
                  · intro a b ha _; contradiction
                  · intro a b ha hb; injection ha with ha'; injection hb with hb'; exact ha'.symm.trans hb'
                  · intro a ha; injection ha with ha'; subst ha'; exact ⟨rfl, rfl, rfl⟩
                  · intro a b ha _; contradiction
                  · intro a b ha _; contradiction
                  · intro h; contradiction
                  · intro h; contradiction
                  · intro h; contradiction
                  · intro h; contradiction
                  · intro _; exact Or.inl rfl
                · have hwuUF : (wu == u) = false := Bool.eq_false_iff.mpr hwuU
                  have hwuNe : u ≠ wu := fun h => by subst h; simp at hwuUF
                  have huNotIn3 : u ∉ addRef (fenceOptMismatch (fenceOptMismatch st.refused st.pendingFromWriter u) st.pendingFromRo u) wu := by
                    intro hm; rw [mem_addRef] at hm
                    cases hm with | inl h1 => exact hwuNe h1 | inr h2 => exact huNotIn2 h2
                  simp only [hwuUF, Bool.false_eq_true, ↓reduceIte]
                  cases hPass : st.usePassive <;> (simp only [Bool.false_eq_true, ↓reduceIte, hRo, hProbeF]; dsimp only [ValidAsync])
                  · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                    · intro x hx; contradiction
                    · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a b _ hb; contradiction
                    · intro a b ha _; contradiction
                    · intro a ha; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro h; contradiction
                    · intro _; exact ⟨rfl, rfl, rfl⟩
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                  · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                    · intro x hx; injection hx with hx'; subst hx'; exact huNotIn3
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro a ha; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
            | none =>
                rcases hNoW hW with ⟨hStopF, _, _⟩
                by_cases hPr : st.writableProbe = true
                · simp only [hPr, ↓reduceIte, hW, hStopF]; dsimp only [ValidAsync]
                  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                  · intro x hx; contradiction
                  · intro x hx; injection hx with hx'; subst hx'; exact huNotIn2
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro a b _ hb; contradiction
                  · intro a b ha _; contradiction
                  · intro a ha; contradiction
                  · intro a b ha _; contradiction
                  · intro a b ha _; contradiction
                  · intro _; exact ⟨rfl, rfl⟩
                  · intro _; exact ⟨rfl, rfl, rfl⟩
                  · intro h; contradiction
                  · intro h; contradiction
                  · intro h; contradiction
                · have hPrF : st.writableProbe = false := Bool.eq_false_iff.mpr hPr
                  simp only [hPrF, Bool.false_eq_true, ↓reduceIte]
                  cases hPass : st.usePassive <;> (simp only [Bool.false_eq_true, ↓reduceIte, hW, hRo, hStopF, hPrF]; dsimp only [ValidAsync])
                  · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                    · intro x hx; contradiction
                    · intro x hx; injection hx with hx'; subst hx'; exact huNotIn2
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a b _ hb; contradiction
                    · intro a b ha _; contradiction
                    · intro a ha; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro h; contradiction
                    · intro _; exact ⟨rfl, rfl, rfl⟩
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                  · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                    · intro x hx; injection hx with hx'; subst hx'; exact huNotIn2
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro a ha; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
  | completeStopReading =>
      dsimp [stepAsync]
      cases hPW : st.pendingFromWriter with
      | none =>
          exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
      | some pu =>
          have ⟨hWpu, _, hStopT⟩ := hPWStrong pu hPW
          have hpuNotIn : pu ∉ st.refused := hPWQ pu hPW
          have hRefF : st.refused.contains pu = false := by
            by_cases hc : st.refused.contains pu = true
            · exact absurd (List.mem_of_elem_eq_true hc) hpuNotIn
            · exact Bool.eq_false_iff.mpr hc
          have hPRNone : st.pendingFromRo = none := by
            cases hOneP with
            | inl h1 => rw [hPW] at h1; contradiction
            | inr h2 => exact h2
          have hProbeF : st.writableProbe = false := by
            by_cases hp : st.writableProbe = true
            · have ⟨hn, _⟩ := hProbe hp; rw [hWpu] at hn; contradiction
            · exact Bool.eq_false_iff.mpr hp
          simp only [hRefF, Bool.false_eq_true, ↓reduceIte, hWpu, Option.isNone_some, Bool.and_false, beq_self_eq_true, hPRNone, hProbeF, hStopT]; dsimp only [ValidAsync]
          refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
          · intro x hx; injection hx with hx'; subst hx'; exact hpuNotIn
          · intro x hx; injection hx with hx'; subst hx'; exact hpuNotIn
          · intro x hx; contradiction
          · intro x hx; contradiction
          · intro a b ha hb; injection ha with ha'; injection hb with hb'; exact ha'.symm.trans hb'
          · intro a b ha _; contradiction
          · intro a ha; contradiction
          · intro a b ha _; contradiction
          · intro a b ha _; contradiction
          · intro h; contradiction
          · intro h; contradiction
          · intro _; exact ⟨rfl, rfl, rfl⟩
          · intro h; contradiction
          · intro _; exact Or.inr (Or.inl rfl)
  | completeTakeOver =>
      dsimp [stepAsync]
      cases hRo : st.roUid with
      | none =>
          exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
      | some ru =>
          cases hPR : st.pendingFromRo with
          | none =>
              exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
          | some pu =>
              have hpuEqRu : pu = ru := hPRIsoR pu ru hPR hRo
              subst hpuEqRu
              have hpuNotIn : pu ∉ st.refused := hPRQ pu hPR
              have hRefF : st.refused.contains pu = false := by
                by_cases hc : st.refused.contains pu = true
                · exact absurd (List.mem_of_elem_eq_true hc) hpuNotIn
                · exact Bool.eq_false_iff.mpr hc
              have hPWNone : st.pendingFromWriter = none := by
                cases hOneP with
                | inl h1 => exact h1
                | inr h2 => rw [hPR] at h2; contradiction
              simp only [hRefF, Bool.false_eq_true, ↓reduceIte, hPWNone]; dsimp only [ValidAsync]
              refine ⟨hWQ, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, hProbe, hNoW, ?_, hResS, ?_⟩
              · intro x hx; injection hx with hx'; subst hx'; exact hpuNotIn
              · intro x hx; contradiction
              · intro x hx; contradiction
              · intro a b ha hb; injection ha with ha'; subst ha'; exact hIso pu b hRo hb
              · intro a b ha _; contradiction
              · intro a ha; contradiction
              · intro a b ha _; contradiction
              · intro a b ha _; contradiction
              · intro hra; have ⟨_, hEq, hst⟩ := hResA hra; rw [hRo] at hEq; exact ⟨rfl, hEq, hst⟩
              · intro hst
                rcases hNoWedge hst with hpw | hra | hrs
                · rw [hPWNone] at hpw
                  exact Or.inl hpw
                · exact Or.inr (Or.inl hra)
                · exact Or.inr (Or.inr hrs)
  | writableTransientFail =>
      dsimp [stepAsync, ValidAsync]
      refine ⟨?_, hRQ, ?_, hPRQ, ?_, ?_, ?_, hPRIsoR, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
      all_goals intros; try contradiction
      · exact ⟨rfl, rfl, rfl⟩
  | roSupervisorFail =>
      dsimp [stepAsync]
      cases hRo : st.roUid with
      | none =>
          simp only [Option.isNone_none, ↓reduceIte]
          exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
      | some ru =>
          have hPWNone : st.pendingFromWriter = none := by
            cases hpw : st.pendingFromWriter with
            | none => rfl
            | some pu => have ⟨_, hrn, _⟩ := hPWStrong pu hpw; rw [hRo] at hrn; contradiction
          simp only [Option.isNone_some, Bool.false_eq_true, ↓reduceIte, hPWNone]; dsimp only [ValidAsync]
          refine ⟨hWQ, ?_, ?_, hPRQ, ?_, ?_, ?_, ?_, hPRIsoW, Or.inl rfl, hProbe, ?_, ?_, ?_, ?_⟩
          · intro x hx; contradiction
          · intro x hx; contradiction
          · intro a b ha _; contradiction
          · intro a b ha _; contradiction
          · intro a ha; contradiction
          · intro a b _ hb; contradiction
          · intro hwn
            rcases hNoW hwn with ⟨hsf, hraf, hrsf⟩
            simp [hsf, hraf, hrsf]
          · intro h; contradiction
          · intro hor
            simp only [Bool.or_eq_true] at hor
            rcases hor with hra | hrs
            · have ⟨_, hEq, hst⟩ := hResA hra
              rw [hRo] at hEq
              refine ⟨?_, hst⟩
              rw [← hEq]; simp
            · exact hResS hrs
          · intro hst
            rcases hNoWedge hst with hpw | hra | hrs
            · rw [hPWNone] at hpw
              rcases hNoW hpw.symm with ⟨hsf, _, _⟩
              rw [hsf] at hst; contradiction
            · simp [hra]
            · simp [hrs]
  | stoppingRoTerminated =>
      dsimp [stepAsync]
      cases hPR : st.pendingFromRo with
      | some pu =>
          have hpuNotIn : pu ∉ st.refused := hPRQ pu hPR
          have hRefF : st.refused.contains pu = false := by
            by_cases hc : st.refused.contains pu = true
            · exact absurd (List.mem_of_elem_eq_true hc) hpuNotIn
            · exact Bool.eq_false_iff.mpr hc
          have hPWNone : st.pendingFromWriter = none := by
            cases hOneP with
            | inl h1 => exact h1
            | inr h2 => rw [hPR] at h2; contradiction
          cases hRo : st.roUid with
          | some _ =>
              simp only [Option.isSome_some, ↓reduceIte]
              exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩
          | none =>
              have hRAF : st.resumableOnActiveRo = false := by
                by_cases hra : st.resumableOnActiveRo = true
                · have ⟨hsm, _, _⟩ := hResA hra; rw [hRo] at hsm; contradiction
                · exact Bool.eq_false_iff.mpr hra
              simp only [Option.isSome_none, Bool.false_eq_true, ↓reduceIte, hRefF]
              cases hW : st.writableUid with
              | none =>
                  rcases hNoW hW with ⟨hStopF, _, hRSF⟩
                  by_cases hPr : st.writableProbe = true
                  · simp only [hPr, Bool.not_true, Bool.false_and, Bool.false_eq_true, ↓reduceIte, hW, hPWNone, hRSF, hStopF]; dsimp only [ValidAsync]
                    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                    · intro x hx; contradiction
                    · intro x hx; injection hx with hx'; subst hx'; exact hpuNotIn
                    · intro x hx; contradiction
                    · intro x hx; contradiction
                    · intro a b _ hb; contradiction
                    · intro a b ha _; contradiction
                    · intro a ha; contradiction
                    · intro a b ha _; contradiction
                    · intro a b ha _; contradiction
                    · intro _; exact ⟨rfl, rfl⟩
                    · intro _; exact ⟨rfl, rfl, rfl⟩
                    · intro h; contradiction
                    · intro h; contradiction
                    · intro h; contradiction
                  · have hPrF : st.writableProbe = false := Bool.eq_false_iff.mpr hPr
                    simp only [hPrF, Bool.not_false, Option.isNone_none, Bool.true_and]
                    cases hPass : st.usePassive <;> (simp only [Bool.false_eq_true, ↓reduceIte, hW, hPWNone, hRSF, hStopF, hPrF]; dsimp only [ValidAsync])
                    · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                      · intro x hx; contradiction
                      · intro x hx; injection hx with hx'; subst hx'; exact hpuNotIn
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro a b _ hb; contradiction
                      · intro a b ha _; contradiction
                      · intro a ha; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro h; contradiction
                      · intro _; exact ⟨rfl, rfl, rfl⟩
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                    · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                      · intro x hx; injection hx with hx'; subst hx'; exact hpuNotIn
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro x hx; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro a ha; contradiction
                      · intro a b ha _; contradiction
                      · intro a b ha _; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
                      · intro h; contradiction
              | some wu =>
                  have hpuEqWu : pu = wu := hPRIsoW pu wu hPR hW
                  subst hpuEqWu
                  have hProbeF : st.writableProbe = false := by
                    by_cases hp : st.writableProbe = true
                    · have ⟨hn, _⟩ := hProbe hp; rw [hW] at hn; contradiction
                    · exact Bool.eq_false_iff.mpr hp
                  simp only [Option.isNone_some, Bool.and_false, Bool.false_and, Bool.false_eq_true, ↓reduceIte, beq_self_eq_true, Bool.and_true, Bool.not_not, hPWNone, hProbeF, hRAF]; dsimp only [ValidAsync]
                  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                  · intro x hx; injection hx with hx'; subst hx'; exact hWQ pu hW
                  · intro x hx; injection hx with hx'; subst hx'; exact hpuNotIn
                  · intro x hx; contradiction
                  · intro x hx; contradiction
                  · intro a b ha hb; injection ha with ha'; injection hb with hb'; exact ha'.symm.trans hb'
                  · intro a b ha _; contradiction
                  · intro a ha; contradiction
                  · intro a b ha _; contradiction
                  · intro a b ha _; contradiction
                  · intro h; contradiction
                  · intro h; contradiction
                  · intro hrs
                    have ⟨_, hst⟩ := hResS hrs
                    simp [hrs, hst]
                  · intro h; contradiction
                  · intro hst
                    by_cases hrs : st.resumableOnStopping = true
                    · simp [hrs]
                    · have hrsf : st.resumableOnStopping = false := Bool.eq_false_iff.mpr hrs
                      rcases hNoWedge (by simpa [hrsf] using hst) with hpw | hra | hrs'
                      · rw [hPWNone, hW] at hpw; contradiction
                      · rw [hRAF] at hra; contradiction
                      · rw [hrsf] at hrs'; contradiction
      | none =>
          by_cases hRS : st.resumableOnStopping = true
          · simp only [hRS, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
            have ⟨hWSome, hStopT⟩ := hResS hRS
            rcases Option.isSome_iff_exists.mp hWSome with ⟨wu, hW⟩
            have hProbeF : st.writableProbe = false := by
              by_cases hp : st.writableProbe = true
              · have ⟨hn, _⟩ := hProbe hp; rw [hW] at hn; contradiction
              · exact Bool.eq_false_iff.mpr hp
            by_cases hActRo : (st.roUid.isSome && (st.roUid == st.writableUid)) = true
            · have hActRo' := hActRo; simp only [Bool.and_eq_true] at hActRo'; rcases hActRo' with ⟨hRoS, hRoEqW⟩
              have hRoEq : st.roUid = st.writableUid := eq_of_beq hRoEqW
              simp only [hActRo, ↓reduceIte, hPR, hProbeF]; dsimp only [ValidAsync]
              refine ⟨hWQ, hRQ, hPWQ, ?_, hIso, hPWIso, hPWStrong, ?_, ?_, Or.inr rfl, ?_, ?_, ?_, ?_, ?_⟩
              · intro x hx; contradiction
              · intro a b ha _; contradiction
              · intro a b ha _; contradiction
              · intro h; contradiction
              · rw [hW]; intro h; contradiction
              · intro _; exact ⟨hRoS, hRoEq, hStopT⟩
              · intro h; contradiction
              · intro _; exact Or.inr (Or.inl rfl)
            · have hActRoF : (st.roUid.isSome && (st.roUid == st.writableUid)) = false := Bool.eq_false_iff.mpr hActRo
              simp only [hActRoF, Bool.false_eq_true, ↓reduceIte]
              by_cases hPendW : (st.pendingFromWriter.isSome && (st.pendingFromWriter == st.writableUid)) = true
              · have hPendW' := hPendW; simp only [Bool.and_eq_true] at hPendW'; rcases hPendW' with ⟨_, hPWEqB⟩
                have hPWEq : st.pendingFromWriter = st.writableUid := eq_of_beq hPWEqB
                simp only [hPendW, ↓reduceIte, hPR, hProbeF]; dsimp only [ValidAsync]
                refine ⟨hWQ, hRQ, hPWQ, ?_, hIso, hPWIso, hPWStrong, ?_, ?_, Or.inr rfl, ?_, ?_, hResA, ?_, ?_⟩
                · intro x hx; contradiction
                · intro a b ha _; contradiction
                · intro a b ha _; contradiction
                · intro h; contradiction
                · rw [hW]; intro h; contradiction
                · intro h; contradiction
                · intro _; exact Or.inl hPWEq
              · have hPendWF : (st.pendingFromWriter.isSome && (st.pendingFromWriter == st.writableUid)) = false := Bool.eq_false_iff.mpr hPendW
                have hRAF : st.resumableOnActiveRo = false := by
                  by_cases hra : st.resumableOnActiveRo = true
                  · have ⟨hRoS, hRoEq, _⟩ := hResA hra
                    have hRoEqB : (st.roUid == st.writableUid) = true := beq_iff_eq.mpr hRoEq
                    rw [hRoS, hRoEqB] at hActRoF; simp at hActRoF
                  · exact Bool.eq_false_iff.mpr hra
                have hPWNone : st.pendingFromWriter = none := by
                  cases hpw : st.pendingFromWriter with
                  | none => rfl
                  | some pu =>
                      have ⟨hw', _, _⟩ := hPWStrong pu hpw
                      have hEq : st.pendingFromWriter = st.writableUid := by rw [hpw, hw']
                      have hEqB : (st.pendingFromWriter == st.writableUid) = true := beq_iff_eq.mpr hEq
                      rw [hpw] at hPendWF
                      have hEqB' : (some pu == st.writableUid) = true := by rw [← hpw]; exact hEqB
                      simp [hEqB'] at hPendWF
                simp only [hPendWF, Bool.false_eq_true, ↓reduceIte, hPR, hPWNone, hRAF, hProbeF]; dsimp only [ValidAsync]
                refine ⟨hWQ, hRQ, ?_, ?_, hIso, ?_, ?_, ?_, ?_, Or.inl rfl, ?_, ?_, ?_, ?_, ?_⟩
                · intro x hx; contradiction
                · intro x hx; contradiction
                · intro a b ha _; contradiction
                · intro a ha; contradiction
                · intro a b ha _; contradiction
                · intro a b ha _; contradiction
                · intro h; contradiction
                · rw [hW]; intro h; contradiction
                · intro h; contradiction
                · intro h; contradiction
                · intro h; contradiction
          · have hRSF : st.resumableOnStopping = false := Bool.eq_false_iff.mpr hRS
            simp only [hRSF, Bool.not_false, ↓reduceIte]
            exact ⟨hWQ, hRQ, hPWQ, hPRQ, hIso, hPWIso, hPWStrong, hPRIsoR, hPRIsoW, hOneP, hProbe, hNoW, hResA, hResS, hNoWedge⟩

/-- REPAIR THEOREM 5 (Unbounded Async Trace-Induction Safety):
    For BOTH `usePassive = true` and `usePassive = false` and across ANY arbitrarily long sequence
    of asynchronous events (`quarantineKnown`, `quarantineUnknown`, `outboundSendProbe`,
    `outboundGotUid`, `inboundConnect`, `completeStopReading`, `completeTakeOver`,
    `writableTransientFail`, `roSupervisorFail`, `stoppingRoTerminated`), the repaired
    `EndpointManager` preserves ALL 15 safety & liveness invariants (`ValidAsync`)! -/
theorem repaired_full_async_manager_unbounded_safety (usePassive : Bool) (trace : List AsyncEvent) :
    ValidAsync (trace.foldl stepAsync (initAsync usePassive)) := by
  have hGen : ∀ (evs : List AsyncEvent) (s : AsyncState), ValidAsync s → ValidAsync (evs.foldl stepAsync s) := by
    intro evs
    induction evs with
    | nil => intro s hs; exact hs
    | cons e es ih =>
        intro s hs
        exact ih (stepAsync s e) (stepAsync_preserves_valid s e hs)
  exact hGen trace (initAsync usePassive) (initAsync_valid usePassive)

end AsyncHandoffAndGotUidIsolationModel

/- ============================================================================
   6. SystemMessage Failed(ro) Preemption, Tokenized StopReading & Atomic Prune
      (PR #4495 commit 53c930561e adversarial review hardening)
   ============================================================================ -/
namespace PreemptionAndTokenHandoffModel

/-- 6.1 Unknown-UID `Quarantine(address, None)` gating order (R1-B2) -/
inductive SimplePolicy where
  | none
  | pass (ep : Nat) (uid : Nat)
  | gated
  deriving DecidableEq, Repr

structure UnknownQuarState where
  policy        : SimplePolicy
  pendingHandle : Option Nat
  sentQuarPdu   : Bool
  deriving DecidableEq, Repr

def buggyUnknownQuar (st : UnknownQuarState) : UnknownQuarState :=
  -- Buggy order: stopQuarantinedInbound ran first and unregistered ep from policy!
  let polAfterDrop :=
    match st.policy, st.pendingHandle with
    | .pass _ _, some _ => SimplePolicy.none
    | p, _              => p
  let polFinal :=
    match polAfterDrop with
    | .pass _ _ => SimplePolicy.gated
    | p         => p
  { policy := polFinal, pendingHandle := none, sentQuarPdu := false }

def repairedUnknownQuar (st : UnknownQuarState) : UnknownQuarState :=
  -- Repaired order: markAsFailed gates Pass FIRST, then stopQuarantinedInbound drops pending handle
  let polFinal :=
    match st.policy with
    | .pass _ _ => SimplePolicy.gated
    | p         => p
  { policy := polFinal, pendingHandle := none, sentQuarPdu := false }

theorem buggy_unknown_uid_quarantine_unregisters_before_gating :
    let s0 : UnknownQuarState := { policy := .pass 1 41, pendingHandle := some 41, sentQuarPdu := false }
    (buggyUnknownQuar s0).policy = .none := by
  decide

theorem repaired_unknown_uid_quarantine_preserves_gated_policy (ep uid : Nat) :
    let s0 : UnknownQuarState := { policy := .pass ep uid, pendingHandle := some uid, sentQuarPdu := false }
    let s1 := repairedUnknownQuar s0
    s1.policy = .gated ∧ s1.pendingHandle = none ∧ s1.sentQuarPdu = false := by
  dsimp [repairedUnknownQuar]
  exact ⟨rfl, rfl, rfl⟩

/-- 6.2 Quarantined `GotUid` preserving healthy different-UID pending handoff (R1-B3) -/
structure QuarGotUidState where
  quarantinedUids    : List Nat
  pendingHandleUid   : Option Nat
  sentQuarToPending  : Bool
  rescuedPendingUid  : Option Nat
  deriving DecidableEq, Repr

def buggyQuarGotUid (st : QuarGotUidState) (_gotUid : Nat) : QuarGotUidState :=
  -- Buggy: unconditionally sent AssociationHandle.Quarantined to pendingReadHandoffs(ep)
  { st with pendingHandleUid := none, sentQuarToPending := st.pendingHandleUid.isSome }

def repairedQuarGotUid (st : QuarGotUidState) (gotUid : Nat) : QuarGotUidState :=
  match st.pendingHandleUid with
  | some pUid =>
      if pUid == gotUid || st.quarantinedUids.contains pUid then
        { st with pendingHandleUid := none, sentQuarToPending := true }
      else
        -- Healthy different-UID pending handoff stays in pendingReadHandoffs and is rescued on Terminated
        { st with pendingHandleUid := none, sentQuarToPending := false, rescuedPendingUid := some pUid }
  | none => st

theorem buggy_quarantined_gotUid_kills_healthy_pending_handoff :
    let s0 : QuarGotUidState :=
      { quarantinedUids := [51], pendingHandleUid := some 52, sentQuarToPending := false, rescuedPendingUid := none }
    let s1 := buggyQuarGotUid s0 51
    s1.sentQuarToPending = true ∧ s1.rescuedPendingUid = none := by
  decide

theorem repaired_quarantined_gotUid_preserves_healthy_pending_handoff :
    let s0 : QuarGotUidState :=
      { quarantinedUids := [51], pendingHandleUid := some 52, sentQuarToPending := false, rescuedPendingUid := none }
    let s1 := repairedQuarGotUid s0 51
    s1.sentQuarToPending = false ∧ s1.rescuedPendingUid = some 52 := by
  decide

/-- 6.3 Unified `GotUid` recovery across `Failed(ro)` preemption & `pendingReadHandoffs` (R1-B1, R2-B1, R3-B1) -/
inductive RecoveryCmd where
  | none
  | resumeReading
  | reconnect
  deriving DecidableEq, Repr

def buggyGotUidRecovery (hadPending : Bool) : RecoveryCmd :=
  -- Buggy: ignored failed ro in readOnlyReaderResumptions AND ignored pendingSameUidDispatched
  if hadPending then .resumeReading else .none

def repairedGotUidRecovery
    (confirmedUid : Nat)
    (pendingOpt : Option (Nat × Bool))
    (failedRoResOpt : Option (Nat × Bool)) : RecoveryCmd :=
  let hadPending := pendingOpt.isSome
  let hadRes := failedRoResOpt.isSome
  if hadPending || hadRes then
    let pendingDisp := match pendingOpt with | some (u, d) => (u == confirmedUid) && d | none => false
    let resDisp := match failedRoResOpt with | some (u, d) => (u == confirmedUid) && d | none => false
    if pendingDisp || resDisp then .reconnect else .resumeReading
  else .none

theorem buggy_gotUid_after_failed_ro_wedges_reader :
    buggyGotUidRecovery false = .none := by
  decide

theorem repaired_gotUid_after_failed_ro_recovers_without_ordering_violation :
    -- Case 1: Failed(ro) with dispatched=false -> ResumeReading (no wedge)
    repairedGotUidRecovery 101 none (some (101, false)) = .resumeReading ∧
    -- Case 2: Failed(ro) with same-UID dispatched=true -> Reconnect (preserves ordering)
    repairedGotUidRecovery 102 none (some (102, true)) = .reconnect ∧
    -- Case 3: Failed(ro) with old-UID dispatched=true, cross-UID GotUid(104) -> ResumeReading
    repairedGotUidRecovery 104 none (some (103, true)) = .resumeReading ∧
    -- Case 4 (Path A): Terminated(ro1) copied dispatched=true onto pending handle2 before GotUid -> Reconnect
    repairedGotUidRecovery 105 (some (105, true)) none = .reconnect ∧
    -- Case 5 (Path B): pending handle2 + failed ro1(dispatched=true) before Terminated(ro1) -> Reconnect
    repairedGotUidRecovery 106 (some (106, false)) (some (106, true)) = .reconnect := by
  decide

/-- 6.4 `Failed(ro)` preempting late `TookOver` must not resurrect `ro` or wipe `quarantinedUidToRestore` (R2-B3) -/
structure LateTookOverState where
  registeredRo       : Option (Nat × Nat)
  pendingFromRo      : Option (Nat × Nat)
  quarUidToRestore   : Option Nat
  deriving DecidableEq, Repr

def buggyCompleteTakeOver (st : LateTookOverState) (roId uid : Nat) : LateTookOverState :=
  match st.pendingFromRo with
  | some (pRo, pUid) =>
      if pRo == roId && pUid == uid then
        -- Buggy: unconditionally called registerReadOnlyEndpoint, resurrecting roId and wiping quarUidToRestore
        { registeredRo := some (roId, uid), pendingFromRo := none, quarUidToRestore := none }
      else st
  | none => st

def repairedCompleteTakeOver (st : LateTookOverState) (roId uid : Nat) : LateTookOverState :=
  match st.pendingFromRo with
  | some (pRo, pUid) =>
      if pRo == roId && pUid == uid then
        if st.registeredRo == some (roId, uid) then
          { st with pendingFromRo := none }
        else
          -- roId was already removed by markAsFailed: clear pendingReadHandoffs only
          { st with pendingFromRo := none }
      else st
  | none => st

theorem buggy_failed_ro_preempting_tookOver_resurrects_and_wipes_quarantine :
    let s0 : LateTookOverState :=
      { registeredRo := none, pendingFromRo := some (7, 121), quarUidToRestore := some 120 }
    let s1 := buggyCompleteTakeOver s0 7 121
    s1.registeredRo = some (7, 121) ∧ s1.quarUidToRestore = none := by
  decide

theorem repaired_late_tookOver_after_failed_ro_preserves_quarantine_and_registry (roId uid qUid : Nat) :
    let s0 : LateTookOverState :=
      { registeredRo := none, pendingFromRo := some (roId, uid), quarUidToRestore := some qUid }
    let s1 := repairedCompleteTakeOver s0 roId uid
    s1.registeredRo = none ∧ s1.pendingFromRo = none ∧ s1.quarUidToRestore = some qUid := by
  dsimp [repairedCompleteTakeOver]
  simp

/-- 6.5 Single resumption-owner folding across failed `ro1` -> `ro2` replacement (R2-B2) -/
structure OwnerEntry where
  roId       : Nat
  dispatched : Bool
  deriving DecidableEq, Repr

def buggyBindNewOwner (owners : List OwnerEntry) (newRo : Nat) (newDisp : Bool) : List OwnerEntry :=
  { roId := newRo, dispatched := newDisp } :: owners

def repairedFoldAndBindOwner (owners : List OwnerEntry) (newRo : Nat) (newDisp : Bool) : List OwnerEntry :=
  let anyPriorDisp := owners.any (·.dispatched)
  [{ roId := newRo, dispatched := newDisp || anyPriorDisp }]

theorem buggy_two_ro_owners_loses_dispatched_flag_and_reorders :
    let owners1 := buggyBindNewOwner [{ roId := 1, dispatched := true }] 2 false
    owners1.length = 2 ∧ (owners1.head?.map (·.dispatched) = some false) := by
  decide

theorem repaired_single_owner_folding_preserves_dispatched_monotone
    (owners : List OwnerEntry) (newRo : Nat) (newDisp : Bool) :
    let owners' := repairedFoldAndBindOwner owners newRo newDisp
    owners'.length = 1 ∧
    (owners.any (·.dispatched) = true → owners'.any (·.dispatched) = true) := by
  dsimp [repairedFoldAndBindOwner]
  refine ⟨rfl, ?_⟩
  intro h
  simp [h]

/-- 6.6 Tokenized `StopReadingAckRef` / `PendingReadHandoffStopped` unbounded safety (R4-B1) -/
structure TokenHandoffState where
  activeToken        : Option Nat
  nextToken          : Nat
  inFlightStaleTokens : List Nat
  staleAccepted      : Bool
  deriving DecidableEq, Repr

inductive TokenEvent where
  | startStopReading
  | gotUidCancel
  | deliverStaleAck (t : Nat)
  | deliverCurrentAck
  deriving DecidableEq, Repr

def initTokenState : TokenHandoffState :=
  { activeToken := none, nextToken := 1, inFlightStaleTokens := [], staleAccepted := false }

def stepToken (st : TokenHandoffState) (ev : TokenEvent) : TokenHandoffState :=
  match ev with
  | .startStopReading =>
      let stale' := match st.activeToken with | some old => old :: st.inFlightStaleTokens | none => st.inFlightStaleTokens
      { activeToken         := some st.nextToken
        nextToken           := st.nextToken + 1
        inFlightStaleTokens := stale'
        staleAccepted       := st.staleAccepted }
  | .gotUidCancel =>
      let stale' := match st.activeToken with | some old => old :: st.inFlightStaleTokens | none => st.inFlightStaleTokens
      { st with activeToken := none, inFlightStaleTokens := stale' }
  | .deliverStaleAck t =>
      if t ∈ st.inFlightStaleTokens then
        let matched := (st.activeToken == some t)
        { st with
          inFlightStaleTokens := st.inFlightStaleTokens.filter (· != t)
          staleAccepted       := st.staleAccepted || matched }
      else st
  | .deliverCurrentAck =>
      { st with activeToken := none }

def ValidTokenState (st : TokenHandoffState) : Prop :=
  st.staleAccepted = false ∧
  (∀ t, st.activeToken = some t → t < st.nextToken) ∧
  (∀ t, t ∈ st.inFlightStaleTokens → t < st.nextToken) ∧
  (∀ t, st.activeToken = some t → t ∉ st.inFlightStaleTokens)

theorem stepToken_preserves_valid (st : TokenHandoffState) (ev : TokenEvent) (hv : ValidTokenState st) :
    ValidTokenState (stepToken st ev) := by
  rcases hv with ⟨hNoStale, hActLt, hStaleLt, hDisj⟩
  cases ev with
  | startStopReading =>
      dsimp [stepToken, ValidTokenState]
      refine ⟨hNoStale, ?_, ?_, ?_⟩
      · intro t ht; injection ht with hEq; subst hEq; omega
      · intro t ht
        cases hA : st.activeToken with
        | none =>
            simp [hA] at ht
            have := hStaleLt t ht; omega
        | some old =>
            simp [hA] at ht
            rcases ht with rfl | ht'
            · have := hActLt t hA; omega
            · have := hStaleLt t ht'; omega
      · intro t ht hMem
        injection ht with hEq; subst hEq
        cases hA : st.activeToken with
        | none =>
            simp [hA] at hMem
            have := hStaleLt st.nextToken hMem; omega
        | some old =>
            simp [hA] at hMem
            rcases hMem with hEq2 | hMem'
            · have := hActLt old hA; omega
            · have := hStaleLt st.nextToken hMem'; omega
  | gotUidCancel =>
      dsimp [stepToken, ValidTokenState]
      refine ⟨hNoStale, by intro t ht; contradiction, ?_, by intro t ht; contradiction⟩
      intro t ht
      cases hA : st.activeToken with
      | none => simp [hA] at ht; exact hStaleLt t ht
      | some old =>
          simp [hA] at ht
          rcases ht with rfl | ht'
          · exact hActLt t hA
          · exact hStaleLt t ht'
  | deliverStaleAck t0 =>
      dsimp [stepToken, ValidTokenState]
      by_cases hMem : t0 ∈ st.inFlightStaleTokens
      · simp only [hMem, ↓reduceIte]
        have hNotMatch : (st.activeToken == some t0) = false := by
          cases hA : st.activeToken with
          | none => rfl
          | some a =>
              by_cases hEq : a = t0
              · subst hEq; exact False.elim (hDisj a hA hMem)
              · simp [hEq]
        refine ⟨by simp [hNoStale, hNotMatch], hActLt, ?_, ?_⟩
        · intro t ht
          have ht' : t ∈ st.inFlightStaleTokens := (List.mem_filter.mp ht).1
          exact hStaleLt t ht'
        · intro t hAt hIn
          exact hDisj t hAt (List.mem_filter.mp hIn).1
      · simp only [hMem, ↓reduceIte]
        exact ⟨hNoStale, hActLt, hStaleLt, hDisj⟩
  | deliverCurrentAck =>
      dsimp [stepToken, ValidTokenState]
      exact ⟨hNoStale, by intro t ht; contradiction, hStaleLt, by intro t ht; contradiction⟩

/-- UNBOUNDED THEOREM 6F: Across ANY arbitrarily long trace of `StopReading` starts, `GotUid`
    cancellations, stale `StoppedReading` deliveries, and current ack deliveries, a stale
    `StoppedReading` token NEVER matches the active handoff token (`staleAccepted = false`)! -/
theorem repaired_tokenized_stopReading_unbounded_trace_safety (trace : List TokenEvent) :
    ValidTokenState (trace.foldl stepToken initTokenState) := by
  have hGen : ∀ (evs : List TokenEvent) (s : TokenHandoffState),
      ValidTokenState s → ValidTokenState (evs.foldl stepToken s) := by
    intro evs
    induction evs with
    | nil => intro s hs; exact hs
    | cons e es ih =>
        intro s hs
        exact ih (stepToken s e) (stepToken_preserves_valid s e hs)
  exact hGen trace initTokenState
    ⟨rfl, by intro t ht; contradiction, by intro t ht; contradiction, by intro t ht; contradiction⟩

/-- 6.7 Atomic single-timestamp `prune()` fallback on `addressToQuarantinedUid` (R1-N1, R4-S3) -/
def atomicPruneQuarantinedUid
    (now : Nat)
    (current : Option (Nat × Nat))
    (allExplicit : List (Nat × Nat)) : Option (Nat × Nat) :=
  let active := allExplicit.filter (fun p => p.2 > now)
  match current with
  | none => none
  | some (u, d) =>
      if d > now then some (u, d)
      else active.head?

theorem repaired_atomic_prune_falls_back_to_active_quarantined_uid :
    -- Expired head (41, deadline=5) at now=10 falls back to active explicit quarantine (42, deadline=100)
    atomicPruneQuarantinedUid 10 (some (41, 5)) [(42, 100), (41, 5)] = some (42, 100) ∧
    -- Cleared probe-restore marker (`none`) is NEVER resurrected by prune
    atomicPruneQuarantinedUid 10 none [(42, 100)] = none := by
  decide

end PreemptionAndTokenHandoffModel
end PekkoIssue4494Verification

#print axioms PekkoIssue4494Verification.RegistryLateTerminatedModel.repaired_late_terminated_preserves_replacement_writable
#print axioms PekkoIssue4494Verification.RegistryLateTerminatedModel.repaired_late_terminated_preserves_replacement_ro
#print axioms PekkoIssue4494Verification.ManagerTakeOverModel.repaired_manager_preserves_all_safety_invariants
#print axioms PekkoIssue4494Verification.EndpointWriterHandoffModel.buggy_context_stop_on_timeout_drops_reader_backlog
#print axioms PekkoIssue4494Verification.EndpointWriterHandoffModel.repaired_handoff_timeout_barrier_drains_state_and_reader_backlogs
#print axioms PekkoIssue4494Verification.EndpointWriterHandoffModel.repaired_handoff_force_timeout_completes_and_drains_reader_backlog
#print axioms PekkoIssue4494Verification.EndpointWriterHandoffModel.repaired_takeover_in_initializing_stays_initializing
#print axioms PekkoIssue4494Verification.EndpointWriterHandoffModel.repaired_repeated_takeover_preserves_original_timer
#print axioms PekkoIssue4494Verification.EndpointWriterHandoffModel.repaired_flush_and_stop_in_handoff_disassociates_and_stops_immediately
#print axioms PekkoIssue4494Verification.EndpointWriterHandoffModel.crash_during_handoff_rescues_replacement_handle

#print axioms PekkoIssue4494Verification.MultiUidRegistryAndProbeRestoreModel.single_slot_refuseUid_overwrites_active_quarantine
#print axioms PekkoIssue4494Verification.MultiUidRegistryAndProbeRestoreModel.buggy_keepQuarantinedOr_on_ro_failure_orphans_live_probe
#print axioms PekkoIssue4494Verification.MultiUidRegistryAndProbeRestoreModel.repaired_multi_uid_retains_quarantine_across_fencing_and_prune
#print axioms PekkoIssue4494Verification.MultiUidRegistryAndProbeRestoreModel.repaired_fencing_never_arms_probe_restore
#print axioms PekkoIssue4494Verification.MultiUidRegistryAndProbeRestoreModel.repaired_registry_trace_preserves_bijection
#print axioms PekkoIssue4494Verification.AsyncHandoffAndGotUidIsolationModel.buggy_gotUid_creates_dual_incarnation_split_brain
#print axioms PekkoIssue4494Verification.AsyncHandoffAndGotUidIsolationModel.buggy_ro_supervisor_failure_pending_handoff_revives_stale_uid
#print axioms PekkoIssue4494Verification.AsyncHandoffAndGotUidIsolationModel.buggy_resumeReadingIfNeeded_drops_resumable_token_wedge
#print axioms PekkoIssue4494Verification.AsyncHandoffAndGotUidIsolationModel.repaired_full_async_manager_unbounded_safety
#print axioms PekkoIssue4494Verification.PreemptionAndTokenHandoffModel.repaired_unknown_uid_quarantine_preserves_gated_policy
#print axioms PekkoIssue4494Verification.PreemptionAndTokenHandoffModel.repaired_quarantined_gotUid_preserves_healthy_pending_handoff
#print axioms PekkoIssue4494Verification.PreemptionAndTokenHandoffModel.repaired_gotUid_after_failed_ro_recovers_without_ordering_violation
#print axioms PekkoIssue4494Verification.PreemptionAndTokenHandoffModel.repaired_late_tookOver_after_failed_ro_preserves_quarantine_and_registry
#print axioms PekkoIssue4494Verification.PreemptionAndTokenHandoffModel.repaired_single_owner_folding_preserves_dispatched_monotone
#print axioms PekkoIssue4494Verification.PreemptionAndTokenHandoffModel.repaired_tokenized_stopReading_unbounded_trace_safety
#print axioms PekkoIssue4494Verification.PreemptionAndTokenHandoffModel.repaired_atomic_prune_falls_back_to_active_quarantined_uid
