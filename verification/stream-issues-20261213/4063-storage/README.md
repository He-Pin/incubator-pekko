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

# Graph stage island storage · apache/pekko#4063

## Model and code

The target is `GraphStageIsland` in `impl/PhasedFusingActorMaterializer.scala`. The two backing arrays initially share empty sentinels. The first insertion grows to at least four entries, a later growth to at least sixteen, then storage doubles. Any requested slot takes precedence over the growth target.

- Lean's `ensure` and `growth` model the growth guard and the capacity calculation. The latter proves the array never shrinks and contains the requested slot for arbitrary nonnegative indices. `reachable` proves that every recorded index fits, the buffers have capacity zero exactly while untouched, stage IDs remain contiguous and ordered, and a shell exists exactly once after the first request. A boundary requests the shell before adding its logic.
- `initialized` and `never_replaced` model the lazy connection cell at each slot. An existing connection identity persists across every future sequence of stage additions, wires, boundary additions and shell reads. Physical array copying is abstracted as preserving the original cells.
- The TLA+ model also checks startup and the exact size of the logic array handed to the shell. It covers slot indices 0, 1, 3, 4, 15, 16 and 64. The negative control omits the requested minimum from the capacity calculation. The model uses -1 for the highest slot before the first wire. Scala retains its existing zero-based maximum and extra final connection slot for zero-port graphs. The model checks transient connection storage and logic handoff size, leaving final connection indexing and concurrent aliases outside its scope.

These models cover serialized materialization with valid nonnegative slots, available memory and arithmetic within the JVM’s array size limits. They omit allocation failures, constructor exceptions, lock implementation, actor execution and graph topology. The separate empty-island startup policy in PR #4071 can avoid a shell request entirely. This storage change alone leaves the startup policy unchanged.

## Reproduce the model checks

Run from this directory with Lean 4.36.0 and Apalache 0.63.0 on JDK 21.

```sh
lean IslandStorage.lean
apalache-mc check --length=12 --inv=Inv IslandStorage.tla
apalache-mc check --length=12 --next=BadNext --inv=Inv IslandStorage.tla
```

Lean elaborated the file successfully. Apalache returned 0 through 12 transitions. Its mutant check found a violation at transition 1 and returned status 12. The Lean statements cover arbitrary finite histories of the model. The Apalache results are bounded safety checks.

## JVM checks

The updated `FusingSpec` passed 28 tests in a direct Scala 2.13.18 build. The four new tests check mandatory attribute validation before wiring, growth to a distant slot, zero-port stage order across two expansions and a chain across async boundaries. The distant-slot test failed on the baseline. Calling `conn(0)` and then `conn(64)` in a standalone probe confirmed the original `ArrayIndexOutOfBoundsException` at index 64 and length 32. The updated code returned the same connection on each repeated access. Real island traversal normally assigns contiguous slots.

The Scala 2.13.18 output of `javap -public` for `GraphStageIsland` was unchanged. A separate integration run applied the two materializer source changes to the file from PR #4071 at `93c578e8918fe8cba7920dbf915ebcf35ef63747`. Both `FusingSpec` and `MaterializerWithAttributesSpec` passed, 34 tests in total.

## Allocation probe

`IslandAllocation.scala` measures bytes allocated on the calling thread using the JDK's `ThreadMXBean`. For each size, it warms up for 20,000 iterations, then reports the median of five batches of 10,000 islands. It retains a volatile reference to the last island. The zero-stage case measures construction alone. Other sizes use simple identity stages with one self-connected slot each and a stub subflow registration hook, including finalization without actor startup. The probe measures allocation in this synthetic workload. It does not measure live heap, throughput or end-to-end stream performance.

For the measurements, set `cp` to the Scala 2.13.18 stream test class path built at main `35421da248f3b5bb0d4e17950c656b905a504ef2`. Use the corresponding Scala 2.13.18 `scalac` and JDK 17. Set `baseline` and `updated` to the two source checkouts. Compile both materializer files with the same compiler options against the same baseline classes. This avoids comparing build settings.

```sh
mkdir -p probe before after
scalac -classpath "$cp" -d probe IslandAllocation.scala
src=stream/src/main/scala/org/apache/pekko/stream/impl/PhasedFusingActorMaterializer.scala
scalac -classpath "$cp" -Xsource:3 -Wconf:cat=scala3-migration:s -d before "$baseline/$src"
scalac -classpath "$cp" -Xsource:3 -Wconf:cat=scala3-migration:s -d after "$updated/$src"
for variant in before after; do
  java -XX:ActiveProcessorCount=2 -Xmx256m -Xbatch -cp "probe:$variant:$cp" org.apache.pekko.stream.impl.IslandAllocation
done
```

The sample logs contain the following median bytes allocated per synthetic island. Object sizes and optimizer decisions depend on the JVM and compiler.

| Stages | Baseline | Updated | Change |
| ---: | ---: | ---: | ---: |
| 0 | 352 | 80 | −272 |
| 1 | 888 | 776 | −112 |
| 2 | 1168 | 1056 | −112 |
| 4 | 1744 | 1600 | −144 |
| 5 | 2040 | 2088 | +48 |
| 8 | 2896 | 2944 | +48 |
| 16 | 5200 | 5168 | −32 |
| 32 | 10224 | 10000 | −224 |

The sampled five- and eight-stage islands pay for the first array growth. At exact capacity the logic array can be handed off directly without trimming.
