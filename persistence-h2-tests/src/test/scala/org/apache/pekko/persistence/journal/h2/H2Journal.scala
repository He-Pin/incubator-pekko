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

import java.nio.file.Paths
import java.sql.{ Connection, DriverManager }

import scala.collection.immutable.Seq
import scala.concurrent.Future
import scala.util.{ Try, Using }

import org.apache.pekko.annotation.InternalApi
import org.apache.pekko.persistence.{ AtomicWrite, PersistentRepr }
import org.apache.pekko.persistence.journal.{ AsyncWriteJournal, Tagged }
import org.apache.pekko.serialization.SerializationExtension

import com.typesafe.config.Config

/** INTERNAL API: a test-only journal. JDBC calls run synchronously on the actor's pinned dispatcher. */
@InternalApi private[h2] final class H2Journal(cfg: Config) extends AsyncWriteJournal {
  private val serde = SerializationExtension(context.system)
  private var conn: Connection = _

  override def preStart(): Unit = {
    super.preStart()
    val path = Paths.get(cfg.getString("file")).toAbsolutePath.normalize()
    require(!path.toString.contains(";"))
    Class.forName("org.h2.Driver")
    conn = DriverManager.getConnection("jdbc:h2:file:" + path.toString + ";WRITE_DELAY=0", "sa", "")
    Using.resource(conn.createStatement()) { statement =>
      statement.executeUpdate(
        "CREATE TABLE IF NOT EXISTS JOURNAL (" +
        "pid VARCHAR NOT NULL, sn BIGINT NOT NULL, repr BLOB NOT NULL, PRIMARY KEY(pid,sn))")
      statement.executeUpdate(
        "CREATE TABLE IF NOT EXISTS HIGHWATER (pid VARCHAR PRIMARY KEY, latest BIGINT NOT NULL)")
    }
  }

  override def postStop(): Unit = try { if (conn != null) conn.close() }
  finally super.postStop()

  private def transaction[A](f: => A): A = {
    conn.setAutoCommit(false)
    try {
      val result = f
      conn.commit()
      conn.setAutoCommit(true)
      result
    } catch {
      case t: Throwable =>
        try {
          conn.rollback()
          conn.setAutoCommit(true)
        } catch {
          case cleanup: Throwable => t.addSuppressed(cleanup)
        }
        throw t
    }
  }

  override def asyncWriteMessages(writes: Seq[AtomicWrite]): Future[Seq[Try[Unit]]] = Future.fromTry(Try {
    // Reject an entire AtomicWrite before adding any of its events to the transaction.
    val prepared = writes.map { write =>
      Try {
        write.payload.map { p =>
          val plain = p.payload match {
            case Tagged(_, labels) if labels.nonEmpty =>
              throw new UnsupportedOperationException("The H2 test journal does not support tags")
            case Tagged(data, _) => p.withPayload(data)
            case _               => p
          }
          (p.persistenceId, p.sequenceNr, serde.serialize(plain.withTimestamp(System.currentTimeMillis())).get)
        }.toVector
      }
    }.toVector
    transaction {
      Using.Manager { use =>
        val append = use(conn.prepareStatement("INSERT INTO JOURNAL(pid,sn,repr) VALUES(?,?,?)"))
        val mark = use(conn.prepareStatement("UPDATE HIGHWATER SET latest=GREATEST(latest,?) WHERE pid=?"))
        val create = use(conn.prepareStatement("INSERT INTO HIGHWATER(pid,latest) VALUES(?,?)"))
        for {
          success <- prepared
          rows <- success.toOption
          (id, sn, data) <- rows
        } {
          append.setString(1, id)
          append.setLong(2, sn)
          append.setBytes(3, data)
          append.executeUpdate()
          mark.setLong(1, sn)
          mark.setString(2, id)
          if (mark.executeUpdate() == 0) {
            create.setString(1, id)
            create.setLong(2, sn)
            create.executeUpdate()
          }
        }
      }.get
    }
    prepared.map(_.map(_ => ()))
  })

  override def asyncReadHighestSequenceNr(persistenceId: String, fromSequenceNr: Long): Future[Long] =
    Future.fromTry(Try {
      Using.resource(conn.prepareStatement("SELECT latest FROM HIGHWATER WHERE pid=?")) { p =>
        p.setString(1, persistenceId)
        Using.resource(p.executeQuery())(rows => if (rows.next()) rows.getLong(1) else 0L)
      }
    })

  override def asyncReplayMessages(persistenceId: String, fromSequenceNr: Long, toSequenceNr: Long, max: Long)(
      recoveryCallback: PersistentRepr => Unit): Future[Unit] = Future.fromTry(Try {
    val sql = "SELECT repr FROM JOURNAL WHERE pid=? AND sn BETWEEN ? AND ? ORDER BY sn"
    Using.resource(conn.prepareStatement(sql)) { p =>
      p.setString(1, persistenceId)
      p.setLong(2, fromSequenceNr)
      p.setLong(3, toSequenceNr)
      Using.resource(p.executeQuery()) { rows =>
        var remaining = max
        while (remaining > 0L && rows.next()) {
          recoveryCallback(serde.deserialize(rows.getBytes(1), classOf[PersistentRepr]).get)
          remaining -= 1L
        }
      }
    }
  })

  override def asyncDeleteMessagesTo(persistenceId: String, toSequenceNr: Long): Future[Unit] = Future.fromTry(Try {
    Using.resource(conn.prepareStatement("DELETE FROM JOURNAL WHERE pid=? AND sn<=?")) { p =>
      p.setString(1, persistenceId)
      p.setLong(2, toSequenceNr)
      p.executeUpdate()
      ()
    }
  })
}
