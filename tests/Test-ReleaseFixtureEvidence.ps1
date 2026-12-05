#Requires -Version 7.4

<#
    .SYNOPSIS
    Verify retained release evidence from real events in the public fixture.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($env:GH_TOKEN)) { throw 'Set GH_TOKEN to a token that can read the public fixture.' }
$module = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'scripts', 'ReleaseFixture.psm1'
Import-Module -Name $module

$fixture = 'PSModule/Release-GHRepository-Test'
$api = "https://api.github.com/repos/$fixture"
$headers = @{
    Accept                 = 'application/vnd.github+json'
    Authorization          = "Bearer $env:GH_TOKEN"
    'X-GitHub-Api-Version' = '2026-03-10'
}
$pr = '8'
$source = '85c5a611586dfaba8d646de475db82468b952048'
$head = 'cfbd78c7b1d040f50f9d5ee05b05bd16d624f89f'
$tag = 'v0.0.1'
$run = "https://github.com/$fixture/actions/runs/47457497452"

$case = Get-MergedReleaseFixtureCase -PullRequest $pr -Lane Legacy
if ($case.source -cne $source -or $case.head -cne $head -or $case.scenario -cne 'one-step' -or
    $case.candidate -cne '750abed0ecab02394554b610dc3aa191e75e3248') {
    throw "The recovered fixture case does not match the recorded v2.0.3 baseline: $($case.url)"
}

$request = @{ Headers = $headers; MaximumRedirection = 0; ConnectionTimeoutSeconds = 20; OperationTimeoutSeconds = 20 }
$commentResponse = Invoke-WebRequest -Uri "$api/issues/comments/7428740911" @request
$comment = ConvertFrom-Json -InputObject $commentResponse.Content -AsHashtable
if ($comment.issue_url -cne "$api/issues/$pr") {
    throw "The baseline report does not belong to $($case.url)."
}
$report = Find-ReleaseFixtureReport -Comments @($comment) -Case $case
if ($null -eq $report -or $report.run -cne $run -or $report.tag -cne $tag -or $report.publish -cne 'success') {
    throw "The fixture report must prove the original publication of $tag. See $run."
}

$release = Invoke-RestMethod -Uri "$api/releases/tags/$tag" @request
$tagRef = Invoke-RestMethod -Uri "$api/git/ref/tags/$tag" @request
if ($release.tag_name -cne $tag -or $release.draft -cne $false -or $release.prerelease -cne $false -or
    $tagRef.ref -cne "refs/tags/$tag" -or $tagRef.object.type -cne 'commit' -or $tagRef.object.sha -cne $source) {
    throw "The real fixture release $tag must still point to the tested squash $source."
}

$closed = $false
try {
    $null = Get-MergedReleaseFixtureCase -PullRequest '6' -Lane Legacy
} catch {
    if ($_.Exception.Message -cne "The fixture pull request has not been merged: https://github.com/$fixture/pull/6") { throw }
    $closed = $true
}
if (-not $closed) { throw 'The driver accepted a fixture pull request that was closed without a merge.' }

Write-Output 'The driver rejected the fixture pull request that GitHub closed without merging.'
Write-Output "Verified $($release.html_url) at $source using $($case.url) and $run."
