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

package org.apache.pekko.persistence.journal.rocksdb

import java.nio.file.{ Files, Path }

import org.apache.pekko.persistence.{ CapabilityFlag, DeleteMessagesSuccess }
import org.apache.pekko.persistence.JournalProtocol._
import org.apache.pekko.persistence.journal.JournalSpec
import org.apache.pekko.persistence.journal.local.LocalFileRecoverySpec
import org.apache.pekko.testkit.TestProbe

class RocksDBJournalSpec private (root: Path)
    extends JournalSpec(LocalFileRecoverySpec.settings(root, "rocksdb", isDirectory = true)) {
  def this() = this(Files.createTempDirectory("pekko-rocksdb-tck-"))

  override protected def supportsRejectingNonSerializableObjects: CapabilityFlag = CapabilityFlag.on()
  override protected def supportsMetadata: CapabilityFlag = CapabilityFlag.on()
  override protected def supportsReplayWindowSpanningDeletedPrefix: CapabilityFlag = CapabilityFlag.on()

  override protected def afterAll(): Unit =
    try super.afterAll()
    finally LocalFileRecoverySpec.clean(root)

  "The RocksDB journal" must {
    "keep a separate event range and highest sequence number for each persistence id" in {
      val other = pid + "-east"
      val probe = TestProbe()
      writeMessages(1, 3, other, probe.ref, writerUuid)
      journal ! DeleteMessagesTo(pid, Long.MaxValue, probe.ref)
      probe.expectMsg(DeleteMessagesSuccess(Long.MaxValue))
      journal ! ReplayMessages(0L, Long.MaxValue, Long.MaxValue, pid, probe.ref)
      probe.expectMsg(RecoverySuccess(5L))
      journal ! ReplayMessages(0L, Long.MaxValue, Long.MaxValue, other, probe.ref)
      List((1L, "a-1"), (2L, "a-2"), (3L, "a-3")).foreach { case (seq, value) =>
        val event = probe.expectMsgType[ReplayedMessage].persistent
        (event.persistenceId, event.sequenceNr, event.payload) shouldBe ((other, seq, value))
      }
      probe.expectMsg(RecoverySuccess(3L))
    }
  }
}

class RocksDBRecoverySpec extends LocalFileRecoverySpec("rocksdb", isDirectory = true)
