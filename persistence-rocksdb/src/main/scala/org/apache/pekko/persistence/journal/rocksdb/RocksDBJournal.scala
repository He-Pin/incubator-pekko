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

import java.nio.ByteBuffer
import java.nio.file.{ Files, Paths }
import java.util.Arrays

import scala.collection.immutable.Seq
import scala.collection.mutable
import scala.concurrent.Future
import scala.util.{ Try, Using }

import org.apache.pekko.annotation.InternalApi
import org.apache.pekko.persistence.{ AtomicWrite, PersistentRepr }
import org.apache.pekko.persistence.journal.{ AsyncWriteJournal, Tagged }
import org.apache.pekko.serialization.SerializationExtension

import com.typesafe.config.Config
import org.rocksdb.{ RocksDB, WriteBatch, WriteOptions }

/** INTERNAL API: a single local journal actor owns the RocksDB directory. */
@InternalApi private[persistence] final class RocksDBJournal(settings: Config) extends AsyncWriteJournal {
  private val serialization = SerializationExtension(context.system)
  private val io = context.dispatcher
  private val lock = new Object
  private var database: Option[RocksDB] = None

  override def preStart(): Unit = {
    super.preStart()
    val root = Files.createDirectories(Paths.get(settings.getString("dir")).toAbsolutePath.normalize())
    lock.synchronized {
      database = Some(RocksDB.open(root.resolve("journal-v1").toString))
    }
  }

  override def postStop(): Unit =
    try {
      lock.synchronized {
        val closing = database
        database = None
        closing.foreach(_.closeE())
      }
    } finally super.postStop()

  // All database work runs on the plugin's pinned dispatcher. Never use a native handle after close.
  private def access[A](run: RocksDB => A): Future[A] =
    Future {
      lock.synchronized {
        run(database.getOrElse(throw new IllegalStateException("RocksDB journal is closed")))
      }
    }(io)

  // Bytewise order: length-prefixed UTF-16 code units, then a big-endian non-negative sequence number.
  // Sequence zero holds the high-water mark and is never in the event range.
  private def key(id: String, sequenceNr: Long): Array[Byte] = {
    val bytes = ByteBuffer.allocate(Integer.BYTES + Character.BYTES * id.length + java.lang.Long.BYTES)
    bytes.putInt(id.length)
    var i = 0
    while (i < id.length) {
      bytes.putChar(id.charAt(i))
      i += 1
    }
    bytes.putLong(sequenceNr).array()
  }

  private def highest(db: RocksDB, id: String): Long = {
    val bytes = db.get(key(id, 0L))
    if (bytes == null) 0L else ByteBuffer.wrap(bytes).getLong()
  }

  private def encode(event: PersistentRepr): Array[Byte] = {
    val message = event.payload match {
      case Tagged(_, tags) if tags.nonEmpty =>
        throw new UnsupportedOperationException("The local RocksDB journal does not support tagged events")
      case Tagged(payload, _) => event.withPayload(payload)
      case _                  => event
    }
    serialization.serialize(message.withTimestamp(System.currentTimeMillis())).get
  }

  override def asyncWriteMessages(messages: Seq[AtomicWrite]): Future[Seq[Try[Unit]]] =
    access { db =>
      Using.resource(new WriteBatch) { batch =>
        val high = mutable.Map.empty[String, Long]
        val results = messages.iterator.map { write =>
          // Prepare the entire AtomicWrite before appending anything to the batch. Only encoding can reject it.
          val result = Try(write.payload.iterator.map(p => (p.sequenceNr, encode(p))).toVector)
          result.foreach { rows =>
            val id = write.persistenceId
            var previous = high.getOrElse(id, highest(db, id))
            rows.foreach { case (sequenceNr, bytes) =>
              require(sequenceNr > previous, "Sequence numbers must increase")
              batch.put(key(id, sequenceNr), bytes)
              previous = sequenceNr
            }
            high.update(id, previous)
          }
          result.map(_ => ())
        }.toVector
        high.foreach { case (id, sequenceNr) =>
          batch.put(key(id, 0L), ByteBuffer.allocate(java.lang.Long.BYTES).putLong(sequenceNr).array())
        }
        if (high.nonEmpty)
          Using.resource(new WriteOptions)(options => db.write(options.setSync(true), batch))
        results
      }
    }

  override def asyncReadHighestSequenceNr(persistenceId: String, fromSequenceNr: Long): Future[Long] =
    access(db => highest(db, persistenceId))

  override def asyncReplayMessages(persistenceId: String, fromSequenceNr: Long, toSequenceNr: Long, max: Long)(
      recoveryCallback: PersistentRepr => Unit): Future[Unit] =
    access { db =>
      val start = math.max(1L, fromSequenceNr)
      if (max > 0L && start <= toSequenceNr) {
        val last = key(persistenceId, toSequenceNr)
        Using.resource(db.newIterator()) { events =>
          events.seek(key(persistenceId, start))
          var remaining = max
          while (remaining > 0L && events.isValid && Arrays.compareUnsigned(events.key(), last) <= 0) {
            recoveryCallback(serialization.deserialize(events.value(), classOf[PersistentRepr]).get)
            remaining -= 1L
            if (remaining > 0L) events.next()
          }
          events.status()
        }
      }
    }

  override def asyncDeleteMessagesTo(persistenceId: String, toSequenceNr: Long): Future[Unit] =
    access { db =>
      if (toSequenceNr > 0L) {
        // deleteRange excludes its upper bound. A trailing zero sorts immediately after the last key,
        // including at Long.MaxValue, and cannot cover the next persistence id.
        val end = key(persistenceId, toSequenceNr) :+ 0.toByte
        Using.resource(new WriteOptions)(options =>
          db.deleteRange(options.setSync(true), key(persistenceId, 1L), end))
      }
    }
}
