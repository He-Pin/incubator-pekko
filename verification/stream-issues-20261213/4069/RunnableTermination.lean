-- Licensed to the Apache Software Foundation (ASF) under one or more
-- contributor license agreements. See the NOTICE file distributed with
-- this work for additional information regarding copyright ownership.
-- The ASF licenses this file to You under the Apache License, Version 2.0
-- (the "License"); you may not use this file except in compliance with
-- the License. You may obtain a copy of the License at
--
--    http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.

import Std

/- Safety of a closed graph watch, with an explicit distinction between
   finishing a cleanup hook and admitting its report to the tracker.
   See README.md for scope, Scala correspondence and replay instructions. -/

set_option warningAsError true
namespace RunnableTermination

-- One item per flattened traversal step. A factory's outer GraphStage is
-- static. The materialization it may start later has a separate lifetime.
inductive Item where
  | stage | cancelSink | unsupported | child | stack
  deriving DecidableEq

def enroll : List Item → Option Nat
  | [] => some 0
  | .unsupported :: _ => none
  | .stage :: xs | .cancelSink :: xs => (enroll xs).map Nat.succ
  | .child :: xs | .stack :: xs => enroll xs

def included : Item → Bool
  | .stage | .cancelSink => true
  | _ => false

theorem enrollment (xs : List Item) :
    enroll xs = if .unsupported ∈ xs then none else some (xs.filter included).length := by
  induction xs with
  | nil => rfl
  | cons x xs ih =>
    cases x <;> simp [enroll, included, ih] <;> split <;> rfl

theorem rejectAnywhere (a b : List Item) :
    enroll (a ++ .unsupported :: b) = none := by simp [enrollment]

theorem dynamicExcluded (a b : List Item) :
    enroll (a ++ .child :: b) = enroll (a ++ b) := by
  simp [enrollment, included]

abbrev Cause := Option Nat

inductive Decision where
  | finish | cancel | fail (cause : Nat) | failCancel (cause : Nat) | abrupt (cause : Nat)

def result (decision : Decision) (post after : Cause) : Cause :=
  match decision with
  | .finish | .cancel => post.or after
  | .fail ex | .failCancel ex | .abrupt ex => some ex

theorem failureBeforeCleanup (e : Nat) (p a : Cause) :
    result (.fail e) p a = some e ∧ result (.failCancel e) p a = some e ∧
    result (.abrupt e) p a = some e := ⟨rfl, rfl, rfl⟩

theorem cancellationStillNeedsCleanup (p a : Nat) :
    result .cancel none none = none ∧ result .cancel (some p) (some a) = some p ∧
    result .finish none (some a) = some a := ⟨rfl, rfl, rfl⟩

-- remaining and winner are the mutable fields under the tracker monitor.
-- pending, cleaned, reports are ghost state. some none denotes successful
-- completion; none denotes an uncompleted future or unfinished cleanup.
structure Watch where
  pending : List Nat
  cleaned : Nat → Option Cause := fun _ => none
  reports : List Cause := []
  remaining : Nat
  winner : Cause := none
  published : Option Cause := none

def init (n : Nat) : Watch :=
  { pending := List.range n, remaining := n,
    published := if n = 0 then some none else none }

def clean (w : Watch) (i : Nat) (cause : Cause) : Watch :=
  if i ∈ w.pending ∧ w.cleaned i = none then
    { w with cleaned := fun j => if j = i then some cause else w.cleaned j }
  else w

def accept (w : Watch) (i : Nat) : Watch :=
  if i ∈ w.pending then
    match w.cleaned i with
    | none => w
    | some cause =>
      { w with pending := w.pending.erase i, remaining := w.remaining - 1,
               reports := w.reports ++ [cause], winner := w.winner.or cause }
  else w

def publish (w : Watch) : Watch :=
  if w.remaining = 0 then { w with published := some w.winner } else w

inductive Reach (n : Nat) : Watch → Prop where
  | begin : Reach n (init n)
  | cleanup {w : Watch} (before : Reach n w) (i : Nat) (d : Decision) (p a : Cause) :
      Reach n (clean w i (result d p a))
  | report {w : Watch} (before : Reach n w) (i : Nat) : Reach n (accept w i)
  | commit {w : Watch} (before : Reach n w) : Reach n (publish w)

structure Safe (n : Nat) (w : Watch) : Prop where
  unique : w.pending.Nodup
  count : w.remaining = w.pending.length
  total : w.remaining + w.reports.length = n
  covered : ∀ j, j < n → j ∈ w.pending ∨ w.cleaned j ≠ none
  first : w.winner = w.reports.findSome? id
  gated : ∀ r, w.published = some r → w.remaining = 0 ∧ r = w.winner

theorem initSafe (n : Nat) : Safe n (init n) := by
  constructor
  · exact List.nodup_range
  · simp [init]
  · simp [init]
  · exact fun _ h => Or.inl (List.mem_range.mpr h)
  · rfl
  · intro r h
    by_cases z : n = 0 <;> simp [init, z] at *
    exact h.symm

theorem cleanSafe {n : Nat} {w : Watch} (s : Safe n w) (i : Nat) (c : Cause) :
    Safe n (clean w i c) := by
  unfold clean
  split
  · refine ⟨s.unique, s.count, s.total, ?_, s.first, s.gated⟩
    intro j h
    by_cases same : j = i
    · right; simp [same]
    · simpa [same] using s.covered j h
  · exact s

theorem acceptSafe {n : Nat} {w : Watch} (s : Safe n w) (i : Nat) :
    Safe n (accept w i) := by
  unfold accept
  split
  · rename_i mem
    cases h : w.cleaned i with
    | none => exact s
    | some c =>
      have pos : 0 < w.remaining := by
        rw [s.count, List.length_pos_iff]
        exact List.ne_nil_of_mem mem
      refine ⟨s.unique.erase i, ?_, ?_, ?_, ?_, ?_⟩
      · simp [List.length_erase_of_mem mem, s.count]
      · have total := s.total
        simp only [List.length_append, List.length_cons, List.length_nil]
        omega
      · intro j hj
        by_cases same : j = i
        · right; simp [same, h]
        · simpa [List.mem_erase_of_ne same] using s.covered j hj
      · simp [List.findSome?_append, s.first]
      · intro r hr
        exact False.elim ((Nat.ne_of_gt pos) (s.gated r hr).1)
  · exact s

theorem invariant {n : Nat} {w : Watch} (run : Reach n w) : Safe n w := by
  induction run with
  | begin => exact initSafe n
  | cleanup _ i d p a ih => exact cleanSafe ih i (result d p a)
  | report _ i ih => exact acceptSafe ih i
  | @commit w _ ih =>
    unfold publish
    split
    · rename_i z
      exact ⟨ih.unique, ih.count, ih.total, ih.covered, ih.first,
        fun _ h => ⟨z, (Option.some.inj h).symm⟩⟩
    · exact ih

theorem atMostOnce {n : Nat} {w : Watch} (run : Reach n w) (i : Nat) :
    accept (accept w i) i = accept w i := by
  have nodup := (invariant run).unique
  by_cases mem : i ∈ w.pending
  · cases h : w.cleaned i <;> simp [accept, mem, h, nodup.not_mem_erase (a := i)]
  · simp [accept, mem]

theorem publishAfterAll {xs : List Item} {n : Nat} {w : Watch} {out : Cause}
    (graph : enroll xs = some n) (run : Reach n w) (done : w.published = some out) :
    .unsupported ∉ xs ∧ w.reports.length = (xs.filter included).length ∧
    (∀ i, i < n → w.cleaned i ≠ none) ∧ out = w.reports.findSome? id := by
  rw [enrollment] at graph
  split at graph
  · contradiction
  · rename_i valid
    have s := invariant run
    obtain ⟨z, r⟩ := s.gated out done
    have absent : w.pending = [] := List.length_eq_zero_iff.mp (s.count.symm.trans z)
    have count := s.total
    rw [z, Nat.zero_add] at count
    refine ⟨valid, count.trans (Option.some.inj graph).symm, ?_, r.trans s.first⟩
    intro i h
    simpa [absent] using s.covered i h

-- Source fails; recovery and the sink succeed. The last report can be a
-- success without undoing the earlier failure. The sink alone sees success.
theorem recoveredStage (ex : Nat) :
    let source := accept (clean (init 3) 0 (result (.fail ex) none none)) 0
    let recovered := accept (clean source 1 (result .finish none none)) 1
    let sink := accept (clean recovered 2 (result .finish none none)) 2
    (publish recovered).published = none ∧
    (publish sink).published = some (some ex) ∧
    (publish (accept (clean (init 1) 0 none) 0)).published = some none := by
  exact ⟨rfl, rfl, rfl⟩

end RunnableTermination
