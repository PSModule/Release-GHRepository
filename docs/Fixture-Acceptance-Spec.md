# Fixture test acceptance specification

Status: intent record. This document states the goal. It does not claim that the current workflows meet it.
For the current implementation, see [Fixture-Test.md](Fixture-Test.md).

## Intent

A contribution to this repository must prove that the action works. The proof comes from real runs against a real test
repository. Do not substitute GitHub events or API calls, or use historical evidence as proof of a new case.
One commit on a pull request must be enough to start verification. No person takes any action for each run.

## Requirements

1. **Automatic start.** Opening or updating a same-repository producer pull request starts verification of its exact
   head SHA. A fork or a moving branch name must not select code for the fixture.
2. **Isolation and initial state.** The tests run in a test repository that is separate from production. Before each run,
   the harness checks that the repository state and inventory meet the case requirements, and it fails if they do not.
3. **Case matrix.** A fixed, deterministic set of scenarios runs. Cases use real GitHub pull request events. Push-driven
   cases also use real default-branch events. A case that must publish creates a real release and tag. A case that must not publish
   (for example, `preview`, `skip`, or a failure case) has an explicit assertion that no release or tag changed.
4. **Evidence.** Each case produces its own outcome evidence. A source other than the candidate code checks that evidence.
   The evidence is bound to the producer SHA, the case, and the pull request head. For publication, the tag must point
   to the tested source: the squash for a merged case or the exact head for an open-PR prerelease.
5. **No per-run approval.** No person approves or merges a test repository pull request for a run.
6. **Secret and write boundaries.** Only the trusted harness does provisioning, fixture setup, pull request
   orchestration, cleanup, and evidence checks. Candidate jobs never receive provisioning credentials and cannot write to
   production. A candidate job may publish releases and tags only in its own isolated fixture, with a least-privilege token
   scoped to that fixture.
7. **Visible failure.** Stale, missing, failed, or timed-out evidence fails the run.
8. **Producer-owned fixtures.** This repository is the source for fixture workflows, code, scenario definitions, and
   expected results. Make those contributions here. The test repository runs a copy of the trusted revision and stores
   runtime case data. It is not a second source for code changes.

## Design decision

The runtime repository is infrastructure. It keeps one initialized default branch with an explanatory README and no test
logic or release inventory between runs. The producer owns and installs all test files and scenario settings. It holds
exclusive access through setup, scenario execution, evidence capture, and cleanup.

After each verified batch, the runtime returns to the exact README-only init commit. No batch release, tag, label, or case
branch remains. Cleanup must not erase unverified resources, change access policy, or rewrite pull request records. The
historical fixture is outside this lifecycle. Candidate action changes and their scenarios are outside the published-action suite.

## Status of the static design

These items are different. Do not treat one as proof of another.

| Item | Meaning | Status |
| --- | --- | --- |
| Fixture ownership | The producer installs scripts and settings for each batch. | No test files need to remain in the runtime between runs. |
| One-time authorization | Restrict writes to the dedicated fixture. | Register and verify the [runtime infrastructure](Fixture-Test.md#register-the-infrastructure-once) before live validation. |
| Published-action scenarios | Exercise v2.0.3 with real pull request events. | The suite tests an initial release and the eight current scenarios. |
| Repeatable cleanup | Retain evidence. Reset only the verified batch resources under the same lock. | The [full lifecycle](Fixture-Test.md#run-the-full-fixture-lifecycle) requires a README-only init and an empty release/tag inventory. |
