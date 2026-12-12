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

namespace PhaseDispatch

-- Constructors have observable identities, modelled by naturals.
inductive Tag where
  | graph | sink | source | processor | tls | unknown (id : Nat)

abbrev Phase := Option Nat -- none represents a missing-key failure
abbrev Table := Tag → Phase

structure Defaults where
  graph : Nat
  sink : Nat
  source : Nat
  processor : Nat
  tls : Nat

def registered (d : Defaults) : Table
  | .graph => some d.graph
  | .sink => some d.sink
  | .source => some d.source
  | .processor => some d.processor
  | .tls => some d.tls
  | .unknown _ => none

-- Custom may be extensionally equal to the built-in map but has distinct identity.
inductive Registry where
  | standard
  | custom (lookup : Table)

def reference (d : Defaults) (r : Registry) : Table :=
  match r with
  | .standard => registered d
  | .custom lookup => lookup

structure Call where
  result : Phase
  lookup : Bool

def dispatch (d : Defaults) (r : Registry) (tag : Tag) : Call :=
  match r with
  | .custom f => ⟨f tag, true⟩
  | .standard =>
    match tag with
    | .graph => ⟨some d.graph, false⟩
    | .sink => ⟨some d.sink, false⟩
    | .source => ⟨some d.source, false⟩
    | .processor => ⟨some d.processor, false⟩
    | .tls => ⟨some d.tls, false⟩
    | .unknown _ => ⟨registered d tag, true⟩

def requiresLookup : Registry → Tag → Bool
  | .standard, .unknown _ => true
  | .standard, _ => false
  | .custom _, _ => true

structure State where
  results : List Phase
  lookups : List Tag

def enter (d : Defaults) (r : Registry) (s : State) (t : Tag) : State :=
  let call := dispatch d r t
  ⟨s.results ++ [call.result], if call.lookup then s.lookups ++ [t] else s.lookups⟩

theorem dispatch_correct (d : Defaults) (r : Registry) (tag : Tag) :
    (dispatch d r tag).result = reference d r tag ∧
    (dispatch d r tag).lookup = requiresLookup r tag := by
  cases r <;> cases tag <;> exact ⟨rfl, rfl⟩

-- Every finite history preserves all phase identities and all observable custom lookups.
theorem history (d : Defaults) (r : Registry) (ts : List Tag) (s : State) :
    (ts.foldl (enter d r) s).results = s.results ++ ts.map (reference d r) ∧
    (ts.foldl (enter d r) s).lookups = s.lookups ++ ts.filter (requiresLookup r) := by
  induction ts generalizing s with
  | nil => simp
  | cons t ts ih =>
    obtain ⟨h1, h2⟩ := ih (enter d r s t)
    obtain ⟨hr, hl⟩ := dispatch_correct d r t
    rw [List.foldl_cons, h1, h2]
    cases h : requiresLookup r t <;> simp [enter, hr, hl, h]

theorem custom_always_delegates (d : Defaults) (f : Table) (ts : List Tag) :
    (ts.foldl (enter d (.custom f)) ⟨[], []⟩).lookups = ts := by
  have all : requiresLookup (.custom f) = fun _ => true := by funext t; cases t <;> rfl
  have filter_all : ts.filter (fun _ => true) = ts := by induction ts <;> simp_all
  simpa [all, filter_all] using (history d (.custom f) ts ⟨[], []⟩).2

end PhaseDispatch
