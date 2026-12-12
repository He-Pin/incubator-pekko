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

---------------------------- MODULE HeadLast ----------------------------
EXTENDS Integers, Sequences
VARIABLES
  \* @type: Str;
  kind,
  \* @type: Seq(Int);
  seen,
  \* @type: Int;
  slot,
  \* @type: Int;
  pulls,
  \* @type: Str;
  event,
  \* @type: Str;
  result,
  \* @type: Int;
  value

vars == <<kind, seen, slot, pulls, event, result, value>>
\* 0 denotes an empty OptionVal. Distinct nonzero integers are payloads.
Init == /\ kind \in {"head", "last", "lastOption"} /\ seen = <<>>
        /\ slot = 0 /\ pulls = 1 /\ event = "start" /\ result = "pending" /\ value = 0

Push(keepFirst) ==
    /\ result = "pending"
    /\ \E x \in {1, 2, 3} :
        /\ seen' = Append(seen, x) /\ event' = "push"
        /\ IF kind = "head"
           THEN /\ result' = "value" /\ value' = x /\ UNCHANGED <<slot, pulls>>
           ELSE /\ slot' = IF keepFirst /\ slot # 0 THEN slot ELSE x
                /\ pulls' = pulls + 1 /\ UNCHANGED <<result, value>>
    /\ UNCHANGED kind

Finish ==
    /\ result = "pending" /\ event' = "finish"
    /\ result' = CASE kind = "head" -> "emptyHead"
                   [] kind = "last" -> IF slot = 0 THEN "emptyLast" ELSE "value"
                   [] OTHER -> IF slot = 0 THEN "none" ELSE "some"
    /\ value' = slot /\ slot' = 0 /\ UNCHANGED <<kind, seen, pulls>>

Failure ==
    /\ result = "pending" /\ event' \in {"failed", "abrupt"}
    /\ result' = event' /\ slot' = 0 /\ value' = 0
    /\ UNCHANGED <<kind, seen, pulls>>

Done == result # "pending" /\ UNCHANGED vars
Next == Push(FALSE) \/ Finish \/ Failure \/ Done
\* Negative control: retain the first input instead of replacing it.
BadNext == Push(TRUE) \/ Finish \/ Failure \/ Done

LastSeen == IF Len(seen) = 0 THEN 0 ELSE seen[Len(seen)]
Empty == CASE kind = "head" -> "emptyHead"
           [] kind = "last" -> "emptyLast"
           [] OTHER -> "none"

Inv ==
    /\ (kind = "head" => Len(seen) <= 1 /\ pulls = 1)
    /\ (kind # "head" => pulls = Len(seen) + 1)
    /\ (kind = "head" /\ Len(seen) = 1 => result = "value" /\ value = seen[1])
    /\ (result = "pending" => slot = LastSeen)
    /\ (result # "pending" => slot = 0)
    /\ (event \in {"failed", "abrupt"} => result = event /\ value = 0)
    /\ (event = "finish" => value = LastSeen /\
         result = (IF Len(seen) = 0 THEN Empty ELSE IF kind = "last" THEN "value" ELSE "some"))
========================================================================
