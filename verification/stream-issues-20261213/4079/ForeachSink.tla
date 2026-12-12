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

-------------------------- MODULE ForeachSink --------------------------
EXTENDS Integers
VARIABLES
  \* @type: Int;
  calls,
  \* @type: Int;
  pulls,
  \* @type: Str;
  result,
  \* @type: Str;
  lastEvent,
  \* @type: Bool;
  stopped

vars == <<calls, pulls, result, lastEvent, stopped>>
Init == /\ calls = 0 /\ pulls = 1 /\ result = "pending"
        /\ lastEvent = "start" /\ stopped = FALSE

Consume ==
    /\ result = "pending" /\ ~stopped
    /\ \E event \in {"ok", "resume", "restart", "stop", "deciderError"} :
        LET continuing == event \in {"ok", "resume", "restart"}
        IN /\ calls' = calls + 1
           /\ pulls' = IF continuing THEN pulls + 1 ELSE pulls
           /\ result' = IF continuing THEN "pending" ELSE event
           /\ lastEvent' = event /\ UNCHANGED stopped

Upstream ==
    /\ result = "pending" /\ ~stopped
    /\ \E event \in {"finish", "upstreamError"} :
        /\ result' = event /\ lastEvent' = event
        /\ UNCHANGED <<calls, pulls, stopped>>

Cleanup(omitFailure) ==
    /\ ~stopped /\ stopped' = TRUE
    /\ result' = IF result = "pending" /\ ~omitFailure THEN "abrupt" ELSE result
    /\ lastEvent' = IF result = "pending" THEN "shutdown" ELSE lastEvent
    /\ UNCHANGED <<calls, pulls>>

Done == stopped /\ UNCHANGED vars
Next == Consume \/ Upstream \/ Cleanup(FALSE) \/ Done
\* Negative control: omit postStop's fallback failure.
BadNext == Consume \/ Upstream \/ Cleanup(TRUE) \/ Done

Inv ==
    /\ stopped => result # "pending"
    /\ (lastEvent \in {"start", "ok", "resume", "restart"}) = (result = "pending")
    /\ (lastEvent = "shutdown") = (result = "abrupt")
    /\ (lastEvent \in {"finish", "upstreamError", "stop", "deciderError"} => result = lastEvent)
    /\ pulls = calls + (IF result \in {"stop", "deciderError"} THEN 0 ELSE 1)
========================================================================
