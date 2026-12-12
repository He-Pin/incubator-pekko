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

------------------------- MODULE PredicateSink -------------------------
EXTENDS Integers
VARIABLES
  \* @type: Str;
  kind,
  \* @type: Str;
  status,
  \* @type: Bool;
  answer,
  \* @type: Int;
  hits,
  \* @type: Int;
  misses,
  \* @type: Int;
  skipped,
  \* @type: Int;
  pulls

vars == <<kind, status, answer, hits, misses, skipped, pulls>>
Init == /\ kind \in {"forall", "none", "exists"}
        /\ status = "pending" /\ answer = FALSE
        /\ hits = 0 /\ misses = 0 /\ skipped = 0 /\ pulls = 1

ShortCircuitOn == kind # "forall"
EmptyResult == kind # "exists"

Evaluate(extraPull) ==
    /\ status = "pending"
    /\ \E matched \in BOOLEAN :
        LET stop == matched = ShortCircuitOn
        IN /\ hits' = hits + (IF matched THEN 1 ELSE 0)
           /\ misses' = misses + (IF matched THEN 0 ELSE 1)
           /\ status' = IF stop THEN "answered" ELSE "pending"
           /\ answer' = IF stop THEN ~EmptyResult ELSE answer
           /\ pulls' = pulls + (IF stop /\ ~extraPull THEN 0 ELSE 1)
           /\ UNCHANGED <<kind, skipped>>

\* Both non-stopping directives skip the element without changing the answer.
Skip == /\ status = "pending" /\ skipped' = skipped + 1 /\ pulls' = pulls + 1
        /\ UNCHANGED <<kind, status, answer, hits, misses>>

Terminate ==
    /\ status = "pending"
    /\ status' \in {"finish", "abrupt", "upstreamError", "stop", "deciderError"}
    /\ answer' = IF status' = "finish" THEN EmptyResult ELSE answer
    /\ UNCHANGED <<kind, hits, misses, skipped, pulls>>

Done == status # "pending" /\ UNCHANGED vars
Next == Evaluate(FALSE) \/ Skip \/ Terminate \/ Done
\* Negative control: request another input after issuing a decisive answer.
BadNext == Evaluate(TRUE) \/ Skip \/ Terminate \/ Done

Expected == CASE kind = "forall" -> misses = 0
              [] kind = "none" -> hits = 0
              [] OTHER -> hits > 0

Inv ==
    /\ (status \in {"answered", "finish"} => answer = Expected)
    /\ (IF kind = "forall" THEN misses ELSE hits) = (IF status = "answered" THEN 1 ELSE 0)
    /\ pulls = hits + misses + skipped + (IF status = "answered" THEN 0 ELSE 1)
========================================================================
