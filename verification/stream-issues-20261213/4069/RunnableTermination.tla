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

------------------------- MODULE RunnableTermination ------------------------
EXTENDS Integers

\* One blueprint is either empty, a source/flow/sink graph, or contains
\* a foreign atom. Distinct codes stand for distinct Throwable identities.
\* At stage 1, Recovered is an explicit source failure later recovered by
\* stage 2. Cancellation without failure uses OK. Stage 3 can also represent
\* a successful cancellation adapter. A child reports outside this watch.
CONSTANTS
    \* @type: Bool;
    EarlyPublish,
    \* @type: Bool;
    LoseRecovered,
    \* @type: Bool;
    AcceptForeign,
    \* @type: Bool;
    CountChild

Empty == 0
Full == 1
Foreign == 2
Stages == {1, 2, 3}
OK == 0
Recovered == 1
Failed == 2
FailedCancel == 3
Abrupt == 4
Post(i) == 10 + i
After(i) == 20 + i
First(a, b) == IF a = OK THEN b ELSE a

VARIABLES
    \* @type: Int;
    kind,
    \* @type: Bool;
    admitted,
    \* @type: Int -> Int;
    decision,
    \* @type: Int -> Int;
    phase,
    \* @type: Int -> Int;
    localCause,
    \* @type: Int -> Bool;
    postFailed,
    \* @type: Int -> Bool;
    afterFailed,
    \* @type: Int -> Int;
    order,
    \* @type: Bool;
    childStopped,
    \* @type: Int;
    remaining,
    \* @type: Int;
    winner,
    \* @type: Bool;
    published

fixed == <<kind, admitted, decision>>
reporter == <<phase, localCause, postFailed, afterFailed>>
monitor == <<order, remaining, winner, published>>
vars == <<fixed, reporter, monitor, childStopped>>

Init ==
    /\ kind \in {Empty, Full, Foreign}
    /\ admitted = (kind # Foreign \/ AcceptForeign)
    /\ decision \in [Stages -> {OK, Recovered, Failed, FailedCancel, Abrupt}]
    /\ decision[1] \in {OK, Recovered, Abrupt}
    /\ decision[2] \in {OK, Failed}
    /\ decision[3] \in {OK, FailedCancel}
    /\ phase = [i \in Stages |-> 0]
    /\ localCause = [i \in Stages |->
        IF LoseRecovered /\ decision[i] = Recovered THEN OK ELSE decision[i]]
    /\ postFailed = [i \in Stages |-> FALSE]
    /\ afterFailed = [i \in Stages |-> FALSE]
    /\ order = [i \in Stages |-> 0]
    /\ childStopped = FALSE
    /\ remaining = IF kind = Full THEN 3 ELSE 0
    /\ winner = OK
    /\ published = (kind = Empty)

\* Phase 0 precedes postStop, 1 precedes afterPostStop. Both hooks are
\* attempted even if the first throws. Phase 2 permits reporting.
Hook(i, throws) ==
    /\ kind = Full /\ phase[i] < 2
    /\ phase' = [phase EXCEPT ![i] = @ + 1]
    /\ LET post == phase[i] = 0
           error == IF post THEN Post(i) ELSE After(i)
       IN /\ localCause' = [localCause EXCEPT ![i] = First(@, IF throws THEN error ELSE OK)]
          /\ postFailed' = IF post THEN [postFailed EXCEPT ![i] = throws] ELSE postFailed
          /\ afterFailed' = IF post THEN afterFailed ELSE [afterFailed EXCEPT ![i] = throws]
    /\ UNCHANGED <<fixed, monitor, childStopped>>

\* Phase 3 is admission under the monitor, once. order is ghost state.
Report(i) ==
    /\ kind = Full /\ phase[i] = 2
    /\ phase' = [phase EXCEPT ![i] = 3]
    /\ order' = [order EXCEPT ![i] = 4 - remaining]
    /\ remaining' = remaining - 1
    /\ winner' = First(winner, localCause[i])
    /\ UNCHANGED <<fixed, localCause, postFailed, afterFailed, published, childStopped>>

Child ==
    /\ kind = Full /\ ~childStopped
    /\ childStopped' = TRUE
    /\ remaining' = IF CountChild THEN remaining - 1 ELSE remaining
    /\ UNCHANGED <<fixed, reporter, order, winner, published>>

Publish ==
    /\ admitted /\ ~published
    /\ remaining = 0 \/ (EarlyPublish /\ remaining = 1)
    /\ published' = TRUE
    /\ UNCHANGED <<fixed, reporter, order, remaining, winner, childStopped>>

Next ==
    \/ \E i \in Stages : (\E throws \in BOOLEAN : Hook(i, throws)) \/ Report(i)
    \/ Child
    \/ Publish
    \/ UNCHANGED vars

Expected(i) ==
    IF decision[i] # OK THEN decision[i]
    ELSE IF postFailed[i] THEN Post(i)
    ELSE IF afterFailed[i] THEN After(i)
    ELSE OK

FailedReport(i) == phase[i] = 3 /\ Expected(i) # OK
Waiting(i) == IF phase[i] = 3 THEN 0 ELSE 1

Safe ==
    /\ admitted = (kind # Foreign)
    /\ (kind = Foreign => ~published)
    /\ (kind = Empty => published /\ winner = OK)
    /\ (kind = Full =>
        /\ remaining = Waiting(1) + Waiting(2) + Waiting(3)
        /\ (published => \A i \in Stages : phase[i] = 3)
        /\ (\A i \in Stages : phase[i] = 3 => localCause[i] = Expected(i))
        /\ (IF winner = OK THEN \A i \in Stages : ~FailedReport(i)
            ELSE \E i \in Stages :
                /\ FailedReport(i) /\ winner = Expected(i)
                /\ \A j \in Stages : FailedReport(j) => order[i] <= order[j]))
=============================================================================
