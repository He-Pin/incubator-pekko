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

-- Accepted mapper results. Output uses none as a forbidden null marker.
namespace MapOption

inductive Result where
  | value (token : Nat)
  | empty | nullContainer | nullValue | thrown

inductive Directive where
  | stop | resume | restart

structure Input where
  result : Result
  directive : Directive

structure State where
  failed : Bool
  output : List (Option Nat)

def start : State := ⟨false, []⟩

def step (s : State) (x : Input) : State :=
  if s.failed then s
  else
    match x.result with
    | .value token => ⟨false, s.output ++ [some token]⟩
    | .empty => s
    | .nullContainer | .nullValue | .thrown =>
      match x.directive with
      | .stop => ⟨true, s.output⟩
      | .resume | .restart => s

-- The reference scans only the prefix before the first stopping failure.
def stops : Input → Bool
  | ⟨.value _, _⟩ | ⟨.empty, _⟩ => false
  | ⟨_, .stop⟩ => true
  | _ => false

def expected : List Input → List Nat
  | [] => []
  | x :: xs => match x.result with
    | .value token => token :: expected xs
    | _ => if stops x then [] else expected xs

theorem output_order (xs : List Input) (s : State) :
    (xs.foldl step s).output =
      s.output ++ (if s.failed then [] else (expected xs).map some) := by
  induction xs generalizing s with
  | nil => simp [expected]
  | cons x xs ih =>
    rw [List.foldl_cons, ih]
    rcases s with ⟨failed, out⟩
    rcases x with ⟨result, mode⟩
    cases failed <;> cases result <;> cases mode <;> simp [step, expected, stops]

theorem stops_exactly_on_error (xs : List Input) (s : State) :
    (xs.foldl step s).failed = (s.failed || xs.any stops) := by
  induction xs generalizing s with
  | nil => simp
  | cons x xs ih =>
    rw [List.foldl_cons, ih]
    rcases s with ⟨failed, out⟩
    rcases x with ⟨result, mode⟩
    cases failed <;> cases result <;> cases mode <;> simp [step, stops]

theorem all_reachable_traces (xs : List Input) :
    let s := xs.foldl step start
    s.output = (expected xs).map some ∧ none ∉ s.output ∧ s.failed = xs.any stops := by
  have order : (xs.foldl step start).output = (expected xs).map some := by
    simpa [start] using output_order xs start
  exact ⟨order, by simp [order], by simpa [start] using stops_exactly_on_error xs start⟩

end MapOption
