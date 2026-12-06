Import-Module (Join-Path $PSScriptRoot 'FixtureEvent.psm1')

$script:Repository = 'PSModule/Release-GHRepository-Test'
$script:RepositoryId = 1477027955
$script:LegacyCandidate = '750abed0ecab02394554b610dc3aa191e75e3248'

function Get-LegacyFixtureCase {
    <#
    .SYNOPSIS
    Validates the Shelly pull request and exact source for a pinned legacy case.

    .DESCRIPTION
    Accepts a verified squash for a closed case, or the one-file head of a labeled open prerelease.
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
        [string] $SourceCase
    )

    if ($Repository -cne $script:Repository -or $RepositoryId -ne $script:RepositoryId) {
        throw "Only [$script:Repository] can publish a legacy fixture."
    }
    $null = Get-FixtureEventBranch -EventPayload $EventPayload -EventName pull_request
    $pullRequest = $EventPayload.pull_request
    $isPrerelease = $EventPayload.action -ceq 'labeled'
    if ($pullRequest -isnot [System.Collections.IDictionary] -or $pullRequest.merged -isnot [bool] -or
        ($isPrerelease -and ($pullRequest.merged -or $pullRequest.state -cne 'open' -or $EventPayload.label.name -cne 'prerelease')) -or
        (-not $isPrerelease -and ($EventPayload.action -cne 'closed' -or -not $pullRequest.merged))) {
        throw 'The legacy fixture requires a merged pull request or an open pull request labeled prerelease.'
    }
    if ($RepositoryId -le 0 -or $pullRequest.base.repo.id -ne $RepositoryId -or $pullRequest.head.repo.id -ne $RepositoryId -or
        $pullRequest.base.repo.full_name -cne $Repository -or $pullRequest.head.repo.full_name -cne $Repository) {
        throw 'The pull request head and base must be this repository, by name and numeric ID.'
    }
    if ($pullRequest.user.id -ne 314722336 -or $pullRequest.user.login -cne 'psmodule-s-shelly[bot]') {
        throw 'Only Shelly can open a legacy fixture case.'
    }

    $caseRef = [regex]::Match([string] $pullRequest.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
    $head = [string] $pullRequest.head.sha
    $source = $isPrerelease ? $head : [string] $pullRequest.merge_commit_sha
    if (-not $caseRef.Success -or $pullRequest.number -le 0 -or $source -cnotmatch '\A[0-9a-f]{40}\z' -or
        $head -cnotmatch '\A[0-9a-f]{40}\z') {
        throw 'The case pull request must identify its run, attempt, number, head SHA, and exact source.'
    }
    $caseId = $caseRef.Groups[1].Value

    if ($HeadCase -cne $SourceCase) { throw 'The case file differs between the PR head and the source commit.' }
    $case = ConvertFrom-Json -InputObject $SourceCase -AsHashtable -NoEnumerate
    if ($case -isnot [System.Collections.IDictionary] -or $case.Count -ne 2 -or
        $case.candidate -cne $script:LegacyCandidate -or $case.scenario -isnot [string]) {
        throw "The case file must name a scenario pinned to [$script:LegacyCandidate]."
    }
    $contract = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'FixtureContract.json') -Raw | ConvertFrom-Json -AsHashtable
    $legacyLabels = $contract.legacyScenarios
    if ($case.scenario -ceq 'one-step') {
        $expectedLabel = 'release:patch'
    } elseif ($contract.schema -eq 2 -and $legacyLabels -is [System.Collections.IDictionary] -and
        $case.scenario -cin $legacyLabels.Keys -and $legacyLabels[$case.scenario] -is [string]) {
        $expectedLabel = $legacyLabels[$case.scenario]
    } else {
        throw "The case file names an unsupported legacy scenario [$($case.scenario)]."
    }
    if ($isPrerelease -ne ($case.scenario -ceq 'legacy-prerelease')) {
        throw "The event does not match the legacy scenario [$($case.scenario)]."
    }

    if ($pullRequest.labels -isnot [array]) { throw 'GitHub did not return labels for the pull request.' }
    $labels = @($pullRequest.labels | ForEach-Object { $_.name })
    if (($labels -join ' ') -cne $expectedLabel) {
        throw "Expected exactly the labels [$expectedLabel] for legacy scenario [$($case.scenario)]."
    }

    if ($Commit.sha -cne $source -or @($Commit.parents).Count -ne 1) {
        throw 'The event source must have exactly one parent.'
    }
    if ($isPrerelease) {
        if ($pullRequest.base.sha -cnotmatch '\A[0-9a-f]{40}\z' -or $Commit.parents[0].sha -cne $pullRequest.base.sha) {
            throw 'The open pull request head must have the case base as its only parent.'
        }
    } elseif ($Commit.commit.verification.verified -ne $true) {
        throw 'The merge commit must be a verified squash commit.'
    }
    $casePath = "tests/cases/$caseId.json"
    if ($CommitFiles.Count -ne 1 -or $CommitFiles[0].filename -cne $casePath -or $CommitFiles[0].status -cne 'added') {
        throw "The source commit must add only [$casePath]."
    }

    [PSCustomObject]@{
        Id          = $caseId
        Scenario    = $case.scenario
        Candidate   = $case.candidate
        PullRequest = [int] $pullRequest.number
        Head        = $head
        Source      = $source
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
    Checks the default branch and calculates the expected tag independently of the action.

    .DESCRIPTION
    Use GitHub's latest stable release, not any version reported by the action. A no-write case returns
    an empty tag; the duplicate-release attempt is safe only when there is already a stable release.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [Alias('MainSha')]
        [string] $DefaultBranchSha,

        [Parameter(Mandatory)]
        [string] $Source,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Inventory,

        [AllowEmptyString()]
        [string] $LatestTag = '',

        [ValidateSet('one-step', 'legacy-patch', 'legacy-minor', 'legacy-major', 'legacy-no-release', 'legacy-auto-on',
            'legacy-auto-off', 'legacy-settings', 'legacy-prerelease')]
        [string] $Scenario = 'one-step',

        [string] $CaseId
    )

    if ($DefaultBranchSha -cne $Source) {
        throw "The default branch moved from [$Source] to [$DefaultBranchSha]. Do not publish."
    }

    if ($LatestTag -ceq '') {
        if ($Scenario -cne 'one-step') { throw "Scenario [$Scenario] requires an existing stable release." }
        if (@($Inventory.releases).Count -ne 0) { throw 'The inventory has releases but GitHub reports no latest release.' }
        $LatestTag = 'v0.0.0'
    } elseif (@($Inventory.releases | Where-Object { $_.tag -ceq $LatestTag -and -not $_.draft -and -not $_.prerelease }).Count -ne 1 -or
        @($Inventory.tags | Where-Object name -CEQ $LatestTag).Count -ne 1) {
        throw "The latest stable release [$LatestTag] must already have a release record and tag."
    }
    $version = [regex]::Match($LatestTag, '\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z')
    if (-not $version.Success) { throw "The latest release tag [$LatestTag] is not a stable v<major>.<minor>.<patch> tag." }
    if ($Scenario -cin 'legacy-no-release', 'legacy-auto-off') { return '' }

    $major, $minor, $patch = $version.Groups[1, 2, 3].Value
    $expected = switch -CaseSensitive ($Scenario) {
        'legacy-major' { "v$(([bigint] $major) + 1).0.0" }
        'legacy-minor' { "v$major.$(([bigint] $minor) + 1).0" }
        default { "v$major.$minor.$(([bigint] $patch) + 1)" }
    }
    if ($Scenario -ceq 'legacy-prerelease') {
        if ($CaseId -cnotmatch '\A[1-9][0-9]*-[1-9][0-9]*\z') { throw 'The prerelease requires a valid case ID.' }
        $expected += "-releasefixture$($CaseId.Replace('-', '')).1"
    }
    if (@($Inventory.tags | Where-Object name -CEQ $expected).Count -ne 0 -or
        @($Inventory.releases | Where-Object tag -CEQ $expected).Count -ne 0) {
        throw "The tag or release [$expected] already exists. Do not publish."
    }
    $expected
}

function Assert-LegacyDuplicateReleaseRejection {
    <#
    .SYNOPSIS
    Requires GitHub to reject the pinned action's attempt to create the existing release.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z')]
        [string] $Tag,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Log
    )

    # Between the command and the response, GitHub records the rest of the multiline release notes.
    $lines = $Log -split '\r?\n' -creplace '^\S+Z ', '' -replace '\x1b\[[0-9;]*m', ''
    $attempt = '^gh release create {0} --title {0} --notes ' -f [regex]::Escape($Tag)
    $rejection = '^HTTP 422: Validation Failed \(https://api\.github\.com/repos/{0}/releases\)$' -f [regex]::Escape($script:Repository)
    $attempted = $false
    for ($index = 0; $index -lt ($lines.Count - 1); $index++) {
        if ($lines[$index] -cmatch '^gh release create ') {
            $attempted = $lines[$index] -cmatch $attempt
        } elseif ($attempted -and $lines[$index] -cmatch $rejection -and $lines[$index + 1] -ceq 'Release.tag_name already exists') {
            return
        }
    }
    throw "Expected GitHub to reject [$Tag] because the release tag already exists."
}

Export-ModuleMember -Function Get-LegacyFixtureCase, Get-LegacyExpectedTag, Test-LegacyCase, Assert-LegacyDuplicateReleaseRejection

