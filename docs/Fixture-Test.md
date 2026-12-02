# Test a release candidate in the fixture repository

Maintainers can run [Fixture Test](../.github/workflows/Fixture-Test.yml) from `main` in this repository after the
[fixture repository](https://github.com/PSModule/Release-GHRepository-Test) has the schema-2 contract and workflows.

| Input | Start a case | Verify a push |
| --- | --- | --- |
| `scenario` | `preview` (default), `staged`, `one-step`, `configured-default`, `missing-decision`, `skip`, or `ci-failure` | Ignored |
| `candidate_pr` | Number of an open pull request from this repository to `main`. Omit only if producer `main` supports the fixture contract. | Omit |
| `fixture_pr` | Omit | Number of the merged fixture pull request |

The driver reads `action.yml` at the selected commit before it requests a fixture write token. The action must declare the
`Mode`, `DefaultBump`, `ReleasePlan`, and `WhatIf` inputs and the `Decision`, `BumpSource`, `ReleaseVersion`, and `ReleasePlan`
outputs. If producer `main` does not declare them, select a compatible pull request with `candidate_pr`.

1. Start one case. The driver opens a fixture pull request and links it in the job summary. It waits up to ten minutes for the
   fixture report for the `labeled` event, or the `opened` event if the case has no label.
2. Read the open-run link in the job summary. Close `missing-decision` without merging. For a case that needs push evidence, use
   the fixture repository's normal independent approval and squash merge. The driver does not approve, merge, or close pull requests.
3. After the squash merge, dispatch again with `fixture_pr`. The driver uses a read-only token and links the final run for the exact
   squash commit. It checks the bot's verification and oracle results, not the overall workflow status.

Limit: Fixture Test still needs these manual steps. It does not merge, so an independent person must approve and squash merge, and then dispatch again with `fixture_pr`. The automated merge exists only in Fixture Pair Test (`run-pair` and `run-legacy`), for the `one-step` `release:patch` pair. Fixture Test needs separate work to get the same automation.

The `staged`, `one-step`, and `configured-default` push reports must include a stable tag. All other reports must use `tag: null`.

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
- The fixture has no releases, no tags, and no open fixture pull request.
- The Shelly app is installed on the fixture repository. The producer workflow has access to `SHELLY_CLIENT_ID` and `SHELLY_PRIVATE_KEY`.
- The `release:patch` label exists in the fixture.
- Fixture pull requests use the normal independent review and squash merge.
- Do not update the fixture case branches.
- Do not run ordinary fixture cases or merge unrelated pull requests in the fixture until the pair finishes.

### Run the whole pair automatically (`run-pair`, default)

`run-pair` does the full comparison in one job. No person approves or merges a fixture pull request. The job uses the fixture-only
Shelly token. Candidate code never receives this token, and the App never approves its own pull request.

For each lane, the driver does these steps:

1. It opens the fixture pull request for the exact case. For the candidate lane, the producer SHA comes from the explicit
   `candidate_pr` number (an open pull request from this repository).
2. It waits up to the timeout for the `Select the case and record the inventory` and `Test the exact commit` checks on the
   exact head. The read is unauthenticated, GET-only, and limited to the public check runs of that one fixture commit. The driver
   checks that every check run has the exact head SHA. It groups the required jobs by check suite (one suite for each pull request
   event). A suite counts only if it has both jobs, from the Actions app, with success. A labeled case needs two such suites.
3. It squash merges with the merge API bound to the exact head SHA. GitHub rejects the call if the head changed.
4. It verifies the squash (one parent, one added case file) and the bot report, oracle, and inventory.

The job fails visibly if the pull request, case, head, or scope is not the expected one, or if a check is stale, failed, cancelled,
timed out, or missing. A failed job leaves the fixture pull request open for inspection. The pinned `v2.0.3` SHA is not changed.

To resume the already-open legacy fixture pull request, set `legacy_pr` and `legacy_head` together. For fixture pull request 6, use
`legacy_pr=6` and `legacy_head=0fa1d098056ee2988386d18f4e5e740da98c4139`. The driver then checks that the pull request is open, is
by Shelly, has this head, and sits on the current fixture `main` (`d1a37576ffdb4be89cc183df6a5700d3e2769d9c`). It also checks that
the head adds only its case file with the `v2.0.3` pin and the `release:patch` label, that the inventory is empty, and that no other
fixture pull request is open. The resume does not change the pull request until all checks pass.

One-time prerequisites (an organization owner must do these; no workflow can):

- Replace the inherited GitHub Flow ruleset (ID `19735208`) for `Release-GHRepository-Test` only. Use equivalent protection with the
  Shelly App (App ID `4528702`) as a bypass actor for pull requests only.

The Shelly App needs no `Checks` permission. Do not add it. The unauthenticated read has the GitHub limit of 60 requests each hour for each runner IP address. The driver polls every 20 seconds, so one wait of ten minutes uses about 30 requests. If GitHub refuses the read, the job fails.

### Get the before result first (`run-legacy`)

`run-legacy` needs no candidate input. It opens a new legacy case, or resumes the open legacy pull request when you set `legacy_pr` and `legacy_head` together. It waits for the checks, squash merges with the head-bound merge, and verifies the bot report and the tag `v0.0.1`. It uses the same code as `run-pair` and needs the same token and prerequisites.

To finish the pair later, run `run-pair` with `candidate_pr` and `legacy_pr` only (no `legacy_head`). The driver verifies the merged legacy case with the same exact checks (head, one-file squash, report, tag, release target, and unchanged fixture `main`). It does not merge the legacy case again. A merged case with a different state fails the job.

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
