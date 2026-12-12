<!--
  Licensed to the Apache Software Foundation (ASF) under one or more
  license agreements; and to You under the Apache License, version 2.0:

    https://www.apache.org/licenses/LICENSE-2.0

  This file is part of the Apache Pekko project, which was derived from Akka.
-->

# wireTap

Observe elements with a function or a `Sink` while passing them downstream unchanged.

@ref[Fan-out operators](../index.md#fan-out-operators)

## Signature

@apidoc[Source.wireTap](Source) { scala="#wireTap(f:Out=&gt;Unit):FlowOps.this.Repr[Out]" java="#wireTap(org.apache.pekko.japi.function.Procedure)" }
@apidoc[Flow.wireTap](Flow) { scala="#wireTap(f:Out=&gt;Unit):FlowOps.this.Repr[Out]" java="#wireTap(org.apache.pekko.japi.function.Procedure)" }
@apidoc[Source.wireTap](Source) { scala="#wireTap(that:org.apache.pekko.stream.Graph[org.apache.pekko.stream.SinkShape[Out],_]):FlowOps.this.Repr[Out]" java="#wireTap(org.apache.pekko.stream.Graph)" }
@apidoc[Flow.wireTap](Flow) { scala="#wireTap(that:org.apache.pekko.stream.Graph[org.apache.pekko.stream.SinkShape[Out],_]):FlowOps.this.Repr[Out]" java="#wireTap(org.apache.pekko.stream.Graph)" }


## Description

The function overload (a `Procedure` in Java) runs synchronously on every element while the tap is active,
before forwarding the element downstream. A slow callback can delay the stream. If the callback throws
a non-fatal exception, the element still reaches downstream. By default the tap stops observing elements.
With `Resume` or `Restart` supervision it continues with the next element.

Earlier versions used a side sink for the function overload, so scheduling could cause the callback to miss
elements. To keep independent demand, pass a `Sink` explicitly, for example `wireTap(Sink.foreach(f).async)`
in Scala or `wireTap(Sink.foreach(f).async())` in Java.

The `Sink` overload has independent demand. If the tap backpressures, it can miss elements while the main stream continues.

## Reactive Streams semantics

@@@div { .callout }

**emits** when an element is available and downstream has demand. The callback runs synchronously
while the tap is active. A wire-tap `Sink` receives elements according to its own demand.

**backpressures** downstream backpressures

**completes** upstream completes

**cancels** downstream cancels

@@@

