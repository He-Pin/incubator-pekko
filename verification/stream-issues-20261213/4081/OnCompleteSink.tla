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

------------------------- MODULE OnCompleteSink -------------------------
EXTENDS Integers, Sequences
VARIABLES
  \* @type: Str;
  phase,
  \* @type: Str;
  cause,
  \* @type: Bool;
  signalled,
  \* @type: Seq(Str);
  calls,
  \* @type: Int;
  slot,
  \* @type: Int;
  pushed,
  \* @type: Int;
  pulls

vars == <<phase, cause, signalled, calls, slot, pushed, pulls>>
Init == /\ phase = "active" /\ cause = "pending" /\ signalled = FALSE
        /\ calls = <<>> /\ slot = 0 /\ pushed = 0 /\ pulls = 1

\* The connection is nonempty only between delivery and the handler's grab.
Push == /\ phase = "active" /\ phase' = "available"
        /\ pushed' = pushed + 1 /\ slot' = pushed'
        /\ UNCHANGED <<cause, signalled, calls, pulls>>

GrabAndPull(omitGrab) == /\ phase = "available" /\ phase' = "active"
               /\ slot' = (IF omitGrab THEN slot ELSE 0) /\ pulls' = pulls + 1
               /\ UNCHANGED <<cause, signalled, calls, pushed>>

Notify(lateFlag) ==
    /\ phase = "active" /\ phase' = "cleanup"
    /\ \E outcome \in {"success", "failure"}, raised \in BOOLEAN :
        /\ calls' = Append(calls, outcome) /\ cause' = outcome
        /\ signalled' = ~(lateFlag /\ raised)
    /\ UNCHANGED <<slot, pushed, pulls>>

PostStop ==
    /\ phase \in {"active", "cleanup"} /\ phase' = "done"
    /\ calls' = IF signalled THEN calls ELSE Append(calls, "abrupt")
    /\ cause' = IF cause = "pending" THEN "abrupt" ELSE cause
    /\ signalled' = TRUE /\ UNCHANGED <<slot, pushed, pulls>>

Done == phase = "done" /\ UNCHANGED vars
Next == Push \/ GrabAndPull(FALSE) \/ Notify(FALSE) \/ PostStop \/ Done
\* Negative control: the callback throws before assigning the flag in the old order.
BadNext == Push \/ GrabAndPull(FALSE) \/ Notify(TRUE) \/ PostStop \/ Done

\* Negative control: forget to release the delivered value before pulling again.
BadSlot == Push \/ GrabAndPull(TRUE) \/ Notify(FALSE) \/ PostStop \/ Done

Inv ==
    /\ calls = (IF cause = "pending" THEN <<>> ELSE <<cause>>)
    /\ (phase = "done" => Len(calls) = 1)
    /\ (slot = 0) = (phase # "available")
    /\ pulls = pushed + (IF phase = "available" THEN 0 ELSE 1)
=========================================================================
