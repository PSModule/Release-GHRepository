BeforeAll {
    Import-Module (Join-Path $PSScriptRoot 'LegacyAction.psm1') -Force
    Import-Module GitHub, PSSemVer, powershell-yaml

    $script:actionPath = $env:LEGACY_ACTION_PATH
    if (-not $actionPath -or -not (Test-Path -LiteralPath (Join-Path $actionPath 'src/main.ps1'))) {
        throw 'Set LEGACY_ACTION_PATH to a checkout of PSModule/Release-GHRepository at the pinned SHA.'
    }
    $script:pinned = '750abed0ecab02394554b610dc3aa191e75e3248'
    $head = git -C $actionPath rev-parse HEAD
    if ($head -cne $pinned) { throw "The action checkout is at [$head], not the pinned [$pinned]." }

    # The inputs the legacy publishing job sets. Everything else keeps the action default.
    $script:legacyInputs = @{
        AutoPatching = 'false'; AutoCleanup = 'false'; CreateMajorTag = 'false'; CreateMinorTag = 'false'
        PatchLabels = 'release:patch'
    }
    $script:push = 'git push origin --tags --force'
}

Describe 'Pinned v2.0.3 baseline with the legacy inputs' {
    It 'publishes the first stable release from an empty inventory (simulated writes)' {
        $result = Invoke-LegacyAction -ActionPath $actionPath -Inputs $legacyInputs `
            -PullRequest (New-LegacyPullRequest -Label 'release:patch')

        $result.Writes | Should -HaveCount 2
        $result.Writes[0] | Should -BeLike 'gh release create v0.0.1 --title v0.0.1 --notes *'
        $result.Writes[1] | Should -BeExactly $push
    }

    It 'bumps the patch of the latest stable release' {
        $latest = @{ tagName = 'v1.2.3'; isLatest = $true; isDraft = $false; isPrerelease = $false; name = 'v1.2.3' }
        $result = Invoke-LegacyAction -ActionPath $actionPath -Inputs $legacyInputs -Releases @($latest) `
            -PullRequest (New-LegacyPullRequest -Label 'release:patch')

        $result.Writes[0] | Should -BeLike 'gh release create v1.2.4 *'
        $result.Writes | Should -HaveCount 2
    }

    It 'previews without any write when WhatIf is on' {
        $result = Invoke-LegacyAction -ActionPath $actionPath -Inputs ($legacyInputs + @{ WhatIf = 'true' }) `
            -PullRequest (New-LegacyPullRequest -Label 'release:patch')

        $result.Writes | Should -BeNullOrEmpty
        $result.Output | Should -Match 'WhatIf: git push origin --tags --force'
    }

    # The action's "Skipping release creation" path runs inside LogGroup, so its return leaves only
    # that block. The script goes on and releases the unchanged version. Candidate requires a decision.
    It 'does not skip without a decision: it releases the unchanged version (v0.0.0 on an empty inventory)' {
        $result = Invoke-LegacyAction -ActionPath $actionPath -Inputs $legacyInputs -PullRequest (New-LegacyPullRequest)

        $result.Output | Should -Match 'Skipping release creation, exiting\.'
        $result.Writes[0] | Should -BeLike 'gh release create v0.0.0 *'
    }

    It 'tries to recreate the latest release without a decision, which gh rejects in a real run' {
        $latest = @{ tagName = 'v1.2.3'; isLatest = $true; isDraft = $false; isPrerelease = $false; name = 'v1.2.3' }
        $result = Invoke-LegacyAction -ActionPath $actionPath -Inputs $legacyInputs -Releases @($latest) `
            -PullRequest (New-LegacyPullRequest -Label 'release:skip')

        $result.Writes[0] | Should -BeLike 'gh release create v1.2.3 *'
    }
    It 'skips with its own NoRelease ignore label' {
        $result = Invoke-LegacyAction -ActionPath $actionPath -Inputs $legacyInputs `
            -PullRequest (New-LegacyPullRequest -Label 'release:patch', 'NoRelease')

        $result.Writes | Should -BeNullOrEmpty
        $result.Output | Should -Match 'Ignoring release creation\.'
    }

    It 'lets an unnamespaced bump label override the explicit patch label' {
        $result = Invoke-LegacyAction -ActionPath $actionPath -Inputs $legacyInputs `
            -PullRequest (New-LegacyPullRequest -Label 'release:patch', 'major')

        $result.Writes[0] | Should -BeLike 'gh release create v1.0.0 *'
    }

    It 'writes nothing for an unmerged pull request or another base' {
        foreach ($pr in (New-LegacyPullRequest -Label 'release:patch' -Merged $false),
            (New-LegacyPullRequest -Label 'release:patch' -Base 'dev')) {
            (Invoke-LegacyAction -ActionPath $actionPath -Inputs $legacyInputs -PullRequest $pr).Writes |
                Should -BeNullOrEmpty
        }
    }
}

Describe 'Pinned v2.0.3 defaults that the legacy inputs turn off' {
    It 'patches without a decision label when auto-patching is on (the default)' {
        $result = Invoke-LegacyAction -ActionPath $actionPath -PullRequest (New-LegacyPullRequest)

        $result.Writes[0] | Should -BeLike 'gh release create v0.0.1 *'
    }

    It 'treats release:skip as no decision, so auto-patching still releases' {
        $result = Invoke-LegacyAction -ActionPath $actionPath -PullRequest (New-LegacyPullRequest -Label 'release:skip')

        $result.Writes[0] | Should -BeLike 'gh release create v0.0.1 *'
    }

    It 'moves the major and minor alias tags with git when they are on' {
        $result = Invoke-LegacyAction -ActionPath $actionPath -PullRequest (New-LegacyPullRequest)

        $result.Writes | Should -Contain 'git tag -f v0 main'
        $result.Writes | Should -Contain 'git tag -f v0.0 main'
    }
}

Describe 'Pinned v2.0.3 configuration file' {
    It 'overrides the workflow inputs when the file is present' {
        $file = Join-Path $TestDrive 'auto-release.yml'
        Set-Content -LiteralPath $file -Value 'AutoPatching: true'
        $result = Invoke-LegacyAction -ActionPath $actionPath -PullRequest (New-LegacyPullRequest) `
            -Inputs ($legacyInputs + @{ ConfigurationFile = $file })

        $result.Writes[0] | Should -BeLike 'gh release create v0.0.1 *'
    }
}
