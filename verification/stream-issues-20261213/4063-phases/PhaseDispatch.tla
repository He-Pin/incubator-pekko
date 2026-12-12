\* Licensed to the Apache Software Foundation (ASF) under one or more
\* contributor license agreements. See the NOTICE file distributed with
\* this work for additional information regarding copyright ownership.
\* The ASF licenses this file to You under the Apache License, Version 2.0
\* (the "License"); you may not use this file except in compliance with
\* the License. You may obtain a copy of the License at
\*
\*    http://www.apache.org/licenses/LICENSE-2.0
\*
\* Unless required by applicable law or agreed to in writing, software
\* distributed under the License is distributed on an "AS IS" BASIS,
\* WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
\* See the License for the specific language governing permissions and
\* limitations under the License.

--------------------------- MODULE PhaseDispatch ---------------------------
EXTENDS Integers, Sequences
VARIABLES
  \* @type: Int;
  registry,
  \* @type: Seq(Int);
  phases,
  \* @type: Seq(Int);
  reference,
  \* @type: Int;
  delegated,
  \* @type: Int;
  entered,
  \* @type: Int;
  unknown,
  \* @type: Bool;
  failed

vars == <<registry, phases, reference, delegated, entered, unknown, failed>>
\* 0 canonical map, 1 distinct map with the same entries, 2 overriding map with a default.
\* 1..5 are the known singleton tags, 6 is missing. 0 is a missing-key failure.
Default(tag) == IF tag = 6 THEN 0 ELSE tag + 10
Lookup(tag) == IF registry = 2 THEN tag + 20 ELSE Default(tag)
Fast(tag) == CASE tag = 1 -> 11 [] tag = 2 -> 12 [] tag = 3 -> 13
             [] tag = 4 -> 14 [] tag = 5 -> 15 [] OTHER -> Lookup(tag)
Init == /\ registry \in 0..2 /\ phases = <<>> /\ reference = <<>>
        /\ delegated = 0 /\ entered = 0 /\ unknown = 0 /\ failed = FALSE

Enter(mutant) ==
  /\ ~failed
  /\ \E tag \in 1..6 :
       LET direct == (registry = 0 \/ mutant) /\ tag < 6
           value == IF direct THEN Fast(tag) ELSE Lookup(tag)
       IN /\ phases' = Append(phases, value)
          /\ reference' = Append(reference, Lookup(tag))
          /\ failed' = (value = 0)
          /\ delegated' = IF direct THEN delegated ELSE delegated + 1
          /\ entered' = entered + 1
          /\ unknown' = IF tag = 6 THEN unknown + 1 ELSE unknown
          /\ UNCHANGED registry

Exit == /\ ~failed /\ Len(phases) > 0
        /\ phases' = SubSeq(phases, 1, Len(phases) - 1)
        /\ reference' = SubSeq(reference, 1, Len(reference) - 1)
        /\ UNCHANGED <<registry, delegated, entered, unknown, failed>>
Done == /\ failed /\ UNCHANGED vars
Next == Enter(FALSE) \/ Exit \/ Done
\* Bug: ignore the supplied map for all known tags.
BadNext == Enter(TRUE) \/ Exit \/ Done

Inv == /\ phases = reference
       /\ delegated = (IF registry = 0 THEN unknown ELSE entered)
       /\ unknown \in 0..entered
       /\ failed = (registry # 2 /\ unknown > 0)
============================================================================
