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

-- Terminal callbacks are invoked on the stage thread. A non-fatal throw can
-- transfer control directly to cleanup without executing further handler code.
set_option warningAsError true

namespace OnCompleteSink

inductive Notice where
  | done | failure (cause : Nat) | abrupt

inductive Event where
  | push (value : Nat)
  | finish (raises : Bool)
  | fail (cause : Nat) (raises : Bool)
  | postStop

structure State where
  signalled : Bool
  calls : List Notice
  slot : Option Nat
  pulls : Nat

def initial : State := ⟨false, [], none, 1⟩

def signal (s : State) (n : Notice) : State :=
  { s with signalled := true, calls := s.calls ++ [n] }

def postStop (s : State) : State :=
  if s.signalled then s else signal s .abrupt

def notify (s : State) (n : Notice) (raises : Bool) : State :=
  let delivered := signal s n
  if raises then postStop delivered else delivered

def grabAndPull (s : State) : State :=
  { s with slot := none, pulls := s.pulls + 1 }

def step (s : State) (e : Event) : State :=
  if s.signalled then s else
  match e with
  | .push x => grabAndPull { s with slot := some x }
  | .finish raises => notify s .done raises
  | .fail ex raises => notify s (.failure ex) raises
  | .postStop => postStop s

def notice : Event → Option Notice
  | .push _ => none
  | .finish _ => some .done
  | .fail ex _ => some (.failure ex)
  | .postStop => some .abrupt

theorem frozen (xs : List Event) (ns : List Notice) (p : Nat) :
    xs.foldl step ⟨true, ns, none, p⟩ = ⟨true, ns, none, p⟩ := by
  induction xs with
  | nil => rfl
  | cons _ _ ih => exact ih

-- Compare against the first terminal event in an arbitrary trace, even if
-- the callback raises or if redundant terminal events follow it.
theorem trace (xs : List Event) (p : Nat) :
    let s := xs.foldl step ⟨false, [], none, p⟩
    s.calls = (xs.filterMap notice).take 1 ∧ s.slot = none := by
  induction xs generalizing p with
  | nil => simp
  | cons e xs ih =>
    cases e <;> simp [step, List.filterMap_cons, notice, grabAndPull, notify, postStop, signal, frozen, ih]

theorem exactlyOnceAtStop (xs : List Event) :
    ((xs ++ [Event.postStop]).foldl step initial).calls.length = 1 := by
  unfold initial
  rw [(trace (xs ++ [Event.postStop]) 1).1]
  simp [List.filterMap_append, notice]

end OnCompleteSink
