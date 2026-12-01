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

[Fixture Pair Test](../.github/workflows/Fixture-Pair-Test.yml) runs two cases in the one fixture repository,
[`Release-GHRepository-Test`](https://github.com/PSModule/Release-GHRepository-Test). The first case is one explicit patch, one-step
case that the published `v2.0.3` action (`750abed0ecab02394554b610dc3aa191e75e3248`) publishes through the fixture's legacy workflow.
The second case is the same scenario with an exact producer pull request SHA. The fixture routes a case file by its action SHA: the
`v2.0.3` SHA runs only in `Legacy-Release-Test.yml`, and every other SHA runs only in the candidate workflow.

The cases are sequential, and their case IDs differ. The legacy case file stays on fixture `main`, so the candidate case starts from the
legacy squash commit. Each release is checked relative to its own starting version, not against the other tag: the legacy release on an
empty fixture must be `v0.0.1`, and the candidate release must be that tag plus one patch (`v0.0.2`).

The driver has no second repository, repository ID, or token. This setup supports one comparison that starts from empty inventory.
A different starting inventory needs a code change.

Minimum setup:

- Fixture `main` includes `.github/workflows/Legacy-Release-Test.yml` and the schema-2 `tests/FixtureContract.json`.
- The fixture has no releases, no tags, and no open fixture pull request.
- The Shelly app can access only the fixture repository with the contents and pull requests permissions that the steps request.
- The `release:patch` label exists in the fixture.
- Fixture pull requests use the normal independent review and squash merge.
- Do not run ordinary fixture cases or merge unrelated pull requests in the fixture until the pair finishes.

| Step | Inputs | Result |
| --- | --- | --- |
| `start-legacy` | None | Opens the legacy pull request and adds `release:patch`. |
| `start-candidate` | `candidate_pr` (open producer pull request), `legacy_pr` | Checks the legacy evidence, then opens the candidate pull request on the legacy squash. |
| `compare` | `legacy_pr`, `candidate_fixture_pr` | Verifies both cases and compares them. |

1. Run `start-legacy`. Approve and squash merge the legacy pull request through the normal process. The driver does not do this.
2. Wait for the legacy bot report for the closed pull request. Run `start-candidate` with the producer pull request and the merged
   legacy pull request. The driver checks the legacy report (event, activity, head, squash, pinned action SHA, successful oracle,
   run URL in the fixture, and tag `v0.0.1`). It requires exactly one release and one tag, the tag at the legacy squash, and
   `main` still at the legacy squash. It resolves the producer pull request to its exact SHA through the API and does not
   check out or run it. The candidate case does not start before this evidence passes.
3. Approve and squash merge the candidate pull request. Run `compare` with both pull request numbers.

The job summary lists the action SHAs, pull requests, run URLs, squash commits, parents, and tags. It shows every comparison,
including a mismatch in the case IDs, the candidate squash parent, a tag, or a release target. A mismatch fails the job after the
summary is written. Other validation failures stop the job before the summary: a missing, stale, or invalid report, an unrelated
release or tag in the inventory, a one-file squash that has other changes, or a tag that does not match the report.

Each step mints one token that is scoped to the fixture repository. The start steps request write access. The `compare` step requests
read access only. The workflow shares the concurrency group of Fixture Test, so only one fixture workflow runs at a time.

Limits of this first case: it covers only the `one-step` scenario with `release:patch`. The legacy workflow reports after the squash
merge and does not report at pull request open. The driver finds each report only by the exact schema 2 fields. It does not prove that
the legacy workflow is correct. After the pair finishes, the fixture holds two releases, so a new pair needs new fixture repositories or
a code change.

## Run unit tests without credentials

[Fixture Driver Test](../.github/workflows/Fixture-Driver-Test.yml) runs the unit tests on pull requests. To run them locally
from the repository root, use PowerShell 7.4 or later, Pester 5.7.1 or later, and [yq v4](https://github.com/mikefarah/yq) on `PATH`:

```powershell
Invoke-Pester -Path ./tests/ReleaseFixture.Tests.ps1, ./tests/ReleaseFixturePair.Tests.ps1
```

These tests substitute the driver's REST boundary. They do not use credentials or exercise the live fixture workflows.
