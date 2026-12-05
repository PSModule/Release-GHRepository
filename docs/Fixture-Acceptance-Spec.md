# Fixture test acceptance specification

Status: intent record. This document states the goal. It does not claim that the current workflows meet it.
For the current implementation, see [Fixture-Test.md](Fixture-Test.md).

## Intent

A contribution to this repository must prove that the action works. The proof comes from real runs against a real test
repository. It must not use mocks. One commit on a pull request must be enough to start it. No person takes any
action for each run.

## Requirements

1. **Automatic start.** Opening or updating a same-repository producer pull request starts verification of its exact
   head SHA. A fork or a moving branch name must not select code for the fixture.
2. **Isolation and initial state.** The tests run in a test repository that is separate from production. Before each run,
   the harness checks that this repository is in the expected clean state, and it fails if it is not.
3. **Case matrix.** A fixed, deterministic set of scenarios runs. Each scenario uses real GitHub pull request events and
   real default-branch events. A case that must publish creates a real release and tag. A case that must not publish
   (for example, `preview`, `skip`, or a failure case) has an explicit assertion that no release or tag changed.
4. **Evidence.** Each case produces its own outcome evidence. A source other than the candidate code checks that evidence.
   The evidence is bound to the producer SHA, the case, and the pull request head. For a publish path, it is also bound
   to the tested squash commit and the tag target.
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

The lifecycle is a static test repository, `PSModule/Release-GHRepository-Test`, with the fixed repository ID. The harness
checks the repository and its trusted files before it writes. A fresh or template repository, several fixtures, or several
repositories remain possible later. Any design must meet requirements 1 to 8.

## Status of the static design

These items are different. Do not treat one as proof of another.

| Item | Meaning | Status |
| --- | --- | --- |
| Seed ownership | This repository holds the versioned trusted fixture files in `fixtures/release-fixture/seed`. The write path fails if fixture `main` differs from them. | Implemented as a preflight. It checks the seed. It does not copy the seed to the fixture. |
| One-time authorization | Protect the fixture branch while allowing Shelly to bypass review only on fixture pull requests. | The [fixture rulesets](Fixture-Test.md#fixture-authorization) are active. Fixture PR 8 verified the legacy squash and release. The candidate pair remains unverified. |
| Automatic candidate check | A producer code change requests a case for its exact pull request head. | The opt-in workflow runs `one-step` after the [initial rollout](Fixture-Test.md#test-a-producer-pull-request-automatically). The live run still needs verification. |
| Published legacy scenarios | Exercise the v2.0.3 caller contract with real pull request events. | The [legacy lane](Fixture-Test.md#test-documented-v203-behavior) runs one selected case per dispatch. Seed rollout, label setup, and live verification are pending. |
| Automatic repeatable matrix | One producer commit runs the whole case matrix, in order, with cleanup between cases. | Missing. The current automatic workflow runs one patch case. |
