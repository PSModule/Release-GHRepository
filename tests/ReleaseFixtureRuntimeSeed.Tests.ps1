#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.1.0'; MaximumVersion = '6.*' }

BeforeAll {
    $root = Split-Path -Path $PSScriptRoot -Parent
    . (Join-Path -Path $root -ChildPath '.github' -AdditionalChildPath 'scripts', 'ReleaseFixture.RuntimeSeed.ps1')

    $script:identity = @{ RepositoryId = 4890010023L; BotId = 4567003218L; BotLogin = 'release-fixture-suite[bot]' }
    $script:repository = 'PSModule/Release-GHRepository-Test-Runtime'
    $script:pin = '750abed0ecab02394554b610dc3aa191e75e3248'
    $eventModule = Join-Path -Path $root -ChildPath 'fixtures' -AdditionalChildPath 'release-fixture', 'seed', 'tests', 'FixtureEvent.psm1'
    $script:hasFixtureEvent = Test-Path -LiteralPath $eventModule -PathType Leaf
    $script:files = Get-ReleaseFixtureRuntimeFiles @identity
    $script:installed = Join-Path -Path $PSScriptRoot -ChildPath ".runtime-seed-$([guid]::NewGuid().ToString('N'))"
    foreach ($entry in $files.GetEnumerator()) {
        $path = Join-Path -Path $installed -ChildPath $entry.Key
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        [IO.File]::WriteAllBytes($path, $entry.Value)
    }
    Import-Module -Name (Join-Path -Path $installed -ChildPath 'tests' -AdditionalChildPath 'LegacyCase.psm1') -Force
}

AfterAll {
    if ($installed) {
        $moduleDirectory = Join-Path -Path $installed -ChildPath 'tests'
        Get-Module | Where-Object ModuleBase -CEQ $moduleDirectory | Remove-Module
        Remove-Item -LiteralPath $installed -Recurse -Force
    }
}

Describe 'Release fixture runtime files' {
    It 'provides the installable published-action suite, without the infrastructure README or candidate code' {
        $files.GetType() | Should -Be ([System.Collections.Generic.Dictionary[string, byte[]]])
        $expected = @(
            '.github/workflows/Legacy-Release-Test.yml'
            '.github/workflows/Release-Test.yml'
            'tests/FixtureContract.json'
            'tests/Invoke-LegacyFixture.ps1'
            'tests/LegacyCase.psm1'
            'tests/LegacyCase.Tests.ps1'
            'tests/ReleaseInventory.psm1'
            'tests/ReleaseInventory.Tests.ps1'
            'tests/Select-ReleaseFixtureCase.ps1'
            'tests/config/legacy-auto-release.yml'
        )
        if ($hasFixtureEvent) {
            $expected += 'tests/FixtureEvent.psm1'
        }
        ($files.Keys | Sort-Object -CaseSensitive) | Should -BeExactly ($expected | Sort-Object -CaseSensitive)
        $files.ContainsKey('.github/workflows/release-test.yml') | Should -BeFalse
    }

    It 'produces the same bytes each time for the same repository and App identity' {
        $second = Get-ReleaseFixtureRuntimeFiles @identity

        foreach ($path in $files.Keys) {
            [Convert]::ToBase64String($second[$path]) | Should -BeExactly ([Convert]::ToBase64String($files[$path]))
        }
    }

    It 'rejects fixture identities that are invalid or unsafe to put in a workflow' {
        {
            Get-ReleaseFixtureRuntimeFiles -RepositoryId 0 -BotId $identity.BotId -BotLogin $identity.BotLogin
        } | Should -Throw
        {
            Get-ReleaseFixtureRuntimeFiles -RepositoryId $identity.RepositoryId -BotId -1 -BotLogin $identity.BotLogin
        } | Should -Throw
        {
            Get-ReleaseFixtureRuntimeFiles -RepositoryId $identity.RepositoryId -BotId $identity.BotId -BotLogin "not'a-bot[bot]"
        } | Should -Throw
    }
}

Describe 'The installed legacy case helper' {
    BeforeEach {
        $repo = @{ id = $identity.RepositoryId; full_name = $repository }
        $head = 'b' * 40
        $base = 'a' * 40
        $caseJson = '{"scenario":"legacy-prerelease","candidate":"' + $pin + '"}'
        $script:caseArguments = @{
            Repository   = $repository
            RepositoryId = $identity.RepositoryId
            EventPayload = @{
                action       = 'labeled'
                label        = @{ name = 'prerelease' }
                repository   = @{ default_branch = 'main' }
                pull_request = @{
                    number = 3
                    state  = 'open'
                    merged = $false
                    user   = @{ id = $identity.BotId; login = $identity.BotLogin }
                    base   = @{ ref = 'main'; sha = $base; repo = $repo }
                    head   = @{ ref = 'release-fixture/123-1'; sha = $head; repo = $repo }
                    labels = @(@{ name = 'prerelease' })
                }
            }
            Commit       = @{ sha = $head; parents = @(@{ sha = $base }) }
            CommitFiles  = @(@{ filename = 'tests/cases/123-1.json'; status = 'added' })
            HeadCase     = $caseJson
            SourceCase   = $caseJson
        }
    }

    It 'selects the configured App case at the exact pull request head' {
        $case = Get-LegacyFixtureCase @caseArguments

        $case.Id | Should -BeExactly '123-1'
        $case.Source | Should -BeExactly ('b' * 40)
        $case.Scenario | Should -BeExactly 'legacy-prerelease'
    }

    It 'rejects the historical fixture App even on the new runtime repository' {
        $caseArguments.EventPayload.pull_request.user = @{ id = 314722336; login = 'psmodule-s-shelly[bot]' }

        { Get-LegacyFixtureCase @caseArguments } | Should -Throw -ExpectedMessage '*fixture App*'
    }
}

Describe 'The installed pre-merge case selector' {
    BeforeEach {
        $base = git rev-parse HEAD
        $head = 'b' * 40
        $casePath = 'tests/cases/123-1.json'
        $repo = @{ id = $identity.RepositoryId; full_name = $repository; default_branch = 'main' }
        $actor = @{ id = $identity.BotId; login = $identity.BotLogin; type = 'Bot' }
        $script:requestPayload = @{
            repository   = $repo
            sender       = $actor
            pull_request = @{
                number = 3
                state  = 'open'
                merged = $false
                user   = $actor
                base   = @{ ref = 'main'; sha = $base; repo = $repo }
                head   = @{ ref = 'release-fixture/123-1'; sha = $head; repo = $repo }
            }
        }
        $commit = @{
            sha     = $head
            parents = @(@{ sha = $base })
            files   = @(@{ filename = $casePath; status = 'added' })
        }
        $eventFile = Join-Path -Path $installed -ChildPath 'event.json'
        $outputFile = Join-Path -Path $installed -ChildPath 'output'
        $script:selector = Join-Path -Path $installed -ChildPath 'tests' -AdditionalChildPath 'Select-ReleaseFixtureCase.ps1'
        $environment = @{
            GITHUB_REPOSITORY    = $repository
            GITHUB_REPOSITORY_ID = [string] $identity.RepositoryId
            GITHUB_EVENT_NAME    = 'pull_request'
            GITHUB_EVENT_PATH    = $eventFile
            GITHUB_OUTPUT        = $outputFile
        }
        $original = @{}
        foreach ($name in $environment.Keys) {
            $original[$name] = [Environment]::GetEnvironmentVariable($name)
            [Environment]::SetEnvironmentVariable($name, $environment[$name])
        }

        # Only the GitHub reads are simulated so the selector can run without fixture credentials.
        function gh {
            <#
                .SYNOPSIS
                Return the simulated GitHub reads for the test case.
            #>
            switch -CaseSensitive ($args[-1]) {
                "repos/$repository/commits/$head" { ConvertTo-Json -InputObject $commit -Depth 4 -Compress }
                "repos/$repository/contents/${casePath}?ref=$head" { '{"scenario":"one-step","candidate":"' + $pin + '"}' }
                "repos/$repository/tags?per_page=100" { '[[]]' }
                "repos/$repository/releases?per_page=100" { '[[]]' }
                default { throw "Unexpected GitHub request: $args" }
            }
        }
    }

    AfterEach {
        foreach ($name in $original.Keys) {
            [Environment]::SetEnvironmentVariable($name, $original[$name])
        }
        if (Test-Path -LiteralPath $outputFile) {
            Remove-Item -LiteralPath $outputFile -Force
        }
    }

    It 'records the exact <Activity> head and its inventory' -ForEach @(
        @{ Activity = 'opened' }
        @{ Activity = 'labeled' }
    ) {
        $requestPayload.action = $Activity
        ConvertTo-Json -InputObject $requestPayload -Depth 6 | Set-Content -LiteralPath $eventFile

        & $selector

        $output = Get-Content -LiteralPath $outputFile
        $output[0] | Should -BeExactly 'caseId=123-1'
        $output[1] | Should -BeExactly "head=$head"
        $output[2] | Should -Match '^before=[A-F0-9]{64}$'
    }

    It 'rejects a head that changes more than the case file' {
        $requestPayload.action = 'opened'
        $commit.files += @{ filename = 'README.md'; status = 'modified' }
        ConvertTo-Json -InputObject $requestPayload -Depth 6 | Set-Content -LiteralPath $eventFile

        { & $selector } | Should -Throw -ExpectedMessage '*add only*'
    }
}
