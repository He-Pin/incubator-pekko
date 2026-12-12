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

---------------------------- MODULE TlsSelection ----------------------------
EXTENDS Integers

CONSTANTS
    \* @type: Bool;
    OldReference,
    \* @type: Bool;
    OldFallback,
    \* @type: Bool;
    IgnoreLegacy,
    \* @type: Bool;
    ReadAgain

Absent == 0
Blank == 1
Graph == 2
Legacy == 3
Invalid == 4
Null == 5
Choices == {Graph, Legacy, Invalid}
Properties == Choices \cup {Absent, Blank}
Scala == 0
Java == 1

VARIABLES
    \* @type: Int;
    prop,
    \* @type: Int;
    app,
    \* @type: Int;
    env,
    \* @type: Bool;
    enabled,
    \* @type: Int;
    atFirstRead,
    \* @type: Int;
    cache,
    \* @type: Int;
    scala,
    \* @type: Int;
    java

Selection(p) ==
    IF p \in Choices /\ ~(IgnoreLegacy /\ p = Legacy) THEN p
    ELSE IF enabled /\ env # Absent THEN env
    ELSE IF app = Absent THEN IF OldReference THEN Legacy ELSE Graph
    ELSE IF app = Null THEN IF OldFallback THEN Legacy ELSE Graph
    ELSE app

Init ==
    /\ prop \in Properties
    /\ app \in Choices \cup {Absent, Null}
    /\ env \in Choices \cup {Absent}
    /\ enabled \in BOOLEAN
    /\ atFirstRead = -1
    /\ cache = Absent
    /\ scala = Absent
    /\ java = Absent

\* Recording the first observed property is ghost state. Both public DSLs
\* use the same singleton. Invalid means initialization fails and no
\* implementation can be observed from that class loader.
Read(caller) ==
    /\ atFirstRead' = IF atFirstRead = -1 THEN prop ELSE atFirstRead
    /\ cache' = IF cache = Absent \/ ReadAgain THEN Selection(prop) ELSE cache
    /\ scala' = IF caller = Scala THEN cache' ELSE scala
    /\ java' = IF caller = Java THEN cache' ELSE java
    /\ UNCHANGED <<prop, app, env, enabled>>

Edit ==
    /\ prop' \in Properties
    /\ UNCHANGED <<app, env, enabled, atFirstRead, cache, scala, java>>

Next == Read(Scala) \/ Read(Java) \/ Edit

\* Independent policy predicates define which explicit choices win.
NoProperty == atFirstRead \in {Absent, Blank}
NoEnv == ~enabled \/ env = Absent
Explicit(c) ==
    \/ atFirstRead = c
    \/ NoProperty /\ enabled /\ env = c
    \/ NoProperty /\ NoEnv /\ app = c
UsesDefault == NoProperty /\ NoEnv /\ app \in {Absent, Null}

Safe ==
    /\ (atFirstRead = -1 <=> cache = Absent)
    /\ (atFirstRead # -1 =>
        /\ cache \in Choices
        /\ (cache = Graph <=> Explicit(Graph) \/ UsesDefault)
        /\ (cache = Legacy <=> Explicit(Legacy))
        /\ (cache = Invalid <=> Explicit(Invalid)))
    /\ scala \in {Absent, cache}
    /\ java \in {Absent, cache}
    /\ (cache # Absent => scala = cache \/ java = cache)
=============================================================================
