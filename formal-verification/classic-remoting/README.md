# Formal Verification Models for Classic Remoting (#4491 & #4494)

This directory contains standalone Lean 4 (`v4.15.0`) and TLA+ / Apalache (`v0.45.2`) specifications and machine-checked proofs for Classic Remoting passive-connection handoff, quarantine enforcement, stale-UID fencing, and `EndpointWriter` takeover handoff:

- **Issue #4494** (`https://github.com/apache/pekko/issues/4494`, PR `#4495` & split-out `EndpointWriter.handoff` PR):
  - `Issue4494FormalVerification.lean`: Mechanized proofs in Lean 4 (`0` `sorry`, `-DwarningAsError=true`) covering:
    1. `RegistryLateTerminatedModel`: Counterexample for `main`'s unguarded `unregisterEndpoint` evicting a live replacement endpoint on late `Terminated(oldActor)`, and unbounded proofs `repaired_late_terminated_preserves_replacement_writable` / `repaired_late_terminated_preserves_replacement_ro`.
    2. `ManagerTakeOverModel`: Unbounded trace-induction theorem `repaired_manager_preserves_all_safety_invariants` proving all 9 invariants across arbitrary sequences of `quarantineKnown`, `quarantineUnknown`, `inboundConnect`, `completeTakeOver`, and `roTerminated` (including strict UID isolation, zero false `Quarantined` signals on `Quarantine(address, None)`, and exact 1-to-1 `AssociatedEvent` / `DisassociatedEvent` lifecycle balance).
    3. `EndpointWriterHandoffModel`: Proofs `handoff_timeout_completes_takeover_and_flushes`, `takeover_with_empty_reader_completes_immediately`, and `crash_during_handoff_rescues_replacement_handle`.
  - `Issue4494_TakeOverQuarantineAndFencing.tla` (buggy counterexample model on `main`) & `Issue4494_TakeOverQuarantineAndFencing_Fixed.tla` (repaired `EndpointManager` + `EndpointRegistry` model).
  - `Issue4494_EndpointWriterHandoff.tla` (buggy counterexample model on `main`) & `Issue4494_EndpointWriterHandoff_Fixed.tla` (repaired `EndpointWriter.handoff` model with deferred `TookOver`, bounded `HandoffTimeout`, `reader.isEmpty` fast-path, and `FlushAndStop` drain).
- **Issue #4491** (PR `#4493` — `https://github.com/apache/pekko/pull/4493`):
  - `Issue4491FormalVerification.lean`: Mechanized Lean 4 disproofs and unbounded FIFO induction proofs for `TestTransport` association isolation / publication readiness and `EndpointWriter` `StopReading` / `ResumeReading` FIFO ordering.
  - `Issue4491_EndpointReadHandoff.tla` & `Issue4491_EndpointReadHandoff_Fixed.tla`.
  - `Issue4491_TestTransport.tla` & `Issue4491_TestTransport_Fixed.tla`.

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
apalache-mc check --length=10 --inv=InvIssue4494ManagerAll \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing_Fixed.tla

apalache-mc check --length=10 --inv=InvIssue4494WriterHandoffAll \
  formal-verification/classic-remoting/Issue4494_EndpointWriterHandoff_Fixed.tla

apalache-mc check --length=10 --inv=InvEndpointHandoffAll \
  formal-verification/classic-remoting/Issue4491_EndpointReadHandoff_Fixed.tla

apalache-mc check --length=10 --inv=InvTestTransportAll \
  formal-verification/classic-remoting/Issue4491_TestTransport_Fixed.tla
```

Buggy `main` counterexample models (expect `The outcome is: Error` with explicit counterexample trace):

```bash
apalache-mc check --length=6 --inv=InvNoQuarantinedUidActive \
  formal-verification/classic-remoting/Issue4494_TakeOverQuarantineAndFencing.tla

apalache-mc check --length=6 --inv=InvReplacementHandleNeverOrphaned \
  formal-verification/classic-remoting/Issue4494_EndpointWriterHandoff.tla

apalache-mc check --length=6 --inv=InvOutboundReaderResumesWhenQuiescent \
  formal-verification/classic-remoting/Issue4491_EndpointReadHandoff.tla

apalache-mc check --length=8 --inv=InvOldDisassociatePreservesNewAssociation \
  formal-verification/classic-remoting/Issue4491_TestTransport.tla
```
