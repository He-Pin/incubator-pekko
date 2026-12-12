<!--
   Licensed to the Apache Software Foundation (ASF) under one or more
   contributor license agreements. See the NOTICE file distributed with
   this work for additional information regarding copyright ownership.
   The ASF licenses this file to You under the Apache License, Version 2.0
   (the "License"); you may not use this file except in compliance with
   the License. You may obtain a copy of the License at

      http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
-->

# Function wire tap · apache/pekko#4082

## Model and implementation

Each Lean input is an element for which the stage has already received demand. Its outcome is a successful callback, a non-fatal exception with one of the three supervision directives, or a failing decider. The state records the installed handler and the two ordered histories. The callback history includes the invocation that failed.

- `WireTapFunction.onPush` in `impl/fusing/Ops.scala` maps to `step`. The normal handler calls the callback before forwarding the element. Stop and a non-fatal decider failure install the direct pass-through handler.
- `main_preserved` and `callback_prefix` establish the exact output and callback histories for arbitrary finite traces. `detached_forever` covers every continuation from an already detached state.
- The TLA+ model adds `onPull` and terminal events. It checks consumed and emitted histories agree, calls form the prefix through the stopping input, and a closed stage has no pending demand. Each input tag is its one-based sequence number.
- The negative control incorrectly reinstalls the callback after the next input. A request, a stopping failure, another request and a further input violate the attachment invariant.

The model covers the function overload. It abstracts away callback execution time, actor scheduling, object mutation, fatal JVM errors and the independently backpressured sink overload. The two implementations can differ in timing because the previous side branch was scheduled independently within the graph interpreter.

## Reproduce

Run in this directory with Lean 4.36.0 and Apalache 0.63.0 on JDK 21. No external Lean packages are required. The adjacent `.cfg` captures the default initial state, transition relation, and invariant.

```sh
lean WireTap.lean
apalache-mc check --length=12 --inv=Inv WireTap.tla
apalache-mc check --length=12 --next=BadNext --inv=Inv WireTap.tla
```

The Lean file elaborated successfully. Apalache returned status 0 through 12 transitions for `Next`. For the intentionally faulty `BadNext`, it reported a counterexample at transition 4 and returned status 12.

The Lean theorems quantify over every finite trace of the abstract machine. The Apalache search is bounded and checks safety. Linking these models to compiled JVM behavior requires the corresponding Scala and Java regression tests and code review.

## JVM scheduling comparison

`WireTapSmoke.java` exercises the Java procedure overload with 40 integers and checks each downstream value in order. The 20 cases combine two demand patterns (bulk and one-at-a-time), two placements (fused and with asynchronous boundaries), and five callback policies (success, default Stop, Resume, Restart, and a throwing decider). It counts callback differences in the baseline, then requires the full callback prefix for the inline stage.

Build the corresponding Pekko checkout with `sbt 'stream-tests / Test / compile'`. Set `cp` to the resulting test class path (the sbt export under `stream-tests/target/streams/test/fullClasspath/_global/streams/export`), then from this directory run the following on JDK 17.

```sh
javac -cp "$cp" WireTapSmoke.java
java -cp ".:$cp" WireTapSmoke false
java -cp ".:$cp" WireTapSmoke true
```

The baseline at `35421da248f3b5bb0d4e17950c656b905a504ef2` passed all 20 downstream assertions in both modes. The callback sequence matched the attached prefix in all ordinary runs and in 12 of 20 fuzzed runs in this sample. The remaining eight had missed observations. Fuzzing deliberately changes scheduling, so the exact count can vary. The checked-in logs record those two sample runs.

The inline implementation passed all 20 downstream and callback-prefix assertions in both scheduling modes. The `inline-*.log` samples used the changed Scala 2.13.18 sources compiled directly on the baseline stream classes and the test class path, on JDK 17. This tests the strengthened synchronous contract. The observed baseline differences rule out claiming callback-trace equivalence under arbitrary scheduling.
