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

## Run unit tests without credentials

[Fixture Driver Test](../.github/workflows/Fixture-Driver-Test.yml) runs the unit tests on pull requests. To run them locally
from the repository root, use PowerShell 7.4 or later, Pester 5.7.1 or later, and [yq v4](https://github.com/mikefarah/yq) on `PATH`:

```powershell
Invoke-Pester -Path ./tests/ReleaseFixture.Tests.ps1
```

These tests substitute the driver's REST boundary. They do not use credentials or exercise the live fixture workflows.
