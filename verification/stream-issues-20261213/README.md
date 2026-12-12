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


## Publication checkpoint

**Nine source branches are published; no upstream pull requests have been created from these branches.** The GitHub integration returned HTTP 403 (`Resource not accessible by integration`) when asked to create the first PR. The fallback browser was signed out. The execution environment then went offline before the remaining documentation test result could be collected. This checkpoint preserves the last confirmed results as of 12 December 2026 at 22:14 UTC.

The source trees in the Results table match the independently reviewed local revisions and the published commits below. The implementation and independent adversarial reviews used GPT-6.3 Astra with maximum reasoning. No remaining blocking code findings were reported. This does not establish a successful full repository validation or a release decision.

| Candidate | Published branch | Immutable source commit | Proposed PR type |
| --- | --- | --- | --- |
| 4063 phases | [`perf/default-phase-dispatch-4063`](https://github.com/He-Pin/incubator-pekko/tree/perf/default-phase-dispatch-4063) | [`4a33fc99c65f`](https://github.com/He-Pin/incubator-pekko/commit/4a33fc99c65f0371065f7725b0c6e51ca9a1e4a2) | Standard |
| 4063 storage | [`perf/island-storage-4063`](https://github.com/He-Pin/incubator-pekko/tree/perf/island-storage-4063) | [`ad4c02d7ad2e`](https://github.com/He-Pin/incubator-pekko/commit/ad4c02d7ad2e8bff8cbceca1f5e3e09b2f23e7c2) | Standard |
| 4067 | [`feat/tls-default-graph-stage-4067`](https://github.com/He-Pin/incubator-pekko/tree/feat/tls-default-graph-stage-4067) | [`027486b961a5`](https://github.com/He-Pin/incubator-pekko/commit/027486b961a5af079f154a6254ba40f19bfb8f8d) | Draft: release decision |
| 4069 | [`feat/runnable-watch-termination-4069`](https://github.com/He-Pin/incubator-pekko/tree/feat/runnable-watch-termination-4069) | [`a7b1d925a78b`](https://github.com/He-Pin/incubator-pekko/commit/a7b1d925a78bceae18f0a0ce27e357c541306b63) | Draft: depends on #4023 |
| 4079 | [`perf/foreach-sink-4079`](https://github.com/He-Pin/incubator-pekko/tree/perf/foreach-sink-4079) | [`b47f4db815fa`](https://github.com/He-Pin/incubator-pekko/commit/b47f4db815fa279eb791470729873f31c24fd017) | Standard |
| 4080 | [`perf/head-last-sinks-4080`](https://github.com/He-Pin/incubator-pekko/tree/perf/head-last-sinks-4080) | [`1434fdaa7f0c`](https://github.com/He-Pin/incubator-pekko/commit/1434fdaa7f0c47cc3dc46374bfcb22c9dc05dd10) | Standard |
| 4081 | [`perf/on-complete-sink-4081`](https://github.com/He-Pin/incubator-pekko/tree/perf/on-complete-sink-4081) | [`c8bd9118a3a5`](https://github.com/He-Pin/incubator-pekko/commit/c8bd9118a3a5f8069cb8af32a1e0dba98b9da60d) | Standard |
| 4082 | [`perf/wire-tap-function-4082`](https://github.com/He-Pin/incubator-pekko/tree/perf/wire-tap-function-4082) | [`d82441a37ee8`](https://github.com/He-Pin/incubator-pekko/commit/d82441a37ee8c418da8201fe7e64dd8f2d85a247) | Standard |
| 4083 | [`perf/map-option-4083`](https://github.com/He-Pin/incubator-pekko/tree/perf/map-option-4083) | [`501216bf0e15`](https://github.com/He-Pin/incubator-pekko/commit/501216bf0e15555f31d0a994cae1506c8baa03ee) | Standard |

Eight candidates start from [main at `35421da`](https://github.com/apache/pekko/commit/35421da248f3b5bb0d4e17950c656b905a504ef2). The graph-watch candidate starts from [#4023 at `f01f2f6`](https://github.com/apache/pekko/pull/4023/commits/f01f2f616337dbeb3bd97a41c9bacde98a5b7d27); its [child-only comparison](https://github.com/He-Pin/incubator-pekko/compare/f01f2f616337dbeb3bd97a41c9bacde98a5b7d27...a7b1d925a78bceae18f0a0ce27e357c541306b63) isolates the proposed change. The upstream main and parent heads were unchanged at the 22:07 UTC publication check.

### Issue scope and duplicate avoidance

The frozen review window runs from 2026-12-11T20:05:29Z through 2026-12-12T20:05:29Z and covers 19 issues by He-Pin in apache/pekko. Nine branches cover eight issues. The two #4063 proposals complement [#4071](https://github.com/apache/pekko/pull/4071). The dedicated head and last stages for #4080 complement the separate takeLast cleanup in [#4093](https://github.com/apache/pekko/pull/4093).

| Disposition | Issues and existing work |
| --- | --- |
| Already covered | #4064 → [#4072](https://github.com/apache/pekko/pull/4072); #4065 → [#4073](https://github.com/apache/pekko/pull/4073); #4074 → [#4076](https://github.com/apache/pekko/pull/4076); #4075 → [#4078](https://github.com/apache/pekko/pull/4078) |
| Already covered | #4077 and #4087 → [#4086](https://github.com/apache/pekko/pull/4086); #4084 → [#4095](https://github.com/apache/pekko/pull/4095); #4085 → [#4099](https://github.com/apache/pekko/pull/4099); #4088 → [#4089](https://github.com/apache/pekko/pull/4089) |
| Already merged | #4066 → [#4070](https://github.com/apache/pekko/pull/4070) |
| Deferred cleanup | [#4068](https://github.com/apache/pekko/issues/4068) tracks future cleanup for 3.0. Existing APIs were retained. |

The nine published candidates account for **54 Lean theorem declarations, nine bounded Apalache checks and 16 negative controls**. Including the independent, unpublished #4085 candidate gives 58 declarations, ten checks and 17 controls. The #4085 model below does **not** verify the exact source of #4099. In particular, it assumes ordinary immediate cancellation; #4099 preserves an extra pull under explicit `AfterDelay` cancellation without evaluating the predicate again. No duplicate collector or predicate-sink PR is proposed.

### JVM checks on the published trees

All nine candidates passed repository-wide `+mimaReportBinaryIssues` against Pekko 2.0.0 and `+headerCheckAll` on Scala 2.13.18 and 3.3.9, using Temurin 17.0.21.1 and sbt 1.13.2. Seven passed `docs/paradox`. The two #4063 candidates change internal Scaladoc only and did not run the site build. Paradox reported duplicate anchors in older release notes.

| Candidate | Scala 2.13.18 focused passes | Scala 3.3.9 focused passes |
| --- | ---: | ---: |
| #4063 phase dispatch | 44 | 44 |
| #4063 island storage | 45 | 45 |
| #4079 foreach | 86 | 86 |
| #4080 head and last | 51 | 51 |
| #4081 onComplete | 48 | 48 |
| #4082 wireTap | 117 | 117 |
| #4083 mapOption | 303 | 303 |

These seven pairs used sbt. Suites overlap, so their counts must not be added as unique coverage. The batch after #4079 pinned `ThisBuild / version` to a common local snapshot label for cache reuse; the Git trees identify the actual source under test.

For #4069, 126 focused cases passed on each Scala version. The final Scala 2.13 run used ScalaTest and JUnit on sbt-built classes with the outlet-recovery test recompiled. Scala 3 used sbt. For #4067, 447 stream/TCP/selection/snapshot cases passed on each of JDK 17, 21 and 25 using direct Scala 2.13.18 runners with isolated sbt-built classes, recompiled changes and the candidate configuration. Additional Artery passes were 52, 61 and 70 respectively. Scala 3 TLS coverage here is limited to the repository checks. The JDK 25 rotating-key timeout reproduced on both main and the candidate; both passed with the repository's nightly JDK 25 settings. Downstream Pekko HTTP at `445e75e7ff4783b60df9dd4e88f4ee1d28e04f94` passed 55 selected core and 49 HTTP/2 cases with the candidate runtime.

Changed Scala files passed native Scalafmt. The changed Java files in #4082 and #4083 passed Google Java Format 1.28.0 on JDK 17 with the repository's `javafmtSortImports := false` setting. This is not a claim that full repository `checkCodeStyle` ran.

### Full repository validation for #4079 remains incomplete

The first `validatePullRequest` attempt exited 137 after remote binding errors. A serialized retry with a JVM-local loopback mapping for remote tests observed a 10-second `PersistentActorReplayBatchingSpec` timeout and a native `pthread lock: Invalid argument` error during persistence-query shutdown. The stalled retry was interrupted with exit 130. Isolated tests on both the candidate and unchanged main passed six replay cases and all 57 cases in the eight persistence-query suites, including 17 `EventsByPersistenceIdSpec` cases. These two failures did not reproduce in those comparisons; their causes remain unresolved.

Separate official `Pr-validation` module runs produced the following results.

| Scope | Last confirmed result |
| --- | --- |
| remote | 795 passed; three ignored; 29 pending |
| stream-tests | 3,764 passed; zero assertion failures; one suite error; three canceled; 20 pending |
| StreamRefsSpec retry | Candidate and main both reproduced the unavailable-address bind error; both passed 27 cases with JVM-local loopback resolution. The candidate's official scoped sbt retry also passed 27 cases. |
| stream-typed | All 24 cases passed |
| docs | Still running at 22:14:54 UTC; no final result was available after the environment went offline |

The stream-tests error was `StreamRefsSpec` aborting during suite construction. The successful isolated retry does not turn the original aggregate into a pass. Host mappings were confined to selected test JVMs; parent sbt kept normal DNS. Test assertions and timeouts were unchanged. The successful Paradox site builds are separate from the unfinished documentation tests. Full `validatePullRequest` was not completed separately for the other eight candidate branches.

### Independent review findings and material trade-offs

- Sink shutdown regressions wait for real demand before shutting down the materializer. Last-value tests wait for the next demand after the value was accepted. The onComplete interpreter test verifies input release and a single callback even when it throws.
- The graph-watch regression distinguishes `failStage` from a single `fail(out, ex)` followed by recovery. Publication waits for all enrolled static stages to finish cleanup. Dynamically materialized children and detached work are outside this contract.
- The function wire tap now invokes each attached observation synchronously before forwarding. Main missed callbacks in eight of 20 fuzzed samples while preserving downstream output; the candidate observed all 20. Slow callbacks can delay downstream. The sink overload is unchanged.
- The island-storage allocation sample improved empty and small islands, but five-stage and eight-stage samples each allocated 48 more bytes. No general throughput improvement is claimed.
- The TLS default switch remains a draft proposal. A maintainer [opposed changing the default in 2.1](https://github.com/apache/pekko/pull/3780#issuecomment-6832559916) and [suggested 3.0](https://github.com/apache/pekko/pull/3780#issuecomment-6817585584). GraphStage cancellation can drain accepted plaintext that the legacy engine discards. The legacy opt-in remains available. One-fork JMH samples found roughly 65% lower allocation for 256-byte warm payloads, but 53% more at 4 KiB and 91% more at 64 KiB. Throughput confidence intervals overlapped.

The Lean dependency audit found only standard Lean axioms. The models and negative controls are already public below. They do not constitute a machine-checked refinement of the Scala/JVM implementations, a proof of arbitrary scheduling or liveness, a TLS/JSSE protocol proof, or a performance guarantee.

The local package of complete native build logs and final PR-body files had not been published before the execution environment disconnected. New local report files had not yet received their generated license headers. This update changes only this existing README and preserves its header and all previously published model files.

## Results

The Lean column counts theorem declarations checked with warnings treated as errors. The bound is the maximum number of transitions checked by Apalache for the intended model. Every listed negative control produced a counterexample. Its final state is in the corresponding log.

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
