BeforeAll {
    Import-Module (Join-Path $PSScriptRoot 'ReleaseCase.psm1') -Force

    $script:caseRoot = $TestDrive
    $script:candidate = 'a' * 40
    $script:head = 'b' * 40
    $script:source = 'c' * 40
    $null = New-Item -ItemType Directory -Path (Join-Path $caseRoot 'cases')
    $script:descriptor = Join-Path -Path $caseRoot -ChildPath 'cases' -AdditionalChildPath '123-1.json'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'FixtureContract.json') -Destination $caseRoot
}

Describe 'Release fixture case selection' {
    BeforeEach {
        $script:pr = @{
            number           = 5
            user             = @{ id = 314722336; login = 'psmodule-s-shelly[bot]' }
            base             = @{ ref = 'main'; repo = @{ id = 1477027955 } }
            head             = @{ ref = 'release-fixture/123-1'; sha = $head; repo = @{ id = 1477027955 } }
            labels           = @(@{ name = 'release:patch' })
            merged_at        = '2026-11-29T12:00:00Z'
            merge_commit_sha = $source
        }
        @{ scenario = 'staged'; candidate = $candidate } | ConvertTo-Json | Set-Content -LiteralPath $descriptor
    }

    It 'selects the exact candidate and head for a labeled fixture pull request' {
        $case = Get-ReleaseFixtureCase -Path $caseRoot -EventName pull_request -Source $source -PullRequests @($pr)

        $case.Id | Should -BeExactly '123-1'
        $case.Candidate | Should -BeExactly $candidate
        $case.Scenario | Should -BeExactly 'staged'
        $case.Head | Should -BeExactly $head
        $case.PullRequest | Should -Be 5
    }

    It 'defers a pull request while it waits for its release label' {
        $pr.labels = @()
        Get-ReleaseFixtureCase -Path $caseRoot -EventName pull_request -Source $source -PullRequests @($pr) |
            Should -BeNullOrEmpty
    }

    It 'selects a label-free scenario on the opening event' {
        @{ scenario = 'missing-decision'; candidate = $candidate } | ConvertTo-Json | Set-Content -LiteralPath $descriptor
        $pr.labels = @(@{ name = 'documentation' })

        $case = Get-ReleaseFixtureCase -Path $caseRoot -EventName pull_request -Source $source -PullRequests @($pr)
        $case.Scenario | Should -BeExactly 'missing-decision'
    }

    It 'leaves the pinned <Scenario> case to the legacy lane' -ForEach @(
        @{ Scenario = 'one-step' }
        @{ Scenario = 'legacy-prerelease' }
    ) {
        @{ scenario = $Scenario; candidate = '750abed0ecab02394554b610dc3aa191e75e3248' } | ConvertTo-Json | Set-Content -LiteralPath $descriptor

        Get-ReleaseFixtureCase -Path $caseRoot -EventName pull_request -Source $source -PullRequests @($pr) |
            Should -BeNullOrEmpty
        $pr.labels = @(@{ name = 'release:patch' }, @{ name = 'major' })
        Get-ReleaseFixtureCase -Path $caseRoot -EventName push -Source $source -PullRequests @($pr) |
            Should -BeNullOrEmpty
    }

    It 'refuses a legacy-only scenario on a candidate SHA' {
        @{ scenario = 'legacy-patch'; candidate = $candidate } | ConvertTo-Json | Set-Content -LiteralPath $descriptor
        { Get-ReleaseFixtureCase -Path $caseRoot -EventName pull_request -Source $source -PullRequests @($pr) } |
            Should -Throw '*candidate scenario*'
    }

    It 'does not select a fixture case from a fork' {
        $pr.head.repo.id = 42
        Get-ReleaseFixtureCase -Path $caseRoot -EventName pull_request -Source $source -PullRequests @($pr) |
            Should -BeNullOrEmpty
    }

    It 'rejects a reserved case branch opened by someone other than Shelly' {
        $pr.user.id = 42
        { Get-ReleaseFixtureCase -Path $caseRoot -EventName pull_request -Source $source -PullRequests @($pr) } |
            Should -Throw '*Shelly*'
    }

    It 'rejects a candidate branch instead of a fixed SHA' {
        @{ scenario = 'staged'; candidate = 'main' } | ConvertTo-Json | Set-Content -LiteralPath $descriptor
        { Get-ReleaseFixtureCase -Path $caseRoot -EventName pull_request -Source $source -PullRequests @($pr) } |
            Should -Throw '*candidate SHA*'
    }

    It 'selects a case only at its exact squash commit' {
        $case = Get-ReleaseFixtureCase -Path $caseRoot -EventName push -Source $source -PullRequests @($pr)
        $case.PullRequest | Should -Be 5
        $case.Head | Should -BeExactly $head

        Get-ReleaseFixtureCase -Path $caseRoot -EventName push -Source ('d' * 40) -PullRequests @($pr) |
            Should -BeNullOrEmpty
    }

    It 'does not reuse a descriptor from main on a maintenance push' {
        $pr.head.ref = 'maintenance'
        Get-ReleaseFixtureCase -Path $caseRoot -EventName push -Source $source -PullRequests @($pr) |
            Should -BeNullOrEmpty
    }

    It 'rejects a squash commit whose case no longer has the required label' {
        $pr.labels = @(@{ name = 'release:minor' })
        { Get-ReleaseFixtureCase -Path $caseRoot -EventName push -Source $source -PullRequests @($pr) } |
            Should -Throw '*release:patch*'
    }
}
