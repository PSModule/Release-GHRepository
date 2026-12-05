#Requires -Version 7.4

BeforeAll {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'scripts', 'ReleaseFixture.psm1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'Get-TestSeedTree.ps1')

    $script:candidate = 'a' * 40
    $script:headSha = 'b' * 40
    $script:mainSha = 'c' * 40
    $script:squashSha = 'd' * 40
    $script:producer = '/repos/PSModule/Release-GHRepository'
    $script:fixture = '/repos/PSModule/Release-GHRepository-Test'
    $script:runUrl = 'https://github.com/PSModule/Release-GHRepository-Test/actions/runs/50'
    $script:fixtureRepo = @{ id = 1477027955; full_name = 'PSModule/Release-GHRepository-Test' }
    $script:shelly = @{ id = 314722336; login = 'psmodule-s-shelly[bot]'; type = 'Bot' }
    $script:contract = @{
        schema          = 2
        scenarios       = @{
            preview              = 'release:patch'
            staged               = 'release:patch'
            'one-step'           = 'release:patch'
            'configured-default' = ''
            'missing-decision'   = ''
            skip                 = 'release:skip'
            'ci-failure'         = 'release:patch'
        }
        legacyScenarios = @{
            'legacy-patch'      = 'release:patch'
            'legacy-minor'      = 'release:minor'
            'legacy-major'      = 'release:major'
            'legacy-no-release' = 'NoRelease'
            'legacy-auto-on'    = ''
            'legacy-auto-off'   = ''
            'legacy-settings'   = ''
            'legacy-prerelease' = 'prerelease'
        }
    }

    function ConvertTo-TestReportComment {
        <#
            .SYNOPSIS
            Create an anonymous report comment with selected field overrides.
        #>
        [OutputType([hashtable])]
        [CmdletBinding()]
        param(
            [Parameter()]
            [hashtable] $Fields = @{},

            [Parameter()]
            [long] $AuthorId = 41898282
        )

        $report = @{
            schema       = 2
            caseId       = '123-2'
            candidate    = $script:candidate
            scenario     = 'staged'
            event        = 'pull_request'
            activity     = 'labeled'
            head         = $script:headSha
            source       = $script:mainSha
            testedSource = $script:mainSha
            verified     = $true
            oracle       = 'success'
            run          = $script:runUrl
            tag          = $null
        }
        foreach ($key in $Fields.Keys) {
            $report[$key] = $Fields[$key]
        }
        @{
            user = @{ login = 'github-actions[bot]'; id = $AuthorId; type = 'Bot' }
            body = (
                '<!-- release-fixture-result -->',
                '```json',
                ($report | ConvertTo-Json -Compress),
                '```'
            ) -join "`n"
        }
    }
}

Describe 'Resolve-ReleaseFixtureCandidate' {
    BeforeEach {
        $script:producerRepo = @{ id = 100; full_name = 'PSModule/Release-GHRepository' }
        $script:dispatchSha = 'e' * 40
        $script:pull = @{
            number = 109
            state  = 'open'
            base   = @{ ref = 'main'; repo = $script:producerRepo }
            head   = @{ ref = 'topic'; repo = $script:producerRepo; sha = $script:candidate }
        }
        $action = @'
name: Test release action
inputs: {Mode: {}, DefaultBump: {}, ReleasePlan: {}, WhatIf: {}}
outputs:
  Decision: {value: release}
  BumpSource: {value: 'release:patch'}
  ReleaseVersion: {value: '1.0.0'}
  ReleasePlan: {value: '{}'}
'@
        $script:candidateMetadataPath = "$script:producer/contents/action.yml?ref=$script:candidate"
        $script:mainMetadataPath = "$script:producer/contents/action.yml?ref=$script:mainSha"
        $script:dispatchMetadataPath = "$script:producer/contents/action.yml?ref=$script:dispatchSha"
        $script:metadata = @{
            $script:candidateMetadataPath = $action
            $script:mainMetadataPath      = $action
            $script:dispatchMetadataPath  = $action
        }

        Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture {
            if ($Method -and $Method -ne 'GET') {
                throw 'Expected a read-only request.'
            }
            switch ($Path) {
                "$script:producer/pulls/109" { $script:pull }
                "$script:producer/git/ref/heads/main" { @{ object = @{ type = 'commit'; sha = $script:mainSha } } }
                default {
                    if (-not $script:metadata.ContainsKey($Path)) {
                        throw "Unexpected request: $Path"
                    }
                    @{
                        type     = 'file'
                        encoding = 'base64'
                        content  = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($script:metadata[$Path]))
                    }
                }
            }
        }
    }

    It 'uses the exact producer pull request head' {
        Resolve-ReleaseFixtureCandidate -PullRequest '109' -DispatchSha $script:dispatchSha | Should -BeExactly $script:candidate
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 1 -Exactly -ParameterFilter {
            $Path -ceq $script:candidateMetadataPath
        }
    }

    It 'checks the contract at the expected pull request head' {
        Resolve-ReleaseFixtureCandidate -PullRequest '109' -ExpectedHead $script:candidate | Should -BeExactly $script:candidate
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 1 -Exactly -ParameterFilter {
            $Path -ceq $script:candidateMetadataPath
        }
    }

    It 'rejects a stale request instead of selecting the new pull request head' {
        { Resolve-ReleaseFixtureCandidate -PullRequest '109' -ExpectedHead $script:headSha } | Should -Throw '*expected head*'
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Path -ceq $script:candidateMetadataPath
        }
    }

    It 'uses the dispatched commit when main advances before the job starts' {
        Resolve-ReleaseFixtureCandidate -DispatchSha $script:dispatchSha | Should -BeExactly $script:dispatchSha
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 1 -Exactly -ParameterFilter {
            $Path -ceq $script:dispatchMetadataPath
        }
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Path -ceq "$script:producer/git/ref/heads/main"
        }
    }

    It 'rejects an invalid dispatch SHA (<Name>) before making a request' -ForEach @(
        @{ Name = 'missing'; Sha = '' }
        @{ Name = 'branch name'; Sha = 'refs/heads/main' }
    ) {
        { Resolve-ReleaseFixtureCandidate -DispatchSha $Sha } | Should -Throw '*exact dispatch commit SHA*'
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly
    }

    It 'requires a compatible candidate_pr if the dispatch commit does not support the fixture contract' {
        $script:metadata[$script:dispatchMetadataPath] = 'inputs: {WhatIf: {description: Preview}}'
        { Resolve-ReleaseFixtureCandidate -DispatchSha $script:dispatchSha } | Should -Throw '*candidate_pr*'
    }

    It 'rejects a producer pull request that does not declare the required version output' {
        $action = $script:metadata[$script:candidateMetadataPath]
        $script:metadata[$script:candidateMetadataPath] = $action.Replace('  ReleaseVersion:', '  LegacyVersion:')
        { Resolve-ReleaseFixtureCandidate -PullRequest '109' } | Should -Throw '*outputs.ReleaseVersion*'
    }

    It 'rejects malformed candidate action metadata' {
        $script:metadata[$script:candidateMetadataPath] = 'inputs: {'
        { Resolve-ReleaseFixtureCandidate -PullRequest '109' } | Should -Throw '*action.yml*'
    }

    It 'rejects a fork even when the head SHA is available' {
        $script:pull.head.repo = @{ id = 101; full_name = 'example/Release-GHRepository' }
        { Resolve-ReleaseFixtureCandidate -PullRequest '109' } | Should -Throw '*open same-repository*'
    }

    It 'rejects a pull request not targeting main' {
        $script:pull.base.ref = 'maintenance'
        { Resolve-ReleaseFixtureCandidate -PullRequest '109' } | Should -Throw '*open same-repository*'
    }

    It 'rejects a closed pull request' {
        $script:pull.state = 'closed'
        { Resolve-ReleaseFixtureCandidate -PullRequest '109' } | Should -Throw '*open same-repository*'
    }

    It 'rejects an arbitrary ref in place of a number before making a request' {
        { Resolve-ReleaseFixtureCandidate -PullRequest 'refs/heads/topic' } | Should -Throw
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly
    }
}

Describe 'Find-ReleaseFixtureReport' {
    BeforeEach {
        $script:case = @{
            caseId    = '123-2'
            candidate = $script:candidate
            scenario  = 'staged'
            event     = 'pull_request'
            activity  = 'labeled'
            head      = $script:headSha
        }
    }

    It 'selects the exact labeled report instead of older or unrelated reports' {
        $comments = @(
            (ConvertTo-TestReportComment -Fields @{ head = 'f' * 40 }),
            (ConvertTo-TestReportComment -Fields @{ activity = 'opened' }),
            (ConvertTo-TestReportComment),
            (ConvertTo-TestReportComment -Fields @{ caseId = '123-1' }),
            (ConvertTo-TestReportComment -Fields @{ candidate = 'f' * 40 }),
            (ConvertTo-TestReportComment -Fields @{ scenario = 'one-step' }),
            (ConvertTo-TestReportComment -AuthorId 100)
        )
        $result = Find-ReleaseFixtureReport -Comments $comments -Case $script:case
        $result.run | Should -BeExactly $script:runUrl
        ($null -eq $result.tag) | Should -BeTrue
    }

    It 'does not accept a report that copies the bot login with a different author ID' {
        $comments = @(ConvertTo-TestReportComment -AuthorId 100)
        Find-ReleaseFixtureReport -Comments $comments -Case $script:case | Should -BeNullOrEmpty
    }

    It 'accepts an opened missing-decision report with no tag and a failed workflow' {
        $script:case.scenario = 'missing-decision'
        $script:case.activity = 'opened'
        $fields = @{
            scenario   = 'missing-decision'
            activity   = 'opened'
            conclusion = 'failure'
            tag        = $null
        }
        $comments = @(
            (ConvertTo-TestReportComment -Fields $fields),
            @{ user = $null; body = 'Unrelated comment from a deleted user.' }
        )
        $result = Find-ReleaseFixtureReport -Comments $comments -Case $script:case
        $result.run | Should -BeExactly $script:runUrl
        $result.tag | Should -BeNullOrEmpty
    }

    It 'does not accept a report for another push SHA' {
        $script:case.event = 'push'
        $script:case.source = $script:squashSha
        $comments = @(ConvertTo-TestReportComment -Fields @{ event = 'push' })
        Find-ReleaseFixtureReport -Comments $comments -Case $script:case | Should -BeNullOrEmpty
    }

    It 'accepts successful push evidence at the exact squash SHA despite workflow failure' {
        $script:case.event = 'push'
        $script:case.scenario = 'ci-failure'
        $script:case.source = $script:squashSha
        $comments = @(ConvertTo-TestReportComment -Fields @{
                event        = 'push'
                activity     = $null
                scenario     = 'ci-failure'
                source       = $script:squashSha
                testedSource = $script:squashSha
                conclusion   = 'failure'
                tag          = $null
            })
        $result = Find-ReleaseFixtureReport -Comments $comments -Case $script:case
        $result.run | Should -BeExactly $script:runUrl
        $result.tag | Should -BeNullOrEmpty
    }

    It 'rejects <Name> on the latest matching report' -ForEach @(
        @{ Name = 'a different tested SHA'; Fields = @{ testedSource = ('f' * 40) }; ExpectedError = '*testedSource*' }
        @{ Name = 'a string in place of a boolean'; Fields = @{ verified = 'true' }; ExpectedError = '*verified*' }
        @{ Name = 'a failed verification'; Fields = @{ verified = $false }; ExpectedError = '*verified*' }
        @{ Name = 'an unsuccessful oracle'; Fields = @{ oracle = 'failure' }; ExpectedError = '*oracle*' }
        @{ Name = 'a run URL outside the fixture'; Fields = @{ run = 'https://example.invalid/actions/runs/50' }; ExpectedError = '*run URL*' }
    ) {
        $comments = @((ConvertTo-TestReportComment), (ConvertTo-TestReportComment -Fields $Fields))
        { Find-ReleaseFixtureReport -Comments $comments -Case $script:case } | Should -Throw $ExpectedError
    }

    It 'rejects a non-null tag in a <Name> report' -ForEach @(
        @{ Name = 'pull request'; Scenario = 'staged'; Event = 'pull_request' }
        @{ Name = 'preview push'; Scenario = 'preview'; Event = 'push' }
        @{ Name = 'skip push'; Scenario = 'skip'; Event = 'push' }
    ) {
        $script:case.scenario = $Scenario
        $script:case.event = $Event
        $script:case.source = $script:squashSha
        $comments = @(ConvertTo-TestReportComment -Fields @{
                scenario     = $Scenario
                event        = $Event
                source       = $script:squashSha
                testedSource = $script:squashSha
                tag          = 'v1.2.3'
            })
        { Find-ReleaseFixtureReport -Comments $comments -Case $script:case } | Should -Throw '*tag*'
    }

    It 'rejects a staged push report without its published stable tag' {
        $script:case.event = 'push'
        $script:case.source = $script:squashSha
        $comments = @(ConvertTo-TestReportComment -Fields @{
                event        = 'push'
                source       = $script:squashSha
                testedSource = $script:squashSha
                tag          = $null
            })
        { Find-ReleaseFixtureReport -Comments $comments -Case $script:case } | Should -Throw '*stable tag*'
    }

    It 'reports the stable tag from a verified staged push' {
        $script:case.event = 'push'
        $script:case.source = $script:squashSha
        $comments = @(ConvertTo-TestReportComment -Fields @{
                event        = 'push'
                source       = $script:squashSha
                testedSource = $script:squashSha
                tag          = 'v1.2.3'
            })
        (Find-ReleaseFixtureReport -Comments $comments -Case $script:case).tag | Should -BeExactly 'v1.2.3'
    }

    It 'requires a labeled prerelease report for the exact head and first tag in its series' {
        $script:case.lane = 'Legacy'
        $script:case.scenario = 'legacy-prerelease'
        $script:case.source = $script:headSha
        $fields = @{ scenario = 'legacy-prerelease'; publish = 'success'; tag = 'v1.2.3-releasefixture1232.1' }
        $comments = @(ConvertTo-TestReportComment -Fields $fields)
        Find-ReleaseFixtureReport -Comments $comments -Case $script:case | Should -BeNullOrEmpty

        $fields.source = $fields.testedSource = $script:headSha
        $comments = @(ConvertTo-TestReportComment -Fields $fields)
        (Find-ReleaseFixtureReport -Comments $comments -Case $script:case).tag | Should -BeExactly $fields.tag

        $fields.tag = 'v1.2.3-releasefixture1232.2'
        $comments = @(ConvertTo-TestReportComment -Fields $fields)
        { Find-ReleaseFixtureReport -Comments $comments -Case $script:case } | Should -Throw '*prerelease tag*'
    }

    It 'requires action failure and an unchanged inventory report for legacy-auto-off' {
        $script:case.lane = 'Legacy'
        $script:case.scenario = 'legacy-auto-off'
        $script:case.activity = 'closed'
        $script:case.source = $script:squashSha
        $fields = @{
            scenario     = 'legacy-auto-off'
            activity     = 'closed'
            source       = $script:squashSha
            testedSource = $script:squashSha
            publish      = 'failure'
        }
        $comments = @(ConvertTo-TestReportComment -Fields $fields)
        (Find-ReleaseFixtureReport -Comments $comments -Case $script:case).publish | Should -BeExactly 'failure'

        $fields.publish = 'success'
        $comments = @(ConvertTo-TestReportComment -Fields $fields)
        { Find-ReleaseFixtureReport -Comments $comments -Case $script:case } | Should -Throw '*failure*'
    }
}

Describe 'Assert-ReleaseFixtureSeed' {
    BeforeEach {
        $script:fixtureTree = Get-TestSeedTree
        Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture { $script:fixtureTree }
    }

    It 'covers the hidden workflow files with the blob SHAs that the fixture API returned' {
        # The unchanged files use blob SHAs recorded from fixture main d1a37576.
        $known = @{
            '.github/workflows/Legacy-Baseline.yml' = '12eeefd061b223e47fc20a88e473cc5fadd2df99'
            '.github/workflows/Release-Test.yml'    = '3d598ba59a8ef49f7224cfd70339310a2301b286'
        }
        $seedRoot = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'fixtures', 'release-fixture', 'seed'
        $legacyWorkflow = Join-Path -Path $seedRoot -ChildPath '.github' -AdditionalChildPath 'workflows', 'Legacy-Release-Test.yml'
        $known['.github/workflows/Legacy-Release-Test.yml'] = git hash-object --no-filters -- $legacyWorkflow
        if ($LASTEXITCODE -ne 0) {
            throw "Git could not hash the legacy fixture workflow at $legacyWorkflow."
        }
        $seed = InModuleScope ReleaseFixture { Get-ReleaseFixtureSeed }
        foreach ($path in $known.Keys) {
            $seed[$path] | Should -BeExactly $known[$path]
        }
        { Assert-ReleaseFixtureSeed -Main $script:mainSha } | Should -Not -Throw
    }

    It 'rejects a fixture file that only differs in letter case' {
        $entry = $script:fixtureTree.tree | Where-Object path -CEQ 'tests/FixtureContract.json'
        $entry.path = 'tests/fixturecontract.json'
        $message = '*missing: tests/FixtureContract.json*unexpected: tests/fixturecontract.json*'
        { Assert-ReleaseFixtureSeed -Main $script:mainSha } | Should -Throw $message
    }

    It 'rejects a fixture file with another mode' {
        $script:fixtureTree.tree[0].mode = '120000'
        { Assert-ReleaseFixtureSeed -Main $script:mainSha } | Should -Throw '*drifted*'
    }
}

Describe 'Start-ReleaseFixtureCase' {
    BeforeEach {
        $script:active = @()
        $script:releases = @()
        $script:prBody = $null
        $script:caseWrite = $null
        $script:contractAtMain = $false
        $script:fixtureTree = Get-TestSeedTree

        Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture {
            $effectiveMethod = $Method ?? 'GET'
            switch ("$effectiveMethod $Path") {
                "GET $script:fixture" { $script:fixtureRepo + @{ default_branch = 'main' } }
                "GET $script:fixture/git/trees/${script:mainSha}?recursive=1" { $script:fixtureTree }
                "GET $script:fixture/pulls?state=open" { $script:active }
                "GET $script:fixture/git/ref/heads/main" { @{ object = @{ type = 'commit'; sha = $script:mainSha } } }
                "GET $script:fixture/contents/tests/FixtureContract.json?ref=$script:mainSha" {
                    $script:contractAtMain = $true
                    $json = ConvertTo-Json -InputObject $script:contract -Depth 4 -Compress
                    @{
                        type     = 'file'
                        encoding = 'base64'
                        content  = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
                    }
                }
                "GET $script:fixture/releases" { $script:releases }
                "GET $script:fixture/git/ref/tags/v1.10.0" { @{ object = @{ type = 'tag'; sha = ('f' * 40) } } }
                "GET $script:fixture/git/tags/$('f' * 40)" { @{ object = @{ type = 'commit'; sha = $script:squashSha } } }
                "GET $script:fixture/git/commits/$script:squashSha" { @{ sha = $script:squashSha } }
                "GET $script:fixture/compare/$script:squashSha...$script:mainSha" { @{ status = 'ahead' } }
                "GET $script:fixture/labels/release%3Apatch" { @{ name = 'release:patch' } }
                "GET $script:fixture/labels/prerelease" { throw 'GitHub API returned HTTP 404 for prerelease.' }
                "GET $script:fixture/labels/NoRelease" { throw 'GitHub API returned HTTP 404 for NoRelease.' }
                "POST $script:fixture/git/refs" {
                    if (-not $script:contractAtMain -or $Body.ref -cne 'refs/heads/release-fixture/123-2' -or
                        $Body.sha -cne $script:mainSha) {
                        throw 'Expected a new branch at the main SHA used to read the contract.'
                    }
                    @{ ref = $Body.ref; object = @{ sha = $Body.sha } }
                }
                "PUT $script:fixture/contents/tests/cases/123-2.json" {
                    $script:caseWrite = $Body
                    @{
                        commit = @{ sha = $script:headSha; parents = @(@{ sha = $script:mainSha }) }
                    }
                }
                "POST $script:fixture/pulls" {
                    $script:prBody = $Body.body
                    @{
                        number = 40
                        state  = 'open'
                        user   = $script:shelly
                        base   = @{ ref = 'main'; repo = $script:fixtureRepo; sha = $script:mainSha }
                        head   = @{ ref = $Body.head; repo = $script:fixtureRepo; sha = $script:headSha }
                    }
                }
                default { throw "Unexpected request: $Method $Path" }
            }
        }
    }

    It 'refuses to write when the trusted fixture files drifted from the seed' {
        $script:fixtureTree.tree[0].sha = 'e' * 40
        { Start-ReleaseFixtureCase -Scenario 'staged' -Candidate $script:candidate -CaseId '123-2' } |
            Should -Throw '*drifted*'
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Method -in 'POST', 'PUT'
        }
    }

    It 'refuses to write when a trusted fixture file is missing' {
        $script:fixtureTree.tree = @($script:fixtureTree.tree | Select-Object -Skip 1)
        { Start-ReleaseFixtureCase -Scenario 'staged' -Candidate $script:candidate -CaseId '123-2' } |
            Should -Throw '*missing*'
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Method -in 'POST', 'PUT'
        }
    }

    It 'refuses to write when the fixture contains an unseeded file at <Path>' -ForEach @(
        @{ Path = 'tests/Extra.ps1'; Mode = '100644' }
        @{ Path = '.github/auto-release.yml'; Mode = '100644' }
        @{ Path = 'tests/cases/Extra.Tests.ps1'; Mode = '100644' }
        @{ Path = 'tests/cases/122-1.json'; Mode = '120000' }
    ) {
        $script:fixtureTree.tree += @{ type = 'blob'; mode = $Mode; path = $Path; sha = 'e' * 40 }
        { Start-ReleaseFixtureCase -Scenario 'staged' -Candidate $script:candidate -CaseId '123-2' } |
            Should -Throw '*unexpected*'
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Method -in 'POST', 'PUT'
        }
    }

    It 'allows synthetic JSON cases and known repository metadata outside the seed' {
        $script:fixtureTree.tree += @{ type = 'blob'; mode = '100644'; path = 'tests/cases/122-1.json'; sha = 'e' * 40 }
        $script:fixtureTree.tree += @{ type = 'blob'; mode = '100644'; path = 'README.md'; sha = 'e' * 40 }
        (Start-ReleaseFixtureCase -Scenario 'staged' -Candidate $script:candidate -CaseId '123-2').number | Should -Be 40
    }

    It 'uses initial with no published stable release and adds only the candidate case' {
        $result = Start-ReleaseFixtureCase -Scenario 'staged' -Candidate $script:candidate -CaseId '123-2'
        $script:prBody -split "`n" | Should -Contain "<!-- release-range: initial...$script:mainSha -->"
        $result.nextPatchTag | Should -BeExactly 'v0.0.1'
        $script:caseWrite.branch | Should -BeExactly 'release-fixture/123-2'
        $script:caseWrite.ContainsKey('sha') | Should -BeFalse
        $caseData = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($script:caseWrite.content)) |
            ConvertFrom-Json -AsHashtable
        $caseData.Count | Should -Be 2
        $caseData.scenario | Should -BeExactly 'staged'
        $caseData.candidate | Should -BeExactly $script:candidate
        $result.head | Should -BeExactly $script:headSha
        $result.activity | Should -BeExactly 'labeled'
    }

    It 'uses the peeled commit of the greatest published stable tag' {
        $script:releases = @(
            @{ tag_name = 'v1.10.0'; draft = $false; prerelease = $false },
            @{ tag_name = 'v1.9.9'; draft = $false; prerelease = $false },
            @{ tag_name = 'v3.0.0'; draft = $true; prerelease = $false },
            @{ tag_name = 'v2.0.0'; draft = $false; prerelease = $true },
            @{ tag_name = 'v4'; draft = $false; prerelease = $false }
        )
        $result = Start-ReleaseFixtureCase -Scenario 'staged' -Candidate $script:candidate -CaseId '123-2'
        $script:prBody -split "`n" | Should -Contain "<!-- release-range: $script:squashSha...$script:mainSha -->"
        $result.nextPatchTag | Should -BeExactly 'v1.10.1'
    }

    It 'refuses <Name> until main itself is the published stable source' -ForEach @(
        @{ Name = 'configured-default' }
        @{ Name = 'missing-decision' }
    ) {
        $script:releases = @(@{ tag_name = 'v1.10.0'; draft = $false; prerelease = $false })
        { Start-ReleaseFixtureCase -Scenario $Name -Candidate $script:candidate -CaseId '123-2' } |
            Should -Throw '*published stable source*'
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Method -in 'POST', 'PUT'
        }
    }

    It 'refuses to create a legacy case without its exact <Label> label' -ForEach @(
        @{ Name = 'legacy-prerelease'; Label = 'prerelease' }
        @{ Name = 'legacy-no-release'; Label = 'NoRelease' }
    ) {
        $script:releases = @(@{ tag_name = 'v1.10.0'; draft = $false; prerelease = $false })
        $pin = '750abed0ecab02394554b610dc3aa191e75e3248'
        { Start-ReleaseFixtureCase -Scenario $Name -Candidate $pin -CaseId '123-2' -Lane Legacy } |
            Should -Throw "*$Label*"
        Should -Invoke Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Method -in 'POST', 'PUT'
        }
    }

    It 'refuses to run a legacy-only case with a different action SHA before writing' {
        { Start-ReleaseFixtureCase -Scenario 'legacy-patch' -Candidate $script:candidate -CaseId '123-2' -Lane Legacy } |
            Should -Throw '*pinned*'
        Should -Invoke Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Method -in 'POST', 'PUT'
        }
    }

    It 'refuses to run the disabled-default attempt without an existing stable release' {
        $pin = '750abed0ecab02394554b610dc3aa191e75e3248'
        { Start-ReleaseFixtureCase -Scenario 'legacy-auto-off' -Candidate $pin -CaseId '123-2' -Lane Legacy } |
            Should -Throw '*existing stable release*'
        Should -Invoke Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Method -in 'POST', 'PUT'
        }
    }

    It 'refuses to write when a fixture pull request is already open' {
        $script:active = @(@{
                number = 39
                user   = $script:shelly
                base   = @{ ref = 'main'; repo = $script:fixtureRepo }
                head   = @{ ref = 'release-fixture/122-1'; repo = $script:fixtureRepo }
            })
        { Start-ReleaseFixtureCase -Scenario 'staged' -Candidate $script:candidate -CaseId '123-2' } |
            Should -Throw '*already open*'
        Should -Invoke -CommandName Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter {
            $Method -in 'POST', 'PUT'
        }
    }

    It 'ignores <Name> with the fixture branch prefix' -ForEach @(
        @{ Name = 'a fork pull request'; Base = 'main'; Fork = $true }
        @{ Name = 'a pull request to another branch'; Base = 'maintenance'; Fork = $false }
    ) {
        $headRepo = $script:fixtureRepo
        if ($Fork) {
            $headRepo = @{ id = 100; full_name = 'example/Release-GHRepository-Test' }
        }
        $script:active = @(@{
                number = 39
                user   = $script:shelly
                base   = @{ ref = $Base; repo = $script:fixtureRepo }
                head   = @{ ref = 'release-fixture/122-1'; repo = $headRepo }
            })

        $result = Start-ReleaseFixtureCase -Scenario 'staged' -Candidate $script:candidate -CaseId '123-2'

        $result.number | Should -Be 40
    }
}

Describe 'Get-MergedReleaseFixtureCase' {
    BeforeEach {
        $script:pull = @{
            state   = 'closed'
            merged  = $true
            number  = 40
            commits = 1
            user    = $script:shelly
            base    = @{ ref = 'main'; repo = $script:fixtureRepo }
            head    = @{ ref = 'release-fixture/123-2'; repo = $script:fixtureRepo; sha = $script:headSha }
        }
        $script:timeline = @(
            @{ event = 'closed'; commit_id = $null }
            @{ event = 'merged'; commit_id = $script:squashSha }
        )
        $script:squash = @{
            sha     = $script:squashSha
            parents = @(@{ sha = $script:mainSha })
            files   = @(@{ filename = 'tests/cases/123-2.json'; status = 'added' })
        }
        $script:caseByRef = @{
            $script:headSha   = @{ scenario = 'staged'; candidate = $script:candidate }
            $script:squashSha = @{ scenario = 'staged'; candidate = $script:candidate }
        }

        Mock Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture {
            if ($Method -and $Method -ne 'GET') {
                throw 'Expected a read-only request.'
            }
            switch -Wildcard ($Path) {
                "$script:fixture/pulls/40" { $script:pull }
                "$script:fixture/issues/40/timeline" { $script:timeline }
                "$script:fixture/commits/$script:squashSha" { $script:squash }
                "$script:fixture/contents/tests/cases/123-2.json?ref=*" {
                    $ref = ($Path -split 'ref=')[1]
                    $json = ConvertTo-Json -InputObject $script:caseByRef[$ref] -Compress
                    @{
                        type     = 'file'
                        encoding = 'base64'
                        content  = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
                    }
                }
                default { throw "Unexpected request: $Path" }
            }
        }
    }

    It 'recovers the exact merge from the timeline when REST omits merge_commit_sha' {
        $result = Get-MergedReleaseFixtureCase -PullRequest '40'
        $result.source | Should -BeExactly $script:squashSha
        $result.head | Should -BeExactly $script:headSha
        $result.candidate | Should -BeExactly $script:candidate
    }

    It 'refuses a pull request that was only closed' {
        $script:pull.merged = $false
        { Get-MergedReleaseFixtureCase -PullRequest '40' } | Should -Throw '*merged*'
    }

    It 'refuses a merge identity that is <Name>' -ForEach @(
        @{ Name = 'missing'; Timeline = { @(@{ event = 'closed'; commit_id = $script:squashSha }) } }
        @{ Name = 'malformed'; Timeline = { @(@{ event = 'merged'; commit_id = 'main' }) } }
        @{
            Name     = 'ambiguous'
            Timeline = { @(@{ event = 'merged'; commit_id = $script:squashSha }, @{ event = 'merged'; commit_id = $script:headSha }) }
        }
    ) {
        $script:timeline = @(& $Timeline)
        { Get-MergedReleaseFixtureCase -PullRequest '40' } | Should -Throw '*exact merge commit*'
        Should -Invoke Invoke-ReleaseFixtureRequest -ModuleName ReleaseFixture -Times 0 -Exactly -ParameterFilter { $Path -like '*/commits/*' }
    }

    It 'refuses a two-parent merge commit' {
        $script:squash.parents += @{ sha = $script:headSha }
        { Get-MergedReleaseFixtureCase -PullRequest '40' } | Should -Throw '*squash*'
    }

    It 'refuses a different case payload at the merge SHA' {
        $script:caseByRef[$script:squashSha].candidate = 'f' * 40
        { Get-MergedReleaseFixtureCase -PullRequest '40' } | Should -Throw '*case payload*'
    }
}
