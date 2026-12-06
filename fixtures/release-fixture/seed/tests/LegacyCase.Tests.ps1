BeforeAll {
    Import-Module (Join-Path $PSScriptRoot 'LegacyCase.psm1') -Force

    $script:repository = 'PSModule/Release-GHRepository-Test'
    $script:candidate = '750abed0ecab02394554b610dc3aa191e75e3248'
    $script:squash = 'c' * 40
    $script:workflow = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\.github\workflows\Legacy-Release-Test.yml') -Raw
}

Describe 'Legacy fixture case' {
    BeforeEach {
        $caseFile = "{`"scenario`":`"one-step`",`"candidate`":`"$candidate`"}"
        $script:arguments = @{
            Repository   = $repository
            RepositoryId = 1477027955
            EventPayload = @{
                action       = 'closed'
                repository   = @{ default_branch = 'main' }
                pull_request = @{
                    number           = 3
                    merged           = $true
                    user             = @{ id = 314722336; login = 'psmodule-s-shelly[bot]' }
                    base             = @{ ref = 'main'; repo = @{ id = 1477027955; full_name = $repository } }
                    head             = @{ ref = 'release-fixture/123-1'; sha = 'b' * 40; repo = @{ id = 1477027955; full_name = $repository } }
                    labels           = @(@{ name = 'release:patch' })
                    merge_commit_sha = $squash
                }
            }
            Commit       = @{
                sha     = $squash
                parents = @(@{ sha = 'a' * 40 })
                commit  = @{ verification = @{ verified = $true } }
            }
            CommitFiles  = @(@{ filename = 'tests/cases/123-1.json'; status = 'added' })
            HeadCase     = $caseFile
            SourceCase   = $caseFile
        }
    }

    It 'accepts the verified one-step squash on the <Branch> default branch' -ForEach @(
        @{ Branch = 'main' }
        @{ Branch = 'release-fixture-runtime' }
    ) {
        $arguments.EventPayload.repository.default_branch = $Branch
        $arguments.EventPayload.pull_request.base.ref = $Branch

        $case = Get-LegacyFixtureCase @arguments

        $case.Id | Should -BeExactly '123-1'
        $case.Source | Should -BeExactly $squash
        $case.Head | Should -BeExactly ('b' * 40)
        $case.Candidate | Should -BeExactly $candidate
        $case.Scenario | Should -BeExactly 'one-step'
    }

    It 'selects a labeled open prerelease at its exact one-file head on the <Branch> default branch' -ForEach @(
        @{ Branch = 'main' }
        @{ Branch = 'release-fixture-runtime' }
    ) {
        $arguments.EventPayload.repository.default_branch = $Branch
        $pull = $arguments.EventPayload.pull_request
        $pull.base.ref = $Branch
        $pull.merged = $false
        $pull.state = 'open'
        $pull.labels = @(@{ name = 'prerelease' })
        $pull.base.sha = 'a' * 40
        $pull.Remove('merge_commit_sha')
        $arguments.EventPayload.action = 'labeled'
        $arguments.EventPayload.label = @{ name = 'prerelease' }
        $arguments.Commit.sha = $pull.head.sha
        $caseFile = '{"scenario":"legacy-prerelease","candidate":"' + $candidate + '"}'
        $arguments.HeadCase = $caseFile
        $arguments.SourceCase = $caseFile

        $result = Get-LegacyFixtureCase @arguments

        $result.Scenario | Should -BeExactly 'legacy-prerelease'
        $result.Source | Should -BeExactly $pull.head.sha

        $arguments.Commit.parents[0].sha = 'e' * 40
        { Get-LegacyFixtureCase @arguments } | Should -Throw '*case base*'
        $arguments.Commit.parents[0].sha = $pull.base.sha
        $arguments.EventPayload.label.name = 'release:prerelease'
        { Get-LegacyFixtureCase @arguments } | Should -Throw '*prerelease*'
    }

    It 'rejects another repository or repository ID' {
        $arguments.Repository = 'PSModule/Release-GHRepository-Test-Legacy'
        { Get-LegacyFixtureCase @arguments } | Should -Throw '*Only*'
        $arguments.Repository = $repository
        $arguments.RepositoryId = 77
        { Get-LegacyFixtureCase @arguments } | Should -Throw '*Only*'
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'an unmerged pull request'; Change = { $arguments.EventPayload.pull_request.merged = $false } }
        @{ Name = 'a fork'; Change = { $arguments.EventPayload.pull_request.head.repo.id = 5 } }
        @{ Name = 'a head repo with another name'; Change = { $arguments.EventPayload.pull_request.head.repo.full_name = 'x/y' } }
        @{ Name = 'a nondefault runtime base'; Change = { $arguments.EventPayload.pull_request.base.ref = 'release-fixture-runtime' } }
        @{ Name = 'a historical main base'; Change = { $arguments.EventPayload.repository.default_branch = 'release-fixture-runtime' } }
        @{ Name = 'missing default branch metadata'; Change = { $arguments.EventPayload.repository.Remove('default_branch') } }
        @{ Name = 'an unsupported default branch'; Change = {
                $arguments.EventPayload.repository.default_branch = 'dev'
                $arguments.EventPayload.pull_request.base.ref = 'dev'
            }
        }
        @{ Name = 'another author'; Change = { $arguments.EventPayload.pull_request.user.id = 42 } }
        @{ Name = 'an ordinary branch'; Change = { $arguments.EventPayload.pull_request.head.ref = 'feature/x' } }
        @{ Name = 'a non-numeric run ID'; Change = { $arguments.EventPayload.pull_request.head.ref = 'release-fixture/abc-1' } }
        @{ Name = 'another release label'; Change = { $arguments.EventPayload.pull_request.labels = @(@{ name = 'release:minor' }) } }
        @{ Name = 'a second release label'; Change = { $arguments.EventPayload.pull_request.labels += @{ name = 'release:skip' } } }
        @{ Name = 'a legacy major label'; Change = { $arguments.EventPayload.pull_request.labels += @{ name = 'major' } } }
        @{ Name = 'a legacy feature label'; Change = { $arguments.EventPayload.pull_request.labels += @{ name = 'feature' } } }
        @{ Name = 'a legacy ignore label'; Change = { $arguments.EventPayload.pull_request.labels += @{ name = 'NoRelease' } } }
        @{ Name = 'an unrelated extra label'; Change = { $arguments.EventPayload.pull_request.labels += @{ name = 'documentation' } } }
        @{ Name = 'a missing label'; Change = { $arguments.EventPayload.pull_request.labels = @() } }
        @{ Name = 'an unverified squash'; Change = { $arguments.Commit.commit.verification.verified = $false } }
        @{ Name = 'a merge commit with two parents'; Change = { $arguments.Commit.parents += @{ sha = 'd' * 40 } } }
        @{ Name = 'a squash that is not the merge commit'; Change = { $arguments.Commit.sha = 'e' * 40 } }
        @{ Name = 'an extra changed file'; Change = { $arguments.CommitFiles += @{ filename = 'README.md'; status = 'modified' } } }
        @{ Name = 'a modified case file'; Change = { $arguments.CommitFiles[0].status = 'modified' } }
        @{ Name = 'a case file for another run'; Change = { $arguments.CommitFiles[0].filename = 'tests/cases/9-9.json' } }
        @{ Name = 'a case that changed after review'; Change = { $arguments.SourceCase = '{}' } }
        @{ Name = 'another scenario'; Change = {
                $other = '{"scenario":"staged","candidate":"' + $candidate + '"}'
                $arguments.HeadCase = $other; $arguments.SourceCase = $other
            }
        }
        @{ Name = 'another candidate'; Change = {
                $other = '{"scenario":"one-step","candidate":"' + ('f' * 40) + '"}'
                $arguments.HeadCase = $other; $arguments.SourceCase = $other
            }
        }
        @{ Name = 'an extra case property'; Change = {
                $other = '{"scenario":"one-step","candidate":"' + $candidate + '","x":1}'
                $arguments.HeadCase = $other; $arguments.SourceCase = $other
            }
        }
    ) {
        & $Change
        { Get-LegacyFixtureCase @arguments } | Should -Throw
    }
}

Describe 'Legacy case routing' {
    It 'owns only cases pinned to the published legacy action' {
        Test-LegacyCase -CaseJson "{`"scenario`":`"one-step`",`"candidate`":`"$candidate`"}" | Should -BeTrue
        Test-LegacyCase -CaseJson ('{"scenario":"one-step","candidate":"' + ('f' * 40) + '"}') | Should -BeFalse
        Test-LegacyCase -CaseJson 'not json' | Should -BeFalse
        Test-LegacyCase -CaseJson '[]' | Should -BeFalse
    }
}

Describe 'Legacy publication gate' {
    BeforeEach {
        $script:inventory = @{
            tags     = @(@{ name = 'v1.2.9'; sha = 'a' * 40 }, @{ name = 'v1.2.10'; sha = 'b' * 40 })
            releases = @(
                @{ tag = 'v1.2.9'; id = 1; draft = $false; prerelease = $false }
                @{ tag = 'v1.2.10'; id = 2; draft = $false; prerelease = $false }
            )
        }
    }

    It 'starts at v0.0.1 in an empty inventory' {
        Get-LegacyExpectedTag -MainSha $squash -Source $squash -Inventory @{ tags = @(); releases = @() } |
            Should -BeExactly 'v0.0.1'
    }

    It 'bumps the patch number of the latest release numerically' {
        Get-LegacyExpectedTag -MainSha $squash -Source $squash -Inventory $inventory -LatestTag 'v1.2.10' |
            Should -BeExactly 'v1.2.11'
    }

    It 'expects <Tag> for <Scenario> from the latest stable release' -ForEach @(
        @{ Scenario = 'legacy-patch'; Tag = 'v1.2.11' }
        @{ Scenario = 'legacy-minor'; Tag = 'v1.3.0' }
        @{ Scenario = 'legacy-major'; Tag = 'v2.0.0' }
        @{ Scenario = 'legacy-auto-on'; Tag = 'v1.2.11' }
        @{ Scenario = 'legacy-auto-off'; Tag = '' }
        @{ Scenario = 'legacy-no-release'; Tag = '' }
        @{ Scenario = 'legacy-settings'; Tag = 'v1.2.11' }
        @{ Scenario = 'legacy-prerelease'; Tag = 'v1.2.11-releasefixture1232.1' }
    ) {
        Get-LegacyExpectedTag -MainSha $squash -Source $squash -Inventory $inventory -LatestTag 'v1.2.10' `
            -Scenario $Scenario -CaseId '123-2' | Should -BeExactly $Tag
    }

    It 'never runs the no-auto-patch release attempt on an empty baseline' {
        {
            Get-LegacyExpectedTag -MainSha $squash -Source $squash -Inventory @{ tags = @(); releases = @() } -Scenario 'legacy-auto-off'
        } | Should -Throw '*existing stable release*'
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'a main that moved'; Change = { $script:main = 'd' * 40 } }
        @{ Name = 'a latest tag that is not stable'; Change = { $script:latest = 'v1.2.3-beta1' } }
        @{ Name = 'releases without a latest release'; Change = { $script:latest = '' } }
        @{ Name = 'an existing tag for the next version'; Change = { $inventory.tags += @{ name = 'v1.2.11'; sha = 'c' * 40 } } }
        @{ Name = 'an existing release for the next version'; Change = {
                $inventory.releases += @{ tag = 'v1.2.11'; id = 3; draft = $true; prerelease = $false }
            }
        }
    ) {
        $script:main = $squash
        $script:latest = 'v1.2.10'
        & $Change
        { Get-LegacyExpectedTag -MainSha $main -Source $squash -Inventory $inventory -LatestTag $latest } | Should -Throw
    }
}

Describe 'Legacy workflow contract' {
    It 'invokes the pinned published action with legacy inputs only' {
        $workflow | Should -Match 'uses: PSModule/Release-GHRepository@750abed0ecab02394554b610dc3aa191e75e3248'
        foreach ($setting in "AutoPatching: 'false'", "AutoCleanup: 'false'", "CreateMajorTag: 'false'",
            "CreateMinorTag: 'false'", 'PatchLabels: release:patch', "WhatIf: 'false'") {
            $workflow | Should -Match ([regex]::Escape($setting))
        }

        $workflow | Should -Not -Match '(?m)^\s+(Mode|ReleasePlan|DefaultBump):'
        (Join-Path $PSScriptRoot '..\.github\auto-release.yml') | Should -Not -Exist
    }

    It 'grants contents write only to the stable and prerelease publishing jobs' {
        ([regex]::Matches($workflow, 'contents: write')).Count | Should -Be 2
        $workflow | Should -Match '(?ms)^  Publish:.*?^      contents: write'
        $workflow | Should -Match '(?ms)^  Prerelease:.*?^      contents: write'
        $workflow | Should -Match '(?m)^permissions: \{\}'
    }

    It 'uses only the job token and never persists it outside the publishing job' {
        $workflow | Should -Not -Match 'secrets\.'
        ([regex]::Matches($workflow, 'persist-credentials: true')).Count | Should -Be 1
        $workflow | Should -Not -Match 'pull_request_target|workflow_dispatch|\bpush:'
    }

    It 'shares the candidate lane concurrency group and runs jobs only for legacy cases' {
        $workflow | Should -Match '(?m)^  group: Release-GHRepository-Test$'
        ([regex]::Matches($workflow, "needs\.Select\.outputs\.caseId != ''")).Count | Should -BeGreaterOrEqual 3
    }

    It 'guards on this repository and a merged Shelly case' {
        foreach ($guard in "github.repository == 'PSModule/Release-GHRepository-Test'",
            "github.repository_id == '1477027955'",
            "github.event.action == 'closed'", 'github.event.pull_request.merged == true',
            'head.repo.id == github.event.pull_request.base.repo.id', 'user.id == 314722336',
            "'psmodule-s-shelly[bot]'", "'release-fixture/'") {
            $workflow | Should -Match ([regex]::Escape($guard))
        }
    }
}

Describe 'Legacy duplicate-release log evidence' {
    BeforeEach {
        $script:attempt = @(
            '2026-12-05T00:53:56.5844696Z gh release create v1.2.10 --title v1.2.10 --notes # Test release fixture'
            '2026-12-05T00:53:56.5844700Z'
            '2026-12-05T00:53:56.5844710Z Synthetic case notes'
        ) -join "`n"
        $script:rejection = @(
            "2026-12-05T00:53:57.1000000Z HTTP 422: Validation Failed (https://api.github.com/repos/$repository/releases)"
            '2026-12-05T00:53:57.1000010Z Release.tag_name already exists'
        ) -join "`n"
    }

    It 'recognizes the duplicate rejection after the action tries the exact stable tag' {
        { Assert-LegacyDuplicateReleaseRejection -Tag 'v1.2.10' -Log "$attempt`n$rejection" } | Should -Not -Throw
    }

    It 'rejects <Name> instead of treating it as duplicate-release evidence' -ForEach @(
        @{ Name = 'an authentication error'; Change = { "$attempt`n2026-12-05T00:53:57.1000000Z HTTP 403: Forbidden" } }
        @{ Name = 'another validation error'; Change = { "$attempt`n$($rejection.Replace('already exists', 'is invalid'))" } }
        @{ Name = 'an attempt for another version'; Change = { "$($attempt.Replace('v1.2.10', 'v1.2.11'))`n$rejection" } }
        @{ Name = 'an earlier duplicate error'; Change = { "$rejection`n$attempt" } }
    ) {
        $log = & $Change
        { Assert-LegacyDuplicateReleaseRejection -Tag 'v1.2.10' -Log $log } | Should -Throw '*because the release tag already exists*'
    }
}
