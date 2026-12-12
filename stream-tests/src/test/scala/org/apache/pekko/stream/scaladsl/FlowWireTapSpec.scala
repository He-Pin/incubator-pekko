/*
 * Licensed to the Apache Software Foundation (ASF) under one or more
 * license agreements; and to You under the Apache License, version 2.0:
 *
 *   https://www.apache.org/licenses/LICENSE-2.0
 *
 * This file is part of the Apache Pekko project, which was derived from Akka.
 */

/*
 * Copyright (C) 2014-2022 Lightbend Inc. <https://www.lightbend.com>
 */

package org.apache.pekko.stream.scaladsl

import scala.util.control.NoStackTrace

import org.apache.pekko
import pekko.Done
import pekko.stream.ActorAttributes
import pekko.stream.Attributes
import pekko.stream.Supervision
import pekko.stream.impl.TraversalTestUtils
import pekko.stream.testkit.Utils._
import pekko.stream.testkit._

class FlowWireTapSpec extends StreamSpec("pekko.stream.materializer.debug.fuzzing-mode = off") {

  import system.dispatcher

  "A wireTap" must {

    "use one linear stage for the function overload" in {
      val flow = Flow[Int].wireTap(_ => ())
      val graph = TraversalTestUtils.testMaterialize(flow.traversalBuilder.wire(flow.shape.out, flow.shape.in))
      graph.connections shouldBe 1
      graph.attributesAssignments should have size 1
      val attributes = graph.attributesAssignments.head._2
      attributes.nameOrDefault() shouldBe "wireTap"
      attributes.get[Attributes.SourceLocation] shouldBe defined
    }

    "detach only the failing tap for the current materialization by default" in {
      val seen = Vector.newBuilder[Int]
      val flow = Flow[Int].wireTap { i =>
        seen += i
        if (i == 2) throw TE("tap")
      }
      val stream = Source(1 to 4).via(flow).toMat(Sink.seq)(Keep.right)
      stream.run().futureValue shouldBe (1 to 4)
      stream.run().futureValue shouldBe (1 to 4)
      seen.result() shouldBe Seq(1, 2, 1, 2)
    }

    for (directive <- Seq(Supervision.Resume, Supervision.Restart)) {
      s"continue tapping after a failure with $directive supervision" in {
        val seen = Vector.newBuilder[Int]
        val result = Source(1 to 4)
          .wireTap { i =>
            seen += i
            if (i == 2) throw TE("tap")
          }
          .withAttributes(ActorAttributes.supervisionStrategy(_ => directive))
          .runWith(Sink.seq)
        result.futureValue shouldBe (1 to 4)
        seen.result() shouldBe (1 to 4)
      }
    }

    "isolate a failure of the tap's supervision decider" in {
      val seen = Vector.newBuilder[Int]
      val result = Source(1 to 3)
        .wireTap { i =>
          seen += i
          throw TE("tap")
        }
        .withAttributes(ActorAttributes.supervisionStrategy(_ => throw TE("decider")))
        .runWith(Sink.seq)
      result.futureValue shouldBe (1 to 3)
      seen.result() shouldBe Seq(1)
    }

    "call the procedure for each element" in {
      Source(1 to 100).wireTap(testActor ! _).runWith(Sink.ignore).futureValue
      (1 to 100).foreach { i =>
        expectMsg(i)
      }
    }

    "complete the future for an empty stream" in {
      Source.empty[String].wireTap(testActor ! _).runWith(Sink.ignore).foreach { _ =>
        testActor ! "done"
      }
      expectMsg("done")
    }

    "yield the first error" in {
      val p = TestPublisher.manualProbe[Int]()
      Source.fromPublisher(p).wireTap(testActor ! _).runWith(Sink.ignore).failed.foreach { ex =>
        testActor ! ex
      }
      val proc = p.expectSubscription()
      proc.expectRequest()
      val rte = new RuntimeException("ex") with NoStackTrace
      proc.sendError(rte)
      expectMsg(rte)
    }

    "not cause subsequent stages to be failed if throws (same as wireTap(Sink))" in {
      val error = TE("Boom!")
      val future = Source.single(1).wireTap(_ => throw error).runWith(Sink.ignore)
      future.futureValue shouldEqual Done
    }
  }

}
