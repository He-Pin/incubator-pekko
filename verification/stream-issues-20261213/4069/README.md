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

# RunnableGraph.watchTermination (#4069)

The proposed behavior watches each statically included stage, including a cancelling sink. A source or intermediate stage that calls `failStage` fails the whole-graph watch even when a downstream recovery succeeds. Ordinary cancellation succeeds unless a stage reports another failure. A recovered error signaled only on one outlet via `fail(out, ex)` counts as a normal decision if the stage itself stops normally. The separate materialized result can differ.

## Reproduce the checks

Run Lean 4.36.0 with its standard library, Apalache 0.63.0 and JDK 21 in a temporary copy of this directory. Set `APALACHE_HOME` to the unpacked Apalache release.

```sh
lean RunnableTermination.lean
export JVM_ARGS='-Xmx1G -XX:ActiveProcessorCount=2'
"$APALACHE_HOME/bin/apalache-mc" typecheck RunnableTermination.tla
"$APALACHE_HOME/bin/apalache-mc" check --config=RunnableTermination.cfg --length=11 RunnableTermination.tla
java -Xmx384m -XX:ActiveProcessorCount=1 -cp "$APALACHE_HOME/lib/apalache.jar" tlc2.TLC \
  -workers 1 -config RunnableTermination.cfg RunnableTermination.tla
```

The 12 Lean theorems include an inductive invariant for any finite report sequence and any number of static stages, including zero. TLC exhausted 56,928 distinct states (193,272 generated) for the finite model. Apalache checked all 11 transitions without a violation. The three-stage model has up to 11 state-changing steps. Each static stage has two cleanup steps and one report. One additional step can publish the result and one can stop a dynamic child. Stuttering is allowed.

Run each negative control independently. Each check should exit with code 12 and provide a counterexample. Generated traces stay in the temporary working directory.

```sh
for fault in EarlyPublish LoseRecovered AcceptForeign CountChild; do
  sed "s/$fault = FALSE/$fault = TRUE/" RunnableTermination.cfg > "$fault.cfg"
  status=0
  "$APALACHE_HOME/bin/apalache-mc" check --config="$fault.cfg" --length=8 RunnableTermination.tla || status=$?
  test "$status" -eq 12 || exit 1
done
```

| Fault | First violating step | Reason |
| --- | ---: | --- |
| EarlyPublish | 7 | A watch publishes with one stage still outstanding. |
| LoseRecovered | 3 | A source failure disappears when the flow recovers it. |
| AcceptForeign | 0 | Enrollment accepts an unsupported boundary module. |
| CountChild | 1 | A child reports against the static parent's count. |

## Correspondence and limits

- `WatchedGraph.watch` in `stream/src/main/scala/org/apache/pekko/stream/impl/fusing/WatchedGraph.scala` visits the flattened traversal, adapts `CancelSink`, rejects unsupported atoms and counts graph stages before materialization. Lean's `enroll` checks this projection and the exclusion of a dynamic child. A factory stage itself counts. An empty graph returns an already successful watch.
- `GraphStageLogic.internalCompleteStage`, `GraphInterpreter.recordStageFailure` and `GraphInterpreter.finalizeStage` supply the stage decision and attempt both cleanup hooks. Lean's `result` and TLA+'s `Hook` prioritize the local decision, then `postStop`, then `afterPostStop`. A non-fatal exception in either hook is a failure.
- `TerminationReporterLogic.reportTermination` consumes its tracker reference once. `TerminationTracker.stageStopped` decrements the remaining count under a monitor and retains the first failing report. Lean's `accept` rejects an early or duplicate report. TLA+'s `Report` enumerates admission orders. The first admitted failure can differ from the earliest failure in wall-clock time.
- Publication follows the final admitted report. `publishAfterAll` proves that every enrolled stage finished cleanup, every report was accounted for and the published outcome is the first failed report or success. The two-level option distinguishes unfinished work from successful completion.
- `RunnableGraphSpec` and `RunnableGraphTest` check actual Scala and Java materialization, including GraphDSL wiring, cancellation, recovery, async boundaries and delayed cleanup. This model assumes a correct traversal projection, fresh per-run state, serialized actions per stage, atomic admission and non-fatal hook exceptions. It does not establish JVM implementation equivalence, memory visibility, scheduling fairness, liveness, resource release by user code, or performance.
