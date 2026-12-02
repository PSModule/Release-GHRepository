# Fixture test acceptance specification

Status: intent record. This document states the goal. It does not claim that the current workflows meet it.
For the current implementation, see [Fixture-Test.md](Fixture-Test.md).

## Intent

A contribution to this repository must prove that the action works. The proof comes from real runs against a real test
repository. It must not use mocks. One commit on a pull request must be enough to start it. No person takes any
action for each run.

## Requirements

1. **Automatic start.** A pull request commit starts the verification. The exact producer commit SHA is the code under test.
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
8. **Producer-owned fixtures.** This repository owns the versioned fixture seeds, scenario definitions, and expected
   results. Tests use an exact trusted revision of them.

## Open design choice

The test repository can be created fresh for each run (for example, from a template), or it can be a static repository that
the harness resets and checks before each run. Several fixtures or several repositories are also possible. Repository
lifecycle is a design choice. It is not a requirement. Any design must meet requirements 1 to 8.
