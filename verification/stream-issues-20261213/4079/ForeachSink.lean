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

-- A pull is an instruction at this stage, independent of upstream buffering.
set_option warningAsError true

namespace ForeachSink

inductive Continuation where
  | ok | resume | restart

inductive Result where
  | done | failed (cause : Nat) | abrupt

inductive Event where
  | push (outcome : Continuation)
  | stop (cause : Nat)
  | deciderFailure (cause : Nat)
  | finish
  | upstreamFailure (cause : Nat)
  | postStop

structure State where
  calls : Nat
  pulls : Nat
  result : Option Result

def initial : State := ⟨0, 1, none⟩

def step (s : State) (e : Event) : State :=
  if s.result.isSome then s else
  match e with
  | .push _ => ⟨s.calls + 1, s.pulls + 1, none⟩
  | .stop ex | .deciderFailure ex => ⟨s.calls + 1, s.pulls, some (.failed ex)⟩
  | .finish => { s with result := some .done }
  | .upstreamFailure ex => { s with result := some (.failed ex) }
  | .postStop => { s with result := some .abrupt }

theorem frozen (xs : List Event) (n p : Nat) (r : Result) :
    xs.foldl step ⟨n, p, some r⟩ = ⟨n, p, some r⟩ := by
  induction xs with
  | nil => rfl
  | cons _ _ ih => exact ih

-- Exactly one procedure call and replacement pull per nonterminal element.
theorem continued (xs : List Continuation) (n p : Nat) :
    (xs.map Event.push).foldl step ⟨n, p, none⟩ =
      ⟨n + xs.length, p + xs.length, none⟩ := by
  induction xs generalizing n p with
  | nil => rfl
  | cons x xs ih =>
    simp [step, ih, Nat.add_comm, Nat.add_left_comm]

-- Only a terminal push consumes the outstanding pull and makes one final call.
theorem stopped (xs : List Continuation) (ys : List Event) (ex : Nat) :
    (xs.map Event.push ++ .stop ex :: ys).foldl step initial =
      ⟨xs.length + 1, xs.length + 1, some (.failed ex)⟩ ∧
    (xs.map Event.push ++ .deciderFailure ex :: ys).foldl step initial =
      ⟨xs.length + 1, xs.length + 1, some (.failed ex)⟩ := by
  simp [List.foldl_append, initial, continued, step, frozen, Nat.add_comm]

theorem terminal (xs : List Continuation) (ys : List Event) (ex : Nat) :
    (xs.map Event.push ++ .finish :: ys).foldl step initial =
      ⟨xs.length, xs.length + 1, some .done⟩ ∧
    (xs.map Event.push ++ .upstreamFailure ex :: ys).foldl step initial =
      ⟨xs.length, xs.length + 1, some (.failed ex)⟩ ∧
    (xs.map Event.push ++ .postStop :: ys).foldl step initial =
      ⟨xs.length, xs.length + 1, some .abrupt⟩ := by
  simp [List.foldl_append, initial, continued, step, frozen, Nat.add_comm]

theorem settlesOnStop (s : State) : (step s .postStop).result.isSome = true := by
  cases s with
  | mk n p r => cases r <;> rfl

end ForeachSink
