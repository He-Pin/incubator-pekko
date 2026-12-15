/*
 * Licensed to the Apache Software Foundation (ASF) under one or more
 * license agreements; and to You under the Apache License, version 2.0:
 *
 *   https://www.apache.org/licenses/LICENSE-2.0
 *
 * This file is part of the Apache Pekko project, which was derived from Akka.
 */

/*
 * Copyright (C) 2019-2022 Lightbend Inc. <https://www.lightbend.com>
 */

package org.apache.pekko.stream.javadsl;

import static org.junit.jupiter.api.Assertions.*;

import java.util.concurrent.CompletionStage;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import org.apache.pekko.Done;
import org.apache.pekko.NotUsed;
import org.apache.pekko.japi.Pair;
import org.apache.pekko.japi.function.Function2;
import org.apache.pekko.stream.StreamTestJupiter;
import org.apache.pekko.stream.SystemMaterializer;
import org.apache.pekko.testkit.PekkoJUnitJupiterActorSystemResource;
import org.apache.pekko.testkit.PekkoSpec;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.RegisterExtension;

public class RunnableGraphTest extends StreamTestJupiter {
  public RunnableGraphTest() {
    super(actorSystemResource);
  }

  @RegisterExtension
  static PekkoJUnitJupiterActorSystemResource actorSystemResource =
      new PekkoJUnitJupiterActorSystemResource("RunnableGraphTest", PekkoSpec.testConf());

  @Test
  public void beAbleToConvertFromJavaToScala() {
    final RunnableGraph<NotUsed> javaRunnable = Source.empty().to(Sink.ignore());
    final org.apache.pekko.stream.scaladsl.RunnableGraph<NotUsed> scalaRunnable =
        javaRunnable.asScala();
    assertEquals(
        NotUsed.getInstance(), scalaRunnable.run(SystemMaterializer.get(system).materializer()));
  }

  @Test
  public void beAbleToConvertFromScalaToJava() {
    final org.apache.pekko.stream.scaladsl.RunnableGraph<NotUsed> scalaRunnable =
        org.apache.pekko.stream.scaladsl.Source.empty()
            .to(org.apache.pekko.stream.scaladsl.Sink.ignore());
    final RunnableGraph<NotUsed> javaRunnable = scalaRunnable.asJava();
    assertEquals(NotUsed.getInstance(), javaRunnable.run(system));
  }

  @Test
  public void watchTerminationRetainsBothValuesAcrossBoundaries() throws Exception {
    // #runnable-watch
    final Pair<CompletionStage<Integer>, CompletionStage<Done>> result =
        Source.single(42)
            .async()
            .toMat(Sink.<Integer>head(), Keep.right())
            .watchTermination(Keep.both())
            .run(system);
    // #runnable-watch
    assertEquals(42, result.first().toCompletableFuture().get(3, TimeUnit.SECONDS));
    assertEquals(Done.done(), result.second().toCompletableFuture().get(3, TimeUnit.SECONDS));
  }

  @Test
  public void watchTerminationReportsRecoveredFailures() throws Exception {
    final IllegalStateException failure = new IllegalStateException("recovered");
    final Pair<CompletionStage<Integer>, CompletionStage<Done>> result =
        Source.<Integer>failed(failure)
            .recover(IllegalStateException.class, 42)
            .toMat(Sink.<Integer>head(), Keep.right())
            .watchTermination(Keep.both())
            .run(system);
    assertEquals(42, result.first().toCompletableFuture().get(3, TimeUnit.SECONDS));
    final ExecutionException error =
        assertThrows(
            ExecutionException.class,
            () -> result.second().toCompletableFuture().get(3, TimeUnit.SECONDS));
    assertSame(failure, error.getCause());
  }

  @Test
  public void watchTerminationHandlesCancellationAndWiderInputTypes() throws Exception {
    final Function2<Object, Object, CompletionStage<Done>> observe =
        (mat, done) -> {
          assertSame(NotUsed.getInstance(), mat);
          return ((CompletionStage<?>) done).thenApply(Done.class::cast);
        };
    final CompletionStage<Done> done =
        Source.single(42).to(Sink.cancelled()).watchTermination(observe).run(system);
    assertEquals(Done.done(), done.toCompletableFuture().get(3, TimeUnit.SECONDS));
  }

  @Test
  public void watchTerminationRejectsExternalReactiveStreamsModules() {
    final RunnableGraph<?> graph = Source.<Integer>asSubscriber().to(Sink.ignore());
    assertThrows(IllegalArgumentException.class, () -> graph.watchTermination(Keep.right()));
  }
}
