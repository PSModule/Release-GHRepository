#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Select', 'Gate', 'Verify')]
    [string] $Stage
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleaseInventory.psm1')
Import-Module (Join-Path $PSScriptRoot 'LegacyCase.psm1')

if ($env:GITHUB_REPOSITORY -cne 'PSModule/Release-GHRepository-Test' -or $env:GITHUB_REPOSITORY_ID -ne '1477027955' -or
    $env:GITHUB_EVENT_NAME -cne 'pull_request') {
    throw 'This suite runs only for pull requests in PSModule/Release-GHRepository-Test.'
}
$repository = $env:GITHUB_REPOSITORY

function Get-GitHubCollection {
    <#
    .SYNOPSIS
    Reads every page and distinguishes an empty collection from a failed read.
    #>
    param([string] $Resource)

    $response = gh api --paginate --slurp "${Resource}?per_page=100"
    if ($LASTEXITCODE -ne 0) { throw "GitHub API read failed for [$Resource]." }

    $pages = ConvertFrom-Json -InputObject ($response -join "`n") -AsHashtable -NoEnumerate
    if ($pages -isnot [array] -or $pages.Count -eq 0) { throw "GitHub returned no pages for [$Resource]." }
    foreach ($page in $pages) {
        if ($page -isnot [array]) { throw "GitHub returned an invalid page for [$Resource]." }
        $page
    }
}

function Get-ReleaseInventory {
    <#
    .SYNOPSIS
    Reads the tag targets and release identities of the legacy repository.
    #>
    @{
        tags     = @(
            Get-GitHubCollection -Resource "repos/$repository/tags" | ForEach-Object {
                @{ name = $_.name; sha = $_.commit.sha }
            }
        )
        releases = @(
            Get-GitHubCollection -Resource "repos/$repository/releases" | ForEach-Object {
                @{ tag = $_.tag_name; id = $_.id; draft = $_.draft; prerelease = $_.prerelease }
            }
        )
    }
}

function Get-MainSha {
    $sha = gh api "repos/$repository/git/ref/heads/main" --jq .object.sha
    if ($LASTEXITCODE -ne 0 -or $sha -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Could not read main.' }
    $sha
}

function Get-CaseFile {
    param([string] $Id, [string] $Ref)

    $content = gh api -H 'Accept: application/vnd.github.raw+json' "repos/$repository/contents/tests/cases/${Id}.json?ref=$Ref"
    if ($LASTEXITCODE -ne 0) { throw "Could not read case [$Id] at [$Ref]." }
    $content -join "`n"
}

$eventPayload = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json -AsHashtable

if ($Stage -ceq 'Select') {
    $pullRequest = $eventPayload.pull_request
    $caseId = [regex]::Match([string] $pullRequest.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z').Groups[1].Value
    $squash = [string] $pullRequest.merge_commit_sha
    if (-not $caseId -or $squash -cnotmatch '\A[0-9a-f]{40}\z') { throw 'The pull request does not identify a case and squash commit.' }

    $squashCase = Get-CaseFile -Id $caseId -Ref $squash
    if (-not (Test-LegacyCase -CaseJson $squashCase)) {
        Write-Information "Case [$caseId] is not pinned to the legacy action. The candidate lane owns it." -InformationAction Continue
        return
    }

    $commit = gh api "repos/$repository/commits/$squash" | ConvertFrom-Json -AsHashtable
    if ($LASTEXITCODE -ne 0) { throw "Could not read the squash commit [$squash]." }
    $case = Get-LegacyFixtureCase -EventPayload $eventPayload -Repository $repository `
        -RepositoryId ([long] $env:GITHUB_REPOSITORY_ID) -Commit $commit -CommitFiles @($commit.files) `
        -HeadCase (Get-CaseFile -Id $caseId -Ref $pullRequest.head.sha) -SquashCase $squashCase

    # v2.0.3 lets this file override the workflow inputs. The path uses a backslash by default.
    foreach ($configuration in '.github/auto-release.yml', '.github\auto-release.yml') {
        if (Test-Path -LiteralPath $configuration) { throw "The legacy configuration [$configuration] must not exist." }
    }

    Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value @(
        "caseId=$($case.Id)"
        "candidate=$($case.Candidate)"
        "scenario=$($case.Scenario)"
        "pullRequest=$($case.PullRequest)"
        "head=$($case.Head)"
        "source=$($case.Source)"
    )
    return
}

if ($Stage -ceq 'Gate') {
    $inventory = Get-ReleaseInventory
    $latestTag = ''
    if (@($inventory.releases).Count -gt 0) {
        $latestTag = gh api "repos/$repository/releases/latest" --jq .tag_name
        if ($LASTEXITCODE -ne 0) { throw 'Could not read the latest release.' }
    }
    $expectedTag = Get-LegacyExpectedTag -MainSha (Get-MainSha) -Source $env:FIXTURE_SOURCE -Inventory $inventory -LatestTag $latestTag
    if ($env:GITHUB_OUTPUT) {
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value @(
            "before=$(Get-ReleaseInventoryFingerprint -Inventory $inventory)"
            "expectedTag=$expectedTag"
        )
    }
    return
}

$report = [ordered]@{
    schema       = 2
    caseId       = $env:FIXTURE_CASE_ID
    candidate    = $env:FIXTURE_CANDIDATE
    scenario     = $env:FIXTURE_SCENARIO
    event        = $env:GITHUB_EVENT_NAME
    activity     = $eventPayload.action
    source       = $env:FIXTURE_SOURCE
    head         = $env:FIXTURE_HEAD
    run          = "$env:GITHUB_SERVER_URL/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID"
    attempt      = $env:GITHUB_RUN_ATTEMPT
    ci           = $env:FIXTURE_CI
    testedSource = $env:FIXTURE_TESTED_SHA
    publish      = $env:FIXTURE_PUBLISH
    tag          = $null
    oracle       = 'failure'
    verified     = $false
}

try {
    if ($report.ci -cne 'success' -or $report.testedSource -cne $report.source) {
        throw "Expected CI to pass at the squash commit [$($report.source)]."
    }
    if ($report.publish -cne 'success') { throw 'Expected the publishing job to succeed.' }
    if ((Get-MainSha) -cne $report.source) { throw 'Main moved during the run.' }

    $after = Get-ReleaseInventory
    $tag = $env:FIXTURE_EXPECTED_TAG
    if ($tag -cnotmatch '\Av[0-9]+\.[0-9]+\.[0-9]+\z') { throw 'The gate did not supply a stable expected tag.' }
    Assert-ReleaseInventory -Before $env:FIXTURE_BEFORE -After $after -Source $report.source -ExpectedTag $tag
    $report.tag = $tag
    $report.oracle = 'success'
    $report.verified = $true
} finally {
    $body = @('<!-- release-fixture-result -->', '```json', (ConvertTo-Json $report -Compress), '```') -join "`n"
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $body

    gh api --method POST "repos/$repository/issues/$env:FIXTURE_PR/comments" -f "body=$body" --silent
    if ($LASTEXITCODE -ne 0) { throw "Could not report the fixture result on PR [$env:FIXTURE_PR]." }
}
