#Requires -Version 7.4

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$producerRepo = 'PSModule/Release-GHRepository'
$fixtureRepo = 'PSModule/Release-GHRepository-Test'
$producerApi = "/repos/$producerRepo"
$fixtureApi = "/repos/$fixtureRepo"
$fixtureId = 1477027955
$fixtureUrl = "https://github.com/$fixtureRepo"
$legacyBaseline = '750abed0ecab02394554b610dc3aa191e75e3248'
$legacyWorkflowPath = '.github/workflows/Legacy-Release-Test.yml'
$shaPattern = '\A[0-9a-f]{40}\z'
$versionCore = 'v(?<major>0|[1-9][0-9]*)\.(?<minor>0|[1-9][0-9]*)\.(?<patch>0|[1-9][0-9]*)'
$scenarioLabels = @{
    preview              = 'release:patch'
    staged               = 'release:patch'
    'one-step'           = 'release:patch'
    'configured-default' = ''
    'missing-decision'   = ''
    skip                 = 'release:skip'
    'ci-failure'         = 'release:patch'
}

function Get-ReleaseFixtureLane {
    <#
        .SYNOPSIS
        Describe a case lane. Both lanes use the one fixture repository. The legacy lane runs the published action in Legacy-Release-Test.yml.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Name = 'Candidate'
    )

    @{
        Name          = $Name
        Repository    = $fixtureRepo
        Id            = $fixtureId
        Api           = $fixtureApi
        Url           = $fixtureUrl
        TokenVariable = 'GH_TOKEN'
    }
}

function Invoke-ReleaseFixtureRequest {
    <#
        .SYNOPSIS
        Send a REST request to GitHub.com using only the supplied step token.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter()]
        [string] $TokenVariable = 'GH_TOKEN',

        [Parameter()]
        [ValidateSet('GET', 'POST', 'PUT')]
        [string] $Method = 'GET',

        [Parameter()]
        [hashtable] $Body,

        [Parameter()]
        [switch] $Paged
    )

    $value = [Environment]::GetEnvironmentVariable($TokenVariable)
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "$TokenVariable must be set for this step."
    }

    $request = @{
        Method                   = $Method
        Headers                  = @{
            Accept                 = 'application/vnd.github+json'
            Authorization          = "Bearer $value"
            'X-GitHub-Api-Version' = '2026-03-10'
        }
        MaximumRedirection       = 0
        ConnectionTimeoutSeconds = 20
        OperationTimeoutSeconds  = 20
        SkipHttpErrorCheck       = $true
    }
    if ($null -ne $Body) {
        $request.ContentType = 'application/json'
        $request.Body = ConvertTo-Json -InputObject $Body -Depth 10 -Compress
    }

    $page = 1
    $uri = "https://api.github.com$Path"
    $separator = '?'
    if ($Path.Contains('?')) {
        $separator = '&'
    }
    do {
        $request.Uri = $uri
        if ($Paged) {
            $request.Uri += "${separator}per_page=100&page=$page"
        }
        $response = Invoke-WebRequest @request
        if ([int] $response.StatusCode -notin 200, 201) {
            throw "GitHub API $Method $Path returned HTTP $($response.StatusCode)."
        }

        $data = ConvertFrom-Json -InputObject $response.Content -AsHashtable -NoEnumerate
        if ($Paged -and $data -isnot [array]) {
            throw "GitHub API $Method $Path did not return a list."
        }
        $data
        $page++
    } while ($Paged -and $data.Count -eq 100)
}

function Get-ReleaseFixtureMain {
    <#
        .SYNOPSIS
        Read the exact commit at a repository's main ref.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $RepositoryApi,

        [Parameter()]
        [string] $TokenVariable = 'GH_TOKEN'
    )

    $ref = Invoke-ReleaseFixtureRequest -Path "$RepositoryApi/git/ref/heads/main" -TokenVariable $TokenVariable
    if ($ref['object']['type'] -cne 'commit' -or $ref['object']['sha'] -cnotmatch $shaPattern) {
        throw "No valid main commit was returned for $RepositoryApi."
    }
    $ref['object']['sha']
}

function Resolve-ReleaseFixtureCandidate {
    <#
        .SYNOPSIS
        Resolve a producer commit that declares the fixture action contract.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [ValidatePattern('\A(?:[1-9][0-9]*)?\z')]
        [string] $PullRequest = ''
    )

    if ($PullRequest -ceq '') {
        $candidate = Get-ReleaseFixtureMain -RepositoryApi $producerApi
    } else {
        $pull = Invoke-ReleaseFixtureRequest -Path "$producerApi/pulls/$PullRequest"
        if ($pull.number -ne $PullRequest -or $pull.state -cne 'open' -or $pull.base.ref -cne 'main' -or
            $null -eq $pull.base.repo -or $null -eq $pull.head.repo -or
            $pull.base.repo.full_name -cne $producerRepo -or $pull.head.repo.full_name -cne $producerRepo -or
            $null -eq $pull.base.repo.id -or $pull.base.repo.id -ne $pull.head.repo.id) {
            throw "Producer pull request #$PullRequest must be an open same-repository pull request to main."
        }
        if ($pull.head.sha -cnotmatch $shaPattern) {
            throw "Producer pull request #$PullRequest did not return a valid head SHA."
        }
        $candidate = $pull.head.sha
    }

    Assert-ReleaseFixtureCandidateContract -Candidate $candidate
    $candidate
}

function Assert-ReleaseFixtureCandidateContract {
    <#
        .SYNOPSIS
        Check the declared inputs and outputs without running candidate code.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Candidate
    )

    $hint = 'Supply candidate_pr for an open producer pull request that supports the fixture contract.'
    $file = Invoke-ReleaseFixtureRequest -Path "$producerApi/contents/action.yml?ref=$Candidate"
    if ($file.type -cne 'file' -or $file.encoding -cne 'base64') {
        throw "Expected a base64-encoded action.yml at $Candidate. $hint"
    }

    $yaml = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($file.content))
    $PSNativeCommandUseErrorActionPreference = $false
    $json = $yaml | yq eval-all --input-format yaml --output-format json --no-colors '[.]' - 2>$null
    $invalidYaml = "Expected one YAML mapping in action.yml at $Candidate. $hint"
    if ($LASTEXITCODE -ne 0) {
        throw $invalidYaml
    }
    $documents = ConvertFrom-Json -InputObject ($json -join "`n") -AsHashtable -NoEnumerate
    if ($documents -isnot [array] -or $documents.Count -ne 1 -or $documents[0] -isnot [System.Collections.IDictionary]) {
        throw $invalidYaml
    }

    $required = [ordered] @{
        inputs  = 'Mode', 'DefaultBump', 'ReleasePlan', 'WhatIf'
        outputs = 'Decision', 'BumpSource', 'ReleaseVersion', 'ReleasePlan'
    }
    $missing = foreach ($section in $required.Keys) {
        $entries = $documents[0][$section]
        foreach ($name in $required[$section]) {
            if ($entries -isnot [System.Collections.IDictionary] -or $name -cnotin $entries.Keys -or
                $entries[$name] -isnot [System.Collections.IDictionary]) {
                "$section.$name"
            }
        }
    }
    if ($missing) {
        throw "The action.yml at $Candidate does not declare the required fixture inputs and outputs: $($missing -join ', '). $hint"
    }
}

function Get-ReleaseFixtureJson {
    <#
        .SYNOPSIS
        Read a JSON object from an immutable fixture commit.
    #>
    [OutputType([System.Collections.IDictionary])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [string] $Commit,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate'
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $file = Invoke-ReleaseFixtureRequest -Path "$($laneInfo.Api)/contents/${Path}?ref=$Commit" -TokenVariable $laneInfo.TokenVariable
    if ($file.type -cne 'file' -or $file.encoding -cne 'base64') {
        throw "$Path at $Commit must be a base64-encoded file."
    }
    $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($file.content))
    $document = ConvertFrom-Json -InputObject $json -AsHashtable -NoEnumerate
    if ($document -isnot [System.Collections.IDictionary]) {
        throw "$Path at $Commit must contain a JSON object."
    }
    $document
}

function Resolve-ReleaseFixtureTagCommit {
    <#
        .SYNOPSIS
        Peel a fixture tag to the commit it points to.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Tag,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate'
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $token = $laneInfo.TokenVariable
    $api = $laneInfo.Api
    $ref = Invoke-ReleaseFixtureRequest -Path "$api/git/ref/tags/$Tag" -TokenVariable $token
    $target = $ref.object
    for ($depth = 0; $depth -lt 16 -and $target.type -ceq 'tag' -and $target.sha -cmatch $shaPattern; $depth++) {
        $annotated = Invoke-ReleaseFixtureRequest -Path "$api/git/tags/$($target.sha)" -TokenVariable $token
        $target = $annotated.object
    }
    if ($target.type -cne 'commit' -or $target.sha -cnotmatch $shaPattern) {
        throw "Stable fixture tag $Tag did not resolve to a commit."
    }
    $commit = Invoke-ReleaseFixtureRequest -Path "$api/git/commits/$($target.sha)" -TokenVariable $token
    if ($commit.sha -cne $target.sha) {
        throw "GitHub did not return the commit at stable fixture tag $Tag."
    }
    $commit.sha
}

function Get-ReleaseFixtureBaseline {
    <#
        .SYNOPSIS
        Find the source commit of the greatest published stable fixture version.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate'
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $stablePattern = "\A$versionCore\z"
    $versions = foreach ($release in (Invoke-ReleaseFixtureRequest -Path "$($laneInfo.Api)/releases" -Paged -TokenVariable $laneInfo.TokenVariable)) {
        if ($release.draft -ceq $false -and $release.prerelease -ceq $false -and $release.tag_name -cmatch $stablePattern) {
            [pscustomobject] @{
                Tag   = $release.tag_name
                Major = [bigint] $Matches.major
                Minor = [bigint] $Matches.minor
                Patch = [bigint] $Matches.patch
            }
        }
    }
    $latest = $versions | Sort-Object -Property Major, Minor, Patch -Descending -Top 1
    if ($null -eq $latest) {
        'initial'
        return
    }
    Resolve-ReleaseFixtureTagCommit -Tag $latest.Tag -Lane $Lane
}

function Test-ReleaseFixturePullRequest {
    <#
        .SYNOPSIS
        Check that Shelly opened a same-repository fixture pull request to main.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $PullRequest,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate'
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $base = $PullRequest.base
    $head = $PullRequest.head
    $author = $PullRequest.user
    $null -ne $base.repo -and $null -ne $head.repo -and $null -ne $author -and $base.ref -ceq 'main' -and
    $base.repo.id -eq $laneInfo.Id -and $base.repo.full_name -ceq $laneInfo.Repository -and
    $head.repo.id -eq $laneInfo.Id -and $head.repo.full_name -ceq $laneInfo.Repository -and
    $author.id -eq 314722336 -and $author.login -ceq 'psmodule-s-shelly[bot]' -and $author.type -ceq 'Bot'
}

function Assert-ReleaseFixtureRepository {
    <#
        .SYNOPSIS
        Check the exact name, ID, and default branch of a fixture repository.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate'
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $repository = Invoke-ReleaseFixtureRequest -Path $laneInfo.Api -TokenVariable $laneInfo.TokenVariable
    if ($repository.id -ne $laneInfo.Id -or $repository.full_name -cne $laneInfo.Repository -or $repository.default_branch -cne 'main') {
        throw "The $($laneInfo.Name) fixture repository identity or default branch does not match the driver."
    }
}

function Assert-ReleaseFixtureEmptyInventory {
    <#
        .SYNOPSIS
        Check that a fixture repository has no releases and no tags.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate'
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $releases = @(Invoke-ReleaseFixtureRequest -Path "$($laneInfo.Api)/releases" -Paged -TokenVariable $laneInfo.TokenVariable)
    $tags = @(Invoke-ReleaseFixtureRequest -Path "$($laneInfo.Api)/git/matching-refs/tags" -Paged -TokenVariable $laneInfo.TokenVariable)
    if ($releases.Count -ne 0 -or $tags.Count -ne 0) {
        throw "The $($laneInfo.Name) fixture repository must have no releases and no tags."
    }
}

function Assert-ReleaseFixtureStableRelease {
    <#
        .SYNOPSIS
        Check that the inventory is exactly the reported tag plus any other expected tags, and that the reported tag points to the exact squash.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Tag,

        [Parameter(Mandatory)]
        [string] $Source,

        # Other tags that must exist, such as the earlier release.
        [Parameter()]
        [string[]] $AlsoTag = @(),

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate',

        # Return a tag target that differs from the squash so the comparison can show it.
        [Parameter()]
        [switch] $AllowTargetMismatch
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    if ($Tag -cnotmatch "\A$versionCore\z" -or $Source -cnotmatch $shaPattern) {
        throw "The $($laneInfo.Name) release evidence needs a stable tag and a squash SHA."
    }
    $releases = @(Invoke-ReleaseFixtureRequest -Path "$($laneInfo.Api)/releases" -Paged -TokenVariable $laneInfo.TokenVariable)
    $tags = @(Invoke-ReleaseFixtureRequest -Path "$($laneInfo.Api)/git/matching-refs/tags" -Paged -TokenVariable $laneInfo.TokenVariable)
    $expected = @($AlsoTag + $Tag | Sort-Object -Unique)
    $drafts = @($releases | Where-Object { $_.draft -cne $false -or $_.prerelease -cne $false })
    if ($drafts.Count -ne 0 -or $releases.Count -ne $expected.Count -or $tags.Count -ne $expected.Count -or
        (@($releases.tag_name | Sort-Object) -join ' ') -cne ($expected -join ' ') -or
        (@($tags.ref | Sort-Object) -join ' ') -cne (($expected | ForEach-Object { "refs/tags/$_" }) -join ' ')) {
        throw "The fixture repository must have only the stable release and tag inventory: $($expected -join ', ')."
    }
    $target = Resolve-ReleaseFixtureTagCommit -Tag $Tag -Lane $Lane
    if ($target -cne $Source -and -not $AllowTargetMismatch) {
        throw "The $($laneInfo.Name) tag $Tag points to $target, not the squash commit $Source."
    }
    @{ tag = $Tag; target = $target }
}

function Start-ReleaseFixtureCase {
    <#
        .SYNOPSIS
        Open a fixture pull request with one synthetic case commit.

        .EXAMPLE
        Start-ReleaseFixtureCase -Scenario staged -Candidate ('a' * 40) -CaseId '123-2'
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string] $Scenario,

        [Parameter(Mandatory)]
        [string] $Candidate,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*-[1-9][0-9]*\z')]
        [string] $CaseId,

        # The lane that receives the case.
        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate',

        # Fail unless fixture main is exactly this commit.
        [Parameter()]
        [string] $ExpectedMain = '',

        # Fail unless the repository has no releases and no tags.
        [Parameter()]
        [switch] $RequireEmptyInventory,

        # Fail unless these files exist at fixture main.
        [Parameter()]
        [string[]] $RequiredPath = @()
    )

    if ($Scenario -cnotin $scenarioLabels.Keys -or $Candidate -cnotmatch $shaPattern) {
        throw 'Supply a defined fixture scenario and a lowercase candidate SHA.'
    }
    if ($ExpectedMain -cne '' -and $ExpectedMain -cnotmatch $shaPattern) {
        throw 'Supply the expected fixture main as a lowercase SHA.'
    }
    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $token = $laneInfo.TokenVariable
    $fixtureApi = $laneInfo.Api
    $fixtureRepo = $laneInfo.Repository
    $fixtureUrl = $laneInfo.Url
    Assert-ReleaseFixtureRepository -Lane $Lane
    foreach ($open in (Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls?state=open" -Paged -TokenVariable $token)) {
        if ($open.head.ref -clike 'release-fixture/*') {
            if (-not (Test-ReleaseFixturePullRequest -PullRequest $open)) {
                continue
            }
            throw "Fixture pull request #$($open.number) is already open. Finish or close it before starting another case."
        }
    }

    $main = Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -TokenVariable $token
    if ($ExpectedMain -cne '' -and $main -cne $ExpectedMain) {
        throw "Fixture main at $main must be the expected commit $ExpectedMain."
    }
    foreach ($requiredFile in $RequiredPath) {
        $null = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/contents/${requiredFile}?ref=$main" -TokenVariable $token
    }
    if ($RequireEmptyInventory) {
        Assert-ReleaseFixtureEmptyInventory -Lane $Lane
    }
    $contract = Get-ReleaseFixtureJson -Path 'tests/FixtureContract.json' -Commit $main -Lane $Lane
    if ($contract.schema -isnot [long] -or $contract.schema -ne 2 -or
        $contract.scenarios -isnot [System.Collections.IDictionary] -or $contract.scenarios.Count -ne $scenarioLabels.Count) {
        throw "The fixture contract at $main must use schema 2 with the supported scenario map."
    }
    foreach ($name in $scenarioLabels.Keys) {
        if ($name -cnotin $contract.scenarios.Keys -or $contract.scenarios[$name] -isnot [string] -or
            $contract.scenarios[$name] -cne $scenarioLabels[$name]) {
            throw "The label for scenario '$name' in the fixture contract at $main does not match the driver."
        }
    }
    $label = $contract.scenarios[$Scenario]

    $baseline = Get-ReleaseFixtureBaseline -Lane $Lane
    if ($Scenario -cin 'configured-default', 'missing-decision' -and $baseline -cne $main) {
        throw "Fixture main must match the published stable source before '$Scenario'. Publish an explicit patch case first."
    }
    if ($baseline -cne 'initial' -and $baseline -cne $main) {
        $comparison = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/compare/$baseline...$main" -TokenVariable $token
        if ($comparison.status -cne 'ahead') {
            throw "Fixture main at $main does not descend from the published stable source at $baseline."
        }
    }
    $activity = 'opened'
    if ($label -cne '') {
        $encodedLabel = [uri]::EscapeDataString($label)
        $fixtureLabel = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/labels/$encodedLabel" -TokenVariable $token
        if ($fixtureLabel.name -cne $label) {
            throw "Fixture label '$label' is not available."
        }
        $activity = 'labeled'
    }
    if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -TokenVariable $token) -cne $main) {
        throw 'Fixture main changed during setup. Start the case again.'
    }

    $branch = "release-fixture/$CaseId"
    if (-not $PSCmdlet.ShouldProcess("$fixtureRepo/$branch", 'Create a case branch, a commit, and a pull request')) {
        return
    }
    $null = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/git/refs" -TokenVariable $token -Body @{
        ref = "refs/heads/$branch"
        sha = $main
    }
    $caseJson = ConvertTo-Json -InputObject @{ scenario = $Scenario; candidate = $Candidate } -Compress
    $created = Invoke-ReleaseFixtureRequest -Method PUT -Path "$fixtureApi/contents/tests/cases/$CaseId.json" -TokenVariable $token -Body @{
        branch  = $branch
        message = "Add release fixture case $CaseId"
        content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$caseJson`n"))
    }
    $head = $created.commit.sha
    if ($head -cnotmatch $shaPattern -or $created.commit.parents.Count -ne 1 -or $created.commit.parents[0].sha -cne $main) {
        throw "The commit on $branch must have fixture main at $main as its only parent."
    }
    if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -TokenVariable $token) -cne $main) {
        throw "Fixture main changed before opening the pull request. The unmerged case branch is $branch."
    }
    $notes = @(
        "Synthetic fixture case $CaseId tests the '$Scenario' scenario with producer commit $Candidate."
        'This release also covers any fixture maintenance changes since the last stable release.'
        ''
        "<!-- release-range: $baseline...$main -->"
    ) -join "`n"
    $pull = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/pulls" -TokenVariable $token -Body @{
        base  = 'main'
        head  = $branch
        title = "Test release fixture: $Scenario ($CaseId)"
        body  = $notes
    }
    if ($pull.number -notmatch '\A[1-9][0-9]*\z') {
        throw "GitHub did not return a pull request number for $branch."
    }
    $url = "$fixtureUrl/pull/$($pull.number)"
    if (-not (Test-ReleaseFixturePullRequest -PullRequest $pull -Lane $Lane) -or $pull.state -cne 'open' -or
        $pull.head.ref -cne $branch -or $pull.head.sha -cne $head -or $pull.base.sha -cne $main) {
        throw "The new fixture pull request does not match the selected base and case head: $url"
    }
    @{
        lane      = $Lane
        number    = $pull.number
        url       = $url
        caseId    = $CaseId
        candidate = $Candidate
        scenario  = $Scenario
        event     = 'pull_request'
        activity  = $activity
        head      = $head
        label     = $label
    }
}

function Add-ReleaseFixtureLabel {
    <#
        .SYNOPSIS
        Add the case label after the fixture pull request opens.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Case
    )

    if ($Case.label -ceq '' -or -not $PSCmdlet.ShouldProcess($Case.url, "Add label '$($Case.label)'")) {
        return
    }
    $laneInfo = Get-ReleaseFixtureLane -Name ($Case['lane'] ?? 'Candidate')
    $body = @{ labels = @($Case.label) }
    $labelPath = "$($laneInfo.Api)/issues/$($Case.number)/labels"
    $labels = @(Invoke-ReleaseFixtureRequest -Method POST -Path $labelPath -TokenVariable $laneInfo.TokenVariable -Body $body)
    if ($labels.Count -eq 0 -or $Case.label -cnotin $labels.name) {
        throw "GitHub did not attach label '$($Case.label)' to $($Case.url)."
    }
}

function Get-MergedReleaseFixtureCase {
    <#
        .SYNOPSIS
        Recover the case identity and exact squash source from a merged fixture pull request.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*\z')]
        [string] $PullRequest,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate'
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $token = $laneInfo.TokenVariable
    $fixtureApi = $laneInfo.Api
    $fixtureUrl = $laneInfo.Url
    $pull = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls/$PullRequest" -TokenVariable $token
    $url = "$fixtureUrl/pull/$PullRequest"
    if ($pull.number -ne $PullRequest -or -not (Test-ReleaseFixturePullRequest -PullRequest $pull -Lane $Lane)) {
        throw "Not a same-repository fixture pull request opened by Shelly: $url"
    }
    if ($pull.state -cne 'closed' -or $pull.merged -isnot [bool] -or -not $pull.merged) {
        throw "The fixture pull request has not been merged: $url"
    }
    $caseRef = [regex]::Match($pull.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
    if (-not $caseRef.Success -or $pull.commits -ne 1 -or
        $pull.head.sha -cnotmatch $shaPattern -or $pull.merge_commit_sha -cnotmatch $shaPattern) {
        throw "The fixture pull request does not have the expected branch and single commit: $url"
    }
    $caseId = $caseRef.Groups[1].Value
    $head = $pull.head.sha
    $source = $pull.merge_commit_sha
    $path = "tests/cases/$caseId.json"
    $commit = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/commits/$source" -TokenVariable $token
    if ($commit.sha -cne $source -or $commit.parents.Count -ne 1 -or $commit.files.Count -ne 1 -or
        $commit.files[0].filename -cne $path -or $commit.files[0].status -cne 'added') {
        throw "Expected a squash commit at $source that only adds $path."
    }

    $original = Get-ReleaseFixtureJson -Path $path -Commit $head -Lane $Lane
    $merged = Get-ReleaseFixtureJson -Path $path -Commit $source -Lane $Lane
    if ($original.Count -ne 2 -or $merged.Count -ne 2 -or
        $original.candidate -isnot [string] -or $original.candidate -cnotmatch $shaPattern -or
        $original.scenario -isnot [string] -or $original.scenario -cnotin $scenarioLabels.Keys -or
        $merged.candidate -isnot [string] -or $merged.candidate -cne $original.candidate -or
        $merged.scenario -isnot [string] -or $merged.scenario -cne $original.scenario) {
        throw "The case payload at the merged source does not match the fixture pull request head: $url"
    }
    if ($original.scenario -ceq 'missing-decision') {
        throw "The missing-decision case must be closed without merging: $url"
    }
    $result = @{
        lane      = $Lane
        number    = $pull.number
        url       = $url
        caseId    = $caseId
        candidate = $original.candidate
        scenario  = $original.scenario
        event     = 'push'
        head      = $head
        source    = $source
        parent    = $commit.parents[0].sha
    }
    if ($Lane -ceq 'Legacy') {
        # The legacy workflow reports the closed pull request instead of a push.
        $result.event = 'pull_request'
        $result.activity = 'closed'
    }
    $result
}

function Find-ReleaseFixtureReport {
    <#
        .SYNOPSIS
        Select and validate the latest bot report bound to the exact fixture case.
    #>
    [OutputType([System.Collections.IDictionary])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Comments,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Case
    )

    $laneInfo = Get-ReleaseFixtureLane -Name ($Case['lane'] ?? 'Candidate')
    $reportPattern = '\A<!-- release-fixture-result -->[ \t]*\r?\n\s*```json[ \t]*\r?\n(?<json>[\s\S]+?)\r?\n```[ \t\r\n]*\z'
    $runPattern = "\A$([regex]::Escape($laneInfo.Url))/actions/runs/[1-9][0-9]*\z"
    # A push report and the legacy closed-pull-request report bind to the exact squash source and publish the stable tag.
    $closedPull = $Case.event -ceq 'pull_request' -and $Case['activity'] -ceq 'closed'
    $bindsSource = $Case.event -ceq 'push' -or $closedPull
    # The comments endpoint returns comments in ascending ID order.
    for ($index = $Comments.Count - 1; $index -ge 0; $index--) {
        $author = $Comments[$index]['user']
        $body = $Comments[$index]['body']
        if ($null -eq $author -or $author['id'] -ne 41898282 -or $author['login'] -cne 'github-actions[bot]' -or
            $author['type'] -cne 'Bot' -or $body -isnot [string] -or $body -cnotmatch $reportPattern) {
            continue
        }
        try {
            $report = ConvertFrom-Json -InputObject $Matches.json -AsHashtable -NoEnumerate -ErrorAction Stop
        } catch [System.ArgumentException] {
            continue
        }
        if ($report -isnot [System.Collections.IDictionary] -or $report['schema'] -isnot [long] -or $report['schema'] -ne 2) {
            continue
        }
        $sameCase = $true
        foreach ($field in 'caseId', 'candidate', 'scenario', 'event', 'head') {
            if ($report[$field] -isnot [string] -or $report[$field] -cne $Case[$field]) {
                $sameCase = $false
                break
            }
        }
        $activity = $report['activity']
        $source = $report['source']
        if (-not $sameCase -or
            ($Case.event -ceq 'pull_request' -and ($activity -isnot [string] -or $activity -cne $Case.activity)) -or
            ($bindsSource -and ($source -isnot [string] -or $source -cne $Case.source))) {
            continue
        }

        $run = $report['run']
        if ($run -isnot [string] -or $run -cnotmatch $runPattern) {
            throw "Fixture case $($Case.caseId) returned an invalid run URL."
        }
        if ($source -isnot [string] -or $source -cnotmatch $shaPattern -or
            $report['testedSource'] -isnot [string] -or $report['testedSource'] -cne $source) {
            throw "Fixture report testedSource must match source. See $run."
        }
        if ($report['verified'] -isnot [bool] -or -not $report['verified'] -or $report['oracle'] -isnot [string] -or
            $report['oracle'] -cne 'success') {
            throw "Fixture report must be verified and have a successful oracle. See $run."
        }
        $tag = $report['tag']
        $stableWrite = $bindsSource -and $Case.scenario -cin 'staged', 'one-step', 'configured-default'
        if ($stableWrite) {
            if ($tag -isnot [string] -or $tag -cnotmatch "\A$versionCore\z") {
                throw "Fixture $($Case.event) report must include the published stable tag. See $run."
            }
        } elseif (-not $report.Contains('tag') -or $null -ne $tag) {
            throw "A non-publishing fixture report must have a null tag. See $run."
        }
        $report
        return
    }
}

function Wait-ReleaseFixtureReport {
    <#
        .SYNOPSIS
        Wait up to ten minutes for a case report without querying the Actions run status.
    #>
    [OutputType([System.Collections.IDictionary])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Case
    )

    $laneInfo = Get-ReleaseFixtureLane -Name ($Case['lane'] ?? 'Candidate')
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    $limit = [TimeSpan]::FromMinutes(10)
    while ($elapsed.Elapsed -lt $limit) {
        $commentPath = "$($laneInfo.Api)/issues/$($Case.number)/comments"
        $comments = @(Invoke-ReleaseFixtureRequest -Path $commentPath -Paged -TokenVariable $laneInfo.TokenVariable)
        if ($elapsed.Elapsed -ge $limit) {
            break
        }
        $report = Find-ReleaseFixtureReport -Comments $comments -Case $Case
        if ($null -ne $report) {
            $report
            return
        }
        $delay = [Math]::Min(10000, ($limit - $elapsed.Elapsed).TotalMilliseconds)
        if ($delay -gt 0) {
            Start-Sleep -Milliseconds $delay
        }
    }
    throw "No matching $($Case.event) report for fixture case $($Case.caseId) within ten minutes. See $($Case.url)."
}

function Find-SingleReleaseFixtureReport {
    <#
        .SYNOPSIS
        Read the comments once and require the exact validated report for a case.
    #>
    [OutputType([System.Collections.IDictionary])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Case
    )

    $laneInfo = Get-ReleaseFixtureLane -Name ($Case['lane'] ?? 'Candidate')
    $comments = @(Invoke-ReleaseFixtureRequest -Path "$($laneInfo.Api)/issues/$($Case.number)/comments" -Paged -TokenVariable $laneInfo.TokenVariable)
    $report = Find-ReleaseFixtureReport -Comments $comments -Case $Case
    if ($null -eq $report) {
        throw "No matching $($Case.event) report exists yet for $($laneInfo.Name) fixture case $($Case.caseId). See $($Case.url)."
    }
    $report
}

function Start-ReleaseFixtureLegacyCase {
    <#
        .SYNOPSIS
        Open the baseline-first legacy pull request when the fixture has no releases and no tags and has the legacy workflow.

        .EXAMPLE
        Start-ReleaseFixtureLegacyCase -CaseId '123-1'
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*-[1-9][0-9]*\z')]
        [string] $CaseId
    )

    Assert-ReleaseFixtureRepository -Lane 'Legacy'
    $main = Get-ReleaseFixtureMain -RepositoryApi $fixtureApi
    Start-ReleaseFixtureCase -Scenario 'one-step' -Candidate $legacyBaseline -CaseId $CaseId -Lane 'Legacy' `
        -ExpectedMain $main -RequireEmptyInventory -RequiredPath $legacyWorkflowPath -Confirm:$false
}

function Get-ReleaseFixtureLegacyEvidence {
    <#
        .SYNOPSIS
        Validate the merged legacy pull request, its bot report, and its only release and tag.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*\z')]
        [string] $PullRequest,

        # Later release tags that must also exist, such as the candidate release.
        [Parameter()]
        [string[]] $AlsoTag = @(),

        [Parameter()]
        [switch] $AllowTargetMismatch
    )

    $case = Get-MergedReleaseFixtureCase -PullRequest $PullRequest -Lane 'Legacy'
    if ($case.scenario -cne 'one-step' -or $case.candidate -cne $legacyBaseline) {
        throw "The legacy case must use the one-step scenario with the pinned baseline $legacyBaseline. See $($case.url)."
    }
    $report = Find-SingleReleaseFixtureReport -Case $case
    if ($report.tag -cne 'v0.0.1') {
        throw "The legacy release on an empty fixture must be v0.0.1, not $($report.tag). See $($report.run)."
    }

    $headCommit = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/commits/$($case.head)"
    $parents = $headCommit['parents']
    if ($headCommit['sha'] -cne $case.head -or $parents -isnot [array] -or $parents.Count -ne 1 -or
        $parents[0]['sha'] -cnotmatch $shaPattern) {
        throw "The original legacy case head $($case.head) must have exactly one valid parent commit. See $($case.url)."
    }
    $originalBase = $parents[0]['sha']
    if ($case.parent -cne $originalBase) {
        throw "The legacy squash parent $($case.parent) does not match the original case base $originalBase. See $($case.url)."
    }

    $release = Assert-ReleaseFixtureStableRelease -Tag $report.tag -Source $case.source -Lane 'Legacy' -AlsoTag $AlsoTag `
        -AllowTargetMismatch:$AllowTargetMismatch
    @{ case = $case; report = $report; release = $release }
}

function Start-ReleaseFixturePairCandidate {
    <#
        .SYNOPSIS
        Open the candidate pull request on the verified legacy squash. The candidate case ID must differ from the legacy case ID.

        .EXAMPLE
        Start-ReleaseFixturePairCandidate -LegacyPullRequest '7' -Candidate ('a' * 40) -CaseId '124-1'
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*\z')]
        [string] $LegacyPullRequest,

        [Parameter(Mandatory)]
        [string] $Candidate,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*-[1-9][0-9]*\z')]
        [string] $CaseId
    )

    if ($Candidate -ceq $legacyBaseline) {
        throw 'The candidate SHA must differ from the published baseline, which routes to the legacy workflow.'
    }
    $legacy = Get-ReleaseFixtureLegacyEvidence -PullRequest $LegacyPullRequest
    if ($CaseId -ceq $legacy.case.caseId) {
        throw "The candidate case needs a different case ID than the legacy case $($legacy.case.caseId)."
    }
    Assert-ReleaseFixtureRepository -Lane 'Candidate'
    $main = Get-ReleaseFixtureMain -RepositoryApi $fixtureApi
    if ($main -cne $legacy.case.source) {
        throw "Fixture main at $main must still equal the legacy squash $($legacy.case.source)."
    }
    Start-ReleaseFixtureCase -Scenario 'one-step' -Candidate $Candidate -CaseId $CaseId -Lane 'Candidate' `
        -ExpectedMain $legacy.case.source -Confirm:$false
}

function Compare-ReleaseFixturePair {
    <#
        .SYNOPSIS
        Compare validated legacy and candidate evidence. Every comparison is returned, including mismatches.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Legacy,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Candidate
    )

    $legacyTag = [string] $Legacy.release.tag
    $expectedCandidateTag = ''
    if ($legacyTag -cmatch "\A$versionCore\z") {
        $expectedCandidateTag = "v$($Matches.major).$($Matches.minor).$(([bigint] $Matches.patch) + 1)"
    }
    $rows = @(
        @{
            check     = 'Case IDs differ'
            value     = $Candidate.case.caseId
            reference = $Legacy.case.caseId
            match     = $Legacy.case.caseId -cne $Candidate.case.caseId
        }
        @{
            check     = 'Candidate squash parent is the legacy squash'
            value     = $Candidate.case.parent
            reference = $Legacy.case.source
            match     = $Legacy.case.source -ceq $Candidate.case.parent
        }
        @{
            check     = 'Legacy tag is the first patch on an empty fixture'
            value     = $Legacy.release.tag
            reference = 'v0.0.1'
            match     = $Legacy.release.tag -ceq 'v0.0.1'
        }
        @{
            check     = 'Candidate tag is the legacy tag plus one patch'
            value     = $Candidate.release.tag
            reference = $expectedCandidateTag
            match     = $expectedCandidateTag -cne '' -and $Candidate.release.tag -ceq $expectedCandidateTag
        }
        @{
            check     = 'Legacy release target is its squash'
            value     = $Legacy.release.target
            reference = $Legacy.case.source
            match     = $Legacy.release.target -ceq $Legacy.case.source
        }
        @{
            check     = 'Candidate release target is its squash'
            value     = $Candidate.release.target
            reference = $Candidate.case.source
            match     = $Candidate.release.target -ceq $Candidate.case.source
        }
    )
    @{ rows = $rows; match = @($rows | Where-Object { -not $_.match }).Count -eq 0 }
}

function Get-ReleaseFixturePairEvidence {
    <#
        .SYNOPSIS
        Validate both lanes and compare their releases.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*\z')]
        [string] $LegacyPullRequest,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*\z')]
        [string] $CandidatePullRequest
    )

    $case = Get-MergedReleaseFixtureCase -PullRequest $CandidatePullRequest -Lane 'Candidate'
    if ($case.scenario -cne 'one-step') {
        throw "The candidate case must use the one-step scenario. See $($case.url)."
    }
    $report = Wait-ReleaseFixtureReport -Case $case
    $legacy = Get-ReleaseFixtureLegacyEvidence -PullRequest $LegacyPullRequest -AlsoTag $report.tag -AllowTargetMismatch
    $release = Assert-ReleaseFixtureStableRelease -Tag $report.tag -Source $case.source -Lane 'Candidate' `
        -AlsoTag $legacy.report.tag -AllowTargetMismatch
    $candidate = @{ case = $case; report = $report; release = $release }
    @{
        legacy     = $legacy
        candidate  = $candidate
        comparison = Compare-ReleaseFixturePair -Legacy $legacy -Candidate $candidate
    }
}

Export-ModuleMember -Function @(
    'Start-ReleaseFixtureLegacyCase'
    'Start-ReleaseFixturePairCandidate'
    'Get-ReleaseFixturePairEvidence'
    'Compare-ReleaseFixturePair'
    'Resolve-ReleaseFixtureCandidate'
    'Start-ReleaseFixtureCase'
    'Add-ReleaseFixtureLabel'
    'Get-MergedReleaseFixtureCase'
    'Find-ReleaseFixtureReport'
    'Wait-ReleaseFixtureReport'
)
