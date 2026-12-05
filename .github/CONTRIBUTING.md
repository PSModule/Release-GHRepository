# Contributing to Release-GHRepository

Follow the [shared PSModule contribution guide](https://github.com/PSModule/.github/blob/main/.github/CONTRIBUTING.md)
and the [MSX contribution workflow](https://msx.no/docs/Ways-of-Working/Contribution-Workflow/).
Use the [MSX pull request format](https://msx.no/docs/Ways-of-Working/PR-Format/#complete-description-example).

## Repository automation

Use PowerShell 7.4 or later (`pwsh`) for repository-owned automation and glue code. This includes local scripts,
fixture tests, and GitHub Actions `run` steps. Set `shell: pwsh` on the step or in the job or workflow defaults.
Keep workflow declarations in YAML. PowerShell can call command-line tools such as `git`, `gh`, and `yq`.

Follow the [MSX PowerShell coding standard](https://msx.no/docs/Coding-Standards/PowerShell/)
and the [MSX GitHub Actions coding standard](https://msx.no/docs/Coding-Standards/GitHub-Actions/).

## Fixture tests

Use Pester 6 and put `yq` on `PATH`. From the repository root, run `Invoke-Pester -Path .\tests`.
The fixture driver tests do not need credentials. For live checks, follow the [fixture test guide](../docs/Fixture-Test.md).
