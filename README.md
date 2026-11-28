# Release-GHRepository

Calculate versions and create GitHub releases from pull request labels and repository settings.

Repository and workflow maintainers can set the release policy in a GitHub Actions workflow or in the repository settings file.

## Release decision

Release-GHRepository manages five [namespaced release labels][automation-labels].
Each name uses the format `<namespace>:<qualifier>`.
The namespace is `release`. The qualifier selects the release instruction.

| Label | Instruction | Valid combination |
| --- | --- | --- |
| `release:patch` | Increment the patch version. | Exactly one bump label. |
| `release:minor` | Increment the minor version. | Exactly one bump label. |
| `release:major` | Increment the major version. | Exactly one bump label. |
| `release:prerelease` | Publish from an open pull request as a prerelease. | With one bump label or a configured default bump. |
| `release:skip` | Validate without publishing a release. | Without another label from the table. |

If the pull request has no bump or skip label from the table, the action uses `DefaultBump`.
Without a configured bump, the effective value is `none`. Apply one bump label or `release:skip`.
A `release:patch`, `release:minor`, or `release:major` label overrides `DefaultBump`.

The `release:prerelease` label permits prerelease publication. It is not necessary to calculate a prerelease version.
The `release:skip` label prevents publication.

The action rejects:

- a `DefaultBump` value other than exactly `none`, `patch`, `minor`, or `major`;
- no bump label or skip decision when `DefaultBump` is `none`;
- multiple bump labels;
- `release:skip` with another label from the table.

The action ignores labels that are not in the table.

## How it works

In `publish` mode during a pull request run with `WhatIf: false`, the action creates missing labels from the table.
It sets their colors and descriptions. It leaves all other labels unchanged.
The action completes label setup before it changes a release or tag.
Push events do not change labels.

The action publishes a prerelease for an open pull request with `release:prerelease`, or for a branch push that matches that pull request.
The prerelease name uses the head branch name. The version tag points to the exact pull request head commit.

Only a push to the default branch can publish a stable release. The version tag points to the exact pushed commit.
The action requires a pull request that merged into that branch at that commit. It uses the labels of that pull request.
A direct push without a matching merged pull request does not publish, even with a configured `DefaultBump`.
The action does not move an existing stable version tag. After publication, it sets each enabled major or minor tag to the same commit.

By default, the release notes start with the pull request title and number, followed by the full pull request description.
Put release-specific upgrade instructions in that description.

When the pull request closes, Publish does not create a release. If `AutoCleanup` is `true`, it deletes matching prereleases and their tags.
Cleanup does not require a bump or skip label.

For cleanup, the action finds the version number after `VersionPrefix`. It then matches the exact, case-sensitive identifier for the head branch.
The prefix can be empty or contain hyphens. If you change the prefix, cleanup does not remove prereleases that use the previous prefix.

The action uses [GitHub-Script](https://github.com/PSModule/GitHub-Script), which uses the workflow token by default.

## Usage

Run Calculate and CI on `pull_request` events, including `synchronize` and changes to labels.
Also run them on pushes to the repository's default branch. For example, use the following triggers for a repository with `main` as its default branch:

```yaml
on:
  pull_request:
    branches: [main]
    types: [opened, reopened, synchronize, labeled, unlabeled, edited]
  push:
    branches: [main]
```

Give Calculate read access to contents and pull requests. Give the stable publisher `contents: write` and `pull-requests: read`.
Pin the action to the full commit SHA of a published release that supports these inputs.
Do not use a pull request head in a production workflow.
Use a moving major tag only if the producer's release automation moves it only to compatible stable releases in that major version.

### Calculate in CI

Use the same action revision and release settings in CI and in the publisher.
For example, set `DefaultBump` in the repository settings file or pass the same literal value to both invocations.

```yaml
- name: Calculate the release plan
  id: calculate
  uses: PSModule/Release-GHRepository@<released-commit-sha>
  with:
    Mode: calculate
```

Calculate does not change releases, tags, labels, or comments.
When there is no bump label, it uses the configured default. Without either, the step fails and tells you how to select a bump or skip.
A valid `release:skip` returns `skip` with no version or plan. CI can still run when publication is skipped.

On `pull_request`, Calculate returns a prerelease version for an open pull request, even without `release:prerelease`.
For a branch push other than a push to the target repository's default branch, Calculate also needs an open pull request with the exact source repository, branch, and pushed commit.
If more than one matches, set `PullRequest` to the target `OWNER/REPO#NUMBER`. Always set it for a push in a fork.

On a default-branch push, Calculate returns a stable version only when a merged pull request at that exact commit supplies a release decision.
Use the version from the push run, not the preview from the pull request run. A failed read, a stale pull request, or an invalid decision fails the run without outputs.

### Publish after CI

Choose one stable publisher. In both paths, make the publish job depend on successful CI and limit it to pushes to the default branch.
Check out the exact pushed commit (`github.sha`). Do not publish from `pull_request` or from a tag push.

**Calculate and publish in one action invocation.** Use this step in the publish job when nothing else needs the stable version before publication.
The action resolves the decision again. It publishes only for `release` and does nothing for a valid skip.

```yaml
- name: Calculate and publish the release
  uses: PSModule/Release-GHRepository@<released-commit-sha>
  with:
    Mode: publish
```

**Calculate early and publish the same plan.** Run Calculate in a read-only `Plan` job on the same push. Expose `Decision`, `ReleaseVersion`, and `ReleasePlan` as job outputs.
Use `ReleaseVersion` for build steps that need the version. Run the publish job only after `Plan` and CI succeed and `needs.Plan.outputs.Decision` is `release`.
Require a nonempty `ReleasePlan` before invoking Publish so a missing output cannot fall back to one-step publication.

```yaml
- name: Require the calculated plan
  shell: pwsh
  env:
    RELEASE_PLAN: ${{ needs.Plan.outputs.ReleasePlan }}
  run: |
    if ([string]::IsNullOrWhiteSpace($env:RELEASE_PLAN)) {
      throw 'A release decision requires a plan from the Plan job.'
    }

- name: Publish the tested release
  uses: PSModule/Release-GHRepository@<released-commit-sha>
  with:
    Mode: publish
    ReleasePlan: ${{ needs.Plan.outputs.ReleasePlan }}
```

Pass the plan unchanged. Publish checks the workflow run, source commit, release settings, supported labels, release history, and PR notes before it writes.
If the plan no longer matches, the action fails instead of publishing with a different version or different notes.
Use `WhatIf: true` to preview either publish path.

[This repository's pipeline](.github/workflows/Release.yml) uses the staged path.
Its read-only `Release decision` job checks the candidate merge on PRs, including forks and changes that affect only documentation, and the exact pushed commit on `main`.
It reads literal inputs from the `PublishStable` job. If it cannot resolve the publisher or its settings, it fails.
CI still runs when the decision is `skip`. The publisher waits for both jobs.

The decision result is advisory until branch policy requires a result for the current inputs.
A label-only rerun does not invalidate an earlier pass on the same commit.
See the [required check design][release-decision-check].

### Publish and clean up prereleases

Use a separate PR job for prereleases and cleanup. Keep it separate from the stable publisher.
Use trusted base-repository code and run the write-enabled job only for same-repository pull requests.
For an open PR, only a valid decision with `release:prerelease` can publish. Edits to the PR description do not require another prerelease.
Handle `closed` for cleanup even when there is no release decision.

```yaml
name: Prerelease and cleanup

on:
  pull_request:
    branches:
      - main
    types:
      - closed
      - opened
      - reopened
      - synchronize
      - labeled
      - unlabeled

concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.base.ref }}
  cancel-in-progress: false

permissions: {}

jobs:
  Release-GHRepository:
    if: >-
      ${{ github.event.pull_request.head.repo.full_name == github.repository
      && (github.event.action == 'closed' || contains(github.event.pull_request.labels.*.name, 'release:prerelease')) }}
    runs-on: ubuntu-24.04
    permissions:
      contents: write # Create releases and tags
      pull-requests: write # Manage release labels and comment on pull requests
    steps:
      - name: Checkout code
        uses: actions/checkout@9c091bb21b7c1c1d1991bb908d89e4e9dddfe3e0 # v7.0.0
        with:
          ref: ${{ github.event.pull_request.base.sha }}
          persist-credentials: false

      - name: Release repository
        uses: PSModule/Release-GHRepository@<released-commit-sha>
```

If a fork contribution needs publication, follow [Prerelease a fork contribution][fork-prerelease].

## Inputs

`SettingsFilePath` selects the settings file. For inputs that are also settings, a file value overrides the default.
A nonempty input overrides the file value, even if the input equals the default. For Boolean settings, `false` overrides the file value.
If you omit an input or supply `null` or an empty string, the action keeps the file value.

| Name | Description | Effective default | Required |
| --- | --- | --- | --- |
| `Mode` | Use `calculate` for a read-only version or `publish` to create the release. | `publish` | false |
| `PullRequest` | Select a pull request as `OWNER/REPO#NUMBER` for a branch push. Publish must run in the target repository. | `''` | false |
| `ReleasePlan` | Use the unchanged plan from Calculate in the same workflow run. Omit it to calculate the version during Publish. | `''` | false |
| `AutoCleanup` | Delete prereleases after the pull request closes. | `true` | false |
| `SettingsFilePath` | Select the repository settings file before startup. | `.github\auto-release.yml` | false |
| `DefaultBump` | Select the bump when no bump or skip label exists. Accepts exactly `none`, `patch`, `minor`, or `major` with case-sensitive matching. | `none` | false |
| `CreateMajorTag` | Create or update the floating major tag after a stable release. | `true` | false |
| `CreateMinorTag` | Create or update the floating minor tag after a stable release. | `true` | false |
| `DatePrereleaseFormat` | Append a [.NET date and time format](https://learn.microsoft.com/en-us/dotnet/standard/base-types/standard-date-and-time-format-strings) to prerelease versions. | `''` | false |
| `IncrementalPrerelease` | Enable prerelease numbering. When false, replace a release at the same prerelease tag. A supplied `ReleasePlan` cannot move that tag to a different commit. | `true` | false |
| `UsePRTitleAsReleaseName` | Use the pull-request title as the GitHub Release name. | `false` | false |
| `UsePRBodyAsReleaseNotes` | Use the pull-request body as release notes. | `true` | false |
| `UsePRTitleAsNotesHeading` | Add the pull-request title and number as the release-notes heading. | `true` | false |
| `VersionPrefix` | Prefix the version number. | `v` | false |
| `WhatIf` | Log release and label changes without mutating repository state. | `false` | false |
| `Debug` | Enable GitHub-Script debug output. | `false` | false |
| `Verbose` | Enable GitHub-Script verbose output. | `false` | false |
| `Version` | Select the GitHub module dependency by exact version or NuGet version range. | `''` (latest) | false |
| `Prerelease` | Allow a prerelease version of the GitHub module dependency. This does not select a repository prerelease. | `false` | false |
| `WorkingDirectory` | Set the execution directory before GitHub-Script starts. Relative values use `github.workspace`. | `github.workspace` | false |

Use `release:prerelease` to publish a repository prerelease. The `Prerelease` input only controls the GitHub module version.

### Settings file path

Omit `SettingsFilePath` to select `.github\auto-release.yml`. To select a different file, supply its path.
Use a file system path. It can contain spaces or brackets.
Do not supply an empty path, a path that contains only whitespace, or a directory.
If the file does not exist, the action uses the defaults and nonempty inputs.

File selection and execution follow this order:

1. The action starts from `github.workspace` unless you supply a nonempty `WorkingDirectory` input. It resolves a relative `WorkingDirectory` from `github.workspace`.
2. The action resolves a relative `SettingsFilePath` from that directory. It uses an absolute path as supplied.
3. The action reads the file once. If the file specifies a relative `WorkingDirectory`, the action resolves it from `github.workspace`, not from the file's directory.
4. The action applies the defaults from `action.yml`, then the file values, then nonempty inputs. It runs in the resulting `WorkingDirectory` without selecting another settings file.

Use the input names in the table as YAML keys, except `SettingsFilePath` and `ReleasePlan`.
The file must contain a YAML mapping.
The action checks the defaults, the file values, and all nonempty inputs before GitHub-Script starts.
It rejects unknown keys, null file values, and invalid values, even if a later input would override them.
Each specified working directory must exist.

For Boolean settings, use `true` or `false`. You can also use these words as strings in any letter case. Do not add spaces.
The action accepts text values as written. Use a value from the table for `DefaultBump`.

The action reports whether a label, a workflow input, or the settings file supplies the bump.
For example, if the file sets `DefaultBump: major`, omit the input to use `major`. Set the input to `patch` to use `patch`.
Set the input to `none` to require one bump label or `release:skip` even if the file sets a default bump.

To remove the prefix or date suffix, set `VersionPrefix: ''` or `DatePrereleaseFormat: ''` in the file.
To use the latest version of the GitHub module, set `Version: ''` in the file.

```yaml
DatePrereleaseFormat: 'yyyyMMddHHmm'
DefaultBump: patch
IncrementalPrerelease: false
VersionPrefix: ''
Debug: false
Verbose: true
Version: '[0.43.0, 1.0.0)'
Prerelease: false
WorkingDirectory: '.'
```

To use a minor bump and turn off cleanup for one run:

```yaml
with:
  DefaultBump: minor
  AutoCleanup: false
```

To use a custom settings file and run without changing the repository:

```yaml
with:
  SettingsFilePath: .github\repository-release.settings.yml
  WhatIf: true
```

## Outputs

These outputs are available only in Calculate mode. For example, read `steps.calculate.outputs.ReleaseVersion` after the step above.

| Name | Description |
| --- | --- |
| `Decision` | `release` if the version is valid. `skip` for a valid `release:skip` decision or a direct push without a matching merged pull request. |
| `BumpSource` | The release label or settings layer that supplied the decision. |
| `ReleaseVersion` | The calculated SemVer string without `VersionPrefix`. Empty for `skip`. |
| `ReleasePlan` | The source-bound handoff to Publish. Empty for `skip`. |
| `CalculatedAt` | The ISO 8601 UTC instant used to calculate a date-dependent prerelease. Empty for other results. |

`Version` remains the GitHub module dependency input. It does not accept the calculated release version.

## Upgrade the action

Use the [MSX consumer upgrade procedure][consumer-upgrades] to plan the upgrade.
Read the [release notes][release-notes] for each applicable release after the one your workflow uses, through the target release.
Apply only the changes that affect your repository. Update the action pin and make those changes in the same pull request.

If your workflow relies on an automatic patch bump, set `DefaultBump: patch` in the settings file or action inputs.

## Contributing

Follow the [MSX coding standards](https://msxorg.github.io/docs/Coding-Standards/) and [contribution workflow](https://msxorg.github.io/docs/Ways-of-Working/Contribution-Workflow/).

Run the local tests with PowerShell 7, Pester 6.1.0, powershell-yaml 0.4.12, PSSemVer 1.1.10, and the GitHub module.
The tests do not need GitHub credentials.

```powershell
Import-Module -Name Pester -RequiredVersion 6.1.0
Invoke-Pester -Path .\tests
```

The tests run the settings and version code. They simulate GitHub responses and prevent repository writes.
The caller job runs the composite action with `WhatIf: true`. These checks do not verify live publication or concurrent release runs.

[automation-labels]: https://msx.no/docs/Ways-of-Working/Automation-Labels/#namespacing
[release-decision-check]: https://msx.no/docs/Capabilities/release-management/design/#required-pre-merge-decision-check
[fork-prerelease]: https://msx.no/docs/Capabilities/release-management/design/#prerelease-a-fork-contribution
[consumer-upgrades]: https://msx.no/docs/Ways-of-Working/Consumer-Upgrades/
[release-notes]: https://github.com/PSModule/Release-GHRepository/releases
