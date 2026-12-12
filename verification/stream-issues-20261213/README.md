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

# Pekko Streams verification

Each directory contains a Lean model, a TLA+ specification, its default configuration, and [replay instructions](#replay). The per-issue notes map model transitions to the proposed implementation, describe the Scala or Java test coverage and state what is assumed. The tree identifiers below are the Git trees of the independently reviewed source revisions. Use `git rev-parse 'HEAD^{tree}'` in a source checkout to compare file contents independently of commit messages or authorship.

## Results

The Lean column counts theorem declarations checked with warnings treated as errors. The bound is the number of transitions checked by Apalache for the intended model. Every listed negative control produced a counterexample. Its final state is in the corresponding log.

| Issue and model | Reviewed source tree | Lean | Bound | Faults detected | Log |
| --- | --- | ---: | ---: | --- | --- |
| [4063-phases · Nested phase dispatch](4063-phases/README.md) | `ae15a0ef65fb23bcfa7b8f3f406a1cd1727fdb9d` | 3 | 12 | Cached phase used for a custom registry | [Results](4063-phases/checks.log) |
| [4063-storage · Graph stage island storage](4063-storage/README.md) | `01a7afb31ef5754c9fc192f90c695030454de680` | 10 | 12 | Growth falls short of a distant slot | [Results](4063-storage/checks.log) |
| [4067 · TLS engine selection](4067/README.md) | `53d914cb318a89287c2bec1a37c745d782b6ac65` | 9 | 5 | Old reference, old fallback, ignored override, repeated read | [Results](4067/checks.log) |
| [4069 · RunnableGraph.watchTermination](4069/README.md) | `9e0765b5bd9577b04f00c04049d2908803ee4391` | 12 | 11 | Premature result, lost failure, foreign stage, dynamic child | [Results](4069/checks.log) |
| [4079 · Sink.foreach](4079/README.md) | `76c028760106d0871eec7348884d7f69f112e19d` | 5 | 12 | Missing shutdown settlement | [Results](4079/checks.log) |
| [4080 · Sink.head, last and lastOption](4080/README.md) | `d9be80caddf69eeb3af3811e33b7bfedd2f5f781` | 5 | 12 | Retained first value in a last-element sink | [Results](4080/checks.log) |
| [4081 · Sink.onComplete](4081/README.md) | `679f9f4f5d78de3c22f9a0830f8416f488cbce71` | 3 | 12 | Duplicate notification, retained input | [Results](4081/checks.log) |
| [4082 · Flow.wireTap function overload](4082/README.md) | `3e379d66097efe18a52b6c5c20fa5ef765a8b3fb` | 4 | 12 | Observer reattached after Stop | [Results](4082/checks.log) |
| [4083 · Flow.mapOption](4083/README.md) | `9b53c5912b7fe6a002edbd894b0881fd9419a719` | 3 | 12 | Null emitted after optional mapping | [Results](4083/checks.log) |
| [4085 · Sink.forall, none and exists](4085/README.md) | `32d1dcc9e6cc84ac4d8887785c2a01fbf4c5c5e5` | 4 | 12 | Extra pull after the answer | [Results](4085/checks.log) |

The Lean theorems concern the stated mathematical models. Apalache checks safety up to the stated bound in each TLA+ transition system. The checks leave implementation refinement, JVM scheduling and performance outside their scope. Code review and regression tests connect the models to the implementations.

For [#4082](4082/README.md), the function overload calls the observer synchronously before forwarding an accepted element while attached. The Java scheduling sample found missed observations in the previous implementation. Its downstream output matched in every sample. The stronger observation contract is intentional, and the scheduling results can differ between runs.

## Replay

Use Lean 4.36.0 with its standard library and Apalache 0.63.0. The individual instructions specify JVM settings. The six sink and flow models below used JDK 21 for Apalache. The wire-tap JVM sample used JDK 17. Run from a temporary copy of this directory so generated solver files and counterexamples stay outside the source tree.

```sh
set -eu
export JVM_ARGS='-Xmx768m -XX:ActiveProcessorCount=2'
for issue in 4079 4080 4081 4082 4083 4085
do
  (
    cd "$issue"
    lean -j1 -DwarningAsError=true *.lean
    apalache-mc check --length=12 --inv=Inv *.tla
    controls=BadNext
    if [ "$issue" = 4081 ]
    then
      controls="BadNext BadSlot"
    fi
    for fault in $controls
    do
      status=0
      apalache-mc check --length=12 --next="$fault" --inv=Inv *.tla || status=$?
      test "$status" -eq 12
    done
  )
done
```

For the other models, use the commands in their linked notes to reproduce their specific bounds or configurations.

For the theorem dependency audit, append a Lean query for each theorem to a temporary copy of a single model. Run this in its issue directory.

```sh
set -- *.lean
model=$1
audit=$(mktemp -d)
{
  cat "$model"
  printf '\n'
  awk '/^namespace / {ns=$2} /^theorem / {print "#print axioms " ns "." $2}' "$model"
} > "$audit/Audit.lean"
lean -j1 -DwarningAsError=true "$audit/Audit.lean"
rm "$audit/Audit.lean"
rmdir "$audit"
```

Each `checks.log` contains the Lean exit status and dependency audit, selected Apalache result lines, and the last state of each failing trace. The audit found only standard Lean axioms where a theorem required them. The logs omit timestamps, paths and intermediate solver output. The state excerpts simplify ITF integers, display finite maps as JSON objects and remove metadata. Apalache exit code 12 is expected only for an intentionally faulty model. Replaying a check may produce another witness to the same fault.
