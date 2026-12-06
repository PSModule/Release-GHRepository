$runtimeScenarios = @(
    'legacy-no-release', 'legacy-auto-off', 'legacy-patch', 'legacy-minor', 'legacy-auto-on', 'legacy-settings', 'legacy-major',
    'legacy-prerelease', 'one-step', 'configured-default', 'missing-decision', 'staged', 'preview', 'skip', 'ci-failure'
)

function Get-ReleaseFixtureRuntimeContext {
    <#
        .SYNOPSIS
        Require the protected producer workflow that holds the fixture lock.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param()

    $workflow = "$producerRepo/.github/workflows/Fixture-Test.yml@refs/heads/main"
    if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_WORKFLOW_REF -cne $workflow -or
        $env:GITHUB_REPOSITORY -cne $producerRepo -or $env:GITHUB_REF -cne 'refs/heads/main' -or
        $env:GITHUB_EVENT_NAME -cnotin 'workflow_dispatch', 'workflow_run' -or
        $env:GITHUB_RUN_ID -cnotmatch '\A[1-9][0-9]*\z' -or $env:GITHUB_RUN_ATTEMPT -cnotmatch '\A[1-9][0-9]*\z') {
        throw 'Run the fixture lifecycle only from Fixture Test on protected producer main.'
    }
    @{
        run      = $env:GITHUB_RUN_ID
        attempt  = $env:GITHUB_RUN_ATTEMPT
        artifact = "release-fixture-evidence-$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
        event    = $env:GITHUB_EVENT_NAME
    }
}

function Get-ReleaseFixtureRuntimeBaseline {
    <#
        .SYNOPSIS
        Get the exact release and tag inventory to keep through a batch.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('historical', 'rollout')]
        [string] $Name
    )

    $stable = @{ releaseId = $historicalReleaseId; tag = $historicalTag; commit = $historicalCommit; prerelease = $false }
    $releases = @($stable)
    if ($Name -ceq 'rollout') {
        # Retain the original live matrix as evidence. It is not part of any new batch.
        $stable = @{ releaseId = 471066726L; tag = 'v1.0.0'; commit = '007345c16cac6b0cbc7fd9905643cba611afba58'; prerelease = $false }
        $releases += @(
            @{ releaseId = 471054974L; tag = 'v0.0.2'; commit = '5947b3e2613cb1e9468e251b6aae6ff443d1dc7c'; prerelease = $false }
            @{ releaseId = 471058334L; tag = 'v0.1.0'; commit = '66bd7b8f3b16eeae79f35734ed021a993eca6cb4'; prerelease = $false }
            @{ releaseId = 471060885L; tag = 'v0.1.1'; commit = '7b232f4243932fbec16d804df3f54a5c2bcdd75d'; prerelease = $false }
            @{ releaseId = 471063323L; tag = 'v0.1.2'; commit = 'ef779992fb738052c194c1fbbcef4ae3d88093e5'; prerelease = $false }
            $stable
            @{
                releaseId = 471068158L; tag = 'v1.0.1-releasefixture476351311291.1'; prerelease = $true
                commit = '59217baa62448933c8d57ec3cfec02f6f3d90bb8'
            }
        )
    }
    @{ releases = $releases; stable = $stable }
}

function Get-ReleaseFixtureStartBaseline {
    <#
        .SYNOPSIS
        Select and verify one of the approved baselines before a fixture write.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Main,

        [Parameter()]
        [switch] $Runtime
    )

    $count = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/releases" -Paged).Count
    $name = switch ($count) {
        1 { 'historical' }
        7 { 'rollout' }
        default { throw 'The fixture inventory does not match either approved baseline.' }
    }
    $baseline = Get-ReleaseFixtureRuntimeBaseline -Name $name
    $inventory = @{
        Main = $Main; Release = $baseline.releases; Tag = $baseline.releases; RetainedTags = $baseline.releases.tag; Runtime = $Runtime
    }
    $null = Get-ReleaseFixtureCleanupInventory @inventory
    $latest = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/releases/latest"
    if ($latest['id'] -ne $baseline.stable.releaseId -or $latest['tag_name'] -cne $baseline.stable.tag) {
        throw "The fixture's latest stable release does not match the $name baseline."
    }
    $start = $baseline.stable.commit
    if ($Main -cne $start) {
        $comparison = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/compare/$start...$Main"
        if ($comparison['status'] -cne 'ahead' -or $comparison['merge_base_commit']?['sha'] -cne $start) {
            throw "Fixture setup does not descend from the retained stable release $($baseline.stable.tag)."
        }
    }
    $name
}

function Assert-ReleaseFixtureRuntimeProtection {
    <#
        .SYNOPSIS
        Require protected historical and init refs and a resettable runtime ref.
    #>
    [CmdletBinding()]
    param()

    $rules = @{
        main           = @('deletion', 'non_fast_forward')
        $initBranch    = @('update', 'deletion', 'non_fast_forward')
        $runtimeBranch = @('update')
    }
    foreach ($branch in $rules.Keys) {
        $effective = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/rules/branches/$branch" -Paged |
                ForEach-Object { $_['type'] })
        foreach ($rule in $rules[$branch]) {
            if ($rule -cnotin $effective) {
                throw "Fixture branch '$branch' lacks the required '$rule' rule. Do not start or reset the runtime."
            }
        }
        if ($branch -ceq $runtimeBranch -and 'non_fast_forward' -cin $effective) {
            throw 'The fixture runtime has a non-fast-forward rule. Do not start a batch that cannot be reset.'
        }
    }
}

function Get-ReleaseFixtureRuntimeInit {
    <#
        .SYNOPSIS
        Verify the protected, case-free init snapshot for the current producer seed.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param()

    Assert-ReleaseFixtureRepository -Runtime
    Assert-ReleaseFixtureRuntimeProtection
    $init = Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -Branch $initBranch
    Assert-ReleaseFixtureSeed -Main $init -WithoutCases
    $comparison = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/compare/$historicalCommit...$init"
    if ($comparison['status'] -cne 'ahead' -or $comparison['merge_base_commit']?['sha'] -cne $historicalCommit) {
        throw 'Fixture init must descend from the retained historical release source.'
    }
    $init
}

function Get-ReleaseFixtureBootstrapRef {
    <#
        .SYNOPSIS
        Read one of the two fixed setup refs, which can be absent before cutover.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('release-fixture-init', 'release-fixture-runtime')]
        [string] $Branch
    )

    $refs = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/matching-refs/heads/$Branch" -Paged)
    if ($refs.Count -eq 0) {
        return
    }
    if ($refs.Count -ne 1 -or $refs[0].ref -cne "refs/heads/$Branch" -or
        $refs[0].object.type -cne 'commit' -or $refs[0].object.sha -cnotmatch $shaPattern) {
        throw "Unexpected ref returned during fixture preparation: $Branch"
    }
    $refs[0].object.sha
}

function Initialize-ReleaseFixtureRuntime {
    <#
        .SYNOPSIS
        Create the fixed setup refs from the verified seed without moving an existing ref.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    Assert-ReleaseFixtureRepository
    Assert-ReleaseFixtureRuntimeProtection
    Wait-ReleaseFixtureIdle
    Assert-ReleaseFixtureCleanupIdle -Runtime
    $main = Get-ReleaseFixtureMain -RepositoryApi $fixtureApi
    $baselineName = Get-ReleaseFixtureStartBaseline -Main $main
    $tree = Assert-ReleaseFixtureSeed -Main $main -PassThru
    $init = Get-ReleaseFixtureBootstrapRef -Branch $initBranch
    $runtime = Get-ReleaseFixtureBootstrapRef -Branch $runtimeBranch
    if ($runtime -and $runtime -cne $init) {
        throw 'The existing runtime does not match init. Preparation never moves an existing ref.'
    }
    if (-not $PSCmdlet.ShouldProcess($fixtureRepo, 'Prepare the fixed fixture refs')) {
        return
    }
    if (-not $init) {
        $init = $main
        $remove = @(foreach ($entry in $tree['tree']) {
                if ($entry['type'] -ceq 'blob' -and $entry['path'] -cmatch $casePathPattern) {
                    @{ path = $entry['path']; mode = '100644'; type = 'blob'; sha = $null }
                }
            })
        if ($remove.Count -gt 0) {
            if ($tree['sha'] -cnotmatch $shaPattern) {
                throw 'GitHub did not return the verified historical tree SHA.'
            }
            $newTree = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/git/trees" -Body @{
                base_tree = $tree.sha
                tree      = $remove
            }
            if ($newTree['sha'] -cnotmatch $shaPattern) { throw 'GitHub did not create the case-free init tree.' }
            $commit = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/git/commits" -Body @{
                message = 'Initialize the release fixture runtime'
                tree    = $newTree.sha
                parents = @($main)
            }
            if ($commit['sha'] -cnotmatch $shaPattern -or $commit['tree']?['sha'] -cne $newTree.sha -or
                $commit['parents'] -isnot [array] -or $commit.parents.Count -ne 1 -or $commit.parents[0]['sha'] -cne $main) {
                throw 'GitHub did not create init from the verified tree and historical parent.'
            }
            $init = $commit.sha
        }
    }
    Assert-ReleaseFixtureSeed -Main $init -WithoutCases
    if ($init -cne $main) {
        $comparison = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/compare/$main...$init"
        if ($comparison['status'] -cne 'ahead' -or $comparison['merge_base_commit']?['sha'] -cne $main) {
            throw 'The fixture init must descend from the verified historical main.'
        }
    }
    Assert-ReleaseFixtureRepository
    Assert-ReleaseFixtureRuntimeProtection
    Assert-ReleaseFixtureCleanupIdle -Runtime
    if ((Get-ReleaseFixtureStartBaseline -Main $main) -cne $baselineName) {
        throw 'The retained baseline changed during preparation.'
    }
    foreach ($branch in $initBranch, $runtimeBranch) {
        $existing = Get-ReleaseFixtureBootstrapRef -Branch $branch
        if ($existing -ceq $init) { continue }
        if ($existing) { throw "Fixture ref '$branch' moved during preparation." }
        $ref = "refs/heads/$branch"
        $created = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/git/refs" -Body @{ ref = $ref; sha = $init }
        if ($created['ref'] -cne $ref -or $created['object']?['type'] -cne 'commit' -or $created['object']?['sha'] -cne $init) {
            throw "GitHub did not create $ref at $init."
        }
    }
    if ((Get-ReleaseFixtureBootstrapRef -Branch $initBranch) -cne $init -or
        (Get-ReleaseFixtureBootstrapRef -Branch $runtimeBranch) -cne $init) {
        throw 'The fixture setup refs do not both point to the verified init commit.'
    }
    Write-Information -MessageData "Prepared fixture init and runtime at $init. The default branch did not change." -InformationAction Continue
}

function Assert-ReleaseFixtureRuntimeBatch {
    <#
        .SYNOPSIS
        Bind a batch to this workflow attempt and the current protected init.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Batch
    )

    $context = Get-ReleaseFixtureRuntimeContext
    $maxCases = $Batch['candidate'] -ceq '' ? $legacyScenarioLabels.Count : $runtimeScenarios.Count
    if ($Batch.Count -ne 7 -or $Batch['run'] -cne $context.run -or $Batch['attempt'] -cne $context.attempt -or
        $Batch['baseline'] -cnotin 'historical', 'rollout' -or $Batch['candidate'] -isnot [string] -or
        ($Batch.candidate -cne '' -and ($Batch.candidate -cnotmatch $shaPattern -or $Batch.candidate -ceq $legacyBaseline)) -or
        $Batch['main'] -isnot [string] -or $Batch.main -cnotmatch $shaPattern -or $Batch['cases'] -isnot [array] -or
        $Batch.cases.Count -gt $maxCases -or $Batch['init'] -cne (Get-ReleaseFixtureRuntimeInit)) {
        throw 'The batch does not match this workflow attempt and the trusted fixture init.'
    }
}

function Get-ReleaseFixtureRuntimeCaseId {
    <#
        .SYNOPSIS
        Give each case its own branch ID within the workflow run and attempt.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Batch,

        [Parameter(Mandatory)]
        [int] $Index
    )

    "$($Batch.run)-$(([bigint] $Batch.attempt * 100) + $Index + 1)"
}

function Assert-ReleaseFixtureRuntimeSeries {
    <#
        .SYNOPSIS
        Prove that only the verified batch prefix advanced the runtime since init.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Batch,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Cases
    )

    $head = $Batch.init
    for ($index = 0; $index -lt $Cases.Count; $index++) {
        $case = $Cases[$index].case
        $expectedScenario = $runtimeScenarios[$index]
        $candidate = $expectedScenario.StartsWith('legacy-', [StringComparison]::Ordinal) ? $legacyBaseline : $Batch.candidate
        if ($case.caseId -cne (Get-ReleaseFixtureRuntimeCaseId -Batch $Batch -Index $index) -or
            $case.scenario -cne $expectedScenario -or $case.candidate -cne $candidate -or $case.parent -cne $head) {
            throw "Fixture pull request $($case.url) is not the next verified case after $head."
        }
        if ($case.event -ceq 'push' -or $case['activity'] -ceq 'closed') {
            $head = $case.source
        }
    }
    if ($head -cne $Batch.main) {
        throw "The runtime head must be the end of the verified case series at $head."
    }
}

function Wait-ReleaseFixtureIdle {
    <#
        .SYNOPSIS
        Wait for fixture workflows to finish after their last report.
    #>
    [CmdletBinding()]
    param()

    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    while ($active = Get-ActiveReleaseFixtureRun -Path "$fixtureApi/actions/runs") {
        if ($elapsed.Elapsed.TotalMinutes -ge 10) {
            throw "Fixture workflows did not finish before cleanup planning: $active"
        }
        Start-Sleep -Seconds 10
    }
}

function Get-ReleaseFixtureEvidenceIdentity {
    <#
        .SYNOPSIS
        Identify the exact archived reports and release/tag pairs that may be removed.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Plan
    )

    "$($Plan.repositoryId):$($Plan.main)"
    foreach ($item in $Plan.baseline) {
        "retain:$($item.releaseId):$($item.tag):$($item.commit):$($item.prerelease)"
    }
    foreach ($item in $Plan.cases) {
        $body = [Text.Encoding]::UTF8.GetBytes($item.comment.body)
        "$($item.case.number):$($item.comment.id):$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($body)))"
    }
    foreach ($item in $Plan.remove) {
        "$($item.releaseId):$($item.tag):$($item.commit):$($item.prerelease)"
    }
}

function Reset-ReleaseFixtureRuntime {
    <#
        .SYNOPSIS
        Restore only the runtime branch if it still points to the expected tested commit.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string] $ExpectedHead,

        [Parameter(Mandatory)]
        [string] $Init
    )

    if ($ExpectedHead -cnotmatch $shaPattern -or $Init -cnotmatch $shaPattern) {
        throw 'Runtime reset requires two exact commit SHAs.'
    }
    if ($ExpectedHead -ceq $Init -or -not $PSCmdlet.ShouldProcess("$fixtureRepo/$runtimeBranch", "Restore init at $Init")) {
        return
    }
    $token = [Environment]::GetEnvironmentVariable('GH_TOKEN')
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw 'GH_TOKEN must be set for the fixture ref reset.'
    }
    $gitDirectory = [IO.Directory]::CreateTempSubdirectory('release-fixture-git-').FullName
    $ref = "refs/heads/$runtimeBranch"
    $gitRef = "refs/heads/$initBranch"
    $authorization = [Environment]::GetEnvironmentVariable('RELEASE_FIXTURE_GIT_AUTH')
    $terminal = [Environment]::GetEnvironmentVariable('GIT_TERMINAL_PROMPT')
    try {
        $credentials = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("x-access-token:$token"))
        $env:RELEASE_FIXTURE_GIT_AUTH = "Authorization: Basic $credentials"
        $env:GIT_TERMINAL_PROMPT = '0'
        $PSNativeCommandUseErrorActionPreference = $true
        $null = git init --bare --quiet $gitDirectory
        $git = @("--git-dir=$gitDirectory", '--config-env=http.https://github.com/.extraheader=RELEASE_FIXTURE_GIT_AUTH')
        $null = git @git fetch --quiet --depth=1 --no-tags "$fixtureUrl.git" $gitRef
        if ((git @git rev-parse FETCH_HEAD) -cne $Init) {
            throw "Fixture init changed before the reset. Expected $Init."
        }
        # An explicit lease makes the reset conditional on the exact verified remote head.
        $null = git @git push --quiet --no-follow-tags "--force-with-lease=${ref}:$ExpectedHead" "$fixtureUrl.git" "${Init}:$ref"
    } finally {
        $env:RELEASE_FIXTURE_GIT_AUTH = $authorization
        $env:GIT_TERMINAL_PROMPT = $terminal
        Remove-Item -LiteralPath $gitDirectory -Recurse -Force
    }
}

function Invoke-ReleaseFixtureLifecycle {
    <#
        .SYNOPSIS
        Run the hosted fixture batch, verify its evidence, or restore the post-init state.

        .EXAMPLE
        Invoke-ReleaseFixtureLifecycle -Stage Legacy -Candidate $candidate -Directory $evidenceDirectory
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Prepare', 'Legacy', 'Candidate', 'Plan', 'Cleanup')]
        [string] $Stage,

        [Parameter(Mandatory)]
        [string] $Directory,

        [Parameter()]
        [AllowEmptyString()]
        [string] $Candidate = '',

        [Parameter()]
        [string] $ArtifactId
    )

    $context = Get-ReleaseFixtureRuntimeContext
    $batchPath = Join-Path -Path $Directory -ChildPath 'batch.json'
    $planPath = Join-Path -Path $Directory -ChildPath 'plan.json'
    if (-not $PSCmdlet.ShouldProcess($fixtureRepo, "Run fixture lifecycle stage '$Stage'")) {
        return
    }
    if ($Stage -ceq 'Prepare') {
        if ($context.event -cne 'workflow_dispatch') {
            throw 'Prepare the fixture runtime only from a manual dispatch.'
        }
        Initialize-ReleaseFixtureRuntime -Confirm:$false
        return
    }
    if ($Stage -ceq 'Legacy') {
        if ($Candidate -cne '' -and ($Candidate -cnotmatch $shaPattern -or $Candidate -ceq $legacyBaseline)) {
            throw 'Supply the exact non-legacy candidate SHA or omit it to test only the published action.'
        }
        $init = Get-ReleaseFixtureRuntimeInit
        if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -Branch $runtimeBranch) -cne $init) {
            throw "Fixture runtime must already match init at $init. Inspect the prior batch."
        }
        Wait-ReleaseFixtureIdle
        Assert-ReleaseFixtureCleanupIdle -Runtime
        $baselineName = Get-ReleaseFixtureStartBaseline -Main $init -Runtime
        $checks = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/commits/$init/check-runs?per_page=1" `
            -TokenVariable 'RELEASE_FIXTURE_READ_TOKEN'
        if ($checks['check_runs'] -isnot [array]) {
            throw 'The fixture Checks API did not return a valid check list.'
        }
        $labels = @($legacyScenarioLabels.Values)
        if ($Candidate) {
            $labels += @($scenarioLabels.Values)
        }
        $labels = $labels | Where-Object { $_ } | Sort-Object -Unique
        foreach ($label in $labels) {
            $encoded = [uri]::EscapeDataString($label)
            $actual = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/labels/$encoded"
            if ($actual['name'] -cne $label) {
                throw "Required fixture label '$label' is not available."
            }
        }
        if (Test-Path -LiteralPath $Directory) {
            throw "The lifecycle evidence directory must be new: $Directory"
        }
        $null = New-Item -Path $Directory -ItemType Directory
        $batch = @{
            init = $init; main = $init; candidate = $Candidate; run = $context.run; attempt = $context.attempt
            baseline = $baselineName; cases = @()
        }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding utf8
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value 'initialized=true' -Encoding utf8
    } else {
        $batch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
        Assert-ReleaseFixtureRuntimeBatch -Batch $batch
    }

    if ($Stage -ceq 'Plan') {
        Wait-ReleaseFixtureIdle
        $plan = Invoke-ReleaseFixtureCleanup -BatchPath $batchPath -Runtime
        $plan | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $planPath -Encoding utf8
        return
    }
    if ($Stage -ceq 'Cleanup') {
        if ($ArtifactId -cnotmatch '\A[1-9][0-9]*\z' -or -not (Test-Path -LiteralPath $planPath -PathType Leaf)) {
            throw 'Cleanup requires the retained evidence artifact and a verified plan.'
        }
        $artifact = Invoke-ReleaseFixtureRequest -Path "$producerApi/actions/artifacts/$ArtifactId" `
            -TokenVariable 'RELEASE_FIXTURE_PRODUCER_TOKEN'
        if ($artifact['id'] -ne $ArtifactId -or $artifact['expired'] -cne $false -or $artifact['name'] -cne $context.artifact -or
            $artifact['workflow_run']?['id'] -ne $context.run) {
            throw 'The evidence artifact is not retained for this workflow attempt.'
        }
        $evidencePath = Join-Path -Path $Directory -ChildPath 'apply-evidence.json'
        $remove = @{ BatchPath = $batchPath; ReviewedPlanPath = $planPath; EvidencePath = $evidencePath; Runtime = $true; Apply = $true }
        $null = Invoke-ReleaseFixtureCleanup @remove -Confirm:$false
        Assert-ReleaseFixtureRuntimeBatch -Batch $batch
        Assert-ReleaseFixtureCleanupIdle -Runtime
        $retained = (Get-ReleaseFixtureRuntimeBaseline -Name $batch.baseline).releases
        $inventory = @{ Runtime = $true; Main = $batch.main; Release = $retained; Tag = $retained; RetainedTags = $retained.tag }
        $null = Get-ReleaseFixtureCleanupInventory @inventory
        Reset-ReleaseFixtureRuntime -ExpectedHead $batch.main -Init $batch.init -Confirm:$false
        $inventory.Main = $batch.init
        $null = Get-ReleaseFixtureCleanupInventory @inventory
        Write-Information -MessageData "Restored fixture runtime to init $($batch.init) and kept the $($batch.baseline) inventory." `
            -InformationAction Continue
        return
    }

    $legacyCount = $legacyScenarioLabels.Count
    $index = $batch.cases.Count
    $limit = $Stage -ceq 'Legacy' ? $legacyCount : $runtimeScenarios.Count
    if ($Stage -ceq 'Candidate' -and ($batch.candidate -ceq '' -or $index -ne $legacyCount)) {
        throw 'Select a candidate and finish all legacy cases before the candidate matrix.'
    }
    $progress = {
        param($Line)
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value "- $Line" -Encoding utf8
        Write-Information -MessageData $Line -InformationAction Continue
    }
    for (; $index -lt $limit; $index++) {
        $caseId = Get-ReleaseFixtureRuntimeCaseId -Batch $batch -Index $index
        $run = @{
            Scenario = $runtimeScenarios[$index]; CaseId = $caseId; ExpectedMain = $batch.main; Runtime = $true; Progress = $progress
        }
        if ($Stage -ceq 'Legacy') {
            $result = Invoke-ReleaseFixtureLegacyScenario @run -Confirm:$false
            $report = $result.report
            $case = $result.case
        } else {
            $result = Invoke-ReleaseFixtureRun @run -Candidate $batch.candidate -Confirm:$false
            $report = $result.pushReport ?? $result.openReport
            $case = $result.merged ?? $result.case
        }
        $releaseId = $null
        if ($report.tag) {
            $tag = [uri]::EscapeDataString($report.tag)
            $release = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/releases/tags/$tag"
            if ($release['id'] -isnot [long] -or $release.id -le 0 -or $release['tag_name'] -cne $report.tag) {
                throw "GitHub did not return the exact release ID for $($report.tag)."
            }
            $releaseId = $release.id
        }
        $caseEvidence = Join-Path -Path $Directory -ChildPath "$caseId.json"
        $result | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $caseEvidence -Encoding utf8
        $batch.cases += @{ pullRequest = $case.number; candidate = $case.candidate; releaseId = $releaseId }
        if ($case.event -ceq 'push' -or $case['activity'] -ceq 'closed') {
            $batch.main = $case.source
        }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding utf8
    }
}
