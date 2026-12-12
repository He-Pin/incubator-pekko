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

# Standard phase dispatch · apache/pekko#4063

## Model and code

The change concerns nested island entry in `impl/PhasedFusingActorMaterializer.scala`. The root phase still comes from the separate `defaultPhase` argument. Its selection is outside this dispatch model.

- The built-in phase map assigns a constructor to each of five singleton tags. Lean models constructor identity by arbitrary natural numbers, with no distinctness assumption. A missing-key failure is `none`. A separate custom registry models all supplied maps, including a different map that has the same entries.
- `dispatch` models `phaseFor` and `reference` models the previous unconditional map lookup. `dispatch_correct` proves the result and the lookup flag for every tag and registry. `history` proves preservation of constructor identities and the ordered history of observable lookups for every finite list of calls. `custom_always_delegates` covers all custom lookups, including standard tags and missing-key policies.
- The TLA+ model explores nested entry and exit with a stack of constructor identities. It covers the default map, a distinct but equal map, and an overriding map with a default. A missing-key failure terminates the model. `Inv` compares the selected stack against ordinary lookup and checks delegation counts. The mutant incorrectly uses cached constructors in custom registries.

The Lean model uses a fixed lookup function. Its history theorem records every call to that function. It does not execute an effectful Scala map. The TLA+ model is bounded, uses finite representative identities, and abstracts away constructor side effects, graph wiring, actor scheduling and JVM execution.

## Reproduce

Use Lean 4.36.0 and Apalache 0.63.0 on JDK 21 from this directory.

```sh
lean PhaseDispatch.lean
apalache-mc check --length=12 --inv=Inv PhaseDispatch.tla
apalache-mc check --length=12 --next=BadNext --inv=Inv PhaseDispatch.tla
```

Lean elaborated the file successfully. Apalache returned 0 through 12 transitions. Its mutant check found a violation on the first entry and returned status 12.

## JVM checks

The six tests in `MaterializerWithAttributesSpec` passed using the directly compiled Scala 2.13.18 source and test overlay on main at `35421da248f3b5bb0d4e17950c656b905a504ef2`. Three targeted checks cover registration identity, missing keys, an effectful custom default and actual nested materialization of an async source. Inspect the compiled method using the following command, with the compiled stream classes on the path.

```sh
javap -p -c -classpath "$classes" 'org.apache.pekko.stream.impl.PhasedFusingActorMaterializer$' | sed -n '/ phaseFor(/,/^$/p'
```

The Scala 2.13.18 method has an identity comparison against the phase map and five identity comparisons against the known tags. The only two `Map.apply` instructions handle a custom registry or an unknown tag. This establishes the dispatch shape in that build. It gives no end-to-end throughput estimate.
