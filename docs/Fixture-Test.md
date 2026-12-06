# Test a release candidate in the fixture repository

The goal of this harness is in the [fixture acceptance specification](Fixture-Acceptance-Spec.md). This guide describes the
current implementation, which does not yet meet that specification.

Use the [full lifecycle](#run-the-full-fixture-lifecycle) to verify the published action without a producer pull request.
The one-shot comparison and the original candidate check are separate. Neither is a prerequisite for the full lifecycle.

## Run the full fixture lifecycle

Dispatch **Fixture Lifecycle** from producer `main` after you [register the infrastructure](#register-the-infrastructure-once).
There are no run inputs. It tests published `v2.0.3`; it does not run a candidate pull request. One concurrency group
holds the only runtime lock from setup through cleanup.

1. **Set up.** Verify the registered repository and the App-only update rule. The exact init commit must contain only
   `README.md`, and there must be no releases, tags, case branches, open fixture cases, or test labels. The producer installs
   the transient workflows, scenario files, and labels. It does not change the README.
2. **Test.** Create `v0.0.1` through a real first-release case. Run the eight published-action scenarios in order. Each case
   uses real GitHub events. The fixture workflow receives only its own GitHub token, not the producer's installation token.
3. **Clean up.** Verify the case reports and exact release, tag, branch, and label identities. Upload the evidence. Delete
   only the verified batch resources. Reset the default branch to the exact init commit and remove verified case heads in
   one atomic Git push. Confirm the README is the only file, the release and tag lists are empty, and the original labels remain.

The workflow attempts cleanup even if a test fails. It can remove a verified prefix if the failed case left no unverified
changes. An open case, unexpected resource, invalid evidence, or failed upload blocks cleanup. Keep the failed run's
artifact and inspect the fixture before starting another run. A canceled or interrupted cleanup can leave a partial batch.

### Register the infrastructure once

`PSModule/Release-GHRepository-Test-Runtime` is the only lifecycle target. The historical fixture keeps its releases and evidence.
Do not move or delete them to set up this runtime.

1. Provision the dedicated repository with squash merges and Actions enabled. Do not enable immutable releases.
   Initialize `main` with the exact bytes of [`fixtures/release-fixture/runtime/README.md`](../fixtures/release-fixture/runtime/README.md),
   and no other files.
2. Install a dedicated GitHub App on this repository only. Grant it `Contents`, `Workflows`, and `Pull requests` write access,
   and `Actions`, `Checks`, and `Administration` read access. Do not expand Shelly's installation. Give the fixture no producer credentials.
3. Protect the exact `refs/heads/main` ref with one active repository ruleset that restricts updates and deletion. Set the App as its sole
   **Always** bypass actor. The producer App needs this for setup, squash merges, and reset. Do not apply any overlapping
   branch policy to this fixture. Keep organizational and historical fixture protections unchanged.
4. In the producer's `release-fixture-runtime` Actions environment, allow only `main`. Set `RELEASE_FIXTURE_RUNTIME_ID`,
   `RELEASE_FIXTURE_INIT` (the init commit SHA), `RELEASE_FIXTURE_APP_ID`, `RELEASE_FIXTURE_BOT_ID`, and
   `RELEASE_FIXTURE_APP_CLIENT_ID`. Save the App key as `RELEASE_FIXTURE_APP_PRIVATE_KEY`.
   If GitHub hides the bypass list from the installation, provide a fixture-scoped `RELEASE_FIXTURE_RULES_TOKEN` that can
   read that list. The workflow uses it only to read the rule. It refuses to run if it cannot verify the App-only policy.
5. After the producer change lands, run **Fixture Lifecycle** twice. Use the retained evidence and the final inventory to
   confirm both runs started and ended at the same README-only commit. No workflow files need a separate deployment.

## Test a producer pull request automatically

Open release code pull requests in `PSModule/Release-GHRepository` against `main`. Do not open them in the fixture
repository or from a fork. The **Fixture Candidate Request** workflow starts when a pull request changes `action.yml`
or `src/`. It runs when the pull request opens, reopens, or gets a new head commit.

This route uses the historical fixture repository. It is not part of the published-action lifecycle.

The request workflow does not use credentials, check out code, or send artifacts. **Fixture Test** runs from the
trusted producer workflow commit. It uses GitHub's request metadata and checks the pull request through the API. If the
pull request moved or closed, the run fails before it requests the fixture write token. It does not use a newer head.

The driver writes a case file with the exact producer SHA. GitHub then runs the fixture workflows in
`PSModule/Release-GHRepository-Test`. Those workflows check out the producer action at that SHA. Only the fixture runs
the candidate action. No fork, branch name input, or fixture dispatch is necessary.

The automatic candidate run uses the original `one-step` patch case. The request job only starts the work. Check the **Fixture Test**
summary for the exact candidate SHA and the fixture evidence. Use `candidate_pr` to test an already-open pull request.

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

After all legacy cases pass, run [Fixture Test](../.github/workflows/Fixture-Test.yml) on producer `main` with
`scenario=one-step` and `candidate_pr=109` for [#109](https://github.com/PSModule/Release-GHRepository/pull/109).
Leave `fixture_pr` empty. Do not use **Fixture Pair Test** or reset the inventory.

The driver pins the open PR's exact head and computes the expected patch from the greatest stable release in the
fixture at that time. The expected tag is not fixed at `v0.0.2`. Keep the exact candidate SHA, fixture PR, run URLs,
tested squash, and verified release and tag target. If the producer PR head changes, test the new head before you use
the result to enable automatic checks.

## Test the lifecycle locally

The credential-free local tests run two batches against one simulated fixture. They also use a local Git repository to verify
the exact reset, case ref deletion, and stale leases. They do not exercise GitHub's live permissions or remove live objects:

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
