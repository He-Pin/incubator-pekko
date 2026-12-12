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

-- α models a non-null element. "optional none" and the two empty errors
-- distinguish the three public contracts without choosing a sentinel value.
set_option warningAsError true

namespace HeadLast

inductive Kind where
  | head | last | lastOption

inductive Answer (α : Type) where
  | value (x : α)
  | optional (x : Option α)
  | emptyHead | emptyLast | upstreamFailure (cause : Nat) | abrupt

inductive State (α : Type) where
  | active (slot : Option α)
  | settled (result : Answer α)

variable {α : Type}

def push (k : Kind) (s : State α) (x : α) : State α :=
  match s, k with
  | .settled _, _ => s
  | .active _, .head => .settled (.value x)
  | .active _, _ => .active (some x)

def finish (k : Kind) (s : State α) : Answer α :=
  match s, k with
  | .settled r, _ => r
  | .active _, .head => .emptyHead
  | .active none, .last => .emptyLast
  | .active (some x), .last => .value x
  | .active slot, .lastOption => .optional slot

def terminate (s : State α) (reason : Answer α) : Answer α :=
  match s with
  | .active _ => reason
  | .settled r => r

theorem firstWins (x : α) (xs : List α) :
    (x :: xs).foldl (push .head) (.active none) = .settled (.value x) := by
  change xs.foldl (push .head) (.settled (.value x)) = _
  induction xs with
  | nil => rfl
  | cons _ _ ih => exact ih

-- Arbitrary prior input and a nonempty suffix overwrite the single slot.
theorem lastSlot (x : α) (xs : List α) (k : Kind) (hk : k ≠ .head) (slot : Option α) :
    (xs ++ [x]).foldl (push k) (.active slot) = .active (some x) := by
  induction xs generalizing slot with
  | nil => cases k <;> simp_all [push]
  | cons y ys ih =>
    have h : push k (.active slot) y = .active (some y) := by cases k <;> simp_all [push]
    rw [List.cons_append, List.foldl_cons, h, ih]

theorem lastResults (x : α) (xs : List α) :
    finish .last ((xs ++ [x]).foldl (push .last) (.active none)) = .value x ∧
    finish .lastOption ((xs ++ [x]).foldl (push .lastOption) (.active none)) = .optional (some x) := by
  rw [lastSlot x xs .last (by intro h; cases h), lastSlot x xs .lastOption (by intro h; cases h)]
  exact ⟨rfl, rfl⟩

theorem emptyResults :
    finish .head (.active (none : Option α)) = .emptyHead ∧
    finish .last (.active (none : Option α)) = .emptyLast ∧
    finish .lastOption (.active (none : Option α)) = .optional none := by
  exact ⟨rfl, rfl, rfl⟩

theorem failurePreemptsSlot (slot : Option α) (cause : Nat) (r : Answer α) :
    terminate (.active slot) (.upstreamFailure cause) = .upstreamFailure cause ∧
    terminate (.active slot) .abrupt = .abrupt ∧
    terminate (.settled r) .abrupt = r := by
  exact ⟨rfl, rfl, rfl⟩

end HeadLast
