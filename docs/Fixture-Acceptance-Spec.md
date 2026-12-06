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

The lifecycle uses the fixed repository `PSModule/Release-GHRepository-Test`. Its resettable default branch starts at a protected
init commit that matches the producer-owned seed. The harness checks the repository, protected refs, init contents, and inventory
before it writes. After each batch, it retains verified evidence, removes only batch release/tag pairs, and restores the runtime
ref to that exact init commit. It retains historical `v0.0.1` and does not rewrite fixture `main` or pull request history.
Each removable pair needs an exact release ID, tag name, tested commit, and verified case report.
A fresh or template repository, several fixtures, or several repositories remain possible later. Any design must meet
requirements 1 to 8.

## Status of the static design

These items are different. Do not treat one as proof of another.

| Item | Meaning | Status |
| --- | --- | --- |
| Seed ownership | This repository holds the versioned trusted fixture files in `fixtures/release-fixture/seed`. The write path fails if fixture `main` differs from them. | Implemented as a preflight. It checks the seed. It does not copy the seed to the fixture. |
| One-time authorization | Protect the fixture branch while allowing Shelly to bypass review only on fixture pull requests. | The [fixture rulesets](Fixture-Test.md#fixture-authorization) are active. Fixture PR 8 verified the legacy squash and release. |
| Automatic candidate check | A producer code change requests a case for its exact pull request head. | Enable the [opt-in check](Fixture-Test.md#test-a-producer-pull-request-automatically) after the legacy matrix and a separate exact-candidate case pass. A one-shot pair is not required. |
| Published legacy scenarios | Exercise the v2.0.3 caller contract with real pull request events. | The initial eight cases passed. The [legacy lane](Fixture-Test.md#test-documented-v203-behavior) runs one selected case per dispatch against an existing stable release. |
| Guarded batch cleanup | Remove only the verified batch's releases and tags after saving evidence. Preserve the historical baseline. | The [operator command](Fixture-Test.md#clean-up-a-completed-batch) supports the first reset after the exact `#109` check. The lifecycle uploads its evidence before teardown. Live apply is not verified. |
| Automatic repeatable matrix | One producer commit runs setup, the ordered matrices, and cleanup under one lock. | The [full lifecycle](Fixture-Test.md#run-the-full-fixture-lifecycle) is opt-in until the resettable default branch is prepared and verified. It stops on unverified changes rather than overwriting them. |
