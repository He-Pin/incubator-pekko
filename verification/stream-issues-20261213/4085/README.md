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

# Short-circuiting predicate sinks · apache/pekko#4085

## What the model checks

The answer to a predicate query is final as soon as a decisive Boolean arrives. Otherwise the sink asks for another element. A supervised failure under Resume or Restart skips that input.

| Sink | Decisive predicate value | Immediate result | Result if no decision |
| --- | --- | --- | --- |
| forall | false | false | true |
| none | true | false | true |
| exists | true | true | false |

- The three Scala constructors select parameters for `PredicateSink` in `stream/src/main/scala/org/apache/pekko/stream/impl/Sinks.scala`. `decisive` maps to `shortCircuitOn` and `empty` to `emptyResult`. The Java DSL delegates to these constructors.
- Lean treats `some b` as a predicate evaluation and `none` as a supervised skip. `equivalent` proves the result for any finite input list against independent `List.all` and `List.any` specifications. `shortCircuit` and `frozen` prove that a decisive input issues no replacement pull and every suffix leaves the answer unchanged. `skipped` proves the extra pull for a supervised skip.
- TLA+ checks counts of true, false and skipped evaluations, including empty inputs. The result must agree with those counts and there can be at most one decisive observation. Terminal events also cover upstream failure, Stop, a failing decider and abrupt shutdown. A stopping failure consumes the outstanding request without joining the successful or skipped counts. `BadNext` issues an extra pull after a decisive element and fails at step 1.
- `SinkSpec` uses a fused source to detect an extra pull and checks upstream termination, all directives and abrupt shutdown.

The model abstracts away exceptions inside lower-level stages, predicate side effects, fatal JVM errors and scheduler timing. Pull counts concern the operator's own requests. An async boundary can independently prefetch.

## Reproduce

Run in a temporary copy of this directory with Lean 4.36.0 and Apalache 0.63.0 on JDK 21. The adjacent configuration file names the standard initial condition, transition relation and invariant.

```sh
lean PredicateSink.lean
export JVM_ARGS='-Xmx768m -XX:ActiveProcessorCount=2'
apalache-mc check --init=Init --next=Next --inv=Inv --length=12 PredicateSink.tla
apalache-mc check --init=Init --next=BadNext --inv=Inv --length=12 PredicateSink.tla
```

Lean checked the theorems with warnings treated as errors. Apalache reported no violation through 12 transitions for `Next` and returned the expected status 12 with a counterexample for each negative control. The proofs concern the abstract model. The bounded checks address safety, and the correspondence to the Scala implementation relies on source review and regression tests.
