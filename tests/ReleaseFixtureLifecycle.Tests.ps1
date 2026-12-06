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
            if ($Path -like '*/releases/latest') { return @{ id = 469899766; tag_name = 'v0.0.1' } }
            if ($Path -like '*/releases') { return @{ id = 469899766; tag_name = 'v0.0.1' } }
            if ($Path -like '*/compare/*') { return @{ status = 'ahead'; merge_base_commit = @{ sha = '85c5a611586dfaba8d646de475db82468b952048' } } }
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

    It 'runs the eight published cases without a candidate and plans cleanup for that batch' {
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureLegacyScenario {
            $state.events.Add($Scenario)
            $number = $state.events.Count + 100
            $source = '{0:x40}' -f $number
            $activity = if ($Scenario -ceq 'legacy-prerelease') { 'labeled' } else { 'closed' }
            if ($activity -ceq 'closed') { $state.head = $source }
            @{
                case   = @{
                    number = $number; candidate = '750abed0ecab02394554b610dc3aa191e75e3248'
                    scenario = $Scenario; source = $source; event = 'pull_request'; activity = $activity
                }
                report = @{ tag = $null }
            }
        }
        Invoke-ReleaseFixtureLifecycle -Stage Legacy -Directory $folder -Confirm:$false
        Invoke-ReleaseFixtureLifecycle -Stage Plan -Directory $folder -Confirm:$false
        $batch = Get-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'batch.json') -Raw | ConvertFrom-Json -AsHashtable
        $batch.candidate | Should -BeNullOrEmpty
        $batch.cases.Count | Should -Be 8
        $batch.main | Should -BeExactly $state.head
        $state.events.ToArray() | Should -Be @(
            'Inventory', 'legacy-no-release', 'legacy-auto-off', 'legacy-patch', 'legacy-minor', 'legacy-auto-on',
            'legacy-settings', 'legacy-major', 'legacy-prerelease'
        )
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
                main = $script:tested; init = $script:base; candidate = $script:candidate; run = '100'; attempt = '1'
                baseline = 'historical'; cases = @()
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

Describe 'Preparing the runtime from the deployed producer seed' {
    BeforeEach {
        $script:bootstrap = @{
            init = $null; runtime = $null; bodies = [System.Collections.Generic.List[object]]::new()
        }
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureRuntimeContext { @{ event = 'workflow_dispatch' } }
        Mock -ModuleName ReleaseFixture -CommandName Assert-ReleaseFixtureRepository {}
        Mock -ModuleName ReleaseFixture -CommandName Assert-ReleaseFixtureRuntimeProtection {}
        Mock -ModuleName ReleaseFixture -CommandName Assert-ReleaseFixtureCleanupIdle {}
        Mock -ModuleName ReleaseFixture -CommandName Wait-ReleaseFixtureIdle {}
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureStartBaseline { 'rollout' }
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureMain { $script:base }
        Mock -ModuleName ReleaseFixture -CommandName Assert-ReleaseFixtureSeed {
            if ($PassThru) {
                @{
                    sha  = 'd' * 40
                    tree = @(
                        @{ path = 'tests/cases/401-1.json'; type = 'blob' }
                        @{ path = '.github/workflows/Release-Test.yml'; type = 'blob' }
                    )
                }
            }
        }
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureRequest {
            if ($Path -like '*/compare/*') { return @{ status = 'ahead'; merge_base_commit = @{ sha = $script:base } } }
            $ref = switch -Wildcard ($Path) {
                '*/matching-refs/heads/release-fixture-init' { 'init' }
                '*/matching-refs/heads/release-fixture-runtime' { 'runtime' }
            }
            if ($ref) {
                if ($script:bootstrap[$ref]) {
                    @{ ref = "refs/heads/release-fixture-$ref"; object = @{ type = 'commit'; sha = $script:bootstrap[$ref] } }
                }
                return
            }
            if ($Method -cne 'POST') { throw "Unexpected request: $Method $Path" }
            $script:bootstrap.bodies.Add($Body)
            switch -Wildcard ($Path) {
                '*/git/trees' { @{ sha = 'e' * 40 } }
                '*/git/commits' { @{ sha = $script:tested; tree = @{ sha = $Body.tree }; parents = @(@{ sha = $script:base }) } }
                '*/git/refs' {
                    $branch = ($Body.ref -split '-')[-1]
                    $script:bootstrap[$branch] = $Body.sha
                    @{ ref = $Body.ref; object = @{ type = 'commit'; sha = $Body.sha } }
                }
                default { throw "Unexpected write: $Path" }
            }
        }
    }

    It 'creates only the two fixed refs from a derived tree that omits old case files' {
        Invoke-ReleaseFixtureLifecycle -Stage Prepare -Directory $TestDrive -Confirm:$false
        $script:bootstrap.bodies.Count | Should -Be 4
        $script:bootstrap.bodies[0].tree.path | Should -BeExactly 'tests/cases/401-1.json'
        $script:bootstrap.bodies[1].parents | Should -Be $script:base
        $script:bootstrap.bodies[2].ref | Should -BeExactly 'refs/heads/release-fixture-init'
        $script:bootstrap.bodies[3].ref | Should -BeExactly 'refs/heads/release-fixture-runtime'
        $script:bootstrap.runtime | Should -BeExactly $script:tested

        Invoke-ReleaseFixtureLifecycle -Stage Prepare -Directory $TestDrive -Confirm:$false
        $script:bootstrap.bodies.Count | Should -Be 4
    }

    It 'never overwrites an existing runtime with an unrelated head' {
        $script:bootstrap.init = $script:base
        $script:bootstrap.runtime = $script:tested
        { Invoke-ReleaseFixtureLifecycle -Stage Prepare -Directory $TestDrive -Confirm:$false } |
            Should -Throw -ExpectedMessage '*existing runtime*'
        $script:bootstrap.bodies.Count | Should -Be 0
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
