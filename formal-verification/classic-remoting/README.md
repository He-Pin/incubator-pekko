# Formal Verification Models for Classic Remoting (#4491 & #4494)

This directory contains standalone Lean 4 (`v4.15.0`) and TLA+ / Apalache (`v0.45.2`) specifications and machine-checked proofs for Classic Remoting passive-connection handoff, quarantine enforcement, stale-UID fencing, `EndpointWriter` takeover handoff, and `TestTransport` concurrency isolation:

- **Issue #4494** (`https://github.com/apache/pekko/issues/4494`, PR `#4495` & PR `#4501`):
  - `Issue4494FormalVerification.lean`: 13 mechanized disproofs and unbounded inductive safety theorems in Lean 4 (`0` `sorry`, `-DwarningAsError=true`) covering:
    1. `RegistryLateTerminatedModel`: Counterexample for `main`'s unguarded `unregisterEndpoint` evicting a live replacement endpoint on late `Terminated(oldActor)`, and unbounded proofs `repaired_late_terminated_preserves_replacement_writable` / `repaired_late_terminated_preserves_replacement_ro`.
    2. `ManagerTakeOverModel`: Unbounded trace-induction theorem `repaired_manager_preserves_all_safety_invariants` proving all 9 invariants across arbitrary sequences of `quarantineKnown`, `quarantineUnknown`, `inboundConnect`, `completeTakeOver`, and `roTerminated` (including strict UID isolation, zero false `Quarantined` signals on `Quarantine(address, None)`, and exact 1-to-1 `AssociatedEvent` / `DisassociatedEvent` lifecycle balance).
    3. `EndpointWriterHandoffModel`: Proofs `handoff_timeout_completes_takeover_and_flushes`, `takeover_with_empty_reader_completes_immediately`, and `crash_during_handoff_rescues_replacement_handle`.
    4. `MultiUidRegistryAndProbeRestoreModel`: Disproofs of single-slot `addressToRefuseUid` quarantine erasure (`single_slot_refuseUid_overwrites_active_quarantine`) and read-only failure clobbering/orphaning a live outbound probe (`buggy_keepQuarantinedOr_on_ro_failure_orphans_live_probe`), plus mechanized proofs of multi-UID explicit-quarantine retention across stale-UID fencing and `prune()` (`repaired_multi_uid_retains_quarantine_across_fencing_and_prune`), fencing vs probe-restore separation (`repaired_fencing_never_arms_probe_restore`), and unbounded 12-operation registry bijection preservation (`repaired_registry_trace_preserves_bijection`).
    5. `AsyncHandoffAndGotUidIsolationModel`: Disproofs of `GotUid` dual-incarnation split-brain when `UsePassiveConnections = false` (`buggy_gotUid_creates_dual_incarnation_split_brain`), 6-step zombie stale-UID revival via `pendingReadHandoffs(stoppingRo)` across `supervisorStrategy` failure and `Terminated(ro)` (`buggy_ro_supervisor_failure_pending_handoff_revives_stale_uid`), and `resumeReadingIfNeeded` token-drop reader wedge (`buggy_resumeReadingIfNeeded_drops_resumable_token_wedge`), plus unbounded 10-event asynchronous trace-induction theorem `repaired_full_async_manager_unbounded_safety` proving all 15 safety and reader-resumption invariants for both `usePassive = true` and `usePassive = false`.
  - `Issue4494_TakeOverQuarantineAndFencing.tla` (3-UID counterexample model reproducing quarantine bypass, dual-incarnation split-brain, and late-`Terminated` eviction) & `Issue4494_TakeOverQuarantineAndFencing_Fixed.tla` (repaired 3-UID, 16-transition `EndpointManager` + `EndpointRegistry` specification verified via both bounded checks on `InvIssue4494ManagerAll` and 1-step unbounded SMT induction on `IndInvIssue4494Manager`).
  - `Issue4494_EndpointWriterHandoff.tla` (buggy counterexample model on `main`) & `Issue4494_EndpointWriterHandoff_Fixed.tla` (repaired `EndpointWriter.handoff` model with deferred `TookOver`, bounded `HandoffTimeout`, `reader.isEmpty` fast-path, and `FlushAndStop` drain).
- **Issue #4491** (`https://github.com/apache/pekko/issues/4491`, PR `#4493` & PR `#4502`):
  - `Issue4491FormalVerification.lean`: 20 mechanized Lean 4 disproofs and unbounded inductive safety theorems (`0` `sorry`, `-DwarningAsError=true`):
    1. `TestTransportModel` (PR `#4493`): Disproofs of `main`'s key-only `deregisterAssociation`, naive single-slot CAS without `activeBindings` restoration, misordered `listenersTable` publication before `publishedListeners`, and concurrent `write()` vs `disassociate()` `IllegalStateException` race; plus 6-step JMM happens-before publication proof (`publication_order_guarantees_bidirectional_and_handler_readiness`), unbounded operation-trace induction (`repaired_registry_unbounded_trace_safety` proving `notifyCount <= 1`, writability invalidation, generation fencing, and zero `IllegalStateException` on tracked writes), `reset()` invalidation (`reset_clears_all_writability_and_active_bindings`), and multi-association value-equality listener restoration (`repaired_registry_comprehensive_scenarios_verified`).
    2. `EndpointHandoffModel` (PR `#4502`): Disproofs of `main`'s `initializing` `ResumeReading` drop, `buffering` backpressure `ResumeReading`-overtakes-`StopReading` race, `ReliableDeliverySupervisor.gated` duplicate/dead-letter `StoppedReading`, and `gated` `ResumeReading`-before-`Terminated` drop-to-`idle` race; plus unbounded mixed-queue (`Send` + `StopReading` + `ResumeReading`) causal stream induction under partial `SendBufferBatchSize` backpressure draining (`repaired_handoff_always_resumes_outbound_reader`) and `ReliableDeliverySupervisor.gated` single-`replyTo` delivery & `ResumeReading` / `Terminated` confluence (`repaired_gated_resumeReading_confluent_with_terminated`).
    3. `QuarantineTakeOverModel`: Read-only `TakeOver` quarantine-bypass disproof & guarded-takeover safety proof.
  - `Issue4491_TestTransport.tla` (buggy counterexample model on `main`) & `Issue4491_TestTransport_Fixed.tla` (repaired PR `#4493` model with both depth-16 BMC `InvTestTransportAll` and 1-step unbounded SMT inductive invariant `IndInvTestTransport`).
  - `Issue4491_EndpointReadHandoff.tla` (buggy counterexample model on `main`) & `Issue4491_EndpointReadHandoff_Fixed.tla` (repaired PR `#4502` model covering mixed `Send` + `StopReading` + `ResumeReading` backpressure queue, `TakeOver` handoff, FIFO `suspendedMessages`, and `ReliableDeliverySupervisor.gated` confluence).

## Reproducing Verification Locally

### 1. Lean 4 (`v4.15.0`)

```bash
lean -DwarningAsError=true formal-verification/classic-remoting/Issue4494FormalVerification.lean
lean -DwarningAsError=true formal-verification/classic-remoting/Issue4491FormalVerification.lean
```

Expected result: exits `0` with `#print axioms` confirming every theorem depends only on standard Lean axioms (`propext`, `Quot.sound`) and zero `sorryAx`.

### 2. Apalache Symbolic Model Checker (`v0.45.2`)

Repaired models (expect `The outcome is: NoError`):

```bash
# Bounded & unbounded 1-step SMT inductive invariant proof for EndpointManager + EndpointRegistry (#4495):
apalache-mc check --length=5 --inv=InvIssue4494ManagerAll \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing_Fixed.tla
apalache-mc check --length=0 --inv=IndInvIssue4494Manager \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing_Fixed.tla
apalache-mc check --init=IndInvIssue4494Manager --inv=IndInvIssue4494Manager --length=1 \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing_Fixed.tla

apalache-mc check --length=10 --inv=InvIssue4494WriterHandoffAll \
  formal-verification/classic-remoting/Issue4494_EndpointWriterHandoff_Fixed.tla

apalache-mc check --length=12 --inv=InvEndpointHandoffAll \
  formal-verification/classic-remoting/Issue4491_EndpointReadHandoff_Fixed.tla

apalache-mc check --length=16 --inv=InvTestTransportAll \
  formal-verification/classic-remoting/Issue4491_TestTransport_Fixed.tla

# Unbounded 1-step SMT inductive invariant proof for TestTransport (#4493):
apalache-mc check --length=0 --inv=IndInvTestTransport \
  formal-verification/classic-remoting/Issue4491_TestTransport_Fixed.tla
apalache-mc check --init=IndInvTestTransport --inv=IndInvTestTransport --length=1 \
  formal-verification/classic-remoting/Issue4491_TestTransport_Fixed.tla
```

Buggy `main` counterexample models (expect `The outcome is: Error` with explicit counterexample trace):

```bash
apalache-mc check --length=6 --inv=InvNoQuarantinedUidActive \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing.tla

apalache-mc check --length=6 --inv=InvStrictUidIsolation \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing.tla

apalache-mc check --length=6 --inv=InvRegistryActorIdConsistency \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing.tla

apalache-mc check --length=6 --inv=InvReplacementHandleNeverOrphaned \
  formal-verification/classic-remoting/Issue4494_EndpointWriterHandoff.tla

apalache-mc check --length=8 --inv=InvOutboundReaderResumesWhenQuiescent \
  formal-verification/classic-remoting/Issue4491_EndpointReadHandoff.tla

apalache-mc check --length=8 --inv=InvGatedStopReadingSingleReplyNoDeadLetter \
  formal-verification/classic-remoting/Issue4491_EndpointReadHandoff.tla

apalache-mc check --length=8 --inv=InvGatedResumeActivatesWriter \
  formal-verification/classic-remoting/Issue4491_EndpointReadHandoff.tla

apalache-mc check --length=8 --inv=InvGetHandlerImpliesBothWritable \
  formal-verification/classic-remoting/Issue4491_TestTransport.tla

apalache-mc check --length=8 --inv=InvOldDisassociatePreservesNewAssociation \
  formal-verification/classic-remoting/Issue4491_TestTransport.tla

apalache-mc check --length=8 --inv=InvWriteNeverThrowsIllegalState \
  formal-verification/classic-remoting/Issue4491_TestTransport.tla
```
