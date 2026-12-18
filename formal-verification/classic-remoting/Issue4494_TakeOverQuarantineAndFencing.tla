---- MODULE Issue4494_TakeOverQuarantineAndFencing ----
EXTENDS Integers

\* Models apache/pekko main Remoting.scala EndpointManager read-only TakeOver bug (#4494):
\* 1. Quarantine stops roEndpoint asynchronously without unregistering it; handleInboundAssociation
\*    matches readOnlyEndpointFor BEFORE isQuarantined, reviving quarantined UID via pendingReadHandoffs.
\* 2. Cross-UID TakeOver (uid2 /= uid1) leaves stale writable Pass(ep, Some(uid1)) unfenced and
\*    copies uid1's inboundMessageDispatched tracker onto uid2's handle.

VARIABLES
  \* @type: Set(Int);
  quarantinedUids,
  \* @type: Int;
  writableUid,       \* 0 = None, >0 = active Pass(ep, Some(uid))
  \* @type: Int;
  roUid,             \* 0 = None, >0 = registered in readOnlyEndpoints
  \* @type: Bool;
  roStopping,
  \* @type: Int;
  roDispatchedOwner, \* 0 = None, >0 = UID owning inboundMessageDispatched AtomicBoolean
  \* @type: Int;
  pendingHandoffUid, \* 0 = None, >0 = handle in pendingReadHandoffs
  \* @type: Int;
  pendingDispatchedOwner

UIDS == {1, 2}

Init ==
  /\ quarantinedUids = {}
  /\ writableUid = 1
  /\ roUid = 1
  /\ roStopping = FALSE
  /\ roDispatchedOwner = 1
  /\ pendingHandoffUid = 0
  /\ pendingDispatchedOwner = 0

\* Remoting.scala:699-768: Quarantine(addr, Some(u))
QuarantineUid(u) ==
  /\ u \in UIDS
  /\ quarantinedUids' = quarantinedUids \cup {u}
  /\ writableUid' = IF writableUid = u THEN 0 ELSE writableUid
  \* Bug on main: context.stop(roEndpoint) called WITHOUT endpoints.unregisterEndpoint(roEndpoint)!
  /\ roStopping' = IF roUid = u THEN TRUE ELSE roStopping
  /\ roUid' = roUid
  /\ roDispatchedOwner' = roDispatchedOwner
  /\ IF pendingHandoffUid = u
     THEN /\ pendingHandoffUid' = 0
          /\ pendingDispatchedOwner' = 0
     ELSE /\ pendingHandoffUid' = pendingHandoffUid
          /\ pendingDispatchedOwner' = pendingDispatchedOwner

\* Remoting.scala:861-911: handleInboundAssociation(InboundAssociation(handle(u)))
InboundConnect(u) ==
  /\ u \in UIDS
  /\ IF roUid /= 0
     THEN \* Bug 1: readOnlyEndpointFor matched BEFORE isQuarantined!
          \* Bug 2: even if u /= roUid, copies previousHandle.inboundMessageDispatched and leaves writableUid alive!
          /\ pendingHandoffUid' = u
          /\ pendingDispatchedOwner' = IF roDispatchedOwner /= 0 THEN roDispatchedOwner ELSE u
          /\ roUid' = roUid
          /\ roStopping' = roStopping
          /\ roDispatchedOwner' = roDispatchedOwner
          /\ writableUid' = writableUid
          /\ quarantinedUids' = quarantinedUids
     ELSE IF u \in quarantinedUids
          THEN UNCHANGED <<quarantinedUids, writableUid, roUid, roStopping, roDispatchedOwner, pendingHandoffUid, pendingDispatchedOwner>>
          ELSE IF writableUid /= 0 /\ writableUid /= u
               THEN /\ quarantinedUids' = quarantinedUids \cup {writableUid}
                    /\ writableUid' = u
                    /\ roUid' = 0
                    /\ roStopping' = FALSE
                    /\ roDispatchedOwner' = 0
                    /\ pendingHandoffUid' = 0
                    /\ pendingDispatchedOwner' = 0
               ELSE /\ roUid' = u
                    /\ roStopping' = FALSE
                    /\ roDispatchedOwner' = u
                    /\ UNCHANGED <<quarantinedUids, writableUid, pendingHandoffUid, pendingDispatchedOwner>>

\* Remoting.scala:812-813, 1077-1088: TookOver(roEndpoint, handle) when roEndpoint is NOT stopping
CompleteTakeOver ==
  /\ roUid /= 0
  /\ ~roStopping
  /\ pendingHandoffUid /= 0
  /\ roUid' = pendingHandoffUid
  /\ roDispatchedOwner' = pendingDispatchedOwner
  /\ pendingHandoffUid' = 0
  /\ pendingDispatchedOwner' = 0
  /\ UNCHANGED <<quarantinedUids, writableUid, roStopping>>

\* Remoting.scala:804-810, 987-1020: Terminated(roEndpoint) -> acceptPendingReader
RoTerminated ==
  /\ roStopping
  /\ IF pendingHandoffUid /= 0
     THEN \* Bug: acceptPendingReader spawns new live read-only endpoint without checking isQuarantined!
          /\ roUid' = pendingHandoffUid
          /\ roDispatchedOwner' = pendingDispatchedOwner
          /\ roStopping' = FALSE
          /\ pendingHandoffUid' = 0
          /\ pendingDispatchedOwner' = 0
     ELSE /\ roUid' = 0
          /\ roDispatchedOwner' = 0
          /\ roStopping' = FALSE
          /\ pendingHandoffUid' = 0
          /\ pendingDispatchedOwner' = 0
  /\ UNCHANGED <<quarantinedUids, writableUid>>

Next ==
  \/ \E u \in UIDS: QuarantineUid(u)
  \/ \E u \in UIDS: InboundConnect(u)
  \/ CompleteTakeOver
  \/ RoTerminated

\* Safety 1: No quarantined UID may hold a live (non-stopping) read-only endpoint.
InvNoQuarantinedUidActive ==
  (roUid /= 0 /\ ~roStopping) => ~(roUid \in quarantinedUids)

\* Safety 2: Active read-only endpoint never inherits inboundMessageDispatched from a different UID,
\* and never coexists with an unfenced writable endpoint of a different UID.
InvStrictUidIsolation ==
  (roUid /= 0 /\ ~roStopping) =>
    (/\ roDispatchedOwner = roUid
     /\ (writableUid /= 0 => writableUid = roUid))

====
