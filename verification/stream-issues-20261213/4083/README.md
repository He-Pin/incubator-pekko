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

# Optional mapping · apache/pekko#4083

## Model and implementation

Each input abstracts the result of one Scala `Option` or Java `Optional` mapper. Outcomes distinguish a present value, an empty container, a null container, a contained null, and an exception. Java cannot hold a null in a present `Optional`.

- `MapOption.onPush` and `MapOptional.onPush` in `impl/fusing/Ops.scala` map to `step`. A null container triggers `requireNonNullElement`. A contained null is rejected by the stage's `push`. Both are supervised failures.
- Lean's `output_order` establishes equality with an independently defined ordered projection of the prefix before a stopping error. `all_reachable_traces` rules out a null output and characterizes the terminal flag for arbitrary finite inputs. Lean represents a forbidden output with `none`.
- TLA+ associates each accepted value with a positive input position. It checks that each present value appears exactly once and in order, skipped inputs preserve the request, no value emerges without a request, and a stopping failure is the last input. The null marker is zero.
- The negative control pushes that marker for a contained null. A request and a null result violate the invariant.

These checks abstract away mapper side effects, timing, the Java/Scala adapters, and fatal JVM errors. The modeled decider returns a directive. An exception escaping a decider is outside this model.

## Reproduce

Run in this directory with Lean 4.36.0 and Apalache 0.63.0 on JDK 21. No external Lean packages are required. The adjacent `.cfg` captures the default initial state, transition relation, and invariant.

```sh
lean MapOption.lean
apalache-mc check --length=12 --inv=Inv MapOption.tla
apalache-mc check --length=12 --next=BadNext --inv=Inv MapOption.tla
```

The Lean file elaborated successfully. Apalache returned status 0 through 12 transitions for `Next`. For the intentionally faulty `BadNext`, it reported a counterexample at transition 2 and returned status 12.

The Lean theorems quantify over every finite trace of the abstract machine. The Apalache search is bounded and checks safety. Linking these models to compiled JVM behavior requires the corresponding Scala and Java regression tests and code review.
