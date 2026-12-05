#Requires -Version 7.4

BeforeAll {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'scripts', 'ReleaseFixture.psm1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'Get-TestSeedTree.ps1')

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

    function New-TestWorkflowRun {
        <#
            .SYNOPSIS
            Create a pull request workflow run for the exact test case.
        #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'In-memory.')]
        [OutputType([hashtable])]
        param(
            [Parameter(Mandatory)]
            [int] $Suite,

            [Parameter()]
            [string] $Status = 'completed',

            [Parameter()]
            [AllowNull()]
            [string] $Conclusion = 'success'
        )

        @{
            id              = 1000 + $Suite
            path            = '.github/workflows/Release-Test.yml'
            event           = 'pull_request'
            head_sha        = $script:head
            head_branch     = 'release-fixture/123-1'
            status          = $Status
            conclusion      = $Conclusion
            check_suite_id  = $Suite
            html_url        = "$script:fixtureUrl/actions/runs/$(1000 + $Suite)"
            repository      = @{ id = 1477027955 }
            head_repository = @{ id = 1477027955 }
            pull_requests   = @(@{ number = 6 })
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
            tree    = Get-TestSeedTree
            runs    = @((New-TestWorkflowRun -Suite 1), (New-TestWorkflowRun -Suite 2))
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
            close   = @{ state = 'closed'; merged = $false }
            tagSha  = $script:head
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
                '\AGET /issues/6/timeline\z' { return @{ event = 'merged'; commit_id = $script:squash } }
                '\AGET /git/ref/heads/main\z' { return @{ object = @{ type = 'commit'; sha = $state.main } } }
                '\AGET /git/ref/tags/' { return @{ object = @{ type = 'commit'; sha = $state.tagSha } } }
                '\AGET /git/commits/(?<sha>[0-9a-f]{40})\z' { return @{ sha = $Matches.sha } }
                '\AGET /git/trees/(?<sha>[0-9a-f]{40})\?recursive=1\z' { return $state.tree }
                '\AGET /actions/workflows/Release-Test\.yml/runs\?event=pull_request&head_sha=[0-9a-f]{40}&per_page=100\z' {
                    return @{ total_count = $state.runs.Count; workflow_runs = @($state.runs) }
                }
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
                    return $state.merge
                }
                '\APATCH /pulls/6\z' {
                    $state.pull.state = 'closed'
                    return @{ state = $state.close.state; merged = $state.close.merged }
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
            $script:case = @{
                lane = 'Legacy'; head = $script:head; url = "$script:fixtureUrl/pull/6"; label = 'release:patch'; number = 6; caseId = '123-1'
            }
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

        It 'does not count same-named jobs in a suite of an unrelated workflow' {
            $script:repo.checks = @(New-TestCheckSet -Suite 1, 2, 3)
            $script:repo.runs = @(New-TestWorkflowRun -Suite 1)
            $wait = @{ Case = $script:case; TimeoutSeconds = 0.2; PollSeconds = 0.05 }
            { Wait-ReleaseFixtureCheck @wait } | Should -Throw '*1 of 2 successful Release-Test.yml runs*'
        }

        It 'does not count a trusted suite that lacks a required job' {
            $script:repo.checks = @(New-TestCheckSet -Suite 1) + (New-TestCheck -Name 'Test the exact commit' -Suite 2)
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 0.2 -PollSeconds 0.05 } | Should -Throw '*suite 2 lacks Select the case*'
        }

        It 'reads only the exact workflow runs, and reads check runs only after they pass' {
            Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 1 -PollSeconds 0
            $reads = @($script:calls | Where-Object Anonymous)
            $runsPath = "$script:fixtureApi/actions/workflows/Release-Test.yml/runs?event=pull_request&head_sha=$script:head&per_page=100"
            $reads.Path | Should -Contain $runsPath
            $reads[-1].Path | Should -BeLike '*/check-runs?per_page=100'
        }

        It 'waits on a running workflow run without reading check runs' {
            $script:repo.runs = @((New-TestWorkflowRun -Suite 1), (New-TestWorkflowRun -Suite 2 -Status 'in_progress' -Conclusion $null))
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 0.2 -PollSeconds 0.05 } | Should -Throw '*still running*'
            @($script:calls | Where-Object Path -Like '*/check-runs*').Count | Should -Be 0
        }

        It 'fails at once on a failed workflow run' {
            $script:repo.runs = @((New-TestWorkflowRun -Suite 1), (New-TestWorkflowRun -Suite 2 -Conclusion 'failure'))
            { Wait-ReleaseFixtureCheck -Case $script:case -TimeoutSeconds 60 -PollSeconds 0 } | Should -Throw '*workflow run 1002 concluded failure*'
        }

        It 'rejects a workflow run that is not bound to <Name>' -ForEach @(
            @{ Name = 'the workflow file'; Setup = { $script:repo.runs[0].path = '.github/workflows/Other.yml' } }
            @{ Name = 'the event'; Setup = { $script:repo.runs[0].event = 'push' } }
            @{ Name = 'the head'; Setup = { $script:repo.runs[0].head_sha = '1' * 40 } }
            @{ Name = 'the branch'; Setup = { $script:repo.runs[0].head_branch = 'release-fixture/9-9' } }
            @{ Name = 'the repository'; Setup = { $script:repo.runs[0].repository.id = 1 } }
            @{ Name = 'the head repository'; Setup = { $script:repo.runs[0].head_repository.id = 1 } }
            @{ Name = 'the pull request'; Setup = { $script:repo.runs[0].pull_requests = @(@{ number = 7 }) } }
        ) {
            & $Setup
            $wait = @{ Case = $script:case; TimeoutSeconds = 1; PollSeconds = 0 }
            { Wait-ReleaseFixtureCheck @wait } | Should -Throw '*not a Release-Test.yml run for pull request #6*'
        }
    }

    Describe 'Close-ReleaseFixtureCase' {
        BeforeEach {
            $script:repo.payload.scenario = 'missing-decision'
            $script:repo.pull.labels = @()
        }

        It 'closes only the validated missing-decision pull request without merging' {
            $closed = Close-ReleaseFixtureCase -PullRequest 6 -ExpectedHead $script:head -Confirm:$false
            $closed.scenario | Should -BeExactly 'missing-decision'
            $writes = @($script:calls | Where-Object Method -NE 'GET')
            $writes.Count | Should -Be 1
            $writes[0].Method | Should -BeExactly 'PATCH'
            $writes[0].Path | Should -BeExactly "$script:fixtureApi/pulls/6"
            $writes[0].Body.Keys | Should -BeExactly 'state'
            $writes[0].Body.state | Should -BeExactly 'closed'
        }

        It 'refuses <Name> without a write' -ForEach @(
            @{ Name = 'a stale head'; Setup = { $script:repo.pull.head.sha = '1' * 40 }; Error = '*not the approved head*' }
            @{ Name = 'another scenario'; Setup = { $script:repo.payload.scenario = 'preview' }; Error = '*Only a missing-decision*' }
            @{ Name = 'a merged pull request'; Setup = { $script:repo.pull.merged = $true }; Error = '*not open*' }
        ) {
            & $Setup
            { Close-ReleaseFixtureCase -PullRequest 6 -ExpectedHead $script:head -Confirm:$false } | Should -Throw $Error
            @($script:calls | Where-Object Method -NE 'GET').Count | Should -Be 0
        }

        It 'fails when GitHub reports a merge' {
            $script:repo.close = @{ state = 'closed'; merged = $true }
            { Close-ReleaseFixtureCase -PullRequest 6 -ExpectedHead $script:head -Confirm:$false } | Should -Throw '*without a merge*'
        }
    }

    Describe 'Invoke-ReleaseFixtureRun' {
        BeforeEach {
            $script:order = @()
            $script:open = @{
                number = 6; url = 'u'; caseId = '123-1'; scenario = 'one-step'; head = $script:head; candidate = 'c'; event = 'pull_request'
            }
            $script:open.nextPatchTag = 'v0.0.2'
            $script:openVersion = '0.0.2'
            $script:pushVersion = '0.0.2'
            $script:pushTag = 'v0.0.2'
            Mock Start-ReleaseFixtureCase -ModuleName ReleaseFixture { $script:order += 'start'; $script:open }
            Mock Add-ReleaseFixtureLabel -ModuleName ReleaseFixture { $script:order += 'label' }
            Mock Wait-ReleaseFixtureReport -ModuleName ReleaseFixture {
                $script:order += "report:$($Case.event)"
                $report = @{
                    run     = 'https://github.com/PSModule/Release-GHRepository-Test/actions/runs/1'
                    version = $script:openVersion
                    tag     = $null
                }
                if ($Case.event -ceq 'push') {
                    $report.version = $script:pushVersion
                    $report.tag = $script:pushTag
                }
                $report
            }
            Mock Merge-ReleaseFixtureCase -ModuleName ReleaseFixture { $script:order += 'merge'; @{ number = 6; event = 'push'; source = 'sq' } }
            Mock Close-ReleaseFixtureCase -ModuleName ReleaseFixture { $script:order += 'close' }
        }

        It 'opens, verifies the open report, merges the exact head, and verifies the push report' {
            $run = Invoke-ReleaseFixtureRun -Scenario one-step -Candidate ('a' * 40) -CaseId '123-1' -Confirm:$false
            $script:order -join ',' | Should -BeExactly 'start,label,report:pull_request,merge,report:push'
            Should -Invoke Merge-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 1 -Exactly -ParameterFilter {
                $PullRequest -ceq '6' -and $ExpectedHead -ceq $script:head -and $Lane -ceq 'Candidate'
            }
            Should -Invoke Close-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 0 -Exactly
            $run.merged.source | Should -BeExactly 'sq'
        }

        It 'refuses to merge a candidate that plans a major bump instead of the expected patch' {
            $script:openVersion = '1.0.0'
            { Invoke-ReleaseFixtureRun -Scenario one-step -Candidate ('a' * 40) -CaseId '123-1' -Confirm:$false } |
                Should -Throw '*expected patch v0.0.2*'
            Should -Invoke Merge-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 0 -Exactly
        }

        It 'fails if the pushed version and tag differ from the expected patch' {
            $script:pushVersion = '1.0.0'
            $script:pushTag = 'v1.0.0'
            { Invoke-ReleaseFixtureRun -Scenario one-step -Candidate ('a' * 40) -CaseId '123-1' -Confirm:$false } |
                Should -Throw '*expected patch v0.0.2*'
        }

        It 'closes without merging for missing-decision after the open report' {
            $script:open.scenario = 'missing-decision'
            $run = Invoke-ReleaseFixtureRun -Scenario missing-decision -Candidate ('a' * 40) -CaseId '123-1' -Confirm:$false
            $script:order -join ',' | Should -BeExactly 'start,label,report:pull_request,close'
            Should -Invoke Merge-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 0 -Exactly
            $run.merged | Should -BeNullOrEmpty
        }

        It 'does not merge when the open report is missing' {
            Mock Wait-ReleaseFixtureReport -ModuleName ReleaseFixture { throw 'No matching pull_request report' }
            { Invoke-ReleaseFixtureRun -Scenario one-step -Candidate ('a' * 40) -CaseId '123-1' -Confirm:$false } | Should -Throw '*No matching*'
            Should -Invoke Merge-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 0 -Exactly
        }
    }

    Describe 'Invoke-ReleaseFixtureLegacyScenario' {
        BeforeEach {
            Mock Start-ReleaseFixtureCase -ModuleName ReleaseFixture { @{ number = 6; head = $script:head; url = 'https://example.invalid' } }
            Mock Add-ReleaseFixtureLabel -ModuleName ReleaseFixture {}
            Mock Wait-ReleaseFixtureReport -ModuleName ReleaseFixture {
                @{ run = 'https://github.com/PSModule/Release-GHRepository-Test/actions/runs/1'; tag = $script:reportTag }
            }
        }

        It 'verifies the prerelease at the exact head and closes without merging' {
            $script:repo.payload.scenario = 'legacy-prerelease'
            $script:repo.pull.labels = @(@{ name = 'prerelease' })
            $script:reportTag = 'v1.2.4-releasefixture1231.1'

            $result = Invoke-ReleaseFixtureLegacyScenario -Scenario legacy-prerelease -CaseId '123-1' -TimeoutSeconds 1 -Confirm:$false

            Should -Invoke Wait-ReleaseFixtureReport -ModuleName ReleaseFixture -Times 1 -Exactly -ParameterFilter {
                $Case.head -ceq $script:head -and $Case.source -ceq $script:head -and $Case.activity -ceq 'labeled'
            }
            $result.case.source | Should -BeExactly $script:head
            $writes = @($script:calls | Where-Object Method -NE 'GET')
            $writes.Method | Should -BeExactly 'PATCH'
            $writes.Path | Should -BeExactly "$script:fixtureApi/pulls/6"
        }

        It 'leaves a prerelease pull request open when its tag points elsewhere' {
            $script:repo.payload.scenario = 'legacy-prerelease'
            $script:repo.pull.labels = @(@{ name = 'prerelease' })
            $script:reportTag = 'v1.2.4-releasefixture1231.1'
            $script:repo.tagSha = $script:mainSha

            { Invoke-ReleaseFixtureLegacyScenario -Scenario legacy-prerelease -CaseId '123-1' -TimeoutSeconds 1 -Confirm:$false } |
                Should -Throw '*exact tested commit*'
            @($script:calls | Where-Object Method -NE 'GET').Count | Should -Be 0
        }

        It 'squash merges an explicit minor case with the exact head after the checks' {
            $script:repo.payload.scenario = 'legacy-minor'
            $script:repo.pull.labels = @(@{ name = 'release:minor' })
            $script:reportTag = 'v1.3.0'
            $script:repo.tagSha = $script:squash

            $result = Invoke-ReleaseFixtureLegacyScenario -Scenario legacy-minor -CaseId '123-1' -TimeoutSeconds 1 -Confirm:$false

            Should -Invoke Start-ReleaseFixtureCase -ModuleName ReleaseFixture -Times 1 -Exactly -ParameterFilter {
                $Candidate -ceq $script:baseline -and $Lane -ceq 'Legacy'
            }
            $result.case.source | Should -BeExactly $script:squash
            $writes = @($script:calls | Where-Object Method -NE 'GET')
            $writes.Method | Should -BeExactly 'PUT'
            $writes.Body.sha | Should -BeExactly $script:head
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
            @{
                Name  = 'the trusted files drifted'
                Setup = { $script:repo.tree.tree[0].sha = 'e' * 40 }
                Error = '*do not match the versioned seed*'
            }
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

    Describe 'Invoke-ReleaseFixture.ps1' {
        BeforeAll {
            function Invoke-TestFixtureDriver {
                <#
                    .SYNOPSIS
                    Run a fixture driver mode in the test GitHub Actions environment.
                #>
                [CmdletBinding()]
                param([hashtable] $Parameters)

                $previous = @{}
                try {
                    foreach ($name in $script:dispatch.Keys) {
                        $previous[$name] = [Environment]::GetEnvironmentVariable($name)
                        [Environment]::SetEnvironmentVariable($name, $script:dispatch[$name])
                    }
                    & $script:driver @Parameters
                } finally {
                    foreach ($name in $previous.Keys) {
                        [Environment]::SetEnvironmentVariable($name, $previous[$name])
                    }
                }
            }
        }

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
            Invoke-TestFixtureDriver -Parameters @{
                Mode = 'RunPair'; Candidate = 'a' * 40; LegacyPullRequest = '6'; LegacyHead = '0' * 40; Confirm = $false
            }
            Should -Invoke Invoke-ReleaseFixturePair -Times 1 -Exactly -ParameterFilter {
                $LegacyCaseId -ceq '123-3' -and $CandidateCaseId -ceq '123-4' -and $LegacyPullRequest -ceq '6' -and $LegacyHead -ceq ('0' * 40)
            }
            Get-Content -LiteralPath $script:summary -Raw | Should -Match 'Baseline-first pair comparison'
        }

        It 'runs only the legacy lane for RunLegacy and points to run-pair' {
            $evidence = @{ case = @{ number = 6; url = 'u'; source = 's' }; report = @{ tag = 'v0.0.1' } }
            Mock Invoke-ReleaseFixtureLegacy -MockWith { $evidence }.GetNewClosure()
            Invoke-TestFixtureDriver -Parameters @{ Mode = 'RunLegacy'; LegacyPullRequest = '6'; LegacyHead = '0' * 40; Confirm = $false }
            Should -Invoke Invoke-ReleaseFixtureLegacy -Times 1 -Exactly -ParameterFilter {
                $CaseId -ceq '123-3' -and $LegacyPullRequest -ceq '6' -and $LegacyHead -ceq ('0' * 40)
            }
            Get-Content -LiteralPath $script:summary -Raw | Should -Match 'legacy_pr=6'
        }

        It 'dispatches a selected legacy scenario without baseline resume inputs' {
            Mock Invoke-ReleaseFixtureLegacyScenario {
                @{ case = @{ candidate = 'c'; source = 's' }; report = @{ tag = 'v1.3.0' } }
            }
            Invoke-TestFixtureDriver -Parameters @{ Mode = 'RunLegacy'; Scenario = 'legacy-minor'; Confirm = $false }
            Should -Invoke Invoke-ReleaseFixtureLegacyScenario -Times 1 -Exactly -ParameterFilter {
                $CaseId -ceq '123-3' -and $Scenario -ceq 'legacy-minor'
            }
            Get-Content -LiteralPath $script:summary -Raw | Should -Match 'Scenario: legacy-minor .* Tag: v1.3.0'
            { Invoke-TestFixtureDriver -Parameters @{ Mode = 'RunLegacy'; Scenario = 'legacy-minor'; LegacyPullRequest = '6'; Confirm = $false } } |
                Should -Throw '*fresh case*'
            Should -Invoke Invoke-ReleaseFixtureLegacyScenario -Times 1 -Exactly
        }

        It 'runs one scenario with the run and attempt as the case ID and writes the summary' {
            $result = @{
                case       = @{ caseId = '123-2'; scenario = 'one-step'; candidate = 'c' }
                merged     = @{ source = 'sq' }
                pushReport = @{ tag = 'v0.0.1' }
            }
            Mock Invoke-ReleaseFixtureRun -MockWith { $result }.GetNewClosure()
            Invoke-TestFixtureDriver -Parameters @{ Mode = 'Run'; Scenario = 'one-step'; Candidate = 'a' * 40; Confirm = $false }
            Should -Invoke Invoke-ReleaseFixtureRun -Times 1 -Exactly -ParameterFilter {
                $CaseId -ceq '123-2' -and $Scenario -ceq 'one-step' -and $Candidate -ceq ('a' * 40)
            }
            Get-Content -LiteralPath $script:summary -Raw | Should -Match 'Tag: v0.0.1'
        }

        It 'writes the full summary and then fails on a mismatch' {
            $result = & $script:pair $false
            Mock Invoke-ReleaseFixturePair -MockWith { $result }.GetNewClosure()
            { Invoke-TestFixtureDriver -Parameters @{ Mode = 'RunPair'; Candidate = 'a' * 40; Confirm = $false } } |
                Should -Throw '*do not match*'
            Get-Content -LiteralPath $script:summary -Raw | Should -Match 'MISMATCH'
        }

        Pester\Context 'Automatic candidate request' {
            BeforeEach {
                $repo = @{ id = 100; full_name = 'PSModule/Release-GHRepository' }
                $script:dispatch.GITHUB_EVENT_NAME = 'workflow_run'
                $script:dispatch.GITHUB_EVENT_PATH = Join-Path -Path $TestDrive -ChildPath 'event.json'
                $script:dispatch.GITHUB_OUTPUT = Join-Path -Path $TestDrive -ChildPath 'resolve.txt'
                $script:dispatch.GITHUB_SHA = 'd' * 40
                $script:requestEvent = @{
                    action       = 'completed'
                    repository   = $repo
                    workflow_run = @{
                        path            = '.github/workflows/Fixture-Candidate-Request.yml'
                        event           = 'pull_request'
                        status          = 'completed'
                        conclusion      = 'success'
                        head_sha        = $script:head
                        repository      = $repo
                        head_repository = $repo
                        pull_requests   = @(@{
                                number = 109
                                base   = @{ ref = 'main'; repo = $repo }
                                head   = @{ sha = $script:head; repo = $repo }
                            })
                    }
                }
                $script:requestEvent | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:dispatch.GITHUB_EVENT_PATH
                Mock Resolve-ReleaseFixtureCandidate { throw 'Unexpected candidate resolution.' }
                Mock Invoke-ReleaseFixtureRun { throw 'Unexpected fixture write.' }
            }

            It 'resolves the PR number and exact event head, not producer main' {
                $head = $script:head
                Mock Resolve-ReleaseFixtureCandidate -MockWith { $head }.GetNewClosure()
                Invoke-TestFixtureDriver -Parameters @{ Mode = 'Resolve' }
                Should -Invoke Resolve-ReleaseFixtureCandidate -Times 1 -Exactly -ParameterFilter {
                    $PullRequest -ceq '109' -and $ExpectedHead -ceq $script:head -and -not $DispatchSha
                }
                Get-Content -LiteralPath $script:dispatch.GITHUB_OUTPUT | Should -BeExactly "sha=$script:head"
            }

            It 'rejects an <Name> before resolving the candidate' -ForEach @(
                @{ Name = 'event from a fork'; Setup = { $script:requestEvent.workflow_run.head_repository = @{ id = 101 } } }
                @{ Name = 'event with no PR'; Setup = { $script:requestEvent.workflow_run.pull_requests = @() } }
                @{
                    Name  = 'event with a different PR head'
                    Setup = { $script:requestEvent.workflow_run.pull_requests[0].head.sha = 'e' * 40 }
                }
            ) {
                & $Setup
                $script:requestEvent | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:dispatch.GITHUB_EVENT_PATH
                { Invoke-TestFixtureDriver -Parameters @{ Mode = 'Resolve' } } | Should -Throw '*same-repository fixture request*'
                Should -Invoke Resolve-ReleaseFixtureCandidate -Times 0 -Exactly
            }

            It 'runs the fixed one-step case and links the producer pull request' {
                $result = @{
                    case       = @{ caseId = '123-2'; scenario = 'one-step'; candidate = $script:head }
                    merged     = @{ source = $script:squash }
                    pushReport = @{ tag = 'v0.0.1' }
                }
                Mock Invoke-ReleaseFixtureRun -MockWith { $result }.GetNewClosure()
                Invoke-TestFixtureDriver -Parameters @{ Mode = 'Run'; Candidate = $script:head; Confirm = $false }
                Should -Invoke Invoke-ReleaseFixtureRun -Times 1 -Exactly -ParameterFilter {
                    $Scenario -ceq 'one-step' -and $Candidate -ceq $script:head
                }
                Get-Content -LiteralPath $script:summary -Raw | Should -Match '/pull/109'
            }

            It 'does not write when the candidate differs from the event head' {
                { Invoke-TestFixtureDriver -Parameters @{ Mode = 'Run'; Candidate = 'e' * 40; Confirm = $false } } |
                    Should -Throw '*does not match the requested head*'
                Should -Invoke Invoke-ReleaseFixtureRun -Times 0 -Exactly
            }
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

BeforeDiscovery {
    $script:runsBase = '/repos/PSModule/Release-GHRepository-Test/actions/workflows'
}

Describe 'Anonymous check run reads' {
    It 'refuses <Name>' -ForEach @(
        @{ Name = 'another path'; Method = 'GET'; Path = '/repos/PSModule/Release-GHRepository-Test/pulls/6' }
        @{ Name = 'another repository'; Method = 'GET'; Path = "/repos/PSModule/Other/commits/$('a' * 40)/check-runs?per_page=100" }
        @{ Name = 'a write'; Method = 'PUT'; Path = "/repos/PSModule/Release-GHRepository-Test/commits/$('a' * 40)/check-runs?per_page=100" }
        @{ Name = 'a patch'; Method = 'PATCH'; Path = "$script:runsBase/Release-Test.yml/runs?event=pull_request&head_sha=$('a' * 40)" }
        @{ Name = 'another workflow'; Method = 'GET'; Path = "$script:runsBase/Legacy-Release-Test.yml/runs?head_sha=$('a' * 40)" }
    ) {
        InModuleScope ReleaseFixture -Parameters @{ Method = $Method; Path = $Path } {
            $call = {
                Invoke-ReleaseFixtureRequest -Method $Method -Path $Path -Anonymous
            }
            $call | Should -Throw '*anonymous request may only read*'
        }
    }

    It 'stops after the per-process budget' {
        InModuleScope ReleaseFixture {
            $script:anonymousRequests = $anonymousLimit
            $path = "/repos/PSModule/Release-GHRepository-Test/commits/$('a' * 40)/check-runs?per_page=100"
            { Invoke-ReleaseFixtureRequest -Path $path -Anonymous } | Should -Throw '*budget*'
            $script:anonymousRequests = 0
        }
    }
}