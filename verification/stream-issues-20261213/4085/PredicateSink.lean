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

-- A successful predicate evaluation is some b. A supervised failure that
-- resumes or restarts the stateless stage is none and consumes one input.
set_option warningAsError true

namespace PredicateSink

inductive Kind where
  | forallP | noneP | existsP

def decisive : Kind → Bool
  | .forallP => false
  | _ => true

def empty : Kind → Bool
  | .existsP => false
  | _ => true

structure State where
  result : Option Bool
  pulls : Nat

def step (k : Kind) (s : State) (input : Option Bool) : State :=
  if s.result.isSome then s
  else if input = some (decisive k) then ⟨some (!empty k), s.pulls⟩
  else ⟨none, s.pulls + 1⟩

def finish (k : Kind) (s : State) := s.result.getD (empty k)

-- Independent list semantics for complete, finite inputs.
def reference (k : Kind) (bs : List Bool) : Bool :=
  match k with
  | .forallP => bs.all id
  | .noneP => !(bs.any id)
  | .existsP => bs.any id

theorem frozen (k : Kind) (ys : List (Option Bool)) (p : Nat) (b : Bool) :
    ys.foldl (step k) ⟨some b, p⟩ = ⟨some b, p⟩ := by
  induction ys with
  | nil => rfl
  | cons _ _ ih => exact ih

theorem shortCircuit (k : Kind) (ys : List (Option Bool)) (p : Nat) :
    (some (decisive k) :: ys).foldl (step k) ⟨none, p⟩ = ⟨some (!empty k), p⟩ := by
  simp [step, frozen]

-- No input length bound. p = 1 is the initial preStart pull.
theorem equivalent (k : Kind) (xs : List (Option Bool)) (p : Nat) :
    finish k (xs.foldl (step k) ⟨none, p⟩) = reference k (xs.filterMap id) := by
  induction xs generalizing p with
  | nil => cases k <;> rfl
  | cons x xs ih =>
    specialize ih (p + 1)
    cases x with
    | none => simpa [step, List.filterMap_cons] using ih
    | some b =>
      cases k <;> cases b <;>
        simp [step, decisive, empty, finish, reference, frozen] at ih ⊢ <;>
        exact ih

theorem skipped (k : Kind) (p : Nat) :
    step k ⟨none, p⟩ none = ⟨none, p + 1⟩ := by
  simp [step]

end PredicateSink
