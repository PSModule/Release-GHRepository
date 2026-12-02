#Requires -Version 7.4

BeforeAll {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'scripts', 'ReleaseFixture.psm1')

    $script:baseline = '750abed0ecab02394554b610dc3aa191e75e3248'
    $script:mainSha = 'c' * 40
    $script:head = 'b' * 40
    $script:squash = 'd' * 40
    $script:fixtureApi = '/repos/PSModule/Release-GHRepository-Test'
    $script:fixtureUrl = 'https://github.com/PSModule/Release-GHRepository-Test'
    $script:shelly = @{ id = 314722336; login = 'psmodule-s-shelly[bot]'; type = 'Bot' }

    function New-TestCheck {
        <#
            .SYNOPSIS
            Create an anonymous check run.
        #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'In-memory.')]
        [OutputType([hashtable])]
        param(
            [Parameter(Mandatory)]
            [string] $Name,

            [Parameter(Mandatory)]
            [int] $Suite,

            [Parameter()]
            [string] $Status = 'completed',

            [Parameter()]
            [AllowNull()]
            [string] $Conclusion = 'success'
        )

        @{
            name        = $Name
            status      = $Status
            conclusion  = $Conclusion
            html_url    = "$script:fixtureUrl/actions/runs/1/job/$Suite"
            head_sha    = $script:head
            app         = @{ id = 15368 }
            check_suite = @{ id = $Suite }
        }
    }

    function New-TestCheckSet {
        <#
            .SYNOPSIS
            Create the successful required checks for some pull request events.
        #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'In-memory.')]
        [OutputType([hashtable[]])]
        param(
            [Parameter(Mandatory)]
            [int[]] $Suite
        )

        foreach ($id in $Suite) {
            New-TestCheck -Name 'Select the case and record the inventory' -Suite $id
            New-TestCheck -Name 'Test the exact commit' -Suite $id
            New-TestCheck -Name 'Verify the fixture result' -Suite $id -Conclusion 'skipped'
        }
    }
}

Describe 'Deterministic fixture merge' {
    BeforeEach {
        $script:calls = @()
        $repoInfo = @{ id = 1477027955; full_name = 'PSModule/Release-GHRepository-Test' }
        $script:repo = @{
            main    = $script:mainSha
            checks  = @(New-TestCheckSet -Suite 1, 2)
            pull    = @{
                state   = 'open'
                merged  = $false
                number  = 6
                commits = 1
                user    = $script:shelly
                labels  = @(@{ name = 'release:patch' })
                base    = @{ ref = 'main'; repo = $repoInfo; sha = $script:mainSha }
                head    = @{ ref = 'release-fixture/123-1'; repo = $repoInfo; sha = $script:head }
            }
            commit  = @{
                sha     = $script:head
                parents = @(@{ sha = $script:mainSha })
                files   = @(@{ filename = 'tests/cases/123-1.json'; status = 'added' })
            }
            payload = @{ scenario = 'one-step'; candidate = $script:baseline }
            merge   = @{ merged = $true; sha = $script:squash }
        }

        Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture {
            $effectiveMethod = $Method ?? 'GET'
            $script:calls += [pscustomobject] @{
                Method = $effectiveMethod; Path = $Path; Token = $TokenVariable; Body = $Body; Anonymous = [bool] $Anonymous
            }
            $state = $script:repo
            $rest = $Path.Substring($script:fixtureApi.Length)
            switch -Regex ("$effectiveMethod $rest") {
                '\AGET /pulls/6\z' { return $state.pull }
                '\AGET /git/ref/heads/main\z' { return @{ object = @{ type = 'commit'; sha = $state.main } } }
                '\AGET /commits/(?<sha>[0-9a-f]{40})/check-runs\?per_page=100\z' {
                    return @{ total_count = $state.checks.Count; check_runs = @($state.checks) }
                }
                '\AGET /commits/(?<sha>[0-9a-f]{40})\z' {
                    if ($Matches.sha -ceq $script:squash) {
                        return @{
                            sha     = $script:squash
                            parents = @(@{ sha = $script:mainSha })
                            files   = @(@{ filename = 'tests/cases/123-1.json'; status = 'added' })
                        }
                    }
                    return $state.commit
                }
                '\AGET /contents/tests/cases/123-1\.json\?ref=[0-9a-f]{40}\z' {
                    $json = ConvertTo-Json -Compress -InputObject $state.payload
                    return @{ type = 'file'; encoding = 'base64'; content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)) }
                }
                '\APUT /pulls/6/merge\z' {
                    $state.pull.state = 'closed'
                    $state.pull.merged = $true
                    $state.pull.merge_commit_sha = $script:squash
                    return $state.merge
                }
                default { throw "Unexpected request: $effectiveMethod $Path" }
            }
        }
    }

    Describe 'Get-ReleaseFixtureOpenCase' {
        It 'returns the exact case for the approved head' {
            $case = Get-ReleaseFixtureOpenCase -PullRequest 6 -ExpectedHead $script:head -Lane Legacy
            $case.caseId | Should -BeExactly '123-1'
            $case.base | Should -BeExactly $script:mainSha
            $case.label | Should -BeExactly 'release:patch'
            $case.activity | Should -BeExactly 'labeled'
        }

        It 'refuses <Name>' -ForEach @(
            @{ Name = 'a stale head'; Setup = { $script:repo.pull.head.sha = '1' * 40 }; Error = '*not the approved head*' }
            @{ Name = 'a stale base'; Setup = { $script:repo.main = '2' * 40 }; Error = '*base*stale*' }
            @{ Name = 'a merged pull request'; Setup = { $script:repo.pull.merged = $true }; Error = '*not open*' }
            @{
                Name  = 'a pull request by another user'
                Setup = { $script:repo.pull.user = @{ id = 1; login = 'x'; type = 'User' } }
                Error = '*opened by Shelly*'
            }
            @{ Name = 'a missing label'; Setup = { $script:repo.pull.labels = @() }; Error = '*labels must be exactly*' }
            @{ Name = 'an extra label'; Setup = { $script:repo.pull.labels += @{ name = 'release:minor' } }; Error = '*labels must be exactly*' }
            @{ Name = 'a second commit'; Setup = { $script:repo.pull.commits = 2 }; Error = '*single commit*' }
            @{
                Name  = 'a changed file list'
                Setup = { $script:repo.commit.files += @{ filename = 'README.md'; status = 'added' } }
                Error = '*only adds*'
            }
            @{ Name = 'a head with another parent'; Setup = { $script:repo.commit.parents = @(@{ sha = '3' * 40 }) }; Error = '*only adds*' }
            @{ Name = 'a missing-decision case'; Setup = { $script:repo.payload.scenario = 'missing-decision' }; Error = '*closed without merging*' }
        ) {
            & $Setup
            { Get-ReleaseFixtureOpenCase -PullRequest 6 -ExpectedHead $script:head -Lane Legacy } | Should -Throw $Error
        }
    }

    Describe 'Wait-ReleaseFixtureCheck' {
        BeforeEach {
            $script:case = @{ lane = 'Legacy'; head = $script:head; url = "$script:fixtureUrl/pull/6"; label = 'release:patch' }
        }

        It 'passes when both pull request events passed every required check' {
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 1 -PollSeconds 0 } | Should -Not -Throw
        }

        It 'needs only one event for a case without a label' {
            $script:repo.checks = @(New-TestCheckSet -Suite 1)
            $script:case.label = ''
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 1 -PollSeconds 0 } | Should -Not -Throw
        }

        It 'fails at once on a <Name> check' -ForEach @(
            @{ Name = 'failed'; Conclusion = 'failure' }
            @{ Name = 'cancelled'; Conclusion = 'cancelled' }
            @{ Name = 'timed out'; Conclusion = 'timed_out' }
        ) {
            $script:repo.checks = @(New-TestCheckSet -Suite 1, 2) + (New-TestCheck -Name 'Extra' -Suite 2 -Conclusion $Conclusion)
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 60 -PollSeconds 0 } | Should -Throw "*concluded $Conclusion*"
        }

        It 'times out on a missing event' {
            $script:repo.checks = @(New-TestCheckSet -Suite 1)
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 0.2 -PollSeconds 0.05 } | Should -Throw '*1 of 2 complete suites*'
        }

        It 'times out on a running check' {
            $script:repo.checks = @(New-TestCheckSet -Suite 1, 2) + (New-TestCheck -Name 'Extra' -Suite 2 -Status 'in_progress' -Conclusion $null)
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 0.2 -PollSeconds 0.05 } | Should -Throw '*still running*'
        }

        It 'reads check runs without credentials' {
            Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 1 -PollSeconds 0
            $reads = @($script:calls | Where-Object Path -Like '*/check-runs*')
            $reads.Count | Should -BeGreaterThan 0
            $reads.Anonymous | Should -Not -Contain $false
        }

        It 'rejects a check run for another head' {
            $script:repo.checks[0].head_sha = '1' * 40
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 1 -PollSeconds 0 } | Should -Throw '*not the approved head*'
        }

        It 'needs every required job in the same suite' {
            $script:repo.checks = @(
                New-TestCheck -Name 'Select the case and record the inventory' -Suite 1
                New-TestCheck -Name 'Test the exact commit' -Suite 2
                New-TestCheck -Name 'Select the case and record the inventory' -Suite 3
                New-TestCheck -Name 'Test the exact commit' -Suite 4
            )
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 0.2 -PollSeconds 0.05 } | Should -Throw '*lacks Test the exact commit*'
        }

        It 'does not accept a success from another app' {
            $script:repo.checks = @(New-TestCheckSet -Suite 1, 2)
            $script:repo.checks[0].app.id = 99
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 0.2 -PollSeconds 0.05 } | Should -Throw '*missing*'
        }
    }

    Describe 'Merge-ReleaseFixtureCase' {
        It 'binds the squash merge to the approved head and verifies the squash' {
            $merged = Merge-ReleaseFixtureCase -PullRequest 6 -ExpectedHead $script:head -Lane Legacy -TimeoutSeconds 1 -PollSeconds 0 -Confirm:$false
            $merged.source | Should -BeExactly $script:squash
            $merged.parent | Should -BeExactly $script:mainSha
            $merged.event | Should -BeExactly 'pull_request'
            $merged.activity | Should -BeExactly 'closed'
            $writes = @($script:calls | Where-Object Method -NE 'GET')
            $writes.Count | Should -Be 1
            $writes[0].Path | Should -BeExactly "$script:fixtureApi/pulls/6/merge"
            $writes[0].Body.sha | Should -BeExactly $script:head
            $writes[0].Body.merge_method | Should -BeExactly 'squash'
            $writes[0].Token | Should -BeExactly 'GH_TOKEN'
        }

        It 'does not write when <Name>' -ForEach @(
            @{ Name = 'the head is stale'; Setup = { $script:repo.pull.head.sha = '1' * 40 }; Error = '*not the approved head*' }
            @{
                Name  = 'a check failed'
                Setup = { $script:repo.checks += New-TestCheck -Name 'Extra' -Suite 1 -Conclusion 'failure' }
                Error = '*concluded failure*'
            }
            @{ Name = 'a check is missing'; Setup = { $script:repo.checks = @() }; Error = '*did not pass in time*' }
        ) {
            & $Setup
            $merge = @{ PullRequest = 6; ExpectedHead = $script:head; Lane = 'Legacy'; TimeoutSeconds = 0.2; PollSeconds = 0.05; Confirm = $false }
            { Merge-ReleaseFixtureCase @merge } | Should -Throw $Error
            @($script:calls | Where-Object Method -NE 'GET').Count | Should -Be 0
        }

        It 'fails visibly when GitHub refuses the merge' {
            $script:repo.merge = @{ merged = $false; sha = $null }
            { Merge-ReleaseFixtureCase -PullRequest 6 -ExpectedHead $script:head -Lane Legacy -TimeoutSeconds 1 -PollSeconds 0 -Confirm:$false } |
                Should -Throw '*did not merge*'
        }

        It 'does not write under WhatIf' {
            $merge = @{ PullRequest = 6; ExpectedHead = $script:head; Lane = 'Legacy'; TimeoutSeconds = 1; PollSeconds = 0 }
            Merge-ReleaseFixtureCase @merge -WhatIf | Should -BeNullOrEmpty
            @($script:calls | Where-Object Method -NE 'GET').Count | Should -Be 0
        }
    }

    Describe 'Invoke-ReleaseFixture.ps1 RunPair' {
        BeforeEach {
            $script:summary = Join-Path -Path $TestDrive -ChildPath 'summary.md'
            Set-Content -LiteralPath $script:summary -Value ''
            $script:pair = {
                param($Match)
                $case = @{ number = 6; url = 'u'; candidate = 'c'; source = 's'; parent = 'p' }
                $item = @{ case = $case; report = @{ run = 'r' }; release = @{ tag = 'v0.0.1' } }
                $comparison = @{ match = $Match; rows = @(@{ check = 'x'; value = 'a'; reference = 'b'; match = $Match }) }
                @{ legacy = $item; candidate = $item; comparison = $comparison }
            }
            $script:driver = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'scripts', 'Invoke-ReleaseFixture.ps1'
            $script:dispatch = @{
                GITHUB_EVENT_NAME   = 'workflow_dispatch'
                GITHUB_REPOSITORY   = 'PSModule/Release-GHRepository'
                GITHUB_REF          = 'refs/heads/main'
                GITHUB_RUN_ID       = '123'
                GITHUB_RUN_ATTEMPT  = '2'
                GITHUB_STEP_SUMMARY = $script:summary
            }
        }

        It 'uses distinct case IDs per attempt, passes the resume inputs, and writes the summary' {
            $result = & $script:pair $true
            Mock Invoke-ReleaseFixturePair -MockWith { $result }.GetNewClosure()
            $previous = @{}
            try {
                foreach ($name in $script:dispatch.Keys) {
                    $previous[$name] = [Environment]::GetEnvironmentVariable($name)
                    [Environment]::SetEnvironmentVariable($name, $script:dispatch[$name])
                }
                & $script:driver -Mode RunPair -Candidate ('a' * 40) -LegacyPullRequest 6 -LegacyHead ('0' * 40) -Confirm:$false
            } finally {
                foreach ($name in $previous.Keys) {
                    [Environment]::SetEnvironmentVariable($name, $previous[$name])
                }
            }
            Should -Invoke Invoke-ReleaseFixturePair -Times 1 -Exactly -ParameterFilter {
                $LegacyCaseId -ceq '123-3' -and $CandidateCaseId -ceq '123-4' -and $LegacyPullRequest -ceq '6' -and $LegacyHead -ceq ('0' * 40)
            }
            Get-Content -LiteralPath $script:summary -Raw | Should -Match 'Baseline-first pair comparison'
        }

        It 'runs only the legacy lane for RunLegacy and points to run-pair' {
            $evidence = @{ case = @{ number = 6; url = 'u'; source = 's' }; report = @{ tag = 'v0.0.1' } }
            Mock Invoke-ReleaseFixtureLegacy -MockWith { $evidence }.GetNewClosure()
            $previous = @{}
            try {
                foreach ($name in $script:dispatch.Keys) {
                    $previous[$name] = [Environment]::GetEnvironmentVariable($name)
                    [Environment]::SetEnvironmentVariable($name, $script:dispatch[$name])
                }
                & $script:driver -Mode RunLegacy -LegacyPullRequest 6 -LegacyHead ('0' * 40) -Confirm:$false
            } finally {
                foreach ($name in $previous.Keys) {
                    [Environment]::SetEnvironmentVariable($name, $previous[$name])
                }
            }
            Should -Invoke Invoke-ReleaseFixtureLegacy -Times 1 -Exactly -ParameterFilter {
                $CaseId -ceq '123-3' -and $LegacyPullRequest -ceq '6' -and $LegacyHead -ceq ('0' * 40)
            }
            Get-Content -LiteralPath $script:summary -Raw | Should -Match 'legacy_pr=6'
        }

        It 'writes the full summary and then fails on a mismatch' {
            $result = & $script:pair $false
            Mock Invoke-ReleaseFixturePair -MockWith { $result }.GetNewClosure()
            $previous = @{}
            try {
                foreach ($name in $script:dispatch.Keys) {
                    $previous[$name] = [Environment]::GetEnvironmentVariable($name)
                    [Environment]::SetEnvironmentVariable($name, $script:dispatch[$name])
                }
                { & $script:driver -Mode RunPair -Candidate ('a' * 40) -Confirm:$false } | Should -Throw '*do not match*'
            } finally {
                foreach ($name in $previous.Keys) {
                    [Environment]::SetEnvironmentVariable($name, $previous[$name])
                }
            }
            Get-Content -LiteralPath $script:summary -Raw | Should -Match 'MISMATCH'
        }
    }

    Describe 'Invoke-ReleaseFixturePair' {
        BeforeEach {
            $script:resume = @{
                Candidate = ('a' * 40); LegacyCaseId = '5-1'; CandidateCaseId = '5-2'; LegacyPullRequest = 6
                LegacyHead = ('0' * 40); Confirm = $false
            }
            $script:order = @()
            Mock Get-ReleaseFixtureOpenCase -ModuleName ReleaseFixture {
                $script:order += "open $PullRequest $ExpectedHead $Lane"
                @{ number = 6; url = 'u'; scenario = 'one-step'; candidate = '750abed0ecab02394554b610dc3aa191e75e3248' }
            }
            Mock Assert-ReleaseFixtureRepository -ModuleName ReleaseFixture {}
            Mock Assert-ReleaseFixtureEmptyInventory -ModuleName ReleaseFixture {}
            Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture { @() }
            Mock Start-ReleaseFixtureLegacyCase -ModuleName ReleaseFixture {
                $script:order += "start-legacy $CaseId"
                @{ number = 6; url = 'u'; head = 'b' * 40; label = 'release:patch' }
            }
            Mock Add-ReleaseFixtureLabel -ModuleName ReleaseFixture { $script:order += 'label' }
            Mock Merge-ReleaseFixtureCase -ModuleName ReleaseFixture {
                $script:order += "merge $Lane $PullRequest $ExpectedHead"
                @{ number = $PullRequest; source = 's' * 40; lane = $Lane }
            }
            Mock Wait-ReleaseFixtureReport -ModuleName ReleaseFixture {
                $script:order += 'wait-report'
                @{ run = 'https://example.test/run'; tag = 'v0.0.1' }
            }
            Mock Get-ReleaseFixtureLegacyEvidence -ModuleName ReleaseFixture {
                $script:order += "legacy-evidence $PullRequest"
                @{ case = @{ number = 6; source = 's' * 40; url = 'u' }; report = @{ tag = 'v0.0.1'; run = 'r' } }
            }
            Mock Start-ReleaseFixturePairCandidate -ModuleName ReleaseFixture {
                $script:order += "start-candidate $LegacyPullRequest $Candidate $CaseId"
                @{ number = 9; url = 'u'; head = 'e' * 40; label = 'release:patch' }
            }
            Mock Get-ReleaseFixturePairEvidence -ModuleName ReleaseFixture {
                $script:order += "pair $LegacyPullRequest $CandidatePullRequest"
                @{ comparison = @{ match = $true } }
            }
        }

        It 'runs a new pair in order' {
            $result = Invoke-ReleaseFixturePair -Candidate ('a' * 40) -LegacyCaseId '5-1' -CandidateCaseId '5-2' -Confirm:$false
            $result.comparison.match | Should -BeTrue
            $script:order | Should -Be @(
                'start-legacy 5-1', 'label', "merge Legacy 6 $('b' * 40)", 'wait-report', 'legacy-evidence 6'
                "start-candidate 6 $('a' * 40) 5-2", 'label', 'wait-report', "merge Candidate 9 $('e' * 40)", 'pair 6 9'
            )
        }

        It 'resumes the exact legacy pull request without opening another' {
            $head = '0' * 40
            $lines = @()
            $null = Invoke-ReleaseFixturePair -Candidate ('a' * 40) -LegacyCaseId '5-1' -CandidateCaseId '5-2' `
                -LegacyPullRequest 6 -LegacyHead $head -Progress { param($Line) $lines += $Line } -Confirm:$false
            $script:order[0] | Should -BeExactly "open 6 $head Legacy"
            $script:order | Should -Not -Contain 'start-legacy 5-1'
            $script:order | Should -Contain "merge Legacy 6 $head"
            Should -Invoke Start-ReleaseFixtureLegacyCase -ModuleName ReleaseFixture -Times 0 -Exactly
        }

        It 'refuses a legacy head without its pull request' {
            { Invoke-ReleaseFixturePair -Candidate ('a' * 40) -LegacyCaseId '5-1' -CandidateCaseId '5-2' -LegacyHead ('0' * 40) -Confirm:$false } |
                Should -Throw '*needs the legacy pull request*'
        }

        It 'continues from a verified merged legacy pull request without another merge' {
            $null = Invoke-ReleaseFixturePair -Candidate ('a' * 40) -LegacyCaseId '5-1' -CandidateCaseId '5-2' -LegacyPullRequest 6 -Confirm:$false
            $script:order | Should -Be @(
                'legacy-evidence 6', "start-candidate 6 $('a' * 40) 5-2", 'label', 'wait-report', "merge Candidate 9 $('e' * 40)", 'pair 6 9'
            )
            Should -Invoke Merge-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 1 -Exactly
            Should -Invoke Start-ReleaseFixtureLegacyCase -ModuleName ReleaseFixture -Times 0 -Exactly
        }

        It 'runs only the legacy lane without a candidate' {
            $result = Invoke-ReleaseFixtureLegacy -CaseId '5-1' -Confirm:$false
            $result.report.tag | Should -BeExactly 'v0.0.1'
            $script:order | Should -Be @('start-legacy 5-1', 'label', "merge Legacy 6 $('b' * 40)", 'wait-report', 'legacy-evidence 6')
        }

        It 'refuses a legacy resume that has only one of the pull request and the head' {
            { Invoke-ReleaseFixtureLegacy -CaseId '5-1' -LegacyPullRequest 6 -Confirm:$false } | Should -Throw '*both*'
        }
        It 'refuses a resumed pull request with another scenario' {
            Mock Get-ReleaseFixtureOpenCase -ModuleName ReleaseFixture {
                @{ number = 6; url = 'u'; scenario = 'preview'; candidate = '750abed0ecab02394554b610dc3aa191e75e3248' }
            }
            { Invoke-ReleaseFixturePair @script:resume } |
                Should -Throw '*one-step*'
            Should -Invoke Merge-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 0 -Exactly
        }

        It 'refuses a resume when another fixture pull request is open' {
            Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture {
                $repo = @{ id = 1477027955; full_name = 'PSModule/Release-GHRepository-Test' }
                @(@{
                        number = 8
                        head   = @{ ref = 'release-fixture/9-1'; repo = $repo }
                        base   = @{ ref = 'main'; repo = $repo }
                        user   = @{ id = 314722336; login = 'psmodule-s-shelly[bot]'; type = 'Bot' }
                    })
            }
            { Invoke-ReleaseFixturePair @script:resume } |
                Should -Throw '*also open*'
            Should -Invoke Merge-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 0 -Exactly
        }
    }
}

Describe 'Anonymous check run reads' {
    It 'refuses <Name>' -ForEach @(
        @{ Name = 'another path'; Method = 'GET'; Path = '/repos/PSModule/Release-GHRepository-Test/pulls/6' }
        @{ Name = 'another repository'; Method = 'GET'; Path = "/repos/PSModule/Other/commits/$('a' * 40)/check-runs?per_page=100" }
        @{ Name = 'a write'; Method = 'PUT'; Path = "/repos/PSModule/Release-GHRepository-Test/commits/$('a' * 40)/check-runs?per_page=100" }
    ) {
        InModuleScope ReleaseFixture -Parameters @{ Method = $Method; Path = $Path } {
            { Invoke-ReleaseFixtureRequest -Method $Method -Path $Path -Anonymous } | Should -Throw '*anonymous request may only read*'
        }
    }
}