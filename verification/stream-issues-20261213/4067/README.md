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

# Stream TLS default selection (#4067)

The proposal moves the default from `legacy-actor` to `graph-stage`. The compatibility requirement is that **only** requests for the default change their outcome. In particular an explicit legacy setting remains effective and an unsupported selection still rejects initialization.

## Run the checks

Use Lean 4.36.0 with its standard library, Apalache 0.63.0 and JDK 21 in a temporary copy of this directory. Set `APALACHE_HOME` to the unpacked Apalache release.

```sh
lean TlsSelection.lean
export JVM_ARGS='-Xmx352m -XX:ActiveProcessorCount=2'
"$APALACHE_HOME/bin/apalache-mc" typecheck TlsSelection.tla
"$APALACHE_HOME/bin/apalache-mc" check --config=TlsSelection.cfg --length=5 TlsSelection.tla
java -Xmx256m -XX:ActiveProcessorCount=1 -cp "$APALACHE_HOME/lib/apalache.jar" tlc2.TLC \
  -workers 1 -config TlsSelection.cfg TlsSelection.tla
```

The nine Lean theorems include `changedExactly`, a two-way characterization of the migration boundary, and `firstReadWins`, which proves stability for either initial factory and any finite sequence of subsequent calls and configuration edits. TLA+ checks the first-read policy against independent predicates for defaults and explicit selections. Edits can change the JVM property before or after first use. Either public DSL can read at any time.

Apalache checked five transitions without a violation. TLC exhausted 3,200 distinct states (22,600 generated). Each negative control yielded a counterexample. The last mutant would appear correct in a test with only one TLS factory call.

```sh
for fault in OldReference OldFallback IgnoreLegacy ReadAgain; do
  sed "s/$fault = FALSE/$fault = TRUE/" TlsSelection.cfg > "$fault.cfg"
  status=0
  "$APALACHE_HOME/bin/apalache-mc" check --config="$fault.cfg" --length=5 TlsSelection.tla || status=$?
  test "$status" -eq 12 || exit 1
done
```

| Mutation | First violating step | Observation |
| --- | ---: | --- |
| OldReference | 1 | An absent application setting inherits the old packaged default. |
| OldFallback | 1 | A masked reference entry uses the old missing-key fallback. |
| IgnoreLegacy | 1 | A non-blank legacy property loses to a lower-priority setting. |
| ReadAgain | 3 | A property change after initialization alters a later factory call. |

## Correspondence and limits

- `stream/src/main/resources/reference.conf` supplies the packaged setting. In `stream/src/main/scala/org/apache/pekko/stream/scaladsl/TLS.scala`, `configuredEngineNameFromConfig` handles a missing value, including a HOCON null that masks the reference. The model distinguishes these two paths.
- `configuredEngineName` checks a trimmed non-blank property first, without evaluating the by-name config argument. A blank or absent property permits an enabled environment override, then the application setting, then the default. The three possible effective choices are graph, legacy or rejection. A blank config string is invalid.
- `selectedEngine` belongs to a single initialized Scala object. `javadsl.TLS.create` delegates to the Scala factory. The immutable selection and both callers are modeled per class loader. JVM class initialization serializes first access. Rejection abstracts the first initialization failure and subsequent inability to load the class. Their runtime exceptions can differ.
- `TlsEngineSelectionSpec` launches fresh JVMs, checks the selected module and its asynchronous boundary, edits the property after first use and exercises both DSLs with TLS 1.2 and TLS 1.3. Four assertions distinguish the proposed default from the previous one.
- Both models begin with classified inputs. They assume successful parsing and resolution of any consulted HOCON layers, including property trimming and environment mapping. They do not model malformed files, unrelated resolution errors, JVM class loading internals or concurrency during input mutation. No theorem concerns JSSE, cryptographic correctness, TLS shutdown, end-to-end protocol behavior, resource usage or rollout readiness.
