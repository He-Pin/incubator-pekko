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

import com.typesafe.config.ConfigFactory;
import java.util.*;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import java.util.stream.IntStream;
import org.apache.pekko.actor.ActorSystem;
import org.apache.pekko.japi.function.Procedure;
import org.apache.pekko.stream.ActorAttributes;
import org.apache.pekko.stream.Supervision;
import org.apache.pekko.stream.javadsl.Flow;
import org.apache.pekko.stream.javadsl.Source;
import org.apache.pekko.stream.testkit.javadsl.TestSink;

class WireTapSmoke {
  public static void main(String[] args) throws Exception {
    boolean fuzz = Boolean.parseBoolean(args[0]);
    boolean linear;
    try {
      Class.forName("org.apache.pekko.stream.impl.fusing.WireTapFunction");
      linear = true;
    } catch (ClassNotFoundException ex) {
      linear = false;
    }
    ActorSystem sys =
        ActorSystem.create(
            "WireTapSmoke",
            ConfigFactory.parseString(
                "pekko.loglevel=OFF\n"
                    + "pekko.stdout-loglevel=OFF\n"
                    + "pekko.stream.materializer.debug.fuzzing-mode="
                    + fuzz));
    var input = IntStream.rangeClosed(1, 40).boxed().toList();
    int mainPass = 0, callbackMatch = 0, callbackDiff = 0;
    try {
      for (boolean async : List.of(false, true)) {
        for (boolean stepped : List.of(false, true)) {
          for (String mode : List.of("pass", "stop", "resume", "restart", "broken")) {
            var observed = new CopyOnWriteArrayList<Integer>();
            Procedure<Integer> callback =
                i -> {
                  observed.add(i);
                  if (i == 3 && !mode.equals("pass")) throw new Exception("trigger");
                };
            var tap = Flow.of(Integer.class).wireTap(callback);
            if ("resume".equals(mode))
              tap =
                  tap.withAttributes(
                      ActorAttributes.withSupervisionStrategy(Supervision.getResumingDecider()));
            if ("restart".equals(mode))
              tap =
                  tap.withAttributes(
                      ActorAttributes.withSupervisionStrategy(Supervision.getRestartingDecider()));
            if ("broken".equals(mode))
              tap =
                  tap.withAttributes(
                      ActorAttributes.withSupervisionStrategy(
                          e -> {
                            throw new RuntimeException("decider");
                          }));
            var source = Source.from(input);
            if (async) source = source.async();
            source = source.via(tap);
            if (async) source = source.async();
            var sub = source.runWith(TestSink.create(sys), sys);
            if (!stepped) sub.request(input.size());
            for (int n : input) {
              if (stepped) sub.request(1);
              sub.expectNext(n);
            }
            sub.expectComplete();
            mainPass++;
            var expected = Set.of("stop", "broken").contains(mode) ? input.subList(0, 3) : input;
            if (observed.equals(expected)) callbackMatch++;
            else {
              callbackDiff++;
              System.out.println(
                  "difference async="
                      + async
                      + " stepped="
                      + stepped
                      + " mode="
                      + mode
                      + " seen="
                      + observed);
            }
          }
        }
      }
    } finally {
      sys.terminate();
      sys.getWhenTerminated().toCompletableFuture().get(10, TimeUnit.SECONDS);
      System.out.println(
          "linear="
              + linear
              + " fuzz="
              + fuzz
              + " mainPass="
              + mainPass
              + " callbackMatch="
              + callbackMatch
              + " callbackDiff="
              + callbackDiff);
    }
    if (mainPass != 20 || (linear && callbackDiff != 0)) throw new AssertionError("contract");
  }
}
