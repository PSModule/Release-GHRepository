#Requires -Version 7.4

BeforeAll {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'scripts', 'ReleaseFixture.psm1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'Get-TestSeedTree.ps1')

    $script:baseline = '750abed0ecab02394554b610dc3aa191e75e3248'
    $script:candidate = 'a' * 40
    $script:mainSha = 'c' * 40
    $script:legacyHead = 'b' * 40
    $script:legacySquash = 'd' * 40
    $script:candidateHead = 'e' * 40
    $script:candidateSquash = '9' * 40
    $script:fixtureApi = '/repos/PSModule/Release-GHRepository-Test'
    $script:fixtureUrl = 'https://github.com/PSModule/Release-GHRepository-Test'
    $script:shelly = @{ id = 314722336; login = 'psmodule-s-shelly[bot]'; type = 'Bot' }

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
            run          = "$script:fixtureUrl/actions/runs/60"
            tag          = 'v0.0.1'
        }
        foreach ($key in $Fields.Keys) {
            $report[$key] = $Fields[$key]
        }
        @{
            user = @{ login = 'github-actions[bot]'; id = 41898282; type = 'Bot' }
            body = ('<!-- release-fixture-result -->', '```json', ($report | ConvertTo-Json -Compress), '```') -join "`n"
        }
    }

    function New-TestPull {
        <#
            .SYNOPSIS
            Create an anonymous merged fixture pull request.
        #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'In-memory.')]
        [OutputType([hashtable])]
        param(
            [Parameter(Mandatory)]
            [int] $Number,

            [Parameter(Mandatory)]
            [string] $CaseId,

            [Parameter(Mandatory)]
            [string] $Head,

            [Parameter(Mandatory)]
            [string] $Squash
        )

        $repo = @{ id = 1477027955; full_name = 'PSModule/Release-GHRepository-Test' }
        @{
            state            = 'closed'
            merged           = $true
            number           = $Number
            commits          = 1
            merge_commit_sha = $Squash
            user             = $script:shelly
            base             = @{ ref = 'main'; repo = $repo }
            head             = @{ ref = "release-fixture/$CaseId"; repo = $repo; sha = $Head }
        }
    }
}

Describe 'Baseline-first pair in one fixture repository' {
    BeforeEach {
        $script:calls = @()
        $script:repo = @{
            main     = $script:legacySquash
            releases = @(@{ tag_name = 'v0.0.1'; draft = $false; prerelease = $false })
            tags     = @(@{ ref = 'refs/tags/v0.0.1' })
            tagSha   = @{ 'v0.0.1' = $script:legacySquash }
            open     = @()
            workflow = $true
            repoId   = 1477027955
            pulls    = @{ 7 = New-TestPull -Number 7 -CaseId '123-1' -Head $script:legacyHead -Squash $script:legacySquash }
            squashes = @{
                $script:legacySquash    = @{
                    sha     = $script:legacySquash
                    parents = @(@{ sha = $script:mainSha })
                    files   = @(@{ filename = 'tests/cases/123-1.json'; status = 'added' })
                }
                $script:candidateSquash = @{
                    sha     = $script:candidateSquash
                    parents = @(@{ sha = $script:legacySquash })
                    files   = @(@{ filename = 'tests/cases/124-1.json'; status = 'added' })
                }
            }
            cases    = @{
                $script:legacyHead      = @{ scenario = 'one-step'; candidate = $script:baseline }
                $script:legacySquash    = @{ scenario = 'one-step'; candidate = $script:baseline }
                $script:candidateHead   = @{ scenario = 'one-step'; candidate = $script:candidate }
                $script:candidateSquash = @{ scenario = 'one-step'; candidate = $script:candidate }
            }
            comments = @{ 7 = @(New-TestReport -Fields @{}) }
        }

        Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture {
            $effectiveMethod = $Method ?? 'GET'
            $script:calls += [pscustomobject] @{ Method = $effectiveMethod; Path = $Path; Token = $TokenVariable }
            if ($Path -cne $script:fixtureApi -and -not $Path.StartsWith("$script:fixtureApi/")) {
                throw "Unexpected repository: $Path"
            }
            $state = $script:repo
            $rest = $Path.Substring($script:fixtureApi.Length)
            $repoInfo = @{ id = $state.repoId; full_name = 'PSModule/Release-GHRepository-Test' }
            switch -Regex ("$effectiveMethod $rest") {
                '\AGET \z' { return @{ id = $state.repoId; full_name = 'PSModule/Release-GHRepository-Test'; default_branch = 'main' } }
                '\AGET /pulls\?state=open\z' { return $state.open }
                '\AGET /git/ref/heads/main\z' { return @{ object = @{ type = 'commit'; sha = $state.main } } }
                '\AGET /git/trees/[0-9a-f]{40}\?recursive=1\z' { return Get-TestSeedTree }
                '\AGET /releases\z' { return $state.releases }
                '\AGET /git/matching-refs/tags\z' { return $state.tags }
                '\AGET /git/ref/tags/(?<tag>.+)\z' { return @{ object = @{ type = 'commit'; sha = $state.tagSha[$Matches.tag] } } }
                '\AGET /git/commits/(?<sha>[0-9a-f]{40})\z' {
                    $commit = @{ sha = $Matches.sha }
                    if ($commit.sha -ceq $script:legacyHead) {
                        $commit.parents = @(@{ sha = $script:mainSha })
                    }
                    return $commit
                }
                '\AGET /compare/' { return @{ status = 'ahead' } }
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
                    $json = ConvertTo-Json -Compress -InputObject $state.cases[$Matches.ref]
                    return @{ type = 'file'; encoding = 'base64'; content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)) }
                }
                '\AGET /contents/\.github/workflows/Legacy-Release-Test\.yml\?ref=' {
                    if (-not $state.workflow) {
                        throw 'GitHub API GET returned HTTP 404.'
                    }
                    return @{ type = 'file' }
                }
                '\AGET /labels/release%3Apatch\z' { return @{ name = 'release:patch' } }
                '\AGET /pulls/(?<number>[0-9]+)\z' { return $state.pulls[[int] $Matches.number] }
                '\AGET /commits/(?<sha>[0-9a-f]{40})\z' { return $state.squashes[$Matches.sha] }
                '\AGET /issues/(?<number>[0-9]+)/comments\z' { return @($state.comments[[int] $Matches.number]) }
                '\APOST /git/refs\z' { return @{ ref = $Body.ref } }
                '\APUT /contents/tests/cases/(?<id>[^/]+)\.json\z' {
                    $script:written = $Body
                    return @{ commit = @{ sha = $script:candidateHead; parents = @(@{ sha = $state.main }) } }
                }
                '\APOST /pulls\z' {
                    return @{
                        number = 12
                        state  = 'open'
                        user   = $script:shelly
                        base   = @{ ref = 'main'; repo = $repoInfo; sha = $state.main }
                        head   = @{ ref = $Body.head; repo = $repoInfo; sha = $script:candidateHead }
                    }
                }
                default { throw "Unexpected request: $effectiveMethod $Path" }
            }
        }
    }

    Describe 'Start-ReleaseFixtureLegacyCase' {
        BeforeEach {
            $script:repo.main = $script:mainSha
            $script:repo.releases = @()
            $script:repo.tags = @()
            $script:repo.tagSha = @{}
        }

        It 'refuses <Name> before writing' -ForEach @(
            @{ Name = 'a release'; Setup = { $script:repo.releases = @(@{ tag_name = 'v1.0.0' }) }; Error = '*no releases*' }
            @{ Name = 'a tag'; Setup = { $script:repo.tags = @(@{ ref = 'refs/tags/v1.0.0' }) }; Error = '*no releases*' }
            @{
                Name  = 'an open fixture pull request'
                Setup = { $script:repo.open = @(New-TestPull -Number 3 -CaseId '1-1' -Head ('1' * 40) -Squash ('2' * 40)) }
                Error = '*already open*'
            }
            @{ Name = 'a fixture without the legacy workflow'; Setup = { $script:repo.workflow = $false }; Error = '*HTTP 404*' }
            @{ Name = 'another repository identity'; Setup = { $script:repo.repoId = 5 }; Error = '*identity*' }
        ) {
            & $Setup
            { Start-ReleaseFixtureLegacyCase -CaseId '123-1' } | Should -Throw $Error
            @($script:calls | Where-Object Method -In 'POST', 'PUT').Count | Should -Be 0
        }

        It 'opens only the pinned one-step case with the one fixture token' {
            $result = Start-ReleaseFixtureLegacyCase -CaseId '123-1'
            $result.lane | Should -BeExactly 'Legacy'
            $result.candidate | Should -BeExactly $script:baseline
            $result.label | Should -BeExactly 'release:patch'
            $writes = @($script:calls | Where-Object Method -In 'POST', 'PUT')
            $writes.Count | Should -Be 3
            $script:calls.Token | Select-Object -Unique | Should -BeExactly 'GH_TOKEN'
            $case = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($script:written.content)) | ConvertFrom-Json -AsHashtable
            $case.scenario | Should -BeExactly 'one-step'
            $case.candidate | Should -BeExactly $script:baseline
        }

        It 'links the opened pull request when the label request fails' {
            Mock Start-ReleaseFixtureLegacyCase {
                @{
                    number    = 12
                    url       = 'https://github.com/PSModule/Release-GHRepository-Test/pull/12'
                    caseId    = '123-1'
                    candidate = '750abed0ecab02394554b610dc3aa191e75e3248'
                    head      = 'b' * 40
                }
            }
            Mock Add-ReleaseFixtureLabel { throw 'GitHub API POST returned HTTP 403.' }

            $driver = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'scripts', 'Invoke-ReleaseFixture.ps1'
            $summary = Join-Path -Path $TestDrive -ChildPath 'summary.md'
            Set-Content -LiteralPath $summary -Value ''
            $dispatch = @{
                GITHUB_EVENT_NAME   = 'workflow_dispatch'
                GITHUB_REPOSITORY   = 'PSModule/Release-GHRepository'
                GITHUB_REF          = 'refs/heads/main'
                GITHUB_RUN_ID       = '123'
                GITHUB_RUN_ATTEMPT  = '1'
                GITHUB_STEP_SUMMARY = $summary
                GH_TOKEN            = $null
            }
            $previous = @{}
            try {
                foreach ($name in $dispatch.Keys) {
                    $previous[$name] = [Environment]::GetEnvironmentVariable($name)
                    [Environment]::SetEnvironmentVariable($name, $dispatch[$name])
                }
                { & $driver -Mode StartLegacy -Confirm:$false } | Should -Throw '*HTTP 403*'
                $text = Get-Content -LiteralPath $summary -Raw
                $text | Should -MatchExactly ([regex]::Escape("$script:fixtureUrl/pull/12"))
                $text | Should -Not -Match 'Approve and squash merge'
            } finally {
                foreach ($name in $previous.Keys) {
                    [Environment]::SetEnvironmentVariable($name, $previous[$name])
                }
            }
        }
    }

    Describe 'Start-ReleaseFixturePairCandidate' {
        It 'refuses <Name> before writing' -ForEach @(
            @{ Name = 'a missing legacy report'; Setup = { $script:repo.comments[7] = @() }; Error = '*No matching*' }
            @{
                Name  = 'a stale report for another head'
                Setup = { $script:repo.comments[7] = @(New-TestReport -Fields @{ head = 'f' * 40 }) }
                Error = '*No matching*'
            }
            @{
                Name  = 'a report with another baseline'
                Setup = { $script:repo.comments[7] = @(New-TestReport -Fields @{ candidate = $script:candidate }) }
                Error = '*No matching*'
            }
            @{
                Name  = 'an unsuccessful oracle'
                Setup = { $script:repo.comments[7] = @(New-TestReport -Fields @{ oracle = 'failure' }) }
                Error = '*oracle*'
            }
            @{
                Name  = 'a report without the stable tag'
                Setup = { $script:repo.comments[7] = @(New-TestReport -Fields @{ tag = $null }) }
                Error = '*stable tag*'
            }
            @{
                Name  = 'a run outside the fixture repository'
                Setup = {
                    $run = 'https://github.com/PSModule/Release-GHRepository/actions/runs/60'
                    $script:repo.comments[7] = @(New-TestReport -Fields @{ run = $run })
                }
                Error = '*run URL*'
            }
            @{
                Name  = 'a legacy tag that is not the first patch'
                Setup = {
                    $script:repo.comments[7] = @(New-TestReport -Fields @{ tag = 'v0.1.0' })
                    $script:repo.releases = @(@{ tag_name = 'v0.1.0'; draft = $false; prerelease = $false })
                    $script:repo.tags = @(@{ ref = 'refs/tags/v0.1.0' })
                    $script:repo.tagSha = @{ 'v0.1.0' = $script:legacySquash }
                }
                Error = '*v0.0.1*'
            }
            @{ Name = 'a tag that does not point to the squash'; Setup = { $script:repo.tagSha['v0.0.1'] = 'f' * 40 }; Error = '*not the squash*' }
            @{
                Name  = 'an unrelated second release'
                Setup = { $script:repo.releases += @{ tag_name = 'v0.0.2'; draft = $false; prerelease = $false } }
                Error = '*only the stable release*'
            }
            @{
                Name  = 'a legacy case with another action pin'
                Setup = {
                    $other = @{ scenario = 'one-step'; candidate = $script:candidate }
                    $script:repo.cases[$script:legacySquash] = $other
                    $script:repo.cases[$script:legacyHead] = $other
                }
                Error = '*pinned baseline*'
            }
            @{ Name = 'a main that moved after the legacy squash'; Setup = { $script:repo.main = 'f' * 40 }; Error = '*legacy squash*' }
            @{
                Name  = 'a legacy squash on a different base from the original case'
                Setup = { $script:repo.squashes[$script:legacySquash].parents = @(@{ sha = 'f' * 40 }) }
                Error = '*legacy squash parent*original case base*'
            }
            @{
                Name  = 'an open fixture pull request'
                Setup = { $script:repo.open = @(New-TestPull -Number 4 -CaseId '2-1' -Head ('1' * 40) -Squash ('2' * 40)) }
                Error = '*already open*'
            }
        ) {
            & $Setup
            { Start-ReleaseFixturePairCandidate -LegacyPullRequest '7' -Candidate $script:candidate -CaseId '124-1' } | Should -Throw $Error
            @($script:calls | Where-Object Method -In 'POST', 'PUT').Count | Should -Be 0
        }

        It 'refuses <Name> before writing' -ForEach @(
            @{ Name = 'the legacy case ID'; Candidate = ('a' * 40); CaseId = '123-1'; Error = '*different case ID*' }
            @{ Name = 'the legacy action pin'; Candidate = '750abed0ecab02394554b610dc3aa191e75e3248'; CaseId = '124-1'; Error = '*legacy workflow*' }
        ) {
            { Start-ReleaseFixturePairCandidate -LegacyPullRequest '7' -Candidate $Candidate -CaseId $CaseId } | Should -Throw $Error
            @($script:calls | Where-Object Method -In 'POST', 'PUT').Count | Should -Be 0
        }

        It 'opens a distinct case on the legacy squash with the one fixture token' {
            $result = Start-ReleaseFixturePairCandidate -LegacyPullRequest '7' -Candidate $script:candidate -CaseId '124-1'
            $result.caseId | Should -BeExactly '124-1'
            $result.lane | Should -BeExactly 'Candidate'
            $result.candidate | Should -BeExactly $script:candidate
            $result.activity | Should -BeExactly 'labeled'
            @($script:calls | Where-Object Method -In 'POST', 'PUT').Count | Should -Be 3
            $script:calls.Token | Select-Object -Unique | Should -BeExactly 'GH_TOKEN'
        }
    }

    Describe 'Get-ReleaseFixturePairEvidence' {
        BeforeEach {
            $script:repo.main = $script:candidateSquash
            $script:repo.pulls[12] = New-TestPull -Number 12 -CaseId '124-1' -Head $script:candidateHead -Squash $script:candidateSquash
            $script:repo.releases += @{ tag_name = 'v0.0.2'; draft = $false; prerelease = $false }
            $script:repo.tags += @{ ref = 'refs/tags/v0.0.2' }
            $script:repo.tagSha['v0.0.2'] = $script:candidateSquash
            $script:repo.comments[12] = @(
                New-TestReport -Fields @{
                    caseId       = '124-1'
                    candidate    = $script:candidate
                    event        = 'push'
                    activity     = $null
                    head         = $script:candidateHead
                    source       = $script:candidateSquash
                    testedSource = $script:candidateSquash
                    run          = "$script:fixtureUrl/actions/runs/61"
                    tag          = 'v0.0.2'
                }
            )
        }

        It 'passes when each release is relative to its own starting version' {
            $result = Get-ReleaseFixturePairEvidence -LegacyPullRequest '7' -CandidatePullRequest '12'
            $result.comparison.match | Should -BeTrue
            $result.legacy.release.tag | Should -BeExactly 'v0.0.1'
            $result.candidate.release.tag | Should -BeExactly 'v0.0.2'
            $script:calls.Token | Select-Object -Unique | Should -BeExactly 'GH_TOKEN'
        }

        It 'returns a candidate tag that points to another commit so the comparison can show it' {
            $script:repo.tagSha['v0.0.2'] = 'f' * 40
            $result = Get-ReleaseFixturePairEvidence -LegacyPullRequest '7' -CandidatePullRequest '12'
            $result.comparison.match | Should -BeFalse
            @($result.comparison.rows | Where-Object { -not $_.match }).check | Should -Contain 'Candidate release target is its squash'
        }

        It 'returns a candidate squash that does not follow the legacy squash' {
            $script:repo.squashes[$script:candidateSquash].parents = @(@{ sha = $script:mainSha })
            $result = Get-ReleaseFixturePairEvidence -LegacyPullRequest '7' -CandidatePullRequest '12'
            $result.comparison.match | Should -BeFalse
            @($result.comparison.rows | Where-Object { -not $_.match }).check | Should -Contain 'Candidate squash parent is the legacy squash'
        }

        It 'rejects an unrelated release in the inventory' {
            $script:repo.releases += @{ tag_name = 'v0.0.3'; draft = $false; prerelease = $false }
            { Get-ReleaseFixturePairEvidence -LegacyPullRequest '7' -CandidatePullRequest '12' } | Should -Throw '*only the stable release*'
        }
    }

    Describe 'Compare-ReleaseFixturePair' {
        BeforeEach {
            $script:evidence = {
                param($Case, $Parent, $Squash, $Tag)
                @{
                    case    = @{ caseId = $Case; parent = $Parent; source = $Squash }
                    release = @{ tag = $Tag; target = $Squash }
                }
            }
            $script:legacyEvidence = & $script:evidence '123-1' $script:mainSha $script:legacySquash 'v0.0.1'
        }

        It 'matches a sequential patch release' {
            $other = & $script:evidence '124-1' $script:legacySquash $script:candidateSquash 'v0.0.2'
            $result = Compare-ReleaseFixturePair -Legacy $script:legacyEvidence -Candidate $other
            $result.match | Should -BeTrue
            $result.rows.Count | Should -Be 6
        }

        It 'reports a <Name> as a visible mismatch' -ForEach @(
            @{ Name = 'repeated case ID'; Case = '123-1'; Parent = ('d' * 40); Tag = 'v0.0.2'; Check = 'Case IDs differ' }
            @{ Name = 'wrong parent'; Case = '124-1'; Parent = ('f' * 40); Tag = 'v0.0.2'; Check = 'Candidate squash parent is the legacy squash' }
            @{
                Name   = 'wrong increment'
                Case   = '124-1'
                Parent = ('d' * 40)
                Tag    = 'v0.1.0'
                Check  = 'Candidate tag is the legacy tag plus one patch'
            }
        ) {
            $other = & $script:evidence $Case $Parent $script:candidateSquash $Tag
            $result = Compare-ReleaseFixturePair -Legacy $script:legacyEvidence -Candidate $other
            $result.match | Should -BeFalse
            @($result.rows | Where-Object { -not $_.match }).check | Should -Contain $Check
            $result.rows.Count | Should -Be 6
        }
    }
}
