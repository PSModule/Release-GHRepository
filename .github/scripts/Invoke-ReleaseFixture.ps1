#Requires -Version 7.4

<#
    .SYNOPSIS
    Resolve a candidate or drive one case in the release fixture repository.

    .DESCRIPTION
    Run only in the producer's main-branch dispatch workflow. Read GH_TOKEN from the current step.

    .EXAMPLE
    ./Invoke-ReleaseFixture.ps1 -Mode Resolve -PullRequest '109'
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    # Resolve a producer SHA, start a fixture case, verify a merged fixture case, or run a baseline-first pair step.
    [Parameter(Mandatory)]
    [ValidateSet('Resolve', 'Start', 'Run', 'Verify', 'StartLegacy', 'StartPairCandidate', 'ComparePair', 'RunPair', 'RunLegacy')]
    [string] $Mode,

    # Producer pull request number in Resolve mode or fixture pull request number in Verify mode.
    # The candidate fixture pull request number in ComparePair mode.
    [Parameter()]
    [AllowEmptyString()]
    [string] $PullRequest,

    # Merged legacy fixture pull request number in StartPairCandidate and ComparePair modes.
    [Parameter()]
    [AllowEmptyString()]
    [string] $LegacyPullRequest,

    # Scenario name in Start mode.
    [Parameter()]
    [string] $Scenario,

    # Resolved producer SHA in Start, StartPairCandidate, and RunPair modes.
    [Parameter()]
    [string] $Candidate,

    # Exact head SHA of the open legacy fixture pull request to resume in RunPair and RunLegacy modes.
    # Omit it in RunPair mode when the legacy pull request is already merged.
    [Parameter()]
    [AllowEmptyString()]
    [string] $LegacyHead
)

$ErrorActionPreference = 'Stop'

if ($env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or $env:GITHUB_REPOSITORY -cne 'PSModule/Release-GHRepository' -or
    $env:GITHUB_REF -cne 'refs/heads/main') {
    throw 'Run this driver only from a manual dispatch on PSModule/Release-GHRepository main.'
}
Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'ReleaseFixture.psm1')

function Write-ReleaseFixturePairSummary {
    <#
        .SYNOPSIS
        Write the pair evidence and comparison to the job summary. Fail after writing it if any comparison does not match.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Pair
    )

    $lines = @(
        'Baseline-first pair comparison'
        ''
        '| Lane | Pull request | Action pin | Squash | Parent | Tag | Run |'
        '| --- | --- | --- | --- | --- | --- | --- |'
    )
    foreach ($lane in 'legacy', 'candidate') {
        $item = $Pair[$lane]
        $caseLink = "[#$($item.case.number)]($($item.case.url))"
        $runLink = "[$($item.report.run)]($($item.report.run))"
        $cells = @($lane, $caseLink, $item.case.candidate, $item.case.source, $item.case.parent, $item.release.tag, $runLink)
        $lines += "| $($cells -join ' | ') |"
    }
    $lines += ''
    $lines += '| Check | Value | Reference | Result |'
    $lines += '| --- | --- | --- | --- |'
    foreach ($row in $Pair.comparison.rows) {
        $result = $row.match ? 'match' : 'MISMATCH'
        $lines += "| $($row.check) | $($row.value) | $($row.reference) | $result |"
    }
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value ($lines + '')
    if (-not $Pair.comparison.match) {
        throw 'The legacy and candidate evidence do not match. See the job summary for every compared value.'
    }
    Write-Information -MessageData 'The legacy and candidate evidence match.' -InformationAction Continue
}

switch ($Mode) {
    'Resolve' {
        $sha = Resolve-ReleaseFixtureCandidate -PullRequest $PullRequest -DispatchSha $env:GITHUB_SHA
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "sha=$sha" -Encoding utf8
        Write-Information -MessageData "Candidate commit: $sha" -InformationAction Continue
        return
    }
    'Start' {
        $caseId = "$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
        if (-not $PSCmdlet.ShouldProcess("Fixture case $caseId", 'Start')) {
            return
        }
        $case = Start-ReleaseFixtureCase -Scenario $Scenario -Candidate $Candidate -CaseId $caseId -Confirm:$false
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @(
            "Fixture pull request: [#$($case.number)]($($case.url))"
            ''
            "Case: $($case.caseId) | Scenario: $($case.scenario) | Candidate: $($case.candidate) | Head: $($case.head)"
            ''
        )
        Write-Information -MessageData "Opened $($case.url)" -InformationAction Continue
        if ($case.scenario -ceq 'missing-decision') {
            Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value 'Close this pull request without merging.' -Encoding utf8
        }
        Add-ReleaseFixtureLabel -Case $case -Confirm:$false
        $runType = 'Open pull request'
    }
    'Run' {
        $caseId = "$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
        if (-not $PSCmdlet.ShouldProcess("Fixture case $caseId", 'Run')) {
            return
        }
        $progress = {
            param($Line)
            Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @("- $Line")
            Write-Information -MessageData $Line -InformationAction Continue
        }
        $run = Invoke-ReleaseFixtureRun -Scenario $Scenario -Candidate $Candidate -CaseId $caseId -Progress $progress -Confirm:$false
        $summary = "Case: $($run.case.caseId) | Scenario: $($run.case.scenario) | Candidate: $($run.case.candidate)"
        if ($null -ne $run.merged) {
            $summary += " | Squash SHA: $($run.merged.source)"
            if ($null -ne $run.pushReport.tag) {
                $summary += " | Tag: $($run.pushReport.tag)"
            }
        }
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @('', $summary, '')
        return
    }
    'StartLegacy' {
        $caseId = "$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
        if (-not $PSCmdlet.ShouldProcess("Legacy fixture case $caseId", 'Start')) {
            return
        }
        $case = Start-ReleaseFixtureLegacyCase -CaseId $caseId -Confirm:$false
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @(
            "Legacy fixture pull request: [#$($case.number)]($($case.url))"
            ''
            "Case: $($case.caseId) | Action pin: $($case.candidate) | Head: $($case.head)"
            ''
        )
        Write-Information -MessageData "Opened $($case.url)" -InformationAction Continue
        Add-ReleaseFixtureLabel -Case $case -Confirm:$false
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @(
            'Approve and squash merge this pull request through the normal process. Then dispatch the candidate step.'
            ''
        )
        return
    }
    'StartPairCandidate' {
        if (-not $PSCmdlet.ShouldProcess("Paired candidate case for legacy pull request #$LegacyPullRequest", 'Start')) {
            return
        }
        $caseId = "$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
        $case = Start-ReleaseFixturePairCandidate -LegacyPullRequest $LegacyPullRequest -Candidate $Candidate -CaseId $caseId -Confirm:$false
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @(
            "Candidate fixture pull request: [#$($case.number)]($($case.url))"
            ''
            "Case: $($case.caseId) (after legacy pull request #$LegacyPullRequest) | Action pin: $($case.candidate) | Head: $($case.head)"
            ''
        )
        Write-Information -MessageData "Opened $($case.url)" -InformationAction Continue
        Add-ReleaseFixtureLabel -Case $case -Confirm:$false
        $runType = 'Open pull request'
    }
    'RunPair' {
        if (-not $PSCmdlet.ShouldProcess("Baseline-first pair for candidate $Candidate", 'Run')) {
            return
        }
        # Two case IDs per attempt, so the legacy and candidate IDs never collide, even across attempts.
        $attempt = [int] $env:GITHUB_RUN_ATTEMPT
        $legacyCaseId = "$env:GITHUB_RUN_ID-$(2 * $attempt - 1)"
        $candidateCaseId = "$env:GITHUB_RUN_ID-$(2 * $attempt)"
        $progress = {
            param($Line)
            Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @("- $Line")
            Write-Information -MessageData $Line -InformationAction Continue
        }
        $parameters = @{
            Candidate         = $Candidate
            LegacyCaseId      = $legacyCaseId
            CandidateCaseId   = $candidateCaseId
            LegacyPullRequest = $LegacyPullRequest
            LegacyHead        = $LegacyHead
            Progress          = $progress
        }
        $pair = Invoke-ReleaseFixturePair @parameters -Confirm:$false
        Write-ReleaseFixturePairSummary -Pair $pair
        return
    }
    'RunLegacy' {
        if (-not $PSCmdlet.ShouldProcess('Legacy lane', 'Run')) {
            return
        }
        $attempt = [int] $env:GITHUB_RUN_ATTEMPT
        $progress = {
            param($Line)
            Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @("- $Line")
            Write-Information -MessageData $Line -InformationAction Continue
        }
        $parameters = @{
            CaseId            = "$env:GITHUB_RUN_ID-$(2 * $attempt - 1)"
            LegacyPullRequest = $LegacyPullRequest
            LegacyHead        = $LegacyHead
            Progress          = $progress
        }
        $legacy = Invoke-ReleaseFixtureLegacy @parameters -Confirm:$false
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @(
            "Legacy baseline verified: [#$($legacy.case.number)]($($legacy.case.url)) | Squash: $($legacy.case.source) | Tag: $($legacy.report.tag)"
            ''
            "To finish the pair, dispatch run-pair with candidate_pr and legacy_pr=$($legacy.case.number). The merge is not repeated."
            ''
        )
        return
    }
    'ComparePair' {
        $pair = Get-ReleaseFixturePairEvidence -LegacyPullRequest $LegacyPullRequest -CandidatePullRequest $PullRequest
        Write-ReleaseFixturePairSummary -Pair $pair
        return
    }
    'Verify' {
        $case = Get-MergedReleaseFixtureCase -PullRequest $PullRequest
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @(
            "Fixture pull request: [#$($case.number)]($($case.url))"
            ''
            "Case: $($case.caseId) | Scenario: $($case.scenario) | Candidate: $($case.candidate) | Squash SHA: $($case.source)"
            ''
        )
        $runType = 'Final push'
    }
}

$report = Wait-ReleaseFixtureReport -Case $case
Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8 -Value @(
    "${runType} run: [$($report.run)]($($report.run))"
    ''
)
if ($null -ne $report.tag) {
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value "Tag: $($report.tag)" -Encoding utf8
}
Write-Information -MessageData "Verified $($case.event) evidence: $($report.run)" -InformationAction Continue
