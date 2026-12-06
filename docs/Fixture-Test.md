# Test a release candidate in the fixture repository

The goal of this harness is in the [fixture acceptance specification](Fixture-Acceptance-Spec.md). This guide describes the
current implementation, which does not yet meet that specification.

Use the [full lifecycle](#run-the-full-fixture-lifecycle) to verify the published action without a producer pull request.
The one-shot comparison and the original candidate check are separate. Neither is a prerequisite for the full lifecycle.

## Run the full fixture lifecycle

This mode runs in **Fixture Test** on producer `main`. After you [prepare the runtime](#prepare-the-runtime-once), select `lifecycle`.
Leave `candidate_pr`, `fixture_pr`, and `prepare_runtime` unset to test the published `v2.0.3` action.
One workflow holds the same concurrency group as **Fixture Pair Test** through setup, testing, evidence upload, and cleanup.

1. **Check setup.** The workflow accepts only the exact historical `v0.0.1` inventory or that pair plus the six retained releases
   and tags from the original matrix. The retained inventory is not part of the new batch. The fixture default branch,
   `release-fixture-runtime`, must point to the same commit as the protected `release-fixture-init` branch.
   Init must match the producer-owned seed and contain no case files. The workflow checks the required rules and labels.
   If the runtime is dirty, it stops. It does not overwrite the evidence of a previous run.
2. **Test.** Run all eight cases for the published action in the documented order. If you set `candidate_pr`, also run
   `one-step`, `configured-default`, `missing-decision`, `staged`, `preview`, `skip`, and `ci-failure` for its exact head SHA.
   Each case uses real GitHub events. The tested action does not receive the producer's Shelly token.
3. **Save evidence and restore.** After fixture workflows finish, verify the reports, release IDs, tags, and exact chain of test
   commits. Upload the evidence to the producer run. Delete only the verified release/tag pairs, then restore
   `release-fixture-runtime` to the exact post-init SHA. The Git push refuses to overwrite a different head.
   This push does not start a release test. Fixture `main`, the init ref, the retained inventory, and PR history stay unchanged.

The workflow attempts cleanup even if a test fails. It can clean up a verified prefix when the failed case left no unverified
changes. An open case, unknown release or ref, invalid evidence, or failed upload blocks cleanup. Keep the failed run's artifact
and inspect the fixture before starting another run. A canceled or interrupted teardown can leave a partial batch.

### Prepare the runtime once

Both action versions publish stable releases only on the fixture's actual default branch. GitHub protects `main` against force pushes.
The workflow prepares Git refs, but it does not change GitHub rules or the default branch.
The original six releases and tags can stay in place. Do not run a cleanup of the original matrix as part of this setup.

1. Land this harness on producer `main`. Deploy its seed to fixture `main` through the approved fixture contribution path.
   Shelly can create case commits but has no permission to deploy workflow files. Keep the seed deployment under review.
2. Set the fixture rules. Keep the original protections on historical `main` by exact branch name, not the default-branch selector.
   Protect `release-fixture-init` from deletion, force pushes, and unapproved updates. Restrict updates to `release-fixture-runtime`
   to Shelly. The runtime must not inherit a non-fast-forward rule. Do not grant the update bypass to the tested action.
3. While the fixture default is still `main`, dispatch **Fixture Test** on producer `main` with `prepare_runtime` on.
   Leave both pull request inputs empty.
   The workflow checks the seed and retained inventory. It creates both refs at the same case-free init commit.
   Repeat preparation if it created only init. It will not overwrite an existing ref. Then make `release-fixture-runtime`
   the fixture default branch.
4. Run the lifecycle with no candidate. The producer job must be able to read the public fixture's
   Actions and Checks metadata. If the producer job token cannot read them, provide a fixture-scoped read-only
   `RELEASE_FIXTURE_READ_TOKEN` secret. Do not widen Shelly's write token. Check that the producer run retained the evidence and
   that the runtime returns to the exact init SHA with the original inventory intact. Run it again to prove that the next batch
   starts from that state.

Set `RELEASE_FIXTURE_LIFECYCLE=true` if you want the lifecycle as the default manual mode. Leave `RELEASE_FIXTURE_PR_TESTS`
off until you want automatic candidate tests.

To update the seed, stop new fixture runs and use the approved seed maintenance procedure to advance both init and runtime while
the inventory is at the baseline. Each run checks the seed bytes. A mismatch does not trigger an automatic deployment or overwrite.

## Test a producer pull request automatically

Open release code pull requests in `PSModule/Release-GHRepository` against `main`. Do not open them in the fixture
repository or from a fork. The **Fixture Candidate Request** workflow starts when a pull request changes `action.yml`
or `src/`. It runs when the pull request opens, reopens, or gets a new head commit.

After the full published-action lifecycle passes, enable automatic candidate tests if you need them.
Set the producer Actions variables `RELEASE_FIXTURE_LIFECYCLE` and `RELEASE_FIXTURE_PR_TESTS` to `true`.
The published-action lifecycle does not require the automatic candidate job.

The request workflow does not use credentials, check out code, or send artifacts. **Fixture Test** runs from the
trusted producer workflow commit. It uses GitHub's request metadata and checks the pull request through the API. If the
pull request moved or closed, the run fails before it requests the fixture write token. It does not use a newer head.

The driver writes a case file with the exact producer SHA. GitHub then runs the fixture workflows in
`PSModule/Release-GHRepository-Test`. Those workflows check out the producer action at that SHA. Only the fixture runs
the candidate action. No fork, branch name input, or fixture dispatch is necessary.

With `RELEASE_FIXTURE_LIFECYCLE=true`, the automatic run uses the [full lifecycle](#run-the-full-fixture-lifecycle). Before
cutover, the request uses the original `one-step` patch case. The request job only starts the work. Check the **Fixture Test**
summary for the exact candidate SHA and the fixture evidence. For an already-open pull request, use the manual `candidate_pr` input.

## Trusted fixture seed

This repository owns the fixture workflows, scenario contract, runner, oracle, and baseline checks.
The seed in `fixtures/release-fixture/seed` started from fixture `main` at `d1a37576ffdb4be89cc183df6a5700d3e2769d9c`.
After approval, make the runtime copy match the producer seed exactly, including removal of the old `tests-baseline/` files.
Do not make independent code changes in the fixture repository.

Before it writes a case, the driver compares the fixture tree with the producer seed by path, file mode, and Git blob SHA.
Only known repository metadata, such as the README, and regular `tests/cases/<run>-<attempt>.json` files are exempt.
A missing, changed, or unexpected file fails the run. The same check applies before a merge, including a legacy resume.
Path matching is case-sensitive and includes hidden paths. The preflight does not repair the runtime copy.

The seed files keep their exact bytes (`-text -whitespace` in `.gitattributes`). Do not reformat unrelated seed files.

Maintenance check: `Assert-ReleaseFixtureSeed -Main <fixture main SHA>` with a read token prints nothing when the files match.

Before the lifecycle cutover, maintainers can run [Fixture Test](../.github/workflows/Fixture-Test.yml) from producer `main`
after the [fixture repository](https://github.com/PSModule/Release-GHRepository-Test) has the schema-2 contract and workflows.

| Input | Run a case | Verify a push (recovery) |
| --- | --- | --- |
| `scenario` | `preview` (default), `staged`, `one-step`, `configured-default`, `missing-decision`, `skip`, or `ci-failure` | Ignored |
| `candidate_pr` | Number of an open pull request from this repository to `main`. Omit it to test the exact commit that started the dispatch, if it supports the fixture contract. | Omit |
| `fixture_pr` | Omit | Number of the merged fixture pull request |

The driver reads `action.yml` at the selected commit before it requests a fixture write token. The action must declare the
`Mode`, `DefaultBump`, `ReleasePlan`, and `WhatIf` inputs and the `Decision`, `BumpSource`, `ReleasePlan`, and `ReleaseVersion`
outputs. The driver uses the dispatch event SHA without reading the current producer `main` ref. If that commit does not
declare the required fields, select a compatible pull request with `candidate_pr`.

One dispatch runs one scenario from start to finish. No person approves or merges a fixture pull request. The job uses the
fixture-only Shelly token. Candidate code never receives this token, and the App never approves its own pull request.

1. The driver opens a fixture pull request for the exact candidate SHA, adds the scenario label, and links the pull request in the job
   summary. It waits up to ten minutes for the open report: the `labeled` event, or the `opened` event if the case has no label.
2. For every scenario except `missing-decision`, the driver waits for the fixture checks of the exact head (see the check rules in
   the pair section), and then squash merges with the merge API bound to that head SHA. The merge result must be one squash commit that
   adds only the case file. It then waits up to ten minutes for the push report for the exact squash commit and checks the bot's
   verification and oracle results, not the overall workflow status. The `ci-failure`, `skip`, and `preview` scenarios use the same flow.
   Their reports must have `tag: null`.
3. For `missing-decision`, the driver verifies the open report and then closes only that validated pull request without a merge.

If a run stops after the merge (for example, a timeout while it waits for the push report), dispatch again with `fixture_pr`. The driver
uses a read-only token and links the final run for the exact squash commit. Do not use this recovery path for any other purpose.

The job fails visibly if the checks are stale, failed, cancelled, timed out, or missing, or if the head changed. It then leaves the open
fixture pull request for inspection. Close it, or fix the cause and finish it, before you start another case.
Fixture Test does not run all scenarios in one dispatch.

The [fixture authorization](#fixture-authorization) also applies to this workflow.

The `staged`, `one-step`, and `configured-default` push reports must include a stable tag. All other reports must use `tag: null`.
For a patch release, the driver calculates the expected version from the greatest stable release before it opens the case.
It refuses to merge if the candidate plans a different version. The push report must include the expected version and tag.

| Existing candidate case | Behavior it checks |
| --- | --- |
| `preview` | Calculate a patch plan and run with `WhatIf`; release and tag inventory must not change. |
| `staged` | Pass the unchanged plan from Calculate to Publish and publish one patch at the tested squash. |
| `one-step` | Calculate and publish a patch in one invocation at the tested squash. |
| `configured-default` | Without a label, plan and publish a patch from the caller's `DefaultBump` input. |
| `missing-decision` | Calculate fails without a decision; the positive control with a caller default succeeds. Close without merging. |
| `skip` | The candidate recognizes `release:skip` and merges without a release or tag. |
| `ci-failure` | The pushed commit fails the intentional CI check; publishing is blocked and inventory stays unchanged. |

Finish or close the open fixture pull request before you start another case. If you merge it, verify its push report before you start
another case. If fixture `main` is not at the greatest published stable release source, complete an explicit patch case such as `staged`
before you start `configured-default` or `missing-decision`. The driver includes the exact stable-to-main range in the pull request notes.

The producer checks out only its workflow commit. Shelly credentials are used only to issue a token scoped to the fixture repository.
The driver sends only the scenario and exact candidate SHA as case data; it does not supply Shelly credentials to fixture jobs.

## Compare against the published baseline

This one-shot comparison is optional. A new pair requires an empty release and tag inventory. To resume after the
legacy merge, fixture `main` must still be the legacy squash and the only release and tag must be `v0.0.1` at that commit.
The legacy seed deployment advances fixture `main`; the matrix adds releases and tags. The pair cannot resume from
fixture PR 8 after this rollout. Keep its evidence and use the ordinary candidate check instead. Do not reset the fixture,
delete releases or tags, or relax the pair's checks.

After the workflow lands on `main`, open [Fixture Pair Test](https://github.com/PSModule/Release-GHRepository/actions/workflows/Fixture-Pair-Test.yml)
in the producer repository, `PSModule/Release-GHRepository`. Select **Run workflow** and branch `main` for each step. You need write
access to the producer repository to start a run. Do not dispatch from the fixture repository or from a pull request branch.

The workflow runs two cases in [`Release-GHRepository-Test`](https://github.com/PSModule/Release-GHRepository-Test).
The first case uses the published `v2.0.3` action (`750abed0ecab02394554b610dc3aa191e75e3248`) for a `one-step` release with `release:patch`.
The second case uses the same scenario and label with an exact producer pull request SHA. The fixture routes a case file by its action SHA.
The `v2.0.3` SHA runs only in `Legacy-Release-Test.yml`. Other SHAs run only in the candidate workflow.

The cases are sequential, and their case IDs differ. The legacy case file stays on fixture `main`, so the candidate case starts from the
legacy squash commit. Each release is checked relative to its own starting version, not against the other tag: the legacy release on an
empty fixture must be `v0.0.1`, and the candidate release must be that tag plus one patch (`v0.0.2`).

This setup supports one comparison that starts with an empty inventory. The workflow and driver accept only this fixture repository.
A different fixture repository needs code and configuration changes.

Minimum setup:

- Fixture `main` includes `.github/workflows/Legacy-Release-Test.yml` and the schema-2 `tests/FixtureContract.json`.
- The fixture has no releases or tags. No other synthetic fixture pull request is open.
- The Shelly app is installed on the fixture repository. The producer workflow has access to `SHELLY_CLIENT_ID` and `SHELLY_PRIVATE_KEY`.
- The `release:patch` label exists in the fixture.
- The [fixture authorization](#fixture-authorization) is active. The fixture accepts squash merges only.
- Do not update the fixture case branches.
- Do not run ordinary fixture cases or merge unrelated pull requests in the fixture until the pair finishes.

### Run the whole pair automatically (`run-pair`, default)

`run-pair` does the full comparison in one job. No person approves or merges a fixture pull request. The job uses the fixture-only
Shelly token. Candidate code never receives this token, and the App never approves its own pull request.

For each lane, the driver does these steps:

1. It opens the fixture pull request for the exact case. For the candidate lane, the producer SHA comes from the explicit
   `candidate_pr` number (an open pull request from this repository).
2. It waits up to the timeout for the fixture checks of the exact head. The reads are unauthenticated and GET-only. They are limited
   to one fixture commit: the runs of `Release-Test.yml` for the event `pull_request`, and the check runs. Only `Release-Test.yml`
   runs count. Each accepted run must be complete with success, and must match the exact
   workflow path, event, head SHA, case branch, fixture repository (as base and head), and pull request number. Any other run for that
   head fails the job. The driver then reads the check runs, checks that every one has the exact head SHA, and groups the required jobs
   `Select the case and record the inventory` and `Test the exact commit` by check suite. A suite counts only if it is one of the
   accepted suites and has both jobs, from the Actions app, with success. A labeled case needs two such suites.
3. It squash merges with the merge API bound to the exact head SHA. GitHub rejects the call if the head changed.
4. It verifies the squash (one parent, one added case file) and the bot report, oracle, and inventory.

The job fails visibly if the pull request, case, head, or scope is not the expected one, or if a check is stale, failed, cancelled,
timed out, or missing. A failed job leaves the fixture pull request open for inspection. The pinned `v2.0.3` SHA is not changed.

To resume an open legacy fixture pull request, set `legacy_pr` and `legacy_head` together. The driver requires a pull request
from Shelly at that exact head, with current fixture `main` as its parent. The head must add only the case file, with the
`v2.0.3` pin. The pull request must have the `release:patch` label, the inventory must be empty, and no other synthetic fixture
pull request can be open. The driver does not change the pull request until all checks pass.

[PSModule/Release-GHRepository-Test#6](https://github.com/PSModule/Release-GHRepository-Test/pull/6) cannot resume. Fixture
`main` advanced from `d1a3757` to `a12ee22` without changing the trusted seed. The old checks do not apply to a new base.
Do not update the old case branch. The successful replacement was fixture PR 8.

### Fixture authorization

The fixture no longer inherits the GitHub Flow ruleset (`19735208`). The fixture branch protection ruleset (`28567988`)
remains active with no bypass. The fixture review ruleset (`28567990`) gives Shelly (App ID `4528702`) a pull-request-only
bypass. The workflow does not change these rules. GitHub Flow still applies to producer `main`.

The Shelly App needs no `Checks` permission. Do not add it. The unauthenticated read has the GitHub limit of 60 requests each hour for each runner IP address. The driver polls every 30 seconds, and one poll uses one request while a run is still pending (two when the runs are complete). A wait of ten minutes therefore uses at most about 40 requests. Each process also stops itself after 50 unauthenticated requests, which is the budget for both lanes of one job. If GitHub refuses the read, the job fails.

### Get only the one-shot baseline (`run-legacy`, `one-step`)

Select `run-legacy` with `legacy_scenario=one-step`. It opens a new legacy case, or resumes an eligible open pull request when you set
`legacy_pr` and `legacy_head` together. It waits for the checks, squash merges the exact head, and verifies the bot report and
the `v0.0.1` release and tag against the tested squash commit. It uses the same code as `run-pair` and needs the same token and
prerequisites. Record the workflow run, fixture pull request, squash SHA, and release URL before testing the candidate.

To finish the pair later, run `run-pair` with `candidate_pr` and `legacy_pr` only (no `legacy_head`). The driver reads the exact merge
SHA from the pull request's `merged` timeline event. It verifies the head, one-file squash, report, tag, release target, and unchanged
fixture `main`. It does not merge the legacy case again. A missing or ambiguous merge event fails the job.

Step-by-step modes remain available when the steps below are selected.

| Step | Inputs | Result |
| --- | --- | --- |
| `run-pair` | `candidate_pr`; optional `legacy_pr` with `legacy_head` (resume an open case) or alone (continue from a merged case) | Runs both lanes, merges, verifies, and compares. |
| `run-legacy` | `legacy_scenario=one-step`; optional `legacy_pr` with `legacy_head` | Finishes only the legacy half of the pair. |
| `start-legacy` | None | Opens the legacy pull request and adds `release:patch`. |
| `start-candidate` | `candidate_pr` (open producer pull request), `legacy_pr` | Checks the legacy evidence, then opens the candidate pull request on the legacy squash. |
| `compare` | `legacy_pr`, `candidate_fixture_pr` | Verifies both cases and compares them. |

1. Run `start-legacy` without any pull request numbers. Find the legacy fixture pull request in the job summary.
   Use normal independent review and squash merge for that pull request. The driver does not approve or merge it.
2. Wait for a successful legacy bot report on the merged fixture pull request. Run `start-candidate` with `candidate_pr` and `legacy_pr`.
   Keep the producer pull request open. The driver checks the report, including the exact action pin, head, squash, run URL, and tag `v0.0.1`.
   The legacy squash parent must match the original case base. Fixture `main` must still be the legacy squash.
   The only release and tag must be `v0.0.1` at that squash. The driver opens the candidate case only after these checks pass.
   It reads the exact producer pull request SHA through the API. It does not check out or run that code.
3. Wait for a successful `start-candidate` run. Find the candidate fixture pull request in the job summary.
   Use normal independent review and squash merge for that pull request.
4. Run `compare` with `legacy_pr` and `candidate_fixture_pr`. Check the job summary for the result.

If a start run fails after it opens a fixture pull request, use the job summary to find it. Close that pull request
without a merge before you retry the start step.

The job summary lists the action SHAs, pull requests, run URLs, squash commits, parents, and tags. It shows every comparison,
including a mismatch in the case IDs, the candidate squash parent, a tag, or a release target. A mismatch fails the job after the
summary is written. Other validation failures stop the job before the summary: a missing, stale, or invalid report, an unrelated
release or tag in the inventory, a one-file squash that has other changes, or a tag that does not match the report.

Each step mints one token that is scoped to the fixture repository. The start steps request write access. The `compare` step requests
read access only. The workflow shares the concurrency group of Fixture Test, so only one fixture workflow runs at a time.

Limits of the pair: it covers only `one-step` with `release:patch`. Its legacy result comes from the squash merge, not an open
pull request. Keep both releases as evidence. The pair cannot start again with that inventory.

## Verify the historical legacy baseline

Before the seed deployment, use the producer checkout with the merge recovery fix. Set `GH_TOKEN` to a token with
read access to fixture contents and pull requests. From the producer repository root, run:

```powershell
Import-Module .\.github\scripts\ReleaseFixture.psm1
$legacy = Get-ReleaseFixtureLegacyEvidence -PullRequest 8
$main = gh api --method GET repos/PSModule/Release-GHRepository-Test/git/ref/heads/main --jq .object.sha
if ($LASTEXITCODE -ne 0 -or $main -cne $legacy.case.source -or $main -cne '85c5a611586dfaba8d646de475db82468b952048') {
    throw 'Fixture main does not match the verified legacy squash.'
}
```

The driver verifies the pinned action, original head and parent, one-file squash, bot report, and only release and tag.
Keep [PSModule/Release-GHRepository-Test#8](https://github.com/PSModule/Release-GHRepository-Test/pull/8), its
[fixture run](https://github.com/PSModule/Release-GHRepository-Test/actions/runs/47457497452), the verified head and
squash SHAs, and the [`v0.0.1` release](https://github.com/PSModule/Release-GHRepository-Test/releases/tag/v0.0.1).
That tag must stay at the tested squash. This check is read-only. Run it before deployment because it checks the
original one-release inventory, not the later matrix inventory.

## Test documented v2.0.3 behavior

The legacy scenarios run the published action at `750abed0ecab02394554b610dc3aa191e75e3248` in
`PSModule/Release-GHRepository-Test`. They need an existing stable `v` release and its tag, not a completed pair.
The original eight cases passed in fixture pull requests 10 through 17. Keep their inventory until the
[separate exact-candidate check](#test-the-exact-candidate-after-the-legacy-matrix) passes.

Before the first dispatch:

- Deploy the [approved seed](#trusted-fixture-seed) from producer `main` byte for byte. Verify the deployed fixture `main` SHA with
  `Assert-ReleaseFixtureSeed` from the matching producer checkout.
- Use the existing [Shelly authorization](#fixture-authorization). Retain `v0.0.1` and finish or close any open fixture case.
- The fixture already has the namespaced bump labels. With approval, add the exact bare labels `NoRelease` and `prerelease`.
  If an exact label is missing, the driver refuses the affected case before it creates a branch.
- Do not add a repository default configuration file. The settings case uses `tests/config/legacy-auto-release.yml` in the seed.

Use **Fixture Pair Test** on producer `main`. Select `run-legacy` and one `legacy_scenario`. Leave all pull request inputs
empty. Run one case at a time in the order shown, and verify its report before you start the next. In this order, the
minor case starts with a nonzero patch, and the major case starts with both a nonzero minor and a nonzero patch.

| Order | `legacy_scenario` | PR label | Expected result |
| --- | --- | --- | --- |
| 1 | `legacy-no-release` | `NoRelease` | Action succeeds without a release or tag write, even with the default `AutoPatching` on. |
| 2 | `legacy-auto-off` | None | The action tries the existing stable version. Require the exact action step to show GitHub's duplicate-tag rejection and an unchanged inventory. |
| 3 | `legacy-patch` | `release:patch` | Explicit patch bump with `AutoPatching` off. |
| 4 | `legacy-minor` | `release:minor` | Minor bump and patch reset, with `AutoPatching` off. |
| 5 | `legacy-auto-on` | None | The omitted `AutoPatching` input defaults to on and creates a patch release. |
| 6 | `legacy-settings` | None | The seeded test file sets `AutoPatching: true` and overrides the explicit `false` caller input. |
| 7 | `legacy-major` | `release:major` | Major bump and minor and patch reset, with `AutoPatching` off. |
| 8 | `legacy-prerelease` | `prerelease` | The real `labeled` event on an open PR publishes the first prerelease in its branch series and posts a comment with its link. |

For closed cases, the driver waits for the exact head checks and squash merges only that head. The fixture tests the squash
and computes the expected tag from GitHub's latest stable release, independent of the output of the action. A stable tag must
point to that squash. In the prerelease case, the fixture verifies the open head and checks that its tag points to the same
head. It verifies the action's comment, then the driver closes the PR without a merge. For all cases the inventory oracle
checks that no other release or tag changed.

For every case, retain the producer run, fixture PR and bot report, fixture run, action SHA, and tested commit. Keep the
release and exact tag target when the case publishes. For no-write cases, retain the `tag: null` and successful oracle
verdict; for `legacy-auto-off`, also retain the rejected tag (`duplicateTag`) and the action step log. Keep the prerelease comment as evidence.

The default `NoRelease` ignore label is not `release:skip`. v2.0.3 accepts configured bump-label names, but recognizes only
the literal `prerelease` label for prerelease mode. It has no `DefaultBump`, plan handoff, or staging-push mode. The
[MSX Release Management design](https://msx.no/docs/Capabilities/release-management/design/) describes newer behavior, not
the published v2.0.3 contract. The live lane tests only the first prerelease and its PR comment. It does not test repeat
prereleases after a `synchronize` event, title or notes overrides, alias movement, or cleanup. All cases disable alias
tags and `AutoCleanup`: legacy cleanup can delete releases not marked as prereleases.

If a scenario fails, inspect the exact fixture PR and run in the summary before you start another scenario. The matrix
does not use the pair's resume inputs or the candidate push recovery path.

## Test the exact candidate after the legacy matrix

This is the original candidate check on fixture `main`, not a prerequisite for the new lifecycle.
Use it only before the runtime cutover if you need to verify or remove the original matrix inventory.

After all legacy cases pass, run [Fixture Test](../.github/workflows/Fixture-Test.yml) on producer `main` with
`scenario=one-step` and `candidate_pr=109` for [#109](https://github.com/PSModule/Release-GHRepository/pull/109).
Leave `fixture_pr` empty. Do not use **Fixture Pair Test** or reset the inventory.

The driver pins the open PR's exact head and computes the expected patch from the greatest stable release in the
fixture at that time. The expected tag is not fixed at `v0.0.2`. Keep the exact candidate SHA, fixture PR, run URLs,
tested squash, and verified release and tag target. If the producer PR head changes, test the new head before you use
the result to enable automatic checks or reset the original matrix inventory.

## Clean up a completed batch

Use this operator procedure for the original fixture on `main` before switching its default. It applies only to
`PSModule/Release-GHRepository-Test` (repository ID `1477027955`).
It never deletes `v0.0.1` (release ID `469899766`, tag commit `85c5a611586dfaba8d646de475db82468b952048`).
It removes only the verified release and tag pairs of the selected batch. It does not change branches, pull requests,
workflows, permissions, or the legacy `AutoCleanup: false` setting. The [full lifecycle](#run-the-full-fixture-lifecycle)
has a separate in-workflow cleanup path for the resettable runtime.

**Before the first reset:** Keep all six matrix releases and tags until the [exact `#109` check](#test-the-exact-candidate-after-the-legacy-matrix)
passes. Include the eight legacy fixture pull requests (10 through 17) and the fixture pull request from that passing
`one-step` run in the first batch. The command checks the current producer PR head, the successful manual producer run,
and the candidate report and release on the legacy matrix inventory. Later batches do not depend on `#109`.

1. Reserve exclusive use of the fixture. Finish every open fixture case and wait for all fixture runs and producer fixture workflows
   to finish. Do not dispatch, rerun, update a candidate PR, merge into fixture `main`, or otherwise start fixture work during
   cleanup. The producer workflow concurrency group does not cover the local command. GitHub cannot make a tag deletion
   conditional on its SHA.
2. Retain the completed producer and fixture run links and reports. Also retain logs needed to interpret results, such as the
   legacy duplicate-release step log. Record each release ID when you verify that case; the report supplies its tag and tested
   commit, not the ID. Do not replace a recorded ID with the ID of a recreated release. Record the fixture `main` SHA at the end of
   the batch and include a case with `releaseId: null` for each verified no-write case.
3. Set `RELEASE_FIXTURE_READ_TOKEN` to a credential that can read Actions runs in both public repositories and PR metadata in the
   producer. Set `GH_TOKEN` to a fixture-scoped credential that can read its contents, releases, and PRs. For apply, use the
   existing fixture-only Shelly token with `Contents: write` and pull request read access. Use a credential that can see drafts for
   an authoritative preview, since GitHub only lists draft releases to users with push access. Do not change settings or permissions.
4. Run the preview and review its `remove` list. With separate authorization to delete those exact pairs, run apply with a new
   evidence file path. Use an operator-controlled location outside the fixture. Retain that file with the run evidence.

Example `batch.json` structure (example values only):

```json
{
  "main": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
  "cases": [
    { "pullRequest": 31, "candidate": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "releaseId": 12345 },
    { "pullRequest": 32, "candidate": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "releaseId": null }
  ]
}
```

From a trusted producer checkout that matches the deployed seed, in PowerShell 7.4 or later:

```powershell
Import-Module .\.github\scripts\ReleaseFixture.psm1
$plan = Invoke-ReleaseFixtureCleanup -BatchPath .\batch.json
$plan.remove

# Run only with approval, while the fixture is still reserved.
Invoke-ReleaseFixtureCleanup -BatchPath .\batch.json -Apply -EvidencePath $evidencePath
```

Preview does not write to GitHub or create a file. Apply saves the verified reports, original comments, and release and tag
metadata before it sends a DELETE. The command rejects mismatched repository identity, seed, main, or report; active work;
unexpected case branches or inventory; and removable releases that are draft, immutable, or have assets. The live tag must point
directly to the tested commit. The command rechecks for active work and verifies the remaining inventory before each DELETE.
It verifies the historical baseline at the end. GitHub deletes releases and tags separately. If a call fails after a deletion,
stop and compare the remaining inventory with the saved evidence. Do not rerun an unchanged batch or delete the remaining objects
by tag pattern.

The credential-free local tests simulate the GitHub HTTP boundary. They do not exercise GitHub's DELETE permissions or
the live removal of a release or tag. The lifecycle tests also use a local Git repository to verify the ref reset and lease:

```powershell
Invoke-Pester -Path .\tests
```

## Check historical evidence without writing to the fixture

[Fixture Driver Test](../.github/workflows/Fixture-Driver-Test.yml) reads the real GitHub API on producer pull requests.
It checks the retained `v0.0.1` release, tag target, and bot report from fixture PR 8. It also checks that the driver rejects
fixture PR 6, which GitHub closed without merging. The check permits newer releases and does not require fixture `main` to
stay at the historical squash. Set `GH_TOKEN` to a token with read access to the fixture. Run this command from
the repository root with PowerShell 7.4 or later:

```powershell
.\tests\Test-ReleaseFixtureEvidence.ps1
```

This check does not write to the fixture or run a new release. The fixture keeps non-mocked Pester checks for case selection
and inventory validation. These checks do not prove release behavior. Only a new run of the selected fixture case verifies
that behavior for the selected action SHA.
