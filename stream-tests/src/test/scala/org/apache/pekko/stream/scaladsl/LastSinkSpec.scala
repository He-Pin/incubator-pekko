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

import scala.concurrent.Await
import scala.concurrent.ExecutionContextExecutor
import scala.concurrent.Future
import scala.concurrent.Promise
import scala.concurrent.duration._

import org.apache.pekko
import pekko.stream.AbruptStageTerminationException
import pekko.stream.Materializer
import pekko.stream.impl.MaterializeAtomic
import pekko.stream.testkit._

class LastSinkSpec extends StreamSpec with ScriptedTest {

  implicit val ec: ExecutionContextExecutor = system.dispatcher

  "The last and lastOption sinks" must {
    "materialize the result directly and isolate consecutive runs" in {
      val last = Sink.last[Int]
      val optional = Sink.lastOption[Int]
      last.traversalBuilder.traversalSoFar shouldBe a[MaterializeAtomic]
      optional.traversalBuilder.traversalSoFar shouldBe a[MaterializeAtomic]
      last.getAttributes.nameOrDefault() shouldBe "lastSink"
      optional.getAttributes.nameOrDefault() shouldBe "lastOptionSink"
      Source.single(42).runWith(last).futureValue shouldBe 42
      Source.single(42).runWith(optional).futureValue shouldBe Some(42)
      Source.empty[Int].runWith(last).failed.futureValue shouldBe a[NoSuchElementException]
      Source.empty[Int].runWith(optional).futureValue shouldBe None
    }

    "propagate a failure after receiving an element" in {
      val ex = new RuntimeException("failed")
      val source = Source(1 to 2).map(n => if (n == 2) throw ex else n)
      (source.runWith(Sink.last).failed.futureValue should be).theSameInstanceAs(ex)
      (source.runWith(Sink.lastOption).failed.futureValue should be).theSameInstanceAs(ex)
    }

    "fail both materialized futures on abrupt termination" in {
      def source(secondPull: Promise[Unit]) = Source.unfoldAsync[Int, Int](0) {
        case 0 => Future.successful(Some((1, 42)))
        case _ =>
          secondPull.success(())
          Future.never
      }
      val mat = Materializer(system)
      val lastReady = Promise[Unit]()
      val optionalReady = Promise[Unit]()
      val last = source(lastReady).runWith(Sink.last)(mat)
      val optional = source(optionalReady).runWith(Sink.lastOption)(mat)
      try {
        lastReady.future.futureValue
        optionalReady.future.futureValue
      } finally mat.shutdown()
      last.failed.futureValue shouldBe a[AbruptStageTerminationException]
      optional.failed.futureValue shouldBe a[AbruptStageTerminationException]
    }
  }

  "A Flow with Sink.last" must {

    "yield the last value" in {
      // #last-operator-example
      val source = Source(1 to 10)
      val result: Future[Int] = source.runWith(Sink.last)
      result.map(println)
      // 10
      // #last-operator-example
      result.futureValue shouldEqual 10
    }

    "yield the first error" in {
      val ex = new RuntimeException("ex")
      (intercept[RuntimeException] {
        Await.result(Source.failed[Int](ex).runWith(Sink.last), 1.second)
      } should be).theSameInstanceAs(ex)
    }

    "yield NoSuchElementException for empty stream" in {
      intercept[NoSuchElementException] {
        Await.result(Source.empty[Int].runWith(Sink.last), 1.second)
      }.getMessage should be("last of empty stream")
    }

  }
  "A Flow with Sink.lastOption" must {

    "yield the last value" in {
      Await.result(Source(1 to 42).map(identity).runWith(Sink.lastOption), 1.second) should be(Some(42))
    }

    "yield the first error" in {
      val ex = new RuntimeException("ex")
      (intercept[RuntimeException] {
        Await.result(Source.failed[Int](ex).runWith(Sink.lastOption), 1.second)
      } should be).theSameInstanceAs(ex)
    }

    "yield None for empty stream" in {
      // #lastOption-operator-example
      val source = Source.empty[Int]
      val result: Future[Option[Int]] = source.runWith(Sink.lastOption)
      result.map(println)
      // None
      // #lastOption-operator-example
      result.futureValue shouldEqual None
    }

  }

}
