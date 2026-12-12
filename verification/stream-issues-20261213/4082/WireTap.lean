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

-- Each input denotes one onPush with demand. A fatal JVM exception is outside this model.
namespace WireTap

inductive Outcome where
  | ok | resume | restart | stop | deciderFailure

structure Input where
  value : Nat
  outcome : Outcome

structure State where
  attached : Bool
  main : List Nat
  calls : List Nat

def start : State := ⟨true, [], []⟩

def step (s : State) (x : Input) : State :=
  let active := match x.outcome with
    | .stop | .deciderFailure => false
    | _ => s.attached
  ⟨active, s.main ++ [x.value], if s.attached then s.calls ++ [x.value] else s.calls⟩

-- Declarative reference sequence, including the element whose callback fails.
def observed : List Input → List Nat
  | [] => []
  | x :: xs => match x.outcome with
    | .stop | .deciderFailure => [x.value]
    | _ => x.value :: observed xs

theorem main_preserved (xs : List Input) (s : State) :
    (xs.foldl step s).main = s.main ++ xs.map Input.value := by
  induction xs generalizing s with
  | nil => simp
  | cons x xs ih => simp [ih, step]

theorem detached_forever (xs : List Input) (s : State) (h : s.attached = false) :
    (xs.foldl step s).attached = false ∧ (xs.foldl step s).calls = s.calls := by
  induction xs generalizing s with
  | nil => simp [h]
  | cons x xs ih =>
    have detached : (step s x).attached = false := by cases hx : x.outcome <;> simp [step, hx, h]
    have suffix := ih (step s x) detached
    exact ⟨suffix.1, suffix.2.trans (by simp [step, h])⟩

theorem callback_prefix (xs : List Input) (s : State) (h : s.attached = true) :
    (xs.foldl step s).calls = s.calls ++ observed xs := by
  induction xs generalizing s with
  | nil => simp [observed]
  | cons x xs ih =>
    cases hx : x.outcome <;>
      first
      | have active : (step s x).attached = true := by simp [step, hx, h]
        rw [List.foldl_cons, ih (step s x) active]
        simp [step, observed, hx, h]
      | have inactive : (step s x).attached = false := by simp [step, hx]
        rw [List.foldl_cons, (detached_forever xs _ inactive).2]
        simp [step, observed, hx, h]

theorem all_reachable_traces (xs : List Input) :
    (xs.foldl step start).main = xs.map Input.value ∧
    (xs.foldl step start).calls = observed xs := by
  exact ⟨by simpa [start] using main_preserved xs start,
         by simpa [start] using callback_prefix xs start rfl⟩

end WireTap
