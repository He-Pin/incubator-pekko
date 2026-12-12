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

----------------------------- MODULE WireTap -----------------------------
EXTENDS Integers, Sequences
VARIABLES
  \* @type: Bool;
  open,
  \* @type: Bool;
  demand,
  \* @type: Bool;
  attached,
  \* @type: Int;
  stoppedAt,
  \* @type: Seq(Int);
  consumed,
  \* @type: Seq(Int);
  emitted,
  \* @type: Seq(Int);
  callbacks

vars == <<open, demand, attached, stoppedAt, consumed, emitted, callbacks>>
Init == /\ open = TRUE /\ demand = FALSE /\ attached = TRUE /\ stoppedAt = 0
        /\ consumed = <<>> /\ emitted = <<>> /\ callbacks = <<>>

Pull == /\ open /\ ~demand /\ demand' = TRUE
        /\ UNCHANGED <<open, attached, stoppedAt, consumed, emitted, callbacks>>

\* An input is tagged by its one-based position. The outcome is ignored once detached.
Push(mutant) ==
    /\ open /\ demand /\ demand' = FALSE /\ open' = TRUE
    /\ \E outcome \in {"ok", "resume", "restart", "stop", "deciderFailure"} :
         LET id == Len(consumed) + 1
             stop == attached /\ outcome \in {"stop", "deciderFailure"}
         IN /\ consumed' = Append(consumed, id)
            /\ emitted' = Append(emitted, id)
            /\ callbacks' = IF attached THEN Append(callbacks, id) ELSE callbacks
            /\ attached' = ((attached \/ mutant) /\ ~stop)
            /\ stoppedAt' = IF stop THEN id ELSE stoppedAt

\* Cancel, completion and upstream failure all close the stage.
Close == /\ open /\ open' = FALSE /\ demand' = FALSE
         /\ UNCHANGED <<attached, stoppedAt, consumed, emitted, callbacks>>
Done == /\ ~open /\ UNCHANGED vars
Next == Pull \/ Push(FALSE) \/ Close \/ Done
\* Negative control: incorrectly reinstall the callback on the next element.
BadNext == Pull \/ Push(TRUE) \/ Close \/ Done

Inv == /\ consumed = emitted
       /\ attached = (stoppedAt = 0)
       /\ stoppedAt \in 0..Len(consumed)
       /\ Len(callbacks) = (IF stoppedAt = 0 THEN Len(consumed) ELSE stoppedAt)
       /\ \A i \in DOMAIN callbacks : callbacks[i] = consumed[i]
       /\ (~open => ~demand)
=========================================================================
