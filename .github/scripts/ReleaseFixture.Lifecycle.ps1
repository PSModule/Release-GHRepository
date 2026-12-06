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
            if ($branch -ceq $runtimeBranch -and 'non_fast_forward' -cin $effective) {
                throw 'The fixture runtime has a non-fast-forward rule. Do not start a batch that cannot be reset.'
            }
        }
    }
    $init = Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -Branch $initBranch
    Assert-ReleaseFixtureSeed -Main $init -WithoutCases
    $comparison = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/compare/$historicalCommit...$init"
    if ($comparison['status'] -cne 'ahead' -or $comparison['merge_base_commit']?['sha'] -cne $historicalCommit) {
        throw 'Fixture init must descend from the retained historical release source.'
    }
    $init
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
    if ($Batch.Count -ne 6 -or $Batch['run'] -cne $context.run -or $Batch['attempt'] -cne $context.attempt -or
        $Batch['candidate'] -isnot [string] -or $Batch.candidate -cnotmatch $shaPattern -or $Batch.candidate -ceq $legacyBaseline -or
        $Batch['main'] -isnot [string] -or $Batch.main -cnotmatch $shaPattern -or $Batch['cases'] -isnot [array] -or
        $Batch.cases.Count -gt $runtimeScenarios.Count -or $Batch['init'] -cne (Get-ReleaseFixtureRuntimeInit)) {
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
        [ValidateSet('Legacy', 'Candidate', 'Plan', 'Cleanup')]
        [string] $Stage,

        [Parameter(Mandatory)]
        [string] $Directory,

        [Parameter()]
        [string] $Candidate,

        [Parameter()]
        [string] $ArtifactId
    )

    $context = Get-ReleaseFixtureRuntimeContext
    $batchPath = Join-Path -Path $Directory -ChildPath 'batch.json'
    $planPath = Join-Path -Path $Directory -ChildPath 'plan.json'
    $baseline = @{ releaseId = $historicalReleaseId; tag = $historicalTag; commit = $historicalCommit; prerelease = $false }
    if (-not $PSCmdlet.ShouldProcess($fixtureRepo, "Run fixture lifecycle stage '$Stage'")) {
        return
    }
    if ($Stage -ceq 'Legacy') {
        if ($Candidate -cnotmatch $shaPattern -or $Candidate -ceq $legacyBaseline) {
            throw 'The lifecycle requires the exact non-legacy producer candidate SHA.'
        }
        $init = Get-ReleaseFixtureRuntimeInit
        if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -Branch $runtimeBranch) -cne $init) {
            throw "Fixture runtime must already match init at $init. Inspect the prior batch."
        }
        Wait-ReleaseFixtureIdle
        Assert-ReleaseFixtureCleanupIdle -Runtime
        $null = Get-ReleaseFixtureCleanupInventory -Runtime -Main $init -Release @($baseline) -Tag @($baseline)
        $checks = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/commits/$init/check-runs?per_page=1" `
            -TokenVariable 'RELEASE_FIXTURE_READ_TOKEN'
        if ($checks['check_runs'] -isnot [array]) {
            throw 'The fixture Checks API did not return a valid check list.'
        }
        $labels = @($legacyScenarioLabels.Values) + @($scenarioLabels.Values) | Where-Object { $_ } | Sort-Object -Unique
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
            init = $init; main = $init; candidate = $Candidate; run = $context.run; attempt = $context.attempt; cases = @()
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
        $null = Get-ReleaseFixtureCleanupInventory -Runtime -Main $batch.main -Release @($baseline) -Tag @($baseline)
        Reset-ReleaseFixtureRuntime -ExpectedHead $batch.main -Init $batch.init -Confirm:$false
        $null = Get-ReleaseFixtureCleanupInventory -Runtime -Main $batch.init -Release @($baseline) -Tag @($baseline)
        Write-Information -MessageData "Restored fixture runtime to init $($batch.init) and retained $historicalTag." -InformationAction Continue
        return
    }

    $legacyCount = $legacyScenarioLabels.Count
    $index = $batch.cases.Count
    $limit = $Stage -ceq 'Legacy' ? $legacyCount : $runtimeScenarios.Count
    if ($Stage -ceq 'Candidate' -and $index -ne $legacyCount) {
        throw 'Finish all legacy cases before testing the candidate.'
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
