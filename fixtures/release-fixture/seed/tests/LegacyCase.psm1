$script:Repository = 'PSModule/Release-GHRepository-Test'
$script:RepositoryId = 1477027955
$script:LegacyCandidate = '750abed0ecab02394554b610dc3aa191e75e3248'

function Get-LegacyFixtureCase {
    <#
    .SYNOPSIS
    Validates a merged Shelly legacy fixture pull request and returns its case.

    .DESCRIPTION
    Accepts only the one-step case for the pinned legacy candidate. Any other input throws, so a
    caller cannot publish from an ordinary, forked, unverified or widened pull request.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $EventPayload,

        [Parameter(Mandatory)]
        [string] $Repository,

        [Parameter(Mandatory)]
        [long] $RepositoryId,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Commit,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.IDictionary[]] $CommitFiles,

        [Parameter(Mandatory)]
        [string] $HeadCase,

        [Parameter(Mandatory)]
        [string] $SquashCase
    )

    if ($Repository -cne $script:Repository -or $RepositoryId -ne $script:RepositoryId) {
        throw "Only [$script:Repository] can publish a legacy fixture."
    }
    $pullRequest = $EventPayload.pull_request
    if ($EventPayload.action -cne 'closed' -or $pullRequest -isnot [System.Collections.IDictionary] -or
        $pullRequest.merged -isnot [bool] -or -not $pullRequest.merged -or $pullRequest.base.ref -cne 'main') {
        throw 'The legacy fixture requires a merged pull request closed into main.'
    }
    if ($RepositoryId -le 0 -or $pullRequest.base.repo.id -ne $RepositoryId -or $pullRequest.head.repo.id -ne $RepositoryId -or
        $pullRequest.base.repo.full_name -cne $Repository -or $pullRequest.head.repo.full_name -cne $Repository) {
        throw 'The pull request head and base must be this repository, by name and numeric ID.'
    }
    if ($pullRequest.user.id -ne 314722336 -or $pullRequest.user.login -cne 'psmodule-s-shelly[bot]') {
        throw 'Only Shelly can open a legacy fixture case.'
    }

    $caseRef = [regex]::Match([string] $pullRequest.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
    $squash = [string] $pullRequest.merge_commit_sha
    $head = [string] $pullRequest.head.sha
    if (-not $caseRef.Success -or $pullRequest.number -le 0 -or $squash -cnotmatch '\A[0-9a-f]{40}\z' -or
        $head -cnotmatch '\A[0-9a-f]{40}\z') {
        throw 'The case pull request must identify its run, attempt, number, head SHA and squash SHA.'
    }
    $caseId = $caseRef.Groups[1].Value

    if ($pullRequest.labels -isnot [array]) { throw 'GitHub did not return labels for the pull request.' }
    $labels = @($pullRequest.labels | ForEach-Object { $_.name })
    # v2.0.3 also reads unnamespaced labels such as major, breaking, minor, feature and NoRelease.
    if ($labels.Count -ne 1 -or $labels[0] -cne 'release:patch') {
        throw 'The legacy fixture requires [release:patch] as the only label.'
    }

    if ($Commit.sha -cne $squash -or @($Commit.parents).Count -ne 1 -or $Commit.commit.verification.verified -ne $true) {
        throw 'The merge commit must be one verified squash commit with a single parent.'
    }
    $casePath = "tests/cases/$caseId.json"
    if ($CommitFiles.Count -ne 1 -or $CommitFiles[0].filename -cne $casePath -or $CommitFiles[0].status -cne 'added') {
        throw "The squash commit must add only [$casePath]."
    }

    if ($HeadCase -cne $SquashCase) { throw 'The case file differs between the PR head and the squash commit.' }
    $case = ConvertFrom-Json -InputObject $SquashCase -AsHashtable -NoEnumerate
    if ($case -isnot [System.Collections.IDictionary] -or $case.Count -ne 2 -or $case.scenario -cne 'one-step' -or
        $case.candidate -cne $script:LegacyCandidate) {
        throw "The case file must be the one-step scenario pinned to [$script:LegacyCandidate]."
    }

    [PSCustomObject]@{
        Id          = $caseId
        Scenario    = $case.scenario
        Candidate   = $case.candidate
        PullRequest = [int] $pullRequest.number
        Head        = $head
        Source      = $squash
    }
}

function Test-LegacyCase {
    <#
    .SYNOPSIS
    Tells whether a case file pins the published legacy action, so the legacy lane owns the case.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string] $CaseJson
    )

    try { $case = ConvertFrom-Json -InputObject $CaseJson -AsHashtable -NoEnumerate } catch { return $false }
    $case -is [System.Collections.IDictionary] -and $case.candidate -is [string] -and $case.candidate -ceq $script:LegacyCandidate
}

function Get-LegacyExpectedTag {
    <#
    .SYNOPSIS
    Checks that main is still the squash commit and returns the tag that v2.0.3 must create.

    .DESCRIPTION
    The repository also holds candidate releases, so the inventory is not empty. v2.0.3 bumps the patch
    number of the latest release, or starts at v0.0.1 when there is none. The new tag must not exist yet.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string] $MainSha,

        [Parameter(Mandatory)]
        [string] $Source,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Inventory,

        [AllowEmptyString()]
        [string] $LatestTag = ''
    )

    if ($MainSha -cne $Source) { throw "Main moved from [$Source] to [$MainSha]. Do not publish." }

    $expected = if ([string]::IsNullOrEmpty($LatestTag)) {
        if (@($Inventory.releases).Count -ne 0) { throw 'The inventory has releases but GitHub reports no latest release.' }
        'v0.0.1'
    } else {
        $version = [regex]::Match($LatestTag, '\Av([0-9]+)\.([0-9]+)\.([0-9]+)\z')
        if (-not $version.Success) { throw "The latest release tag [$LatestTag] is not a stable v<major>.<minor>.<patch> tag." }
        'v{0}.{1}.{2}' -f $version.Groups[1].Value, $version.Groups[2].Value, ([bigint] $version.Groups[3].Value + 1)
    }
    if (@($Inventory.tags | Where-Object name -CEQ $expected).Count -ne 0 -or
        @($Inventory.releases | Where-Object tag -CEQ $expected).Count -ne 0) {
        throw "The tag or release [$expected] already exists. Do not publish."
    }
    $expected
}

Export-ModuleMember -Function Get-LegacyFixtureCase, Get-LegacyExpectedTag, Test-LegacyCase

