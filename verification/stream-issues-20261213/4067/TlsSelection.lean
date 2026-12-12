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

/- The setting is read once, on the first Scala or Java factory call.
   Inputs are already classified after trimming and HOCON resolution.
   See README.md for correspondence, assumptions and replay instructions. -/

set_option warningAsError true
namespace TlsSelection

inductive Engine where | graph | legacy deriving DecidableEq
inductive Choice where | use (engine : Engine) | reject deriving DecidableEq
inductive Property where | absent | blank | named (choice : Choice) deriving DecidableEq
inductive Config where | missing | masked | named (choice : Choice) deriving DecidableEq

structure Inputs where
  prop : Property
  enabled : Bool
  env : Option Choice
  app : Config

-- A null value masks the reference entry. ConfigException.Null extends
-- Missing, so it takes the catch branch. Missing app entries inherit the
-- packaged reference. Keep these two paths independently mutable.
def fromConfig (reference fallback : Engine) : Config → Choice
  | .missing => .use reference
  | .masked => .use fallback
  | .named value => value

def configure (reference fallback : Engine) (i : Inputs) : Choice :=
  match i.prop with
  | .named value => value
  | .blank | .absent =>
    match i.enabled, i.env with
    | true, some value => value
    | _, _ => fromConfig reference fallback i.app

def select := configure .graph .graph
def previous := configure .legacy .legacy

-- A semantic description of the migration boundary, independent of the
-- implementation's branch order. Bad settings are explicit choices.
def usesDefault (i : Inputs) : Prop :=
  (i.prop = .absent ∨ i.prop = .blank) ∧
  (i.enabled = false ∨ i.env = none) ∧
  (i.app = .missing ∨ i.app = .masked)

theorem changedExactly (i : Inputs) : select i ≠ previous i ↔ usesDefault i := by
  rcases i with ⟨p, b, e, a⟩
  cases p <;> cases b <;> cases e <;> cases a <;>
    simp [select, previous, configure, usesDefault, fromConfig]

theorem defaultIsGraph (i : Inputs) (h : usesDefault i) : select i = .use .graph := by
  rcases i with ⟨p, b, e, a⟩
  cases p <;> cases b <;> cases e <;> cases a <;>
    simp_all [select, configure, usesDefault, fromConfig]

theorem propertyWins (i : Inputs) (c : Choice) :
    select { i with prop := .named c } = c := by rfl

theorem blankIgnored (i : Inputs) :
    select { i with prop := .blank } = select { i with prop := .absent } := by rfl

theorem environmentWins (i : Inputs) (c : Choice) (p : i.prop = .absent ∨ i.prop = .blank) :
    select { i with enabled := true, env := some c } = c := by
  rcases p with p | p <;> simp [select, configure, p]

theorem appWins (i : Inputs) (c : Choice) (p : i.prop = .absent ∨ i.prop = .blank)
    (e : i.enabled = false ∨ i.env = none) :
    select { i with app := .named c } = c := by
  rcases p with p | p <;> rcases e with e | e <;>
    simp [select, configure, fromConfig, p, e] <;> cases i.enabled <;> rfl

inductive Factory where | scala | java deriving DecidableEq

inductive Event where
  | change (inputs : Inputs)
  | call (factory : Factory)

structure Runtime where
  inputs : Inputs
  cache : Option Choice
  scala : Option Choice
  java : Option Choice

def step (r : Runtime) : Event → Runtime
  | .change i => { r with inputs := i }
  | .call factory =>
    let observed := some (r.cache.getD (select r.inputs))
    match factory with
    | .scala => { r with cache := observed, scala := observed }
    | .java => { r with cache := observed, java := observed }

def agrees (c : Choice) (r : Runtime) : Prop :=
  r.cache = some c ∧ (r.scala = none ∨ r.scala = some c) ∧ (r.java = none ∨ r.java = some c)

theorem stableStep (c : Choice) (r : Runtime) (h : agrees c r) (e : Event) :
    agrees c (step r e) := by
  rcases h with ⟨cache, scala, java⟩
  cases e with
  | change i => exact ⟨cache, scala, java⟩
  | call f => cases f <;> simp [agrees, step, cache, scala, java]

theorem stable (c : Choice) (events : List Event) (r : Runtime) (h : agrees c r) :
    agrees c (events.foldl step r) := by
  induction events generalizing r with
  | nil => exact h
  | cons e tail ih => exact ih _ (stableStep c r h e)

theorem firstReadWins (i : Inputs) (f : Factory) (events : List Event) :
    agrees (select i) (events.foldl step (step ⟨i, none, none, none⟩ (.call f))) := by
  apply stable
  cases f <;> simp [agrees, step]

end TlsSelection
