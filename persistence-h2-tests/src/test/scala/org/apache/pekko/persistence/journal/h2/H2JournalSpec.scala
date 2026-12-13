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

package org.apache.pekko.persistence.journal.h2

import java.nio.file.{ Files, Path }

import org.apache.pekko.persistence.CapabilityFlag
import org.apache.pekko.persistence.journal.JournalSpec
import org.apache.pekko.persistence.journal.local.LocalFileRecoverySpec

class H2JournalSpec private (root: Path)
    extends JournalSpec(LocalFileRecoverySpec.settings(root, "h2", isDirectory = false)) {
  def this() = this(Files.createTempDirectory("pekko-h2-tck-"))

  override protected def supportsRejectingNonSerializableObjects: CapabilityFlag = CapabilityFlag.on()
  override protected def supportsMetadata: CapabilityFlag = CapabilityFlag.on()
  override protected def supportsReplayWindowSpanningDeletedPrefix: CapabilityFlag = CapabilityFlag.on()

  override protected def afterAll(): Unit =
    try super.afterAll()
    finally LocalFileRecoverySpec.clean(root)
}

class H2RecoverySpec extends LocalFileRecoverySpec("h2", isDirectory = false)
