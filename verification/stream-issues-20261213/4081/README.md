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

# Sink.onComplete callback delivery · apache/pekko#4081

## What the model checks

A callback receives the first terminal notice exactly once, even if user code throws. Each consumed input must leave the connection slot empty before the sink requests the next one.

- In `stream/src/main/scala/org/apache/pekko/stream/impl/Sinks.scala`, `OnCompleteSink.onPush` maps to `grabAndPull`. `signal` sets the guard before invoking user code. `notify` models a non-fatal exception immediately entering cleanup, while a returning callback can reach cleanup later. Unexpected cleanup first supplies an abrupt termination notice.
- Lean's `trace` theorem compares the callback history with the first terminal event in any finite input trace and verifies the handler leaves no stored input. `frozen` proves later events are ineffective after delivery. `exactlyOnceAtStop` also covers traces without an explicit upstream terminal event.
- TLA+ models the occupied slot between delivery and the handler, followed by the grab and pull. It distinguishes a delivered notice from subsequent cleanup. `BadNext` sets the guard too late when the callback throws. A terminal callback followed by cleanup produces a duplicate abrupt notification at step 2. `BadSlot` omits the grab and leaves a stale element after the replacement pull at step 2.
- `GraphInterpreterSpec` inspects the actual connection slot and invokes a throwing callback. `FlowOnCompleteSpec` exercises the materialized value and terminal signals.

The model assumes serialized callbacks and non-fatal exceptions. A callback that never returns, external effects inside callbacks and actor scheduling are outside the model. The slot represents retention by this connection alone.

## Reproduce

Run in a temporary copy of this directory with Lean 4.36.0 and Apalache 0.63.0 on JDK 21. The adjacent configuration file names the standard initial condition, transition relation and invariant.

```sh
lean OnCompleteSink.lean
export JVM_ARGS='-Xmx768m -XX:ActiveProcessorCount=2'
apalache-mc check --init=Init --next=Next --inv=Inv --length=12 OnCompleteSink.tla
apalache-mc check --init=Init --next=BadNext --inv=Inv --length=12 OnCompleteSink.tla
apalache-mc check --init=Init --next=BadSlot --inv=Inv --length=12 OnCompleteSink.tla
```

Lean checked the theorems with warnings treated as errors. Apalache reported no violation through 12 transitions for `Next` and returned the expected status 12 with a counterexample for each negative control. The proofs concern the abstract model. The bounded checks address safety, and the correspondence to the Scala implementation relies on source review and regression tests.
