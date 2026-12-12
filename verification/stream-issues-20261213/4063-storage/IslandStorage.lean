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

namespace IslandStorage

-- Capacities and slots use mathematical naturals. There is no JVM integer overflow in this model.
def ensure (capacity slot : Nat) : Nat :=
  if slot < capacity then capacity else
    max (slot + 1) (if capacity = 0 then 4 else max 16 (capacity * 2))

theorem growth (c i : Nat) : c ≤ ensure c i ∧ i < ensure c i := by
  unfold ensure
  split <;> try split
  all_goals omega

structure Storage where
  capacity : Nat
  visits : List Nat

def empty : Storage := ⟨0, []⟩
def visit (b : Storage) (i : Nat) : Storage := ⟨ensure b.capacity i, b.visits ++ [i]⟩

def Fits (b : Storage) : Prop :=
  (b.capacity = 0 ↔ b.visits = []) ∧ (∀ i ∈ b.visits, i < b.capacity)

theorem visit_fits (b : Storage) (i : Nat) (h : Fits b) : Fits (visit b i) := by
  obtain ⟨hc, hi⟩ := growth b.capacity i
  constructor
  · simp [visit, Nat.ne_of_gt (Nat.zero_lt_of_lt hi)]
  · intro j hj
    simp only [visit, List.mem_append, List.mem_singleton] at hj
    rcases hj with hj | rfl
    · exact Nat.lt_of_lt_of_le (h.2 j hj) hc
    · exact hi

-- A present cell keeps its original identity even after later visits and array copies.
abbrev Cells := Nat → Option Nat
def connect (a : Cells) (slot fresh : Nat) : Cells :=
  fun i => if i = slot ∧ a i = none then some fresh else a i

theorem retained (a : Cells) (slot fresh i id : Nat) (h : a i = some id) :
    connect a slot fresh i = some id := by simp [connect, h]

theorem initialized (a : Cells) (i fresh : Nat) (h : a i = none) :
    connect a i fresh i = some fresh := by simp [connect, h]

structure State where
  logic : Storage
  wiring : Storage
  cells : Cells
  requests : Nat
  shells : Nat

def start : State := ⟨empty, empty, fun _ => none, 0, 0⟩

inductive Event where
  | stage | boundary | wire (slot id : Nat) | useShell

def request (s : State) : State :=
  { s with requests := s.requests + 1, shells := if s.shells = 0 then s.shells + 1 else s.shells }

def add (s : State) : State :=
  { s with logic := visit s.logic s.logic.visits.length }

def step (s : State) : Event → State
  | .stage => add s
  | .boundary => add (request s)
  | .wire slot fresh => { s with wiring := visit s.wiring slot, cells := connect s.cells slot fresh }
  | .useShell => request s

def Safe (s : State) : Prop :=
  Fits s.logic ∧ Fits s.wiring ∧
  s.logic.visits = List.range s.logic.visits.length ∧
  s.shells = (if s.requests = 0 then 0 else 1)

theorem request_safe (s : State) (h : Safe s) : Safe (request s) := by
  refine ⟨h.1, h.2.1, h.2.2.1, ?_⟩
  simp [request, h.2.2.2]
  split <;> simp

theorem add_safe (s : State) (h : Safe s) : Safe (add s) := by
  refine ⟨visit_fits _ _ h.1, h.2.1, ?_, h.2.2.2⟩
  simp only [add, visit, List.length_append, List.length_singleton, List.range_succ]
  exact congrArg (· ++ [s.logic.visits.length]) h.2.2.1

theorem step_safe (s : State) (e : Event) (h : Safe s) : Safe (step s e) := by
  cases e with
  | stage => exact add_safe _ h
  | boundary => exact add_safe _ (request_safe _ h)
  | wire i fresh => exact ⟨h.1, visit_fits _ _ h.2.1, h.2.2⟩
  | useShell => exact request_safe _ h

theorem history_safe (es : List Event) (s : State) (h : Safe s) : Safe (es.foldl step s) := by
  induction es generalizing s with
  | nil => exact h
  | cons e es ih => exact ih _ (step_safe _ e h)

theorem reachable (es : List Event) : Safe (es.foldl step start) :=
  history_safe es start (by simp [Safe, Fits, start, empty])

theorem never_replaced (es : List Event) (s : State) (i id : Nat) (h : s.cells i = some id) :
    (es.foldl step s).cells i = some id := by
  induction es generalizing s with
  | nil => exact h
  | cons e es ih =>
    apply ih (step s e)
    cases e with
    | wire slot fresh => exact retained _ slot fresh i id h
    | _ => exact h

end IslandStorage
