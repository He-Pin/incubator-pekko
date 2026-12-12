/*
 * Licensed to the Apache Software Foundation (ASF) under one or more
 * contributor license agreements. See the NOTICE file distributed with
 * this work for additional information regarding copyright ownership.
 * The ASF licenses this file to You under the Apache License, Version 2.0
 * (the "License"); you may not use this file except in compliance with
 * the License. You may obtain a copy of the License at
 *
 *    http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package org.apache.pekko.stream.impl

import java.lang.management.ManagementFactory

import scala.concurrent.Await
import scala.concurrent.duration._

import org.apache.pekko.actor.ActorSystem
import org.apache.pekko.stream.SystemMaterializer
import org.apache.pekko.stream.impl.fusing.{ GraphStageModule, GraphStages }
import org.apache.pekko.util.OptionVal

// Single-thread allocation probe for island bookkeeping. No stream actors run in the measured section.
object IslandAllocation {
  @volatile private var keep: GraphStageIsland = _

  def main(args: Array[String]): Unit = {
    val system = ActorSystem("IslandAllocation")
    try {
      val mat = SystemMaterializer(system).materializer.asInstanceOf[PhasedFusingActorMaterializer]
      val attrs = mat.defaultAttributes
      val stage = GraphStages.identity[Int]
      val module = GraphStageModule(stage.shape, attrs, stage)
      val _ = stage.traversalBuilder
      val bean = ManagementFactory.getPlatformMXBean(classOf[com.sun.management.ThreadMXBean])
      require(bean.isThreadAllocatedMemorySupported)
      bean.setThreadAllocatedMemoryEnabled(true)
      val thread = Thread.currentThread().getId

      def batch(size: Int, reps: Int): Long = {
        val before = bean.getThreadAllocatedBytes(thread)
        var iteration = 0
        while (iteration < reps) {
          val island = new GraphStageIsland(attrs, mat, "probe", OptionVal.Some(_ => system.deadLetters))
          var slot = 0
          while (slot < size) {
            val logic = island.materializeAtomic(module, attrs)._1
            island.assignPort(stage.in, slot, logic)
            island.assignPort(stage.out, slot, logic)
            slot += 1
          }
          if (size > 0) island.onIslandReady()
          keep = island
          iteration += 1
        }
        (bean.getThreadAllocatedBytes(thread) - before) / reps
      }

      for (size <- List(0, 1, 2, 4, 5, 8, 16, 32)) {
        batch(size, 20000)
        val samples = List.fill(5)(batch(size, 10000))
        println(s"size=$size median=${samples.sorted.apply(2)} bytes samples=$samples")
      }
    } finally {
      Await.result(system.terminate(), 10.seconds)
    }
  }
}
