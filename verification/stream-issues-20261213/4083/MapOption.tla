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

-------------------------- MODULE MapOption ------------------------------
EXTENDS Integers, Sequences
VARIABLES
  \* @type: Bool;
  active,
  \* @type: Bool;
  demand,
  \* @type: Int;
  requests,
  \* @type: Seq(Int);
  history,
  \* @type: Seq(Int);
  emitted

vars == <<active, demand, requests, history, emitted>>
Init == /\ active = TRUE /\ demand = FALSE /\ requests = 0
        /\ history = <<>> /\ emitted = <<>>

Pull == /\ active /\ ~demand /\ demand' = TRUE /\ requests' = requests + 1
        /\ UNCHANGED <<active, history, emitted>>

\* Inputs carry unique positive tags. Record 1 for a value, 0 for a skip, -1 for Stop.
Push(mutant) ==
    /\ active /\ demand /\ UNCHANGED requests
    /\ \E result \in {"value", "empty", "nullContainer", "nullValue", "thrown"},
          directive \in {"stop", "resume", "restart"} :
         LET value == result = "value"
             stop == result \notin {"value", "empty"} /\ directive = "stop"
             leak == mutant /\ result = "nullValue"
         IN /\ history' = Append(history, IF value THEN 1 ELSE IF stop THEN -1 ELSE 0)
            /\ active' = ~stop
            /\ demand' = (~stop /\ ~value)
            /\ emitted' = IF value THEN Append(emitted, Len(history) + 1)
                           ELSE IF leak THEN Append(emitted, 0) ELSE emitted

Close == /\ active /\ active' = FALSE /\ demand' = FALSE
         /\ UNCHANGED <<requests, history, emitted>>
Done == /\ ~active /\ UNCHANGED vars
Next == Pull \/ Push(FALSE) \/ Close \/ Done
\* Negative control: emit a null sentinel for Some(null).
BadNext == Pull \/ Push(TRUE) \/ Close \/ Done

Inv == /\ requests - Len(emitted) \in 0..1
       /\ demand = (active /\ requests > Len(emitted))
       /\ \A i \in DOMAIN emitted :
             /\ emitted[i] \in 1..Len(history)
             /\ history[emitted[i]] = 1
             /\ i > 1 => emitted[i-1] < emitted[i]
       /\ \A i \in DOMAIN history :
             /\ history[i] = 1 => (\E j \in DOMAIN emitted : emitted[j] = i)
             /\ history[i] = -1 => (~active /\ i = Len(history))
=========================================================================
