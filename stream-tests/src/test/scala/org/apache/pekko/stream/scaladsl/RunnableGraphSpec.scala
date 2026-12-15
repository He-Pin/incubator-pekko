/*
 * Licensed to the Apache Software Foundation (ASF) under one or more
 * license agreements; and to You under the Apache License, version 2.0:
 *
 *   https://www.apache.org/licenses/LICENSE-2.0
 *
 * This file is part of the Apache Pekko project, which was derived from Akka.
 */

/*
 * Copyright (C) 2015-2022 Lightbend Inc. <https://www.lightbend.com>
 */

package org.apache.pekko.stream.scaladsl

import java.util.concurrent.atomic.AtomicReference

import scala.concurrent.{ Future, Promise }

import org.apache.pekko
import pekko.Done
import pekko.NotUsed
import pekko.stream._
import pekko.stream.stage.{ AsyncCallback, GraphStage, GraphStageLogic, InHandler, OutHandler }
import pekko.stream.testkit.{ StreamSpec, TestPublisher, TestSubscriber }

class RunnableGraphSpec extends StreamSpec {

  "A RunnableGraph" must {

    "suitably override attribute handling methods" in {
      import Attributes._
      val r: RunnableGraph[NotUsed] =
        RunnableGraph.fromGraph(Source.empty.to(Sink.ignore)).async.addAttributes(none).named("useless")

      val name = r.traversalBuilder.attributes.get[Name]
      name shouldEqual Some(Name("useless"))
      val boundary = r.traversalBuilder.attributes.get[AsyncBoundary.type]
      boundary shouldEqual (Some(AsyncBoundary))
    }

    "allow conversion from scala to java" in {
      val runnable: javadsl.RunnableGraph[NotUsed] = Source.empty.to(Sink.ignore).asJava
      runnable.run(system) shouldBe NotUsed
    }

    "allow conversion from java to scala" in {
      val runnable: RunnableGraph[NotUsed] = javadsl.Source.empty[String]().to(javadsl.Sink.ignore()).asScala
      runnable.run() shouldBe NotUsed
    }

  }

  "RunnableGraph.watchTermination" must {
    "return the result and lifecycle of the same run" in {
      // #runnable-watch
      val (head, terminated) =
        Source.single(42).async.toMat(Sink.head)(Keep.right).watchTermination(Keep.both).run()
      // #runnable-watch
      head.futureValue shouldBe 42
      terminated.futureValue shouldBe Done
    }

    "preserve attributes and materialized values and track each run independently" in {
      val graph = Source.maybe[Int].toMat(Sink.headOption)(Keep.both).named("initial").async
      val watched = graph.watchTermination(Keep.both)
      watched.getAttributes shouldBe graph.getAttributes
      val renamed = watched.withAttributes(Attributes.name("replaced"))
      renamed.getAttributes shouldBe Attributes.name("replaced")
      val ((first, head), done) = renamed.run()
      val ((second, empty), other) = watched.run()
      first.success(Some(42))
      head.futureValue shouldBe Some(42)
      done.futureValue shouldBe Done
      other.isCompleted shouldBe false
      second.success(None)
      empty.futureValue shouldBe None
      other.futureValue shouldBe Done
    }

    "wait for disconnected GraphDSL branches, including a cancelling sibling" in {
      val graph = RunnableGraph.fromGraph(GraphDSL.createGraph(Sink.seq[Int], Source.maybe[Int])(Keep.both) {
        implicit b => (values, pending) =>
          import GraphDSL.Implicits._
          val broadcast = b.add(Broadcast[Int](2))
          Source(1 to 3) ~> broadcast
          broadcast      ~> values
          broadcast      ~> Sink.cancelled[Int]
          pending        ~> Sink.ignore.async
          ClosedShape
      })
      val ((values, pending), done) = graph.async.watchTermination(Keep.both).run()
      try {
        values.futureValue shouldBe Seq(1, 2, 3)
        done.isCompleted shouldBe false
      } finally pending.success(None)
      done.futureValue shouldBe Done
    }

    "keep a transformed materialized value when a GraphDSL graph contains no stages" in {
      val graph = RunnableGraph.fromGraph(GraphDSL.create()(_ => ClosedShape)).mapMaterializedValue(_ => 42)
      val (value, done) = graph.watchTermination(Keep.both).run()
      value shouldBe 42
      done.futureValue shouldBe Done
    }

    for (origin <- List("source", "flow")) {
      s"report a recovered $origin failure without changing the sink result or sink watch" in {
        val failure = new IllegalStateException(origin)
        val source =
          if (origin == "source") Source.failed[Int](failure)
          else Source.single(1).map[Int](_ => throw failure)
        val sink = Sink.seq[Int].watchTermination(Keep.both)
        val ((values, sinkDone), done) =
          source.async.recover { case _ => 42 }.toMat(sink)(Keep.right).watchTermination(Keep.both).run()
        values.futureValue shouldBe Seq(42)
        sinkDone.futureValue shouldBe Done
        (done.failed.futureValue should be).theSameInstanceAs(failure)
      }
    }

    "allow a recovered outlet error when the stage itself stops normally" in {
      val failure = new IllegalStateException("outlet")
      val source = new GraphStage[SourceShape[Int]] {
        val out = Outlet[Int]("error.out")
        override val shape = SourceShape(out)
        override def createLogic(attributes: Attributes): GraphStageLogic =
          new GraphStageLogic(shape) with OutHandler {
            override def onPull(): Unit = fail(out, failure)
            setHandler(out, this)
          }
      }
      val (values, done) = Source.fromGraph(source)
        .recover { case `failure` => 42 }
        .toMat(Sink.seq)(Keep.right)
        .watchTermination(Keep.both)
        .run()
      values.futureValue shouldBe Seq(42)
      done.futureValue shouldBe Done
    }

    "distinguish ordinary cancellation from cancellation with a failure" in {
      val (pending, cancelled) = Source.maybe[Int].to(Sink.cancelled).watchTermination(Keep.both).run()
      cancelled.futureValue shouldBe Done
      pending.future.futureValue shouldBe None

      val failure = new IllegalStateException("cancelled")
      val sink = new GraphStage[SinkShape[Int]] {
        val in = Inlet[Int]("cancel.in")
        override val shape = SinkShape(in)
        override def createLogic(attributes: Attributes): GraphStageLogic =
          new GraphStageLogic(shape) {
            setHandler(in, eagerTerminateInput)
            override def preStart(): Unit = cancel(in, failure)
          }
      }
      val done = Source.maybe[Int].to(sink).watchTermination(Keep.right).run()
      (done.failed.futureValue should be).theSameInstanceAs(failure)
    }

    "exclude a dynamically materialized source that outlives its outlet" in {
      val release = Promise[AsyncCallback[Unit]]()
      val cleaned = Promise[Done]()
      val child = new GraphStage[SourceShape[Int]] {
        val out = Outlet[Int]("child.out")
        override val shape = SourceShape(out)
        override def createLogic(attributes: Attributes): GraphStageLogic =
          new GraphStageLogic(shape) with OutHandler {
            override def onPull(): Unit = {
              setKeepGoing(true)
              release.success(getAsyncCallback[Unit](_ => completeStage()))
              complete(out)
            }
            override def postStop(): Unit = cleaned.success(Done)
            setHandler(out, this)
          }
      }
      val graph = Source.lazySource(() => Source.fromGraph(child)).to(Sink.ignore)
      val done = graph.watchTermination(Keep.right).run()
      val finish = release.future.futureValue
      try {
        done.futureValue shouldBe Done
        cleaned.isCompleted shouldBe false
      } finally finish.invoke(())
      cleaned.future.futureValue shouldBe Done
    }

    "fail on abrupt materializer shutdown" in {
      val mat = Materializer(system)
      try {
        val done = Source.maybe[Int].to(Sink.ignore).watchTermination(Keep.right).run()(mat)
        mat.shutdown()
        done.failed.futureValue shouldBe an[AbruptStageTerminationException]
      } finally mat.shutdown()
    }

    "reject external Reactive Streams modules before creating any stage" in {
      val processor = Flow.fromProcessor[Int, Int](() => throw new AssertionError("created processor"))
      val graphs = List(
        Source.fromPublisher(TestPublisher.manualProbe[Int]()).to(Sink.ignore),
        Source.asSubscriber[Int].to(Sink.cancelled),
        Source.single(1).to(Sink.fromSubscriber(TestSubscriber.manualProbe[Int]())),
        Source.single(1).to(Sink.asPublisher(fanout = false)),
        Source.single(1).via(processor).to(Sink.ignore))
      graphs.foreach { graph =>
        val error = intercept[IllegalArgumentException](graph.watchTermination(Keep.right))
        error.getMessage should include("RunnableGraph.watchTermination")
      }
    }

    for (last <- List("source", "flow", "sink")) {
      s"wait for $last cleanup when it is the last stage to stop across async boundaries" in {
        val failure = new IllegalStateException("late cleanup")
        val termination = new AtomicReference[Future[Done]]()
        class Gate {
          val release = Promise[AsyncCallback[Unit]]()
          val cleaned = Promise[Boolean]()
        }
        val gates = List("source", "flow", "sink").map(_ -> new Gate).toMap
        abstract class DelayedStop(shape: Shape, name: String) extends GraphStageLogic(shape) {
          def delayStop(): Unit = {
            setKeepGoing(true)
            gates(name).release.success(getAsyncCallback[Unit](_ => completeStage()))
          }
          override def postStop(): Unit = if (last == "source" && name == last) throw failure
          override protected[stream] def afterPostStop(): Unit = {
            super.afterPostStop()
            gates(name).cleaned.success(termination.get().isCompleted)
            if (last == "flow" && name == last) throw failure
          }
        }
        val source = new GraphStage[SourceShape[Int]] {
          val out = Outlet[Int]("gated.out")
          override val shape = SourceShape(out)
          override def createLogic(attributes: Attributes): GraphStageLogic =
            new DelayedStop(shape, "source") with OutHandler {
              override def onPull(): Unit = { delayStop(); complete(out) }
              setHandler(out, this)
            }
        }
        val flow = new GraphStage[FlowShape[Int, Int]] {
          val in = Inlet[Int]("gated.in")
          val out = Outlet[Int]("gated.out")
          override val shape = FlowShape(in, out)
          override def createLogic(attributes: Attributes): GraphStageLogic =
            new DelayedStop(shape, "flow") with InHandler with OutHandler {
              override def onPush(): Unit = push(out, grab(in))
              override def onPull(): Unit = pull(in)
              override def onUpstreamFinish(): Unit = { delayStop(); complete(out) }
              setHandlers(in, out, this)
            }
        }
        val sink = new GraphStage[SinkShape[Int]] {
          val in = Inlet[Int]("gated.in")
          override val shape = SinkShape(in)
          override def createLogic(attributes: Attributes): GraphStageLogic =
            new DelayedStop(shape, "sink") with InHandler {
              override def preStart(): Unit = pull(in)
              override def onPush(): Unit = { grab(in); pull(in) }
              override def onUpstreamFinish(): Unit = delayStop()
              setHandler(in, this)
            }
        }
        val graph = Source.fromGraph(source).async.via(Flow.fromGraph(flow).async).to(sink)
        val done = graph.watchTermination(Keep.right).run()
        termination.set(done)
        val finish = gates(last).release.future.futureValue
        try {
          (gates - last).values.foreach { gate =>
            gate.release.future.futureValue.invoke(())
            gate.cleaned.future.futureValue shouldBe false
          }
          done.isCompleted shouldBe false
        } finally finish.invoke(())
        if (last == "sink") done.futureValue shouldBe Done
        else (done.failed.futureValue should be).theSameInstanceAs(failure)
        gates(last).cleaned.future.futureValue shouldBe false
      }
    }
  }
}
