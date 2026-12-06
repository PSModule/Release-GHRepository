#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.1.0'; MaximumVersion = '6.*' }

BeforeAll {
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $root -ChildPath '.github' -AdditionalChildPath 'scripts', 'ReleaseFixture.psm1') -Force
    $script:base = 'a' * 40
    $script:candidate = 'b' * 40
    $script:tested = 'c' * 40
    $script:originalOutput = $env:GITHUB_OUTPUT
}

AfterAll {
    $env:GITHUB_OUTPUT = $script:originalOutput
}

Describe 'The hosted fixture lifecycle' {
    BeforeEach {
        $script:folder = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $env:GITHUB_OUTPUT = Join-Path -Path $TestDrive -ChildPath 'output'
        $state = @{ head = $script:base; events = [System.Collections.Generic.List[string]]::new() }
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureRuntimeContext {
            @{ run = '100'; attempt = '1'; artifact = 'release-fixture-evidence-100-1' }
        }
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureRuntimeInit { $script:base }
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureMain { $state.head }
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureCleanupInventory { $state.events.Add('Inventory') }
        Mock -ModuleName ReleaseFixture -CommandName Assert-ReleaseFixtureCleanupIdle {}
        Mock -ModuleName ReleaseFixture -CommandName Wait-ReleaseFixtureIdle {}
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureRequest {
            if ($Path -like '*/labels/*') { return @{ name = [uri]::UnescapeDataString(($Path -split '/')[-1]) } }
            if ($Path -like '*/check-runs?per_page=1') { return @{ check_runs = @() } }
            if ($Path -like '*/actions/artifacts/*') {
                return @{ id = 24; name = 'release-fixture-evidence-100-1'; expired = $false; workflow_run = @{ id = 100 } }
            }
            throw "Unexpected request: $Method $Path"
        }
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureLegacyScenario {
            throw 'A test case started unexpectedly.'
        }
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureCleanup {
            if ($Apply) { $state.events.Add('Delete verified release/tag pairs') }
            @{ main = $script:tested; remove = @(@{ releaseId = 123 }) }
        }
        Mock -ModuleName ReleaseFixture -CommandName Reset-ReleaseFixtureRuntime {
            $state.events.Add("Reset $ExpectedHead to $Init")
            $state.head = $Init
        }
    }

    It 'does not try to overwrite a dirty starting runtime' {
        $state.head = $script:tested
        { Invoke-ReleaseFixtureLifecycle -Stage Legacy -Candidate $script:candidate -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*runtime*init*'
        Should -Invoke -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureLegacyScenario -Times 0 -Exactly
        Should -Invoke -ModuleName ReleaseFixture -CommandName Reset-ReleaseFixtureRuntime -Times 0 -Exactly
        Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath 'batch.json') | Should -BeFalse
    }

    It 'runs the two case matrices in order from the verified predecessors with distinct IDs' {
        $mockCase = {
            if ($ExpectedMain -cne $state.head -or -not $Runtime) { throw "Case $CaseId did not use the verified runtime head." }
            $state.events.Add($Scenario)
            $number = $state.events.Count + 100
            $source = '{0:x40}' -f $number
            $closedOnly = $Scenario -cin 'legacy-prerelease', 'missing-decision'
            $case = @{
                number    = $number
                scenario  = $Scenario
                source    = $source
                event     = if ($Scenario -clike 'legacy-*' -or $closedOnly) { 'pull_request' } else { 'push' }
                activity  = if (-not $closedOnly) { 'closed' }
                candidate = if ($Scenario -clike 'legacy-*') { '750abed0ecab02394554b610dc3aa191e75e3248' } else { $Candidate }
            }
            if (-not $closedOnly) { $state.head = $source }
            $report = @{ tag = $null }
            if ($Scenario -clike 'legacy-*') { return @{ case = $case; report = $report } }
            @{ case = $case; merged = $null; openReport = $report; pushReport = $null }
        }
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureLegacyScenario -MockWith $mockCase
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureRun -MockWith $mockCase

        Invoke-ReleaseFixtureLifecycle -Stage Legacy -Candidate $script:candidate -Directory $folder -Confirm:$false
        Invoke-ReleaseFixtureLifecycle -Stage Candidate -Directory $folder -Confirm:$false

        $state.events.ToArray() | Should -Be @(
            'Inventory', 'legacy-no-release', 'legacy-auto-off', 'legacy-patch', 'legacy-minor', 'legacy-auto-on',
            'legacy-settings', 'legacy-major', 'legacy-prerelease', 'one-step', 'configured-default', 'missing-decision',
            'staged', 'preview', 'skip', 'ci-failure'
        )
        $batch = Get-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'batch.json') -Raw | ConvertFrom-Json -AsHashtable
        $batch.cases.Count | Should -Be 15
        $batch.main | Should -BeExactly $state.head
        $recorded = @(Get-ChildItem -LiteralPath $folder -Filter '100-*.json' | ForEach-Object { $_.BaseName })
        $recorded | Should -Be @(101..115 | ForEach-Object { "100-$_" })
    }

    Context 'After validated cases' {
        BeforeEach {
            $state.head = $script:tested
            $null = New-Item -Path $folder -ItemType Directory
            $batch = @{
                main = $script:tested; init = $script:base; candidate = $script:candidate; run = '100'; attempt = '1'; cases = @()
            }
            $batch | ConvertTo-Json | Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'batch.json')
            @{ main = $script:tested; remove = @(@{ releaseId = 123 }) } | ConvertTo-Json |
                Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'plan.json')
        }

        It 'deletes the verified inventory before resetting the exact tested head and verifies the restored baseline' {
            Invoke-ReleaseFixtureLifecycle -Stage Cleanup -Directory $folder -ArtifactId '24' -Confirm:$false
            $state.events.ToArray() | Should -Be @(
                'Delete verified release/tag pairs', 'Inventory', "Reset $script:tested to $script:base", 'Inventory'
            )
        }

        It 'does not write when the retained evidence artifact does not belong to this run' {
            Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureRequest {
                @{ id = 24; name = 'release-fixture-evidence-100-1'; expired = $false; workflow_run = @{ id = 101 } }
            }
            { Invoke-ReleaseFixtureLifecycle -Stage Cleanup -Directory $folder -ArtifactId '24' -Confirm:$false } |
                Should -Throw -ExpectedMessage '*evidence artifact*'
            $state.events.Count | Should -Be 0
        }

        It 'never resets after the verified release/tag cleanup fails' {
            Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureCleanup { throw 'Inventory drifted.' }
            { Invoke-ReleaseFixtureLifecycle -Stage Cleanup -Directory $folder -ArtifactId '24' -Confirm:$false } |
                Should -Throw -ExpectedMessage '*Inventory drifted*'
            $state.events.Count | Should -Be 0
        }
    }
}

Describe 'The exact Git ref restore' {
    BeforeEach {
        $PSNativeCommandUseErrorActionPreference = $true
        $source = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $script:remote = "$source-remote"
        git init --quiet --initial-branch=main $source
        git -C $source -c user.name=Test -c user.email=test@example.invalid commit --quiet --allow-empty -m 'Init'
        $script:init = git -C $source rev-parse HEAD
        git -C $source branch release-fixture-init
        git -C $source switch --quiet -c release-fixture-runtime
        git -C $source -c user.name=Test -c user.email=test@example.invalid commit --quiet --allow-empty -m 'Test case'
        $script:head = git -C $source rev-parse HEAD
        git clone --quiet --bare $source "$remote.git"
    }

    It 'moves only the runtime ref, and does not move it when the expected SHA is stale' {
        InModuleScope ReleaseFixture -Parameters @{ Remote = $remote; Init = $init; Head = $head } {
            param($Remote, $Init, $Head)

            $url = $script:fixtureUrl
            $token = $env:GH_TOKEN
            try {
                $script:fixtureUrl = $Remote
                $env:GH_TOKEN = 'local-git-test'
                $params = @{ Init = $Init; Confirm = $false }
                { Reset-ReleaseFixtureRuntime @params -ExpectedHead ('d' * 40) } | Should -Throw
                (git "--git-dir=$Remote.git" rev-parse refs/heads/release-fixture-runtime) | Should -BeExactly $Head
                Reset-ReleaseFixtureRuntime @params -ExpectedHead $Head
            } finally {
                $script:fixtureUrl = $url
                $env:GH_TOKEN = $token
            }
        }
        (git "--git-dir=$remote.git" rev-parse refs/heads/release-fixture-runtime) | Should -BeExactly $init
        (git "--git-dir=$remote.git" rev-parse refs/heads/main) | Should -BeExactly $init
        (git "--git-dir=$remote.git" rev-parse refs/heads/release-fixture-init) | Should -BeExactly $init
    }
}
