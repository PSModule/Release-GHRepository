# Test a release candidate in the fixture repository

The goal of this harness is in the [fixture acceptance specification](Fixture-Acceptance-Spec.md). This guide describes the
current implementation, which does not yet meet that specification.

Rollout order:

1. Land the harness on producer `main` before [#109](https://github.com/PSModule/Release-GHRepository/pull/109).
2. Run the legacy baseline from producer `main` and verify the release in the fixture repository.
3. Test the exact #109 candidate before merging it. Adapt the fixture matrix as needed. Do not weaken the legacy assertions.
4. After the first pair passes, enable the [automatic check](#test-a-producer-pull-request-automatically).

## Test a producer pull request automatically

Open release code pull requests in `PSModule/Release-GHRepository` against `main`. Do not open them in the fixture
repository or from a fork. The **Fixture Candidate Request** workflow starts when a pull request changes `action.yml`
or `src/`. It runs when the pull request opens, reopens, or gets a new head commit.

After the first verified legacy and candidate pair, set the producer Actions variable `RELEASE_FIXTURE_PR_TESTS` to `true`.
This is a one-time setting. Until then, the automatic fixture job is skipped. Use the manual modes below for the first pair.

The request workflow does not use credentials, check out code, or send artifacts. **Fixture Test** runs from the
trusted producer workflow commit. It uses GitHub's request metadata and checks the pull request through the API. If the
pull request moved or closed, the run fails before it requests the fixture write token. It does not use a newer head.

The driver writes a case file with the exact producer SHA. GitHub then runs the fixture workflows in
`PSModule/Release-GHRepository-Test`. Those workflows check out the producer action at that SHA. Only the fixture runs
the candidate action. No fork, branch name input, or fixture dispatch is necessary.

The automatic run uses the `one-step` patch case. It does not run the full bump matrix or reset the fixture. The request job
only starts the work. Check the **Fixture Test** run summary for the producer pull request, exact SHA, fixture pull request,
and release evidence. For an already-open pull request, use the manual `candidate_pr` input to test its current head.

## Trusted fixture seed

This repository owns the fixture workflows, scenario contract, runner, oracle, and baseline scripts with their tests.
The seed in `fixtures/release-fixture/seed` contains the exact trusted files from fixture `main` at
`d1a37576ffdb4be89cc183df6a5700d3e2769d9c`. Make changes to these files in a producer pull request. After approval, update
the runtime copy in the fixture repository to match. Do not make independent code changes in the fixture repository.

Before it writes a case, the driver compares the fixture tree with the producer seed by path, file mode, and Git blob SHA.
Only known repository metadata, such as the README, and regular `tests/cases/<run>-<attempt>.json` files are exempt.
A missing, changed, or unexpected file fails the run. The same check applies before a merge, including a legacy resume.
Path matching is case-sensitive and includes hidden paths. The preflight does not repair the runtime copy.

The seed files keep their exact bytes (`-text -whitespace` in `.gitattributes`). Do not reformat them.

Maintenance check: `Assert-ReleaseFixtureSeed -Main <fixture main SHA>` with a read token prints nothing when the files match.

Maintainers can run [Fixture Test](../.github/workflows/Fixture-Test.yml) from `main` in this repository after the
[fixture repository](https://github.com/PSModule/Release-GHRepository-Test) has the schema-2 contract and workflows.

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

Finish or close the open fixture pull request before you start another case. If you merge it, verify its push report before you start
another case. If fixture `main` is not at the greatest published stable release source, complete an explicit patch case such as `staged`
before you start `configured-default` or `missing-decision`. The driver includes the exact stable-to-main range in the pull request notes.

The producer checks out only its workflow commit. Shelly credentials are used only to issue a token scoped to the fixture repository.
The driver sends only the scenario and exact candidate SHA as case data; it does not supply Shelly credentials to fixture jobs.

## Compare against the published baseline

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
   runs count (the legacy workflow runs only on closed). Each accepted run must be complete with success, and must match the exact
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
With authorization, close that pull request without merging. Then start a new `run-legacy` with no inputs. Do not update
the old case branch.

### Fixture authorization

The fixture no longer inherits the GitHub Flow ruleset (`19735208`). The fixture branch protection ruleset (`28567988`)
remains active with no bypass. The fixture review ruleset (`28567990`) gives Shelly (App ID `4528702`) a pull-request-only
bypass. The workflow does not change these rules. GitHub Flow still applies to producer `main`.

The Shelly App needs no `Checks` permission. Do not add it. The unauthenticated read has the GitHub limit of 60 requests each hour for each runner IP address. The driver polls every 30 seconds, and one poll uses one request while a run is still pending (two when the runs are complete). A wait of ten minutes therefore uses at most about 40 requests. Each process also stops itself after 50 unauthenticated requests, which is the budget for both lanes of one job. If GitHub refuses the read, the job fails.

### Get the before result first (`run-legacy`)

`run-legacy` needs no candidate input. It opens a new legacy case, or resumes an eligible open legacy pull request when you set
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
| `run-legacy` | Optional `legacy_pr` with `legacy_head` | Finishes only the legacy lane. |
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

Limits of this first case: it covers only the `one-step` scenario with `release:patch`. The legacy workflow reports after the squash
merge and does not report at pull request open. The driver finds each report only by the exact schema 2 fields. It does not prove that
the legacy workflow is correct. After the pair finishes, keep both fixture releases as evidence. This workflow cannot start another pair
with that inventory.

## Run unit tests without credentials

[Fixture Driver Test](../.github/workflows/Fixture-Driver-Test.yml) runs the unit tests on pull requests. To run them locally
from the repository root, use PowerShell 7.4 or later, Pester 5.7.1 or later, and [yq v4](https://github.com/mikefarah/yq) on `PATH`:

```powershell
Invoke-Pester -Path ./tests/ReleaseFixture.Tests.ps1, ./tests/ReleaseFixturePair.Tests.ps1, ./tests/ReleaseFixtureMerge.Tests.ps1
```

These tests substitute the driver's REST boundary. They do not use credentials or exercise the live fixture workflows.
