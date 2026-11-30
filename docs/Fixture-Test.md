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

The `staged`, `one-step`, and `configured-default` push reports must include a stable tag. All other reports must use `tag: null`.

Finish or close the open fixture pull request before you start another case. If you merge it, verify its push report before you start
another case. If fixture `main` is not at the greatest published stable release source, complete an explicit patch case such as `staged`
before you start `configured-default` or `missing-decision`. The driver includes the exact stable-to-main range in the pull request notes.

The producer checks out only its workflow commit. Shelly credentials are used only to issue a token scoped to the fixture repository.
The driver sends only the scenario and exact candidate SHA as case data; it does not supply Shelly credentials to fixture jobs.

## Compare against the published baseline

[Fixture Pair Test](../.github/workflows/Fixture-Pair-Test.yml) runs one explicit patch, one-step case first in
[`Release-GHRepository-Test-Legacy`](https://github.com/PSModule/Release-GHRepository-Test-Legacy) with the published `v2.0.3` action
(`750abed0ecab02394554b610dc3aa191e75e3248`), then the same case in the candidate fixture repository. Both lanes use the same case ID.

The two repository names and the candidate repository ID are fixed in the driver. This setup supports one comparison with empty
inventory. A new allowlisted replica needs code and configuration changes, not only new repositories.

Minimum setup:

- Both repositories have the same `main` commit and the exact same tree. The tree includes `.github/workflows/Legacy-Release-Test.yml`
  and the schema-2 `tests/FixtureContract.json`.
- Both repositories have no releases and no tags, and no open fixture pull request.
- The Shelly app can access the legacy repository with only the contents and pull requests permissions that the steps request.
- The `release:patch` label exists in both repositories.
- A maintainer sets the `LEGACY_FIXTURE_REPOSITORY_ID` repository variable to the numeric ID of the legacy repository. Without it,
  the workflow fails before it requests a token.
- Fixture pull requests use the normal independent review and squash merge.
- Do not run ordinary fixture cases or merge unrelated pull requests in either fixture repository until the pair finishes.

| Step | Inputs | Result |
| --- | --- | --- |
| `start-legacy` | None | Opens the legacy pull request and adds `release:patch`. |
| `start-candidate` | `candidate_pr` (open producer pull request), `legacy_pr` | Checks the legacy evidence, then opens the candidate pull request with the legacy case ID. |
| `compare` | `legacy_pr`, `candidate_fixture_pr` | Verifies both lanes and compares them. |

1. Run `start-legacy`. Approve and squash merge the legacy pull request through the normal process. The driver does not do this.
2. Wait for the legacy bot report for the closed pull request. Run `start-candidate` with the producer pull request and the merged
   legacy pull request. The driver checks the legacy report, its only release, and its only tag. It requires that the tag points to the
   legacy squash commit. It also requires that candidate `main` is still the legacy squash parent and that the candidate repository
   still has no releases. It resolves the producer pull request to its exact SHA through the API and does not check out or run it.
3. Approve and squash merge the candidate pull request. Run `compare` with both pull request numbers.

The job summary lists the action SHAs, pull requests, run URLs, squash commits, and tags. It shows every comparison, including a
mismatch in the case ID, squash parent, stable tag, or release target. A mismatch fails the job after the summary is written. Other
validation failures stop the job before the summary: a missing, stale, or invalid report, a release or tag that is not the only one in
its repository, or a tag that does not match the report.

Each step mints separate repository-scoped tokens. A token can write only to the lane that the step starts. All other tokens are read-only.
The workflow shares the concurrency group of Fixture Test, so only one fixture workflow runs at a time.

Limits of this first case: it covers only the `one-step` scenario with `release:patch`. The legacy lane waits for the report after the
squash merge and does not wait for a report at pull request open. The driver finds the legacy report only by the exact schema 2
fields in the legacy repository. It does not prove that the legacy workflow is correct. To run another pair, create new empty fixture
repositories at the same commit, because a pair needs repositories with no releases.

## Run unit tests without credentials

[Fixture Driver Test](../.github/workflows/Fixture-Driver-Test.yml) runs the unit tests on pull requests. To run them locally
from the repository root, use PowerShell 7.4 or later, Pester 5.7.1 or later, and [yq v4](https://github.com/mikefarah/yq) on `PATH`:

```powershell
Invoke-Pester -Path ./tests/ReleaseFixture.Tests.ps1, ./tests/ReleaseFixturePair.Tests.ps1
```

These tests substitute the driver's REST boundary. They do not use credentials or exercise the live fixture workflows.
