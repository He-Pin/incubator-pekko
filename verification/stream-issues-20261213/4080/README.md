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

# Direct head and last results · apache/pekko#4080

## What the model checks

The first element settles `Sink.head`. Both last sinks retain the most recent element until upstream terminates. Normal completion of an empty stream produces different missing-element errors for head and last, and the empty option for lastOption.

- `HeadStage`, `LastElementStage`, `LastStage` and `LastOptionStage` in `stream/src/main/scala/org/apache/pekko/stream/impl/Sinks.scala` correspond to `push` and `finish`. The active slot models one `OptionVal` and assumes non-null elements as required by Reactive Streams.
- Lean's `firstWins` proves the head result for any first value and finite suffix. `lastSlot` and `lastResults` prove the last result for any finite prefix and trailing value. `emptyResults` distinguishes the three empty cases. `failurePreemptsSlot` checks that a pending slot never masks a failure and a settled result survives cleanup.
- The TLA+ model records received values as a separate reference sequence over three nonzero tags. It checks the single-slot contents, promise outcome, and demand. `Finish` and `Failure` include subsequent synchronous cleanup. The Scala stage clears the last slot in `postStop` after assigning the promise. The negative control retains the first value in the last slot. Two distinct pushes violate the invariant at step 2.
- `HeadSinkSpec` and `LastSinkSpec` check the direct materialization, name and buffer attributes, empty cases, failure, reuse and shutdown.

The scope excludes `Sink.takeLast(n)` and `Sink.headOption`, which keep their own implementations. This model abstracts away failure delivery from external publishers, async prefetch and allocation costs.

## Reproduce

Run in a temporary copy of this directory with Lean 4.36.0 and Apalache 0.63.0 on JDK 21. The adjacent configuration file names the standard initial condition, transition relation and invariant.

```sh
lean HeadLast.lean
export JVM_ARGS='-Xmx768m -XX:ActiveProcessorCount=2'
apalache-mc check --init=Init --next=Next --inv=Inv --length=12 HeadLast.tla
apalache-mc check --init=Init --next=BadNext --inv=Inv --length=12 HeadLast.tla
```

Lean checked the theorems with warnings treated as errors. Apalache reported no violation through 12 transitions for `Next` and returned the expected status 12 with a counterexample for each negative control. The proofs concern the abstract model. The bounded checks address safety, and the correspondence to the Scala implementation relies on source review and regression tests.
