#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.1.0'; MaximumVersion = '6.*' }

BeforeAll {
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $root -ChildPath '.github' -AdditionalChildPath 'scripts', 'ReleaseFixture.psm1') -Force
    $api = '/repos/PSModule/Release-GHRepository-Test'
    $script:producerApi = '/repos/PSModule/Release-GHRepository'
    $fixtureUrl = 'https://github.com/PSModule/Release-GHRepository-Test'
    $repository = @{ id = 1477027955; full_name = 'PSModule/Release-GHRepository-Test'; default_branch = 'main' }
    $script:baselineSha = '85c5a611586dfaba8d646de475db82468b952048'
    $legacySha = '750abed0ecab02394554b610dc3aa191e75e3248'
    $candidateSha = 'a' * 40
    $main = 'b' * 40
    $seedRoot = Join-Path -Path $root -ChildPath 'fixtures' -AdditionalChildPath 'release-fixture', 'seed'
    $seedTree = @(Get-ChildItem -LiteralPath $seedRoot -Recurse -File -Force | ForEach-Object {
            $sha = git -C $root hash-object --no-filters -- $_.FullName
            if ($LASTEXITCODE -ne 0) { throw "Could not hash the fixture seed file $($_.FullName)." }
            $path = [IO.Path]::GetRelativePath($seedRoot, $_.FullName).Replace('\', '/')
            @{ path = $path; mode = '100644'; type = 'blob'; sha = $sha }
        })
    if ($seedTree.Count -eq 0) { throw 'The fixture seed files are required for this test.' }

    $script:originalFixtureToken = $env:GH_TOKEN
    $script:originalReadToken = $env:RELEASE_FIXTURE_READ_TOKEN
    $script:originalProducerToken = $env:RELEASE_FIXTURE_PRODUCER_TOKEN
    $env:GH_TOKEN = 'fixture-test-token'
    $env:RELEASE_FIXTURE_READ_TOKEN = 'producer-test-token'
    $env:RELEASE_FIXTURE_PRODUCER_TOKEN = 'producer-artifact-test-token'

    function Add-TestFixtureCase {
        <#
            .SYNOPSIS
            Add a completed fixture case to the simulated GitHub responses.
        #>
        param(
            [int] $Number,
            [string] $Scenario = 'one-step',
            [string] $Candidate = $candidateSha,
            [string] $Tag,
            [long] $ReleaseId,
            [string] $Parent = ('c' * 40),
            [string] $CaseId = "50$Number-1"
        )

        $head = '{0:x40}' -f $Number
        $prerelease = $Scenario -ceq 'legacy-prerelease'
        $source = if ($prerelease) { $head } else { '{0:x40}' -f (100 + $Number) }
        $id = $CaseId
        $path = "tests/cases/$id.json"
        $branch = "release-fixture/$id"
        $legacy = $Candidate -ceq $legacySha
        $eventName = if ($legacy) { 'pull_request' } else { 'push' }
        $activity = if ($prerelease) { 'labeled' } elseif ($legacy) { 'closed' }
        $workflow = if ($legacy) { 'Legacy-Release-Test.yml' } else { 'Release-Test.yml' }
        $runId = 1000 + $Number

        $pull = @{
            number = $Number; state = 'closed'; merged = -not $prerelease; commits = 1
            user       = @{ id = 314722336; login = 'psmodule-s-shelly[bot]'; type = 'Bot' }
            head       = @{ ref = $branch; sha = $head; repo = $repository }
            base       = @{ ref = 'main'; repo = $repository }
            labels     = if ($prerelease) { @(@{ name = 'prerelease' }) } else { @() }
            created_at = '2026-11-01T09:00:00Z'
            closed_at  = '2026-11-01T10:00:00Z'
        }
        $state.get["$api/pulls/$Number"] = $pull
        $state.get["$api/issues/$Number/timeline"] = @(@{ event = 'merged'; commit_id = $source })
        $state.get["$api/commits/$source"] = @{
            sha = $source; parents = @(@{ sha = $Parent }); files = @(@{ filename = $path; status = 'added' })
        }
        $json = ConvertTo-Json -InputObject @{ candidate = $Candidate; scenario = $Scenario } -Compress
        $file = @{ type = 'file'; encoding = 'base64'; content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)) }
        $state.get["$api/contents/${path}?ref=$head"] = $file
        $state.get["$api/contents/${path}?ref=$source"] = $file
        $report = @{
            schema = 2; caseId = $id; candidate = $Candidate; scenario = $Scenario; event = $eventName; activity = $activity
            head = $head; source = $source; testedSource = $source; attempt = '1'; run = "$fixtureUrl/actions/runs/$runId"
            verified = $true; oracle = 'success'; ci = 'success'
            publish = if ($Scenario -ceq 'legacy-auto-off') { 'failure' } else { 'success' }
            tag     = if ($Tag) { $Tag }
            version = $Tag -creplace '\Av', ''
        }
        $comment = @{
            id = (2000 + $Number); user = @{ id = 41898282; login = 'github-actions[bot]'; type = 'Bot' }
            issue_url = "https://api.github.com$api/issues/$Number"
            html_url  = "$fixtureUrl/pull/$Number#issuecomment-$($Number + 2000)"
            body      = @('<!-- release-fixture-result -->', '```json', (ConvertTo-Json -InputObject $report -Compress), '```') -join "`n"
        }
        $state.get["$api/issues/$Number/comments"] = @($comment)
        $state.get["$api/actions/runs/$runId"] = @{
            id = $runId; html_url = $report.run; run_attempt = 1; status = 'completed'; conclusion = 'success'; event = $eventName
            path = ".github/workflows/$workflow"; repository = $repository; head_repository = $repository
            head_branch = if ($legacy) { $branch } else { 'main' }
            head_sha    = if ($legacy) { $head } else { $source }
        }
        if ($Tag) {
            $state.releases.Add(@{ id = $ReleaseId; tag_name = $Tag; draft = $false; prerelease = $prerelease; immutable = $false; assets = @() })
            $state.tags.Add(@{ ref = "refs/tags/$Tag"; object = @{ type = 'commit'; sha = $source } })
        }
        @{ pullRequest = $Number; candidate = $Candidate; releaseId = if ($Tag) { $ReleaseId } }
    }

    function Save-TestBatch {
        <#
            .SYNOPSIS
            Write the recorded batch to the test drive.
        #>
        param([hashtable[]] $Cases)

        ConvertTo-Json -InputObject @{ main = $main; cases = $Cases } -Depth 5 | Set-Content -LiteralPath $state.batchPath
    }

    function Add-TestRolloutBaseline {
        <#
            .SYNOPSIS
            Add the six observed rollout pairs to the historical fixture baseline.
        #>
        $rollout = @(
            @{ id = 471054974; tag = 'v0.0.2'; sha = '5947b3e2613cb1e9468e251b6aae6ff443d1dc7c' }
            @{ id = 471058334; tag = 'v0.1.0'; sha = '66bd7b8f3b16eeae79f35734ed021a993eca6cb4' }
            @{ id = 471060885; tag = 'v0.1.1'; sha = '7b232f4243932fbec16d804df3f54a5c2bcdd75d' }
            @{ id = 471063323; tag = 'v0.1.2'; sha = 'ef779992fb738052c194c1fbbcef4ae3d88093e5' }
            @{ id = 471066726; tag = 'v1.0.0'; sha = '007345c16cac6b0cbc7fd9905643cba611afba58' }
            @{ id = 471068158; tag = 'v1.0.1-releasefixture476351311291.1'; sha = '59217baa62448933c8d57ec3cfec02f6f3d90bb8' }
        )
        foreach ($item in $rollout) {
            $state.releases.Add(@{ id = $item.id; tag_name = $item.tag; draft = $false; prerelease = $item.tag.Contains('-') })
            $state.tags.Add(@{ ref = "refs/tags/$($item.tag)"; object = @{ type = 'commit'; sha = $item.sha } })
        }
        $rollout
    }
}

AfterAll {
    $env:GH_TOKEN = $originalFixtureToken
    $env:RELEASE_FIXTURE_READ_TOKEN = $originalReadToken
    $env:RELEASE_FIXTURE_PRODUCER_TOKEN = $originalProducerToken
}

Describe 'The static release fixture cleanup' {
    BeforeEach {
        $evidencePath = Join-Path -Path $TestDrive -ChildPath ([IO.Path]::GetRandomFileName())
        $state = @{
            batchPath = Join-Path -Path $TestDrive -ChildPath 'batch.json'
            get       = @{
                $api                                           = $repository.Clone()
                "$api/git/ref/heads/main"                      = @{ ref = 'refs/heads/main'; object = @{ type = 'commit'; sha = $main } }
                "$api/pulls?state=open"                        = @()
                "$api/git/matching-refs/heads/release-fixture" = @()
            }
            releases  = [System.Collections.Generic.List[object]]::new()
            tags      = [System.Collections.Generic.List[object]]::new()
            writes    = [System.Collections.Generic.List[string]]::new()
            retag     = $false
            startRun  = $false
            archive   = @{ main = $main; pairs = 2; cases = 3; path = $evidencePath; start = 0 }
        }
        $state.releases.Add(@{ id = 469899766; tag_name = 'v0.0.1'; draft = $false; prerelease = $false; immutable = $false; assets = @() })
        $state.tags.Add(@{ ref = 'refs/tags/v0.0.1'; object = @{ type = 'commit'; sha = $baselineSha } })
        $cases = @(
            Add-TestFixtureCase -Number 31 -Tag 'v0.0.2' -ReleaseId 401
            Add-TestFixtureCase -Number 32 -Scenario 'legacy-prerelease' -Candidate $legacySha `
                -Tag 'v0.0.3-releasefixture50321.1' -ReleaseId 402
            Add-TestFixtureCase -Number 33 -Scenario 'legacy-no-release' -Candidate $legacySha
        )
        Save-TestBatch -Cases $cases

        # The HTTP boundary is simulated so even the apply path cannot write to GitHub.
        Mock -CommandName Invoke-WebRequest -ModuleName ReleaseFixture -MockWith {
            $endpoint = $Uri.PathAndQuery -creplace '[?&]per_page=100&page=1\z', ''
            $response = if ($Method -ceq 'DELETE') {
                if ($state.writes.Count -eq $state.archive.start) {
                    $archive = [IO.File]::ReadAllText($state.archive.path) | ConvertFrom-Json -AsHashtable
                    if ($archive.main -cne $state.archive.main -or $archive.remove.Count -ne $state.archive.pairs -or
                        $archive.cases.Count -ne $state.archive.cases) {
                        throw 'An API write started before the complete evidence was saved.'
                    }
                }
                $state.writes.Add($endpoint)
                if ($endpoint -cmatch "\A$api/releases/([0-9]+)\z") {
                    $id = [long] $Matches[1]
                    $null = $state.releases.RemoveAll({ param($release) $release.id -eq $id })
                    if ($state.retag) { $state.tags[1].object.sha = 'f' * 40 }
                    if ($state.startRun) {
                        $state.get["$api/actions/runs?status=in_progress&per_page=1"] = @{
                            total_count = 1; workflow_runs = @(@{ id = 1; status = 'in_progress' })
                        }
                    }
                } elseif ($endpoint -cmatch "\A$api/git/refs/(tags/.+)\z") {
                    $ref = "refs/$($Matches[1])"
                    $null = $state.tags.RemoveAll({ param($tag) $tag.ref -ceq $ref })
                } else {
                    throw "Unexpected DELETE: $endpoint"
                }
                return @{ StatusCode = 204; Content = '' }
            } elseif ($Method -cne 'GET') {
                throw "Unexpected method: $Method $endpoint"
            } elseif ($state.get.ContainsKey($endpoint)) {
                Write-Output -InputObject $state.get[$endpoint] -NoEnumerate
            } elseif ($endpoint -ceq "$api/releases") {
                Write-Output -InputObject $state.releases.ToArray() -NoEnumerate
            } elseif ($endpoint -ceq "$api/git/matching-refs/tags") {
                Write-Output -InputObject $state.tags.ToArray() -NoEnumerate
            } elseif ($endpoint -cmatch '\A.+/actions/(?:workflows/[^/]+/)?runs\?status=[a-z_]+&per_page=1\z') {
                @{ total_count = 0; workflow_runs = @() }
            } elseif ($endpoint -cmatch "\A$api/git/trees/[0-9a-f]{40}\?recursive=1\z") {
                @{ truncated = $false; tree = $seedTree }
            } else {
                throw "Unexpected GET: $endpoint"
            }
            @{ StatusCode = 200; Content = ConvertTo-Json -InputObject $response -Depth 20 -Compress }
        }
    }

    It 'previews only exact verified release/tag pairs and writes nothing, even with Apply and WhatIf' {
        $preview = Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath
        $preview.remove.releaseId | Should -Be @(401, 402)
        $preview.remove.tag | Should -Be @('v0.0.2', 'v0.0.3-releasefixture50321.1')
        $preview.remove.commit | Should -Be @('0000000000000000000000000000000000000083', '0000000000000000000000000000000000000020')
        $preview.cases[2].report.tag | Should -BeNullOrEmpty
        $null = Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath -Apply -EvidencePath $evidencePath -WhatIf
        $state.writes.Count | Should -Be 0
        Test-Path -LiteralPath $evidencePath | Should -BeFalse
    }

    It 'allows unrelated open pull requests without touching them' {
        $state.get["$api/pulls?state=open"] = @(@{ number = 99; head = @{ ref = 'dependabot/github_actions/actions/checkout-7.0.1' } })
        (Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath).remove.Count | Should -Be 2
        $state.writes.Count | Should -Be 0
    }

    Context 'Hosted cleanup' {
        BeforeEach {
            $state.run = '100'
            Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureRuntimeContext {
                @{ run = $state.run; attempt = '1'; artifact = "release-fixture-evidence-$($state.run)-1" }
            }
            Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureRuntimeInit { $main }
            $state.runtimeRef = "$api/git/ref/heads/release-fixture-runtime"
            $state.get[$api].default_branch = 'release-fixture-runtime'
            $state.get[$state.runtimeRef] = @{ ref = 'refs/heads/release-fixture-runtime'; object = @{ type = 'commit'; sha = $main } }
            $state.get["$api/git/matching-refs/heads/release-fixture/"] = @()
            $state.releases.RemoveRange(1, 2)
            $state.tags.RemoveRange(1, 2)
            $state.batch = @{
                init = $main; main = $main; run = '100'; attempt = '1'; baseline = 'historical'; cases = @()
            }
            $state.batch | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $state.batchPath
        }

        It 'refuses apply when the verified plan no longer matches the retained evidence' {
            $plan = Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath -Runtime
            $plan.main = 'f' * 40
            $planPath = Join-Path -Path $TestDrive -ChildPath 'archived-plan.json'
            $plan | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $planPath

            $apply = @{ BatchPath = $state.batchPath; ReviewedPlanPath = $planPath; EvidencePath = $evidencePath; Runtime = $true }
            { Invoke-ReleaseFixtureCleanup @apply -Apply -Confirm:$false } |
                Should -Throw -ExpectedMessage '*does not match the retained plan*'
            $state.writes.Count | Should -Be 0
        }

        It 'refuses to plan a reset when a verified case does not account for a runtime commit' {
            $state.batch.main = 'e' * 40
            $state.get[$state.runtimeRef].object.sha = $state.batch.main
            $state.batch | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $state.batchPath
            { Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath -Runtime } |
                Should -Throw -ExpectedMessage '*end of the verified case series*'
            $state.writes.Count | Should -Be 0
        }

        It 'removes a new batch publication without deleting any of the seven retained rollout pairs' {
            $rollout = @(Add-TestRolloutBaseline)
            $state.batch.baseline = 'rollout'
            $parent = $state.batch.init
            $legacyScenarios = 'legacy-no-release', 'legacy-auto-off', 'legacy-patch'
            for ($index = 0; $index -lt $legacyScenarios.Count; $index++) {
                $number = 41 + $index
                $params = @{ Number = $number; Candidate = $legacySha; Scenario = $legacyScenarios[$index]; Parent = $parent }
                if ($index -eq 2) {
                    $params.Tag = 'v1.0.1'
                    $params.ReleaseId = 999
                }
                $state.batch.cases += Add-TestFixtureCase @params -CaseId "100-$(101 + $index)"
                $state.get["$api/pulls/$number"].base.ref = 'release-fixture-runtime'
                $parent = '{0:x40}' -f (100 + $number)
            }
            $state.batch.main = $parent
            $state.get[$state.runtimeRef].object.sha = $parent
            $state.archive.main = $parent
            $state.archive.pairs = 1
            $state.batch | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $state.batchPath
            $plan = Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath -Runtime
            $plan.baseline.releaseId | Should -Be (@(469899766) + $rollout.id)
            $plan.remove.releaseId | Should -Be 999
            $planPath = Join-Path -Path $TestDrive -ChildPath 'approved-rollout-plan.json'
            $plan | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $planPath

            $apply = @{ BatchPath = $state.batchPath; ReviewedPlanPath = $planPath; EvidencePath = $evidencePath; Runtime = $true }
            $null = Invoke-ReleaseFixtureCleanup @apply -Apply -Confirm:$false
            $state.writes.ToArray() | Should -Be @("$api/releases/999", "$api/git/refs/tags/v1.0.1")
            $state.releases.id | Should -Be (@(469899766) + $rollout.id)
            $state.tags.ref | Should -Be (@('refs/tags/v0.0.1') + ($rollout.tag | ForEach-Object { "refs/tags/$_" }))
        }

        It 'completes two sequential published-action batches and restores the same clean fixture after each' {
            $rollout = @(Add-TestRolloutBaseline)
            $caseRefs = "$api/git/matching-refs/heads/release-fixture/"
            $state.order = [System.Collections.Generic.List[string]]::new()
            $stableCommit = '007345c16cac6b0cbc7fd9905643cba611afba58'
            $state.get["$api/releases/latest"] = @{ id = 471066726; tag_name = 'v1.0.0' }
            $state.get["$api/compare/$stableCommit...$main"] = @{ status = 'ahead'; merge_base_commit = @{ sha = $stableCommit } }
            $state.get["$api/commits/$main/check-runs?per_page=1"] = @{ check_runs = @() }
            foreach ($label in 'NoRelease', 'release:patch', 'release:minor', 'release:major', 'prerelease') {
                $encoded = [uri]::EscapeDataString($label)
                $state.get["$api/labels/$encoded"] = @{ name = $label }
            }
            Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureLegacyScenario {
                if (-not $Runtime -or $ExpectedMain -cne $state.get[$state.runtimeRef].object.sha) {
                    throw 'The case started on the wrong runtime commit.'
                }
                $state.order.Add($Scenario)
                $number = [int] $state.run * 100 + $state.order.Count
                $tag = switch -CaseSensitive ($Scenario) {
                    'legacy-patch' { 'v1.0.1' }
                    'legacy-minor' { 'v1.1.0' }
                    'legacy-auto-on' { 'v1.1.1' }
                    'legacy-settings' { 'v1.1.2' }
                    'legacy-major' { 'v2.0.0' }
                    'legacy-prerelease' { "v2.0.1-releasefixture$($CaseId.Replace('-', '')).1" }
                }
                $caseParams = @{
                    Number = $number; Candidate = $legacySha; Scenario = $Scenario; Parent = $ExpectedMain; CaseId = $CaseId
                }
                if ($tag) {
                    $caseParams.Tag = $tag
                    $caseParams.ReleaseId = 50000 + $number
                }
                $null = Add-TestFixtureCase @caseParams
                $pull = $state.get["$api/pulls/$number"]
                $pull.base.ref = 'release-fixture-runtime'
                $prerelease = $Scenario -ceq 'legacy-prerelease'
                $source = $pull.head.sha
                if ($prerelease) {
                    $ref = $pull.head.ref
                    $state.get[$caseRefs] = @(@{ ref = "refs/heads/$ref"; object = @{ type = 'commit'; sha = $source } })
                    $escaped = [uri]::EscapeDataString("PSModule:$ref")
                    $state.get["$api/pulls?state=closed&head=$escaped"] = @($pull)
                } else {
                    $source = '{0:x40}' -f (100 + $number)
                    $state.get[$state.runtimeRef].object.sha = $source
                }
                if ($tag) {
                    $state.get["$api/releases/tags/$tag"] = $state.releases[-1]
                }
                @{
                    case   = @{
                        number = $number; candidate = $legacySha; source = $source
                        activity = if ($prerelease) { 'labeled' } else { 'closed' }
                    }
                    report = @{ tag = $tag }
                }
            }
            Mock -ModuleName ReleaseFixture -CommandName Reset-ReleaseFixtureRuntime {
                $owned = $Cases | Where-Object scenario -CEQ 'legacy-prerelease'
                $remaining = $state.get[$caseRefs]
                if ($state.get[$state.runtimeRef].object.sha -cne $ExpectedHead -or $Init -cne $main -or $Cases.Count -ne 8 -or
                    $remaining.Count -ne 1 -or $remaining[0].ref -cne "refs/heads/release-fixture/$($owned.caseId)" -or
                    $remaining[0].object.sha -cne $owned.head) {
                    throw 'The reset did not receive the verified runtime and case refs.'
                }
                $state.get[$state.runtimeRef].object.sha = $Init
                $state.get[$caseRefs] = @()
            }

            $output = $env:GITHUB_OUTPUT
            try {
                $env:GITHUB_OUTPUT = Join-Path -Path $TestDrive -ChildPath 'hosted-output'
                foreach ($runId in '100', '101') {
                    $state.run = $runId
                    $state.order.Clear()
                    $folder = Join-Path -Path $TestDrive -ChildPath "evidence-$runId"
                    Invoke-ReleaseFixtureLifecycle -Stage Legacy -Directory $folder -Confirm:$false
                    Invoke-ReleaseFixtureLifecycle -Stage Plan -Directory $folder -Confirm:$false
                    $plan = Get-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'plan.json') -Raw | ConvertFrom-Json -AsHashtable
                    $plan.cases.case.scenario | Should -Be @(
                        'legacy-no-release', 'legacy-auto-off', 'legacy-patch', 'legacy-minor', 'legacy-auto-on', 'legacy-settings',
                        'legacy-major', 'legacy-prerelease'
                    )
                    $plan.remove.tag | Should -Be @(
                        'v1.0.1', 'v1.1.0', 'v1.1.1', 'v1.1.2', 'v2.0.0', "v2.0.1-releasefixture${runId}108.1"
                    )
                    $state.get["$script:producerApi/actions/artifacts/$runId"] = @{
                        id = [long] $runId; name = "release-fixture-evidence-$runId-1"; expired = $false
                        workflow_run = @{ id = [long] $runId }
                    }
                    $state.archive = @{
                        main  = $plan.main; pairs = 6; cases = 8; start = $state.writes.Count
                        path = Join-Path -Path $folder -ChildPath 'apply-evidence.json'
                    }
                    Invoke-ReleaseFixtureLifecycle -Stage Cleanup -Directory $folder -ArtifactId $runId -Confirm:$false
                    ($state.writes.Count - $state.archive.start) | Should -Be 12
                    $state.get[$state.runtimeRef].object.sha | Should -BeExactly $main
                    $state.get[$caseRefs].Count | Should -Be 0
                    $state.releases.id | Should -Be (@(469899766) + $rollout.id)
                    $state.tags.ref | Should -Be (@('refs/tags/v0.0.1') + ($rollout.tag | ForEach-Object { "refs/tags/$_" }))
                    $state.tags.object.sha | Should -Be (@($baselineSha) + $rollout.sha)
                }
            } finally {
                $env:GITHUB_OUTPUT = $output
            }
        }
    }

    It 'archives evidence first, removes only the two approved pairs, and preserves the baseline and main' {
        $null = Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath -Apply -EvidencePath $evidencePath -Confirm:$false
        $state.writes.ToArray() | Should -Be @(
            "$api/releases/401", "$api/git/refs/tags/v0.0.2"
            "$api/releases/402", "$api/git/refs/tags/v0.0.3-releasefixture50321.1"
        )
        $saved = Get-Content -LiteralPath $evidencePath -Raw | ConvertFrom-Json -AsHashtable
        $saved.main | Should -BeExactly $main
        $saved.cases[0].report.run | Should -BeExactly "$fixtureUrl/actions/runs/1031"
        $saved.cases[1].comment.body | Should -Match 'release-fixture-result'
        $saved.inventory.releases.id | Should -Be @(469899766, 401, 402)
        $state.releases.id | Should -Be 469899766
        $state.tags.ref | Should -BeExactly 'refs/tags/v0.0.1'
        $state.tags[0].object.sha | Should -BeExactly $baselineSha
    }

    It 'rejects <case> during apply before the first deletion' -ForEach @(
        @{ case = 'a different repository ID'; message = '*repository identity*'; change = { $state.get[$api].id = 123 } }
        @{ case = 'a different main commit'; message = '*main*'; change = { $state.get["$api/git/ref/heads/main"].object.sha = 'e' * 40 } }
        @{
            case   = 'an open fixture case'; message = '*open*pull request*'
            change = { $state.get["$api/pulls?state=open"] = @(@{ number = 99; head = @{ ref = 'release-fixture/123-1' } }) }
        }
        @{
            case   = 'an in-progress fixture run'; message = '*active*in_progress*'
            change = {
                $state.get["$api/actions/runs?status=in_progress&per_page=1"] = @{
                    total_count = 1; workflow_runs = @(@{ id = 1; status = 'in_progress' })
                }
            }
        }
        @{
            case = 'a queued producer fixture workflow'; message = '*active*queued*'
            change = {
                $state.get["$script:producerApi/actions/workflows/Fixture-Test.yml/runs?status=queued&per_page=1"] = @{
                    total_count = 1; workflow_runs = @(@{ id = 1; status = 'queued' })
                }
            }
        }
        @{
            case = 'an orphan case branch'; message = '*case ref*'
            change = {
                $state.get["$api/git/matching-refs/heads/release-fixture"] =
                @(@{ ref = 'refs/heads/release-fixture/999-1'; object = @{ type = 'commit'; sha = ('e' * 40) } })
                $state.get["$api/pulls?state=closed&head=PSModule%3Arelease-fixture%2F999-1"] = @()
            }
        }
        @{
            case = 'an unverified report'; message = '*report must be verified*'
            change = {
                $comments = $state.get["$api/issues/31/comments"]
                $comments[0].body = $comments[0].body.Replace('"verified":true', '"verified":false')
            }
        }
        @{
            case = 'a report run from the wrong workflow'; message = '*workflow run*'
            change = { $state.get["$api/actions/runs/1031"].path = '.github/workflows/other.yml' }
        }
        @{ case = 'a recreated release with the same tag'; message = '*release*401*'; change = { $state.releases[1].id = 900 } }
        @{ case = 'an immutable release late in the batch'; message = '*immutable*'; change = { $state.releases[2].immutable = $true } }
        @{
            case = 'the protected release ID as a batch target'; message = '*protected*'
            change = {
                $cases[0].releaseId = 469899766
                Save-TestBatch -Cases $cases
            }
        }
        @{ case = 'a moved historical tag'; message = '*refs/tags/v0.0.1*'; change = { $state.tags[0].object.sha = 'e' * 40 } }
        @{
            case = 'an unexpected tag ref'; message = '*tag*inventory*'
            change = { $state.tags.Add(@{ ref = 'refs/tags/v0'; object = @{ type = 'commit'; sha = ('e' * 40) } }) }
        }
        @{
            case = 'an existing evidence file'; message = '*already exists*'
            change = { Set-Content -LiteralPath $evidencePath -Value 'Do not overwrite.' }
        }
    ) {
        & $change
        { Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath -Apply -EvidencePath $evidencePath -Confirm:$false } |
            Should -Throw -ExpectedMessage $message
        $state.writes.Count | Should -Be 0
    }

    It 'stops before removing a tag when <drift> after its release was deleted' -ForEach @(
        @{ drift = 'the tag moves'; trigger = 'retag'; message = '*refs/tags/v0.0.2*' }
        @{ drift = 'a fixture run starts'; trigger = 'startRun'; message = '*active*in_progress*' }
    ) {
        $state[$trigger] = $true
        { Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath -Apply -EvidencePath $evidencePath -Confirm:$false } |
            Should -Throw -ExpectedMessage $message
        $state.writes.ToArray() | Should -Be @("$api/releases/401")
        Test-Path -LiteralPath $evidencePath -PathType Leaf | Should -BeTrue
    }

    It 'requires the initial matrix to include the verified current head of producer PR 109' {
        $state.releases.RemoveRange(1, 2)
        $state.tags.RemoveRange(1, 2)
        $rollout = @(
            Add-TestFixtureCase -Number 10 -Scenario 'legacy-no-release' -Candidate $legacySha
            Add-TestFixtureCase -Number 11 -Scenario 'legacy-auto-off' -Candidate $legacySha
            Add-TestFixtureCase -Number 12 -Scenario 'legacy-patch' -Candidate $legacySha -Tag 'v0.0.2' -ReleaseId 501
            Add-TestFixtureCase -Number 13 -Scenario 'legacy-minor' -Candidate $legacySha -Tag 'v0.1.0' -ReleaseId 502
            Add-TestFixtureCase -Number 14 -Scenario 'legacy-auto-on' -Candidate $legacySha -Tag 'v0.1.1' -ReleaseId 503
            Add-TestFixtureCase -Number 15 -Scenario 'legacy-settings' -Candidate $legacySha -Tag 'v0.1.2' -ReleaseId 504
            Add-TestFixtureCase -Number 16 -Scenario 'legacy-major' -Candidate $legacySha -Tag 'v1.0.0' -ReleaseId 505
            Add-TestFixtureCase -Number 17 -Scenario 'legacy-prerelease' -Candidate $legacySha `
                -Tag 'v1.0.1-releasefixture50171.1' -ReleaseId 506
        )
        $producer = @{ id = 42; full_name = 'PSModule/Release-GHRepository' }
        $producerPullPath = "$script:producerApi/pulls/109"
        $state.get[$producerPullPath] = @{
            number = 109; state = 'open'; base = @{ repo = $producer; ref = 'main' }
            head = @{ repo = $producer; sha = $candidateSha }
        }
        Save-TestBatch -Cases $rollout
        { Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath } | Should -Throw -ExpectedMessage '*exact candidate*#109*'

        $rollout += Add-TestFixtureCase -Number 18 -Tag 'v1.0.1' -ReleaseId 507 -Parent ('{0:x40}' -f 116)
        $state.get["$api/pulls/18"].created_at = '2026-11-01T11:00:00Z'
        Save-TestBatch -Cases $rollout
        $state.get[$producerPullPath].head.sha = 'd' * 40
        { Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath } | Should -Throw -ExpectedMessage '*exact candidate*#109*'

        $state.get[$producerPullPath].head.sha = $candidateSha
        $producerRunPath = "$script:producerApi/actions/runs/5018"
        $state.get[$producerRunPath] = @{
            id = 5018; run_attempt = 1; repository = $producer; head_branch = 'main'
            path = '.github/workflows/Fixture-Test.yml'; event = 'workflow_dispatch'; status = 'completed'; conclusion = 'failure'
        }
        { Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath } | Should -Throw -ExpectedMessage '*successful manual Fixture Test*'

        $state.get[$producerRunPath].conclusion = 'success'
        (Invoke-ReleaseFixtureCleanup -BatchPath $state.batchPath).remove.Count | Should -Be 7
        $state.writes.Count | Should -Be 0
    }
}
