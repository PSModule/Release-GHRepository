#Requires -Version 7.4

<#
    .SYNOPSIS
    Select the exact head of an opened or labeled runtime fixture pull request.

    .DESCRIPTION
    Read the case and fingerprint the current inventory without publishing.
    Run from the pull request's trusted base checkout.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repository = '__FIXTURE_REPOSITORY__'
$repositoryId = [long] '__FIXTURE_REPO_ID__'
$botId = [long] '__FIXTURE_BOT_ID__'
$botLogin = '__FIXTURE_BOT_LOGIN__'
if ($env:GITHUB_REPOSITORY -cne $repository -or $env:GITHUB_REPOSITORY_ID -cne [string] $repositoryId -or
    $env:GITHUB_EVENT_NAME -cne 'pull_request') {
    throw "This selector runs only for pull requests in [$repository]."
}

$eventPayload = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
$pullRequest = $eventPayload.pull_request
$caseRef = [regex]::Match([string] $pullRequest.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
$head = [string] $pullRequest.head.sha
$base = [string] $pullRequest.base.sha
if ($eventPayload.action -cnotin 'opened', 'labeled' -or $pullRequest.state -cne 'open' -or
    $pullRequest.merged -isnot [bool] -or $pullRequest.merged -or $pullRequest.number -le 0 -or
    -not $caseRef.Success -or $head -cnotmatch '\A[0-9a-f]{40}\z' -or $base -cnotmatch '\A[0-9a-f]{40}\z') {
    throw 'Expected an opened or labeled fixture pull request with an exact head and base.'
}
if ($eventPayload.repository.default_branch -cne 'main' -or $pullRequest.base.ref -cne 'main') {
    throw 'The fixture pull request must target the main default branch.'
}
foreach ($repo in $eventPayload.repository, $pullRequest.base.repo, $pullRequest.head.repo) {
    if ($repo.id -ne $repositoryId -or $repo.full_name -cne $repository) {
        throw 'The event repository, head, and base must match the runtime repository.'
    }
}
foreach ($actor in $eventPayload.sender, $pullRequest.user) {
    if ($actor.id -ne $botId -or $actor.login -cne $botLogin -or $actor.type -cne 'Bot') {
        throw 'The fixture App must open the pull request and send the event.'
    }
}

$checkout = git rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $checkout -cne $base) {
    throw 'Case selection must run from the exact pull request base.'
}

Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'LegacyCase.psm1')
Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'ReleaseInventory.psm1')

function Get-FixtureInventoryItem {
    <#
        .SYNOPSIS
        Read every page of the fixture's tag or release inventory.
    #>
    [OutputType([System.Collections.IDictionary])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('tags', 'releases')]
        [string] $Collection
    )

    $resource = "repos/$repository/${Collection}?per_page=100"
    $response = gh api --paginate --slurp $resource
    if ($LASTEXITCODE -ne 0) {
        throw "GitHub API read failed for [$resource]."
    }
    $pages = ConvertFrom-Json -InputObject ($response -join "`n") -AsHashtable -NoEnumerate
    if ($pages -isnot [array] -or $pages.Count -eq 0) {
        throw "GitHub returned no pages for [$resource]."
    }
    foreach ($page in $pages) {
        if ($page -isnot [array]) {
            throw "GitHub returned an invalid page for [$resource]."
        }
        $page
    }
}

$caseId = $caseRef.Groups[1].Value
$casePath = "tests/cases/$caseId.json"
$commit = gh api "repos/$repository/commits/$head" | ConvertFrom-Json -AsHashtable
if ($LASTEXITCODE -ne 0 -or $commit.sha -cne $head -or @($commit.parents).Count -ne 1 -or
    $commit.parents[0].sha -cne $base -or @($commit.files).Count -ne 1 -or
    $commit.files[0].filename -cne $casePath -or $commit.files[0].status -cne 'added') {
    throw "The pull request head must have only the event base as its parent and add only [$casePath]."
}

$content = gh api -H 'Accept: application/vnd.github.raw+json' "repos/$repository/contents/${casePath}?ref=$head"
if ($LASTEXITCODE -ne 0) {
    throw "Could not read case [$caseId] at [$head]."
}
$caseJson = $content -join "`n"
$case = ConvertFrom-Json -InputObject $caseJson -AsHashtable -NoEnumerate
$contract = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'FixtureContract.json') -Raw |
    ConvertFrom-Json -AsHashtable
if ($case -isnot [System.Collections.IDictionary] -or $case.Count -ne 2 -or
    -not (Test-LegacyCase -CaseJson $caseJson) -or $case.scenario -isnot [string] -or
    ($case.scenario -cne 'one-step' -and $case.scenario -cnotin $contract.legacyScenarios.Keys)) {
    throw "Case [$caseId] must name a supported scenario pinned to the published action."
}

$inventory = @{
    tags     = @(Get-FixtureInventoryItem -Collection tags | ForEach-Object {
            @{ name = $_.name; sha = $_.commit.sha }
        })
    releases = @(Get-FixtureInventoryItem -Collection releases | ForEach-Object {
            @{ tag = $_.tag_name; id = $_.id; draft = $_.draft; prerelease = $_.prerelease }
        })
}
$before = Get-ReleaseInventoryFingerprint -Inventory $inventory
Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value @("caseId=$caseId", "head=$head", "before=$before")
