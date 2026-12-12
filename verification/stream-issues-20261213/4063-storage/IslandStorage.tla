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

--------------------------- MODULE IslandStorage ---------------------------
EXTENDS Integers, Sequences
VARIABLES
  \* @type: Seq(Int);
  stageIds,
  \* @type: Int;
  logicCapacity,
  \* @type: Int;
  connCapacity,
  \* @type: Int;
  highestSlot,
  \* @type: Int;
  requests,
  \* @type: Int;
  shells,
  \* @type: Bool;
  ready,
  \* @type: Int;
  handedOff

vars == <<stageIds, logicCapacity, connCapacity, highestSlot, requests, shells, ready, handedOff>>

Init == /\ stageIds = <<>> /\ logicCapacity = 0 /\ connCapacity = 0 /\ highestSlot = -1
        /\ requests = 0 /\ shells = 0 /\ ready = FALSE /\ handedOff = -1

Max(a, b) == IF a > b THEN a ELSE b
Ensure(capacity, slot, mutant) ==
  LET grown == IF capacity = 0 THEN 4 ELSE Max(16, capacity * 2)
  IN IF slot < capacity THEN capacity ELSE IF mutant THEN grown ELSE Max(grown, slot + 1)

Request == /\ requests' = requests + 1
           /\ shells' = IF shells = 0 THEN shells + 1 ELSE shells

Attach ==
  /\ ~ready
  /\ stageIds' = Append(stageIds, Len(stageIds))
  /\ logicCapacity' = Ensure(logicCapacity, Len(stageIds), FALSE)
  /\ (Request \/ UNCHANGED <<requests, shells>>)
  /\ UNCHANGED <<connCapacity, highestSlot, ready, handedOff>>

Wire(mutant) ==
  /\ ~ready
  /\ \E slot \in {0, 1, 3, 4, 15, 16, 64} :
       /\ connCapacity' = Ensure(connCapacity, slot, mutant)
       /\ highestSlot' = Max(highestSlot, slot)
  /\ UNCHANGED <<stageIds, logicCapacity, requests, shells, ready, handedOff>>

ReadShell == /\ Request
             /\ UNCHANGED <<stageIds, logicCapacity, connCapacity, highestSlot, ready, handedOff>>

Start ==
  /\ ~ready /\ ready' = TRUE
  /\ Request
  /\ handedOff' = IF Len(stageIds) = logicCapacity THEN logicCapacity ELSE Len(stageIds)
  /\ UNCHANGED <<stageIds, logicCapacity, connCapacity, highestSlot>>

Next == Attach \/ Wire(FALSE) \/ ReadShell \/ Start
\* Negative control: grow once without accounting for a distant first slot.
BadNext == Attach \/ Wire(TRUE) \/ ReadShell \/ Start

Inv == /\ Len(stageIds) <= logicCapacity
       /\ (logicCapacity = 0) = (Len(stageIds) = 0)
       /\ \A i \in DOMAIN stageIds : stageIds[i] = i - 1
       /\ highestSlot < connCapacity
       /\ (connCapacity = 0) = (highestSlot = -1)
       /\ shells = (IF requests = 0 THEN 0 ELSE 1)
       /\ ready => (shells = 1 /\ handedOff = Len(stageIds))
============================================================================
