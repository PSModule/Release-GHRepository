#Requires -Version 7.4

BeforeAll {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'scripts', 'ReleaseFixture.psm1')

    $script:baseline = '750abed0ecab02394554b610dc3aa191e75e3248'
    $script:candidate = 'a' * 40
    $script:mainSha = 'c' * 40
    $script:legacyHead = 'b' * 40
    $script:legacySquash = 'd' * 40
    $script:candidateHead = 'e' * 40
    $script:candidateSquash = '9' * 40
    $script:candidateApi = '/repos/PSModule/Release-GHRepository-Test'
    $script:legacyApi = '/repos/PSModule/Release-GHRepository-Test-Legacy'
    $script:shelly = @{ id = 314722336; login = 'psmodule-s-shelly[bot]'; type = 'Bot' }
    $script:workflowPath = '.github/workflows/Legacy-Release-Test.yml'

    function New-TestReport {
        <#
            .SYNOPSIS
            Create an anonymous bot report comment with selected field overrides.
        #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'In-memory.')]
        [OutputType([hashtable])]
        param(
            [Parameter(Mandatory)]
            [hashtable] $Fields
        )

        $report = @{
            schema       = 2
            caseId       = '123-1'
            candidate    = $script:baseline
            scenario     = 'one-step'
            event        = 'pull_request'
            activity     = 'closed'
            head         = $script:legacyHead
            source       = $script:legacySquash
            testedSource = $script:legacySquash
            verified     = $true
            oracle       = 'success'
            run          = 'https://github.com/PSModule/Release-GHRepository-Test-Legacy/actions/runs/60'
            tag          = 'v0.1.0'
        }
        foreach ($key in $Fields.Keys) {
            $report[$key] = $Fields[$key]
        }
        @{
            user = @{ login = 'github-actions[bot]'; id = 41898282; type = 'Bot' }
            body = ('<!-- release-fixture-result -->', '```json', ($report | ConvertTo-Json -Compress), '```') -join "`n"
        }
    }

    function New-TestLane {
        <#
            .SYNOPSIS
            Create the anonymous state of one fixture repository.
        #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'In-memory.')]
        [OutputType([hashtable])]
        param(
            [Parameter(Mandatory)]
            [string] $Name,

            [Parameter(Mandatory)]
            [long] $Id
        )

        @{
            name     = $Name
            id       = $Id
            main     = $script:mainSha
            releases = @()
            tags     = @()
            open     = @()
            pull     = $null
            squash   = $null
            cases    = @{}
            comments = @()
            tagSha   = @{}
        }
    }
}

Describe 'Baseline-first pair' {
    BeforeEach {
        $env:LEGACY_FIXTURE_REPOSITORY_ID = '777'
        $script:calls = @()
        $script:legacy = New-TestLane -Name 'PSModule/Release-GHRepository-Test-Legacy' -Id 777
        $script:cand = New-TestLane -Name 'PSModule/Release-GHRepository-Test' -Id 1477027955
        $script:cand.defaultBranch = 'main'
        $script:legacy.defaultBranch = 'main'

        # A merged legacy pull request with its report, release, and tag.
        $legacyRepo = @{ id = 777; full_name = $script:legacy.name }
        $script:legacy.pull = @{
            state            = 'closed'
            merged           = $true
            number           = 7
            commits          = 1
            merge_commit_sha = $script:legacySquash
            user             = $script:shelly
            base             = @{ ref = 'main'; repo = $legacyRepo }
            head             = @{ ref = 'release-fixture/123-1'; repo = $legacyRepo; sha = $script:legacyHead }
        }
        $script:legacy.squash = @{
            sha     = $script:legacySquash
            parents = @(@{ sha = $script:mainSha })
            files   = @(@{ filename = 'tests/cases/123-1.json'; status = 'added' })
        }
        $payload = @{ scenario = 'one-step'; candidate = $script:baseline }
        $script:legacy.cases = @{ $script:legacyHead = $payload; $script:legacySquash = $payload }
        $script:legacy.comments = @(New-TestReport -Fields @{})
        $script:legacy.releases = @(@{ tag_name = 'v0.1.0'; draft = $false; prerelease = $false })
        $script:legacy.tags = @(@{ ref = 'refs/tags/v0.1.0' })
        $script:legacy.tagSha = @{ 'v0.1.0' = $script:legacySquash }

        Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture {
            $effectiveMethod = $Method ?? 'GET'
            $script:calls += [pscustomobject] @{ Method = $effectiveMethod; Path = $Path; Token = $TokenVariable }
            $lane = $script:cand
            $rest = $Path.Substring($script:candidateApi.Length)
            if ($Path -ceq $script:legacyApi -or $Path.StartsWith("$script:legacyApi/")) {
                $lane = $script:legacy
                $rest = $Path.Substring($script:legacyApi.Length)
            }
            $repoInfo = @{ id = $lane.id; full_name = $lane.name }
            switch -Regex ("$effectiveMethod $rest") {
                '\AGET \z' { return @{ id = $lane.id; full_name = $lane.name; default_branch = $lane.defaultBranch } }
                '\AGET /pulls\?state=open\z' { return $lane.open }
                '\AGET /git/ref/heads/main\z' { return @{ object = @{ type = 'commit'; sha = $lane.main } } }
                '\AGET /releases\z' { return $lane.releases }
                '\AGET /git/matching-refs/tags\z' { return $lane.tags }
                '\AGET /git/ref/tags/(?<tag>.+)\z' { return @{ object = @{ type = 'commit'; sha = $lane.tagSha[$Matches.tag] } } }
                '\AGET /git/commits/(?<sha>[0-9a-f]{40})\z' { return @{ sha = $Matches.sha } }
                '\AGET /contents/tests/FixtureContract\.json' {
                    $json = ConvertTo-Json -Compress -Depth 4 -InputObject @{
                        schema    = 2
                        scenarios = @{
                            preview              = 'release:patch'
                            staged               = 'release:patch'
                            'one-step'           = 'release:patch'
                            'configured-default' = ''
                            'missing-decision'   = ''
                            skip                 = 'release:skip'
                            'ci-failure'         = 'release:patch'
                        }
                    }
                    return @{ type = 'file'; encoding = 'base64'; content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)) }
                }
                '\AGET /contents/tests/cases/[^?]+\?ref=(?<ref>[0-9a-f]{40})\z' {
                    $json = ConvertTo-Json -Compress -InputObject $lane.cases[$Matches.ref]
                    return @{ type = 'file'; encoding = 'base64'; content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)) }
                }
                '\AGET /contents/\.github/workflows/Legacy-Release-Test\.yml\?ref=' { return @{ type = 'file' } }
                '\AGET /labels/release%3Apatch\z' { return @{ name = 'release:patch' } }
                '\AGET /pulls/7\z' { return $lane.pull }
                '\AGET /commits/(?<sha>[0-9a-f]{40})\z' { return $lane.squash }
                '\AGET /issues/7/comments\z' { return $lane.comments }
                '\APOST /git/refs\z' { return @{ ref = $Body.ref } }
                '\APUT /contents/tests/cases/(?<id>[^/]+)\.json\z' {
                    $script:written = $Body
                    return @{ commit = @{ sha = $script:candidateHead; parents = @(@{ sha = $lane.main }) } }
                }
                '\APOST /pulls\z' {
                    return @{
                        number = 12
                        state  = 'open'
                        user   = $script:shelly
                        base   = @{ ref = 'main'; repo = $repoInfo; sha = $lane.main }
                        head   = @{ ref = $Body.head; repo = $repoInfo; sha = $script:candidateHead }
                    }
                }
                default { throw "Unexpected request: $effectiveMethod $Path" }
            }
        }
    }

    AfterEach {
        $env:LEGACY_FIXTURE_REPOSITORY_ID = $null
    }

    Describe 'Start-ReleaseFixtureLegacyCase' {
        It 'fails closed without a legacy repository ID before any request' {
            $env:LEGACY_FIXTURE_REPOSITORY_ID = $null
            { Start-ReleaseFixtureLegacyCase -CaseId '123-1' } | Should -Throw '*LEGACY_FIXTURE_REPOSITORY_ID*'
            Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly
        }

        It 'refuses a legacy repository with another ID before writing' {
            $env:LEGACY_FIXTURE_REPOSITORY_ID = '778'
            { Start-ReleaseFixtureLegacyCase -CaseId '123-1' } | Should -Throw '*identity*'
            @($script:calls | Where-Object Method -In 'POST', 'PUT').Count | Should -Be 0
        }

        It 'refuses <Name> before writing' -ForEach @(
            @{
                Name  = 'a shifted candidate main'
                Setup = { $script:legacy.main = 'f' * 40 }
                Error = '*expected commit*'
            }
            @{
                Name  = 'a candidate release'
                Setup = { $script:cand.releases = @(@{ tag_name = 'v1.0.0' }) }
                Error = '*no releases*'
            }
            @{
                Name  = 'a legacy tag'
                Setup = { $script:legacy.tags = @(@{ ref = 'refs/tags/v1.0.0' }) }
                Error = '*no releases*'
            }
            @{
                Name  = 'an open legacy pull request'
                Setup = { $script:legacy.open = @(@{ number = 3; head = @{ ref = 'release-fixture/1-1' } }) }
                Error = '*already open*'
            }
            @{
                Name  = 'an open candidate fixture pull request'
                Setup = { $script:cand.open = @(@{ number = 4; head = @{ ref = 'release-fixture/2-1' } }) }
                Error = '*already open*'
            }
        ) {
            $script:legacy.releases = @()
            $script:legacy.tags = @()
            & $Setup
            { Start-ReleaseFixtureLegacyCase -CaseId '123-1' } | Should -Throw $Error
            @($script:calls | Where-Object Method -In 'POST', 'PUT').Count | Should -Be 0
        }

        It 'opens only the pinned one-step legacy case using the legacy token' {
            $script:legacy.releases = @()
            $script:legacy.tags = @()
            $result = Start-ReleaseFixtureLegacyCase -CaseId '123-1'
            $result.lane | Should -BeExactly 'Legacy'
            $result.candidate | Should -BeExactly $script:baseline
            $result.label | Should -BeExactly 'release:patch'
            $writes = @($script:calls | Where-Object Method -In 'POST', 'PUT')
            $writes.Count | Should -Be 3
            $writes.Token | Select-Object -Unique | Should -BeExactly 'LEGACY_GH_TOKEN'
            $writes.Path | Should -Not -Match 'Release-GHRepository-Test/'
            $case = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($script:written.content)) | ConvertFrom-Json -AsHashtable
            $case.scenario | Should -BeExactly 'one-step'
            $case.candidate | Should -BeExactly $script:baseline
        }
    }

    Describe 'Start-ReleaseFixturePairCandidate' {
        It 'refuses <Name> before writing' -ForEach @(
            @{
                Name  = 'a missing legacy report'
                Setup = { $script:legacy.comments = @() }
                Error = '*No matching*'
            }
            @{
                Name  = 'a stale report for another head'
                Setup = { $script:legacy.comments = @(New-TestReport -Fields @{ head = 'f' * 40 }) }
                Error = '*No matching*'
            }
            @{
                Name  = 'a report with another baseline'
                Setup = { $script:legacy.comments = @(New-TestReport -Fields @{ candidate = $script:candidate }) }
                Error = '*No matching*'
            }
            @{
                Name  = 'an unsuccessful oracle'
                Setup = { $script:legacy.comments = @(New-TestReport -Fields @{ oracle = 'failure' }) }
                Error = '*oracle*'
            }
            @{
                Name  = 'a report without the stable tag'
                Setup = { $script:legacy.comments = @(New-TestReport -Fields @{ tag = $null }) }
                Error = '*stable tag*'
            }
            @{
                Name  = 'a run outside the legacy repository'
                Setup = {
                    $run = 'https://github.com/PSModule/Release-GHRepository-Test/actions/runs/60'
                    $script:legacy.comments = @(New-TestReport -Fields @{ run = $run })
                }
                Error = '*run URL*'
            }
            @{
                Name  = 'a tag that does not point to the squash'
                Setup = { $script:legacy.tagSha['v0.1.0'] = 'f' * 40 }
                Error = '*not the squash*'
            }
            @{
                Name  = 'a second legacy release'
                Setup = { $script:legacy.releases += @{ tag_name = 'v0.1.1'; draft = $false; prerelease = $false } }
                Error = '*only the stable release*'
            }
            @{
                Name  = 'a legacy case with another action pin'
                Setup = {
                    $other = @{ scenario = 'one-step'; candidate = $script:candidate }
                    $script:legacy.cases[$script:legacySquash] = $other
                    $script:legacy.cases[$script:legacyHead] = $other
                }
                Error = '*pinned baseline*'
            }
            @{
                Name  = 'a shifted candidate main'
                Setup = { $script:cand.main = 'f' * 40 }
                Error = '*legacy squash parent*'
            }
            @{
                Name  = 'a candidate release'
                Setup = { $script:cand.releases = @(@{ tag_name = 'v1.0.0' }) }
                Error = '*no releases*'
            }
        ) {
            & $Setup
            { Start-ReleaseFixturePairCandidate -LegacyPullRequest '7' -Candidate $script:candidate } | Should -Throw $Error
            @($script:calls | Where-Object Method -In 'POST', 'PUT').Count | Should -Be 0
        }

        It 'reuses the legacy case ID and writes only to the candidate repository' {
            $result = Start-ReleaseFixturePairCandidate -LegacyPullRequest '7' -Candidate $script:candidate
            $result.caseId | Should -BeExactly '123-1'
            $result.lane | Should -BeExactly 'Candidate'
            $result.candidate | Should -BeExactly $script:candidate
            $result.activity | Should -BeExactly 'labeled'
            $writes = @($script:calls | Where-Object Method -In 'POST', 'PUT')
            $writes.Token | Select-Object -Unique | Should -BeExactly 'GH_TOKEN'
            $writes.Path | Should -Not -Match 'Legacy'
            @($script:calls | Where-Object { $_.Path -like "$script:legacyApi*" }).Token | Select-Object -Unique |
                Should -BeExactly 'LEGACY_GH_TOKEN'
        }
    }

    Describe 'Get-ReleaseFixturePairEvidence' {
        BeforeEach {
            $repo = @{ id = 1477027955; full_name = $script:cand.name }
            $script:cand.pull = @{
                state            = 'closed'
                merged           = $true
                number           = 7
                commits          = 1
                merge_commit_sha = $script:candidateSquash
                user             = $script:shelly
                base             = @{ ref = 'main'; repo = $repo }
                head             = @{ ref = 'release-fixture/123-1'; repo = $repo; sha = $script:candidateHead }
            }
            $script:cand.squash = @{
                sha     = $script:candidateSquash
                parents = @(@{ sha = $script:mainSha })
                files   = @(@{ filename = 'tests/cases/123-1.json'; status = 'added' })
            }
            $payload = @{ scenario = 'one-step'; candidate = $script:candidate }
            $script:cand.cases = @{ $script:candidateHead = $payload; $script:candidateSquash = $payload }
            $report = New-TestReport -Fields @{
                candidate    = $script:candidate
                event        = 'push'
                activity     = $null
                head         = $script:candidateHead
                source       = $script:candidateSquash
                testedSource = $script:candidateSquash
                run          = 'https://github.com/PSModule/Release-GHRepository-Test/actions/runs/61'
            }
            $script:cand.comments = @($report)
            $script:cand.releases = @(@{ tag_name = 'v0.1.0'; draft = $false; prerelease = $false })
            $script:cand.tags = @(@{ ref = 'refs/tags/v0.1.0' })
            $script:cand.tagSha = @{ 'v0.1.0' = $script:candidateSquash }
        }

        It 'passes when both lanes agree' {
            $result = Get-ReleaseFixturePairEvidence -LegacyPullRequest '7' -CandidatePullRequest '7'
            $result.comparison.match | Should -BeTrue
        }

        It 'returns a tag that points to another commit so the comparison can show it' {
            $script:cand.tagSha['v0.1.0'] = 'f' * 40
            $result = Get-ReleaseFixturePairEvidence -LegacyPullRequest '7' -CandidatePullRequest '7'
            $result.comparison.match | Should -BeFalse
            @($result.comparison.rows | Where-Object { -not $_.match }).check | Should -Contain 'Release target is the lane squash'
        }
    }

    Describe 'Compare-ReleaseFixturePair' {
        BeforeEach {
            $script:evidence = {
                param($Case, $Squash, $Tag)
                @{
                    case    = @{ caseId = $Case; parent = $script:mainSha; source = $Squash }
                    release = @{ tag = $Tag; target = $Squash }
                }
            }
        }

        It 'matches equal tags, case IDs, and parents with different squash commits' {
            $result = Compare-ReleaseFixturePair -Legacy (& $script:evidence '123-1' $script:legacySquash 'v0.1.0') `
                -Candidate (& $script:evidence '123-1' $script:candidateSquash 'v0.1.0')
            $result.match | Should -BeTrue
            $result.rows.Count | Should -Be 4
        }

        It 'reports a <Name> as a visible mismatch' -ForEach @(
            @{ Name = 'tag mismatch'; Case = '123-1'; Tag = 'v0.2.0'; Parent = $null; Check = 'Stable tag' }
            @{ Name = 'case ID mismatch'; Case = '123-2'; Tag = 'v0.1.0'; Parent = $null; Check = 'Case ID' }
            @{ Name = 'parent mismatch'; Case = '123-1'; Tag = 'v0.1.0'; Parent = ('f' * 40); Check = 'Squash parent' }
        ) {
            $other = & $script:evidence $Case $script:candidateSquash $Tag
            if ($Parent) {
                $other.case.parent = $Parent
            }
            $result = Compare-ReleaseFixturePair -Legacy (& $script:evidence '123-1' $script:legacySquash 'v0.1.0') -Candidate $other
            $result.match | Should -BeFalse
            @($result.rows | Where-Object { -not $_.match }).check | Should -Contain $Check
            $result.rows.Count | Should -Be 4
        }

        It 'reports a release target that is not the lane squash' {
            $other = & $script:evidence '123-1' $script:candidateSquash 'v0.1.0'
            $other.release.target = 'f' * 40
            $result = Compare-ReleaseFixturePair -Legacy (& $script:evidence '123-1' $script:legacySquash 'v0.1.0') -Candidate $other
            $result.match | Should -BeFalse
        }
    }
}
