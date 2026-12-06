#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Prepare', 'Verify')]
    [string] $Stage
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleaseInventory.psm1')
Import-Module (Join-Path $PSScriptRoot 'FixtureEvent.psm1')

if ($env:GITHUB_REPOSITORY -cne 'PSModule/Release-GHRepository-Test' -or $env:GITHUB_REPOSITORY_ID -ne '1477027955' -or
    $env:GITHUB_EVENT_NAME -cnotin @('pull_request', 'push') -or
    $env:GITHUB_SHA -cnotmatch '\A[0-9a-f]{40}\z') {
    throw 'This suite runs only for PRs and pushes in PSModule/Release-GHRepository-Test.'
}

function Get-GitHubCollection {
    <#
    .SYNOPSIS
    Reads every page and distinguishes an empty collection from a failed read.
    #>
    param([string] $Resource)

    $response = gh api --paginate --slurp "${Resource}?per_page=100"
    if ($LASTEXITCODE -ne 0) { throw "GitHub API read failed for [$Resource]." }

    $pages = ConvertFrom-Json -InputObject ($response -join "`n") -AsHashtable -NoEnumerate
    if ($pages -isnot [array] -or $pages.Count -eq 0) {
        throw "GitHub returned no inventory pages for [$Resource]."
    }
    foreach ($page in $pages) {
        if ($page -isnot [array]) { throw "GitHub returned an invalid page for [$Resource]." }
        $page
    }
}

function Get-ReleaseInventory {
    <#
    .SYNOPSIS
    Reads the tag targets and release identities needed to verify a fixture run.
    #>
    @{
        tags     = @(
            Get-GitHubCollection -Resource "repos/$env:GITHUB_REPOSITORY/tags" | ForEach-Object {
                @{ name = $_.name; sha = $_.commit.sha }
            }
        )
        releases = @(
            Get-GitHubCollection -Resource "repos/$env:GITHUB_REPOSITORY/releases" | ForEach-Object {
                @{ tag = $_.tag_name; id = $_.id; draft = $_.draft; prerelease = $_.prerelease }
            }
        )
    }
}

$isPush = $env:GITHUB_EVENT_NAME -ceq 'push'
$eventPayload = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json -AsHashtable
$defaultBranch = Get-FixtureEventBranch -EventPayload $eventPayload -EventName $env:GITHUB_EVENT_NAME -Source $env:GITHUB_SHA

if ($Stage -ceq 'Prepare') {
    Import-Module (Join-Path $PSScriptRoot 'ReleaseCase.psm1')
    $pullRequests = if ($isPush) {
        Get-GitHubCollection -Resource "repos/$env:GITHUB_REPOSITORY/commits/$env:GITHUB_SHA/pulls"
    } else {
        $eventPayload.pull_request
    }
    $caseParams = @{
        Path          = $PSScriptRoot
        EventName     = $env:GITHUB_EVENT_NAME
        Source        = $env:GITHUB_SHA
        DefaultBranch = $defaultBranch
        PullRequests  = @($pullRequests | Where-Object { $_ })
    }
    $case = Get-ReleaseFixtureCase @caseParams
    if (-not $case) {
        Write-Information 'No active release case. Run only the fixture tests.' -InformationAction Continue
        return
    }

    $before = Get-ReleaseInventoryFingerprint -Inventory (Get-ReleaseInventory)
    $defaultBump = if ($case.Scenario -ceq 'configured-default') { 'patch' } else { 'none' }
    $whatIf = if ($case.Scenario -ceq 'preview') { 'true' } else { 'false' }
    Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value @(
        "caseId=$($case.Id)"
        "candidate=$($case.Candidate)"
        "scenario=$($case.Scenario)"
        "pullRequest=$($case.PullRequest)"
        "head=$($case.Head)"
        "before=$before"
        "defaultBump=$defaultBump"
        "whatIf=$whatIf"
    )
    return
}

$scenario = $env:FIXTURE_SCENARIO
$report = [ordered]@{
    schema       = 2
    caseId       = $env:FIXTURE_CASE_ID
    candidate    = $env:FIXTURE_CANDIDATE
    scenario     = $scenario
    event        = $env:GITHUB_EVENT_NAME
    activity     = $eventPayload.action
    source       = $env:GITHUB_SHA
    head         = $env:FIXTURE_HEAD
    run          = "$env:GITHUB_SERVER_URL/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID"
    attempt      = $env:GITHUB_RUN_ATTEMPT
    plan         = $env:FIXTURE_PLAN
    decision     = $env:FIXTURE_DECISION
    bumpSource   = $env:FIXTURE_BUMP_SOURCE
    version      = $env:FIXTURE_VERSION
    ci           = $env:FIXTURE_CI
    testedSource = $env:FIXTURE_TESTED_SHA
    publish      = $env:FIXTURE_PUBLISH
    tag          = $null
    oracle       = 'failure'
    verified     = $false
}

try {
    $expectMissing = $scenario -ceq 'missing-decision'
    $expectSkip = $scenario -ceq 'skip'
    $expectFailure = $isPush -and $scenario -ceq 'ci-failure'
    $expectPublish = $isPush -and -not ($expectMissing -or $expectSkip -or $expectFailure)

    $planResult = if ($expectMissing) { 'failure' } else { 'success' }
    if ($report.plan -cne $planResult -or $env:FIXTURE_CALCULATE -cne $planResult) {
        throw "Expected the Calculate step and Plan job to report [$planResult]."
    }
    if ($expectMissing -and $env:FIXTURE_CONTROL -cne 'true') {
        throw 'The missing-decision case must first calculate a release with a configured default.'
    }
    if ($expectMissing -or $expectSkip) {
        $expectedDecision = if ($expectMissing) { '' } else { 'skip' }
        if ($report.decision -cne $expectedDecision -or $report.version -or $env:FIXTURE_HAS_PLAN -cne 'false') {
            throw 'A missing or skipped decision must not supply a version or plan.'
        }
    } else {
        $expectedSource = if ($scenario -ceq 'configured-default') { 'ActionInput' } else { 'release:patch' }
        if ($report.decision -cne 'release' -or $report.bumpSource -cne $expectedSource -or
            -not $report.version -or $env:FIXTURE_HAS_PLAN -cne 'true') {
            throw "Expected Calculate to supply a version and plan from [$expectedSource]."
        }
    }

    $ciResult = if ($expectFailure) { 'failure' } else { 'success' }
    $faultResult = if ($expectFailure) { 'failure' } else { 'skipped' }
    if ($report.ci -cne $ciResult -or $env:FIXTURE_FAULT -cne $faultResult -or $report.testedSource -cne $report.source) {
        throw "Expected CI [$ciResult] and the intentional fault [$faultResult] at [$($report.source)]."
    }

    $publishResult = if ($expectPublish) { 'success' } else { 'skipped' }
    if ($report.publish -cne $publishResult) {
        throw "Expected Publish to report [$publishResult]."
    }

    $expectedTag = if ($expectPublish -and $scenario -cne 'preview') {
        if ($report.version -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+$') {
            throw "Expected a stable version for publication, not [$($report.version)]."
        }
        "v$($report.version)"
    }
    Assert-ReleaseInventory -Before $env:FIXTURE_BEFORE -After (Get-ReleaseInventory) -Source $report.source -ExpectedTag $expectedTag
    $report.tag = $expectedTag
    $report.oracle = 'success'
    $report.verified = $true
} finally {
    $body = @('<!-- release-fixture-result -->', '```json', (ConvertTo-Json $report -Compress), '```') -join "`n"
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $body

    $pullRequest = $env:FIXTURE_PR
    gh api --method POST "repos/$env:GITHUB_REPOSITORY/issues/$pullRequest/comments" -f "body=$body" --silent
    if ($LASTEXITCODE -ne 0) { throw "Could not report the fixture result on PR [$pullRequest]." }
}
