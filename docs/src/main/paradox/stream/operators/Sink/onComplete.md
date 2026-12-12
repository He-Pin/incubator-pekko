<!--
  Licensed to the Apache Software Foundation (ASF) under one or more
  license agreements; and to You under the Apache License, version 2.0:

    https://www.apache.org/licenses/LICENSE-2.0

  This file is part of the Apache Pekko project, which was derived from Akka.
-->

# Sink.onComplete

Invoke a callback when the stream has completed or failed.

@ref[Sink operators](../index.md#sink-operators)

## Signature

@apidoc[Sink.onComplete](Sink$) { scala="#onComplete[T](callback:scala.util.Try[org.apache.pekko.Done]=&gt;Unit):org.apache.pekko.stream.scaladsl.Sink[T,org.apache.pekko.NotUsed]" java="#onComplete(org.apache.pekko.japi.function.Procedure)" }


## Description

The sink consumes and discards all elements. It invokes the callback once with `Success(Done)` on
normal completion, including for an empty stream, or with `Failure(cause)` on failure. If the stage
stops before receiving either signal, the callback receives a `Failure` containing an
`AbruptStageTerminationException`. A callback that throws is never retried.

The sink materializes to `NotUsed`.

## Reactive Streams semantics

@@@div { .callout }

**cancels** never

**backpressures** never

@@@


