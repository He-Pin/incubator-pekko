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

# RunnableGraph.watchTermination

Waits for every stage in a closed graph to finish synchronous cleanup, including stages across asynchronous boundaries.

@ref[Watching status operators](../index.md#watching-status-operators)

## Signature

@apidoc[RunnableGraph.watchTermination](RunnableGraph) { scala="#watchTermination[Mat2](matF:(Mat,scala.concurrent.Future[org.apache.pekko.Done])=&gt;Mat2):org.apache.pekko.stream.scaladsl.RunnableGraph[Mat2]" java="#watchTermination(org.apache.pekko.japi.function.Function2)" }

## Description

Use this operator when a resource can be released only after the source, intermediate stages and
sinks finish their cleanup. Each run supplies the combiner with the graph's materialized value
and a fresh @scala[`Future[Done]`] @java[`CompletionStage<Done>`]. The latter waits for every statically
included stage to run `postStop` and internal cleanup, even if one stage fails. An empty graph
has no cleanup to wait for.

When a stage calls `failStage`, the watch fails even when a downstream `recover` produces a
successful result. A stage can also signal an error on just one outlet with `fail(out, ex)`.
If another stage handles that error and all stages stop normally, the watch succeeds.
Failure cancellation, abrupt termination and exceptions during cleanup are also failures.
If several stages fail, the watch reports the first failure it receives. Ordinary cancellation
succeeds. A failure communicated solely through a materialized value does not fail the watch.

For example, @scala[`Source.failed[Int](ex).recover { case _ => 42 }`] @java[`Source.<Integer>failed(ex).recover(Exception.class, 42)`]
can deliver `42` to a sink. The whole graph still reports the source failure. Use
@ref[Sink.watchTermination](../Sink/watchTermination.md) to watch only the sink or
@ref[Source or Flow watchTermination](../Source-or-Flow/watchTermination.md) to observe signals at a particular point.

The graph can contain GraphStages and `Sink.cancelled`. Wrapping a graph that contains other
modules throws an `IllegalArgumentException` before materialization. Examples include
`Source.fromPublisher`, `Source.asSubscriber`, `Flow.fromProcessor`, `Sink.fromSubscriber` and
@scala[`Sink.asPublisher(fanout = false)`] @java[`Sink.asPublisher(AsPublisher.WITHOUT_FANOUT)`].

The watch excludes dynamically materialized children such as the source returned by
`Source.lazySource`, substreams and asynchronous work that continues after the hooks return.

## Examples

The sink's result and the cleanup signal belong to the same run. To keep only the cleanup signal,
use @scala[`Keep.right`] @java[`Keep.right()`] as the combiner for `watchTermination`.

Scala
:   @@snip [RunnableGraphSpec.scala](/stream-tests/src/test/scala/org/apache/pekko/stream/scaladsl/RunnableGraphSpec.scala) { #runnable-watch }

Java
:   @@snip [RunnableGraphTest.java](/stream-tests/src/test/java/org/apache/pekko/stream/javadsl/RunnableGraphTest.java) { #runnable-watch }

## Reactive Streams semantics

A closed graph has no exposed ports. The watch observes its lifecycle without adding an element-processing stage.
