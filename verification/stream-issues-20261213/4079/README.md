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

# Sink.foreach and supervision · apache/pekko#4079

## What the model checks

The procedure runs once for each consumed element, including the element whose procedure throws. A normal return, Resume or Restart issues one replacement pull. Stop and an exception from the decider fail the single materialized result without issuing another pull.

- `ForeachSink.preStart` in `stream/src/main/scala/org/apache/pekko/stream/impl/Sinks.scala` accounts for the initial pull. `onPush` grabs an element before calling the procedure. Lean's `Continuation` records its nonterminal outcomes. The terminal events `stop` and `deciderFailure` preserve the identity of the failure using a natural number.
- `continued` proves exact invocation and pull counts for any finite continuing prefix. `stopped` and `terminal` characterize every terminal path after such a prefix, including upstream completion, upstream failure and abrupt shutdown. `frozen` rules out a second settlement for an arbitrary suffix. `settlesOnStop` proves that cleanup always leaves a settled result.
- TLA+ separates cleanup from the terminal event, tracking invocation and pull counts and checking the result against the most recent effective event. The negative control omits the fallback failure in `postStop`. Immediate shutdown then leaves the promise pending, a violation at step 1.
- `SinkSpec` exercises the Scala stage count, supervision, exception identity and shutdown. The Java DSL delegates to this path.

Counts describe instructions issued by this sink. Upstream buffers and concurrent producers can have additional work in flight. The model abstracts procedure side effects, fatal JVM errors, scheduling and interpreter internals.

## Reproduce

Run in a temporary copy of this directory with Lean 4.36.0 and Apalache 0.63.0 on JDK 21. The adjacent configuration file names the standard initial condition, transition relation and invariant.

```sh
lean ForeachSink.lean
export JVM_ARGS='-Xmx768m -XX:ActiveProcessorCount=2'
apalache-mc check --init=Init --next=Next --inv=Inv --length=12 ForeachSink.tla
apalache-mc check --init=Init --next=BadNext --inv=Inv --length=12 ForeachSink.tla
```

Lean checked the theorems with warnings treated as errors. Apalache reported no violation through 12 transitions for `Next` and returned the expected status 12 with a counterexample for each negative control. The proofs concern the abstract model. The bounded checks address safety, and the correspondence to the Scala implementation relies on source review and regression tests.
