# Formal Verification Models for Classic Remoting (#4491 & #4494)

This directory contains standalone Lean 4 (`v4.19.0`) and TLA+ / Apalache (`v0.63.0`) specifications and machine-checked proofs for Classic Remoting passive-connection handoff, quarantine enforcement, stale-UID fencing, `EndpointWriter` takeover handoff, and `TestTransport` concurrency isolation:

- **Issue #4494** (`https://github.com/apache/pekko/issues/4494`, PR `#4501` merged as `aef20ab86d` & PR `#4495` at `53c930561e`):
  - `Issue4494FormalVerification.lean`: **26** mechanized disproofs and unbounded inductive safety theorems in Lean 4 (`0` `sorry`, `-DwarningAsError=true`) covering:
    1. `RegistryLateTerminatedModel`: Counterexample for `main`'s unguarded `unregisterEndpoint` evicting a live replacement endpoint on late `Terminated(oldActor)`, and unbounded proofs `repaired_late_terminated_preserves_replacement_writable` / `repaired_late_terminated_preserves_replacement_ro`.
    2. `ManagerTakeOverModel`: Unbounded trace-induction theorem `repaired_manager_preserves_all_safety_invariants` proving all 9 invariants across arbitrary sequences of `quarantineKnown`, `quarantineUnknown`, `inboundConnect`, `completeTakeOver`, and `roTerminated`.
    3. `EndpointWriterHandoffModel` (**PR `#4501`**, `aef20ab86d`): Disproof `buggy_context_stop_on_timeout_drops_reader_backlog` plus mechanized proofs covering `Identify(HandoffStateActorBarrier)` + FIFO `Disassociated(Unknown)` draining arbitrary `s` stateActor + `r` reader payloads (`repaired_handoff_timeout_barrier_drains_state_and_reader_backlogs`), bounded `HandoffForceTimeout` fallback still draining all `r` reader payloads (`repaired_handoff_force_timeout_completes_and_drains_reader_backlog`), rejecting `TakeOver` in `initializing` (`repaired_takeover_in_initializing_stays_initializing`), preserving the original handoff timer across repeated `TakeOver` (`repaired_repeated_takeover_preserves_original_timer`), immediate `FlushAndStop` cleanup (`repaired_flush_and_stop_in_handoff_disassociates_and_stops_immediately`), and replacement-handle rescue on `oldReader` crash (`crash_during_handoff_rescues_replacement_handle`).
    4. `MultiUidRegistryAndProbeRestoreModel`: Disproofs of single-slot `addressToRefuseUid` quarantine erasure (`single_slot_refuseUid_overwrites_active_quarantine`) and read-only failure clobbering/orphaning a live outbound probe (`buggy_keepQuarantinedOr_on_ro_failure_orphans_live_probe`), plus mechanized proofs of multi-UID explicit-quarantine retention across stale-UID fencing and `prune()`, fencing vs probe-restore separation, and unbounded 12-operation registry bijection preservation (`repaired_registry_trace_preserves_bijection`).
    5. `AsyncHandoffAndGotUidIsolationModel`: Disproofs of `GotUid` dual-incarnation split-brain when `UsePassiveConnections = false`, 6-step zombie stale-UID revival via `pendingReadHandoffs(stoppingRo)`, and `resumeReadingIfNeeded` token-drop reader wedge, plus unbounded 10-event asynchronous trace-induction theorem `repaired_full_async_manager_unbounded_safety` proving all 15 safety and reader-resumption invariants for both `usePassive = true` and `usePassive = false`.
    6. `PreemptionAndTokenHandoffModel` (**PR `#4495`**, `53c930561e`): Disproofs and mechanized proofs (including unbounded trace induction `repaired_tokenized_stopReading_unbounded_trace_safety`) covering:
       - Unknown-UID `Quarantine(address, None)` gating `Pass` before `stopQuarantinedInbound` (`repaired_unknown_uid_quarantine_preserves_gated_policy`),
       - Quarantined `GotUid` preserving healthy different-UID `pendingReadHandoffs` (`repaired_quarantined_gotUid_preserves_healthy_pending_handoff`),
       - Unified `GotUid` recovery across `Failed(ro)` SystemMessage preemption and `pendingReadHandoffs` (`Reconnect` vs `ResumeReading`, `repaired_gotUid_after_failed_ro_recovers_without_ordering_violation`),
       - Late `TookOver` after `Failed(ro)` preemption not resurrecting `ro` or wiping `addressToQuarantinedUid` (`repaired_late_tookOver_after_failed_ro_preserves_quarantine_and_registry`),
       - Single resumption-owner folding preserving `inboundMessageDispatched` monotonicity (`repaired_single_owner_folding_preserves_dispatched_monotone`),
       - Token-correlated `StopReadingAckRef` / `PendingReadHandoffStopped` rejecting stale `StoppedReading` replies across arbitrary traces (`repaired_tokenized_stopReading_unbounded_trace_safety`),
       - Atomic single-timestamp `prune()` fallback on `addressToQuarantinedUid` (`repaired_atomic_prune_falls_back_to_active_quarantined_uid`).
  - `Issue4494_TakeOverQuarantineAndFencing.tla` (3-UID counterexample model reproducing quarantine bypass, dual-incarnation split-brain, and late-`Terminated` eviction) & `Issue4494_TakeOverQuarantineAndFencing_Fixed.tla` (repaired 3-UID, **18-transition** `EndpointManager` + `EndpointRegistry` specification including `StaleStoppedReadingArrives`, `LateTookOverAfterFailedRo`, `Failed(ro)` preemption, single-owner folding, and healthy pending handoff preservation; verified via both 5-step BMC on `InvIssue4494ManagerAll` and **1-step unbounded SMT induction** on `IndInvIssue4494Manager` across **88** verification conditions).
  - `Issue4494_EndpointWriterHandoff.tla` (buggy counterexample model on `main`) & `Issue4494_EndpointWriterHandoff_Fixed.tla` (repaired PR `#4501` 12-transition `EndpointWriter.handoff` model with `TakeOverWhileInitializing`, `Identify(HandoffStateActorBarrier)` + `HandoffForceTimeout` backlog draining, repeated `TakeOver` timer preservation, and immediate `FlushAndStop` cleanup; verified up to length 12 on `InvIssue4494WriterHandoffAll`).
- **Issue #4491** (`https://github.com/apache/pekko/issues/4491`, PR `#4493` & PR `#4502`):
  - `Issue4491FormalVerification.lean`: **20** mechanized Lean 4 disproofs and unbounded inductive safety theorems (`0` `sorry`, `-DwarningAsError=true`) for `TestTransportModel` (PR `#4493`), `EndpointHandoffModel` (PR `#4502`), and `QuarantineTakeOverModel`.
  - `Issue4491_TestTransport.tla` & `Issue4491_TestTransport_Fixed.tla` (depth-16 BMC + 1-step unbounded SMT induction `IndInvTestTransport`).
  - `Issue4491_EndpointReadHandoff.tla` & `Issue4491_EndpointReadHandoff_Fixed.tla` (depth-12 BMC `InvEndpointHandoffAll`).

## Reproducing Verification Locally

### 1. Lean 4 (`v4.19.0`)

```bash
lean -DwarningAsError=true formal-verification/classic-remoting/Issue4494FormalVerification.lean
lean -DwarningAsError=true formal-verification/classic-remoting/Issue4491FormalVerification.lean
```

Expected result: exits `0` with `#print axioms` confirming every theorem depends only on standard Lean axioms (`propext`, `Quot.sound`) and zero `sorryAx`.

### 2. Apalache Symbolic Model Checker (`v0.63.0`)

Repaired models (expect `The outcome is: NoError`):

```bash
# Bounded & unbounded 1-step SMT inductive invariant proof for EndpointManager + EndpointRegistry (#4495):
apalache-mc check --length=5 --inv=InvIssue4494ManagerAll \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing_Fixed.tla
apalache-mc check --length=0 --inv=IndInvIssue4494Manager \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing_Fixed.tla
apalache-mc check --init=IndInvIssue4494Manager --inv=IndInvIssue4494Manager --length=1 \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing_Fixed.tla

# EndpointWriter.handoff (#4501):
apalache-mc check --length=12 --inv=InvIssue4494WriterHandoffAll \
  formal-verification/classic-remoting/Issue4494_EndpointWriterHandoff_Fixed.tla

# Issue #4491 (#4502 & #4493):
apalache-mc check --length=12 --inv=InvEndpointHandoffAll \
  formal-verification/classic-remoting/Issue4491_EndpointReadHandoff_Fixed.tla

apalache-mc check --length=16 --inv=InvTestTransportAll \
  formal-verification/classic-remoting/Issue4491_TestTransport_Fixed.tla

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
