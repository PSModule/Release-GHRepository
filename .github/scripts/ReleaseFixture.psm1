#Requires -Version 7.4

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$producerRepo = 'PSModule/Release-GHRepository'
$fixtureRepo = 'PSModule/Release-GHRepository-Test'
$producerApi = "/repos/$producerRepo"
$fixtureApi = "/repos/$fixtureRepo"
$fixtureId = 1477027955
$fixtureUrl = "https://github.com/$fixtureRepo"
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
        [ValidateSet('GET', 'POST', 'PUT')]
        [string] $Method = 'GET',

        [Parameter()]
        [hashtable] $Body,

        [Parameter()]
        [switch] $Paged
    )

    $value = [Environment]::GetEnvironmentVariable('GH_TOKEN')
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw 'GH_TOKEN must be set for this step.'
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
        [string] $RepositoryApi
    )

    $ref = Invoke-ReleaseFixtureRequest -Path "$RepositoryApi/git/ref/heads/main"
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
        [string] $Commit
    )

    $file = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/contents/${Path}?ref=$Commit"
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

function Get-ReleaseFixtureBaseline {
    <#
        .SYNOPSIS
        Find the source commit of the greatest published stable fixture version.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param()

    $stablePattern = "\A$versionCore\z"
    $versions = foreach ($release in (Invoke-ReleaseFixtureRequest -Path "$fixtureApi/releases" -Paged)) {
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

    $ref = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/ref/tags/$($latest.Tag)"
    $target = $ref.object
    for ($depth = 0; $depth -lt 16 -and $target.type -ceq 'tag' -and $target.sha -cmatch $shaPattern; $depth++) {
        $tag = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/tags/$($target.sha)"
        $target = $tag.object
    }
    if ($target.type -cne 'commit' -or $target.sha -cnotmatch $shaPattern) {
        throw "Stable fixture tag $($latest.Tag) did not resolve to a commit."
    }
    $commit = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/commits/$($target.sha)"
    if ($commit.sha -cne $target.sha) {
        throw "GitHub did not return the commit at stable fixture tag $($latest.Tag)."
    }
    $commit.sha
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
        [System.Collections.IDictionary] $PullRequest
    )

    $base = $PullRequest.base
    $head = $PullRequest.head
    $author = $PullRequest.user
    $null -ne $base.repo -and $null -ne $head.repo -and $null -ne $author -and $base.ref -ceq 'main' -and
    $base.repo.id -eq $fixtureId -and $base.repo.full_name -ceq $fixtureRepo -and
    $head.repo.id -eq $fixtureId -and $head.repo.full_name -ceq $fixtureRepo -and
    $author.id -eq 314722336 -and $author.login -ceq 'psmodule-s-shelly[bot]' -and $author.type -ceq 'Bot'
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
        [string] $CaseId
    )

    if ($Scenario -cnotin $scenarioLabels.Keys -or $Candidate -cnotmatch $shaPattern) {
        throw 'Supply a defined fixture scenario and a lowercase candidate SHA.'
    }
    $repository = Invoke-ReleaseFixtureRequest -Path $fixtureApi
    if ($repository.id -ne $fixtureId -or $repository.full_name -cne $fixtureRepo -or $repository.default_branch -cne 'main') {
        throw 'The fixture repository identity or default branch does not match the driver.'
    }
    foreach ($open in (Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls?state=open" -Paged)) {
        if ($open.head.ref -clike 'release-fixture/*') {
            if (-not (Test-ReleaseFixturePullRequest -PullRequest $open)) {
                continue
            }
            throw "Fixture pull request #$($open.number) is already open. Finish or close it before starting another case."
        }
    }

    $main = Get-ReleaseFixtureMain -RepositoryApi $fixtureApi
    $contract = Get-ReleaseFixtureJson -Path 'tests/FixtureContract.json' -Commit $main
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

    $baseline = Get-ReleaseFixtureBaseline
    if ($Scenario -cin 'configured-default', 'missing-decision' -and $baseline -cne $main) {
        throw "Fixture main must match the published stable source before '$Scenario'. Publish an explicit patch case first."
    }
    if ($baseline -cne 'initial' -and $baseline -cne $main) {
        $comparison = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/compare/$baseline...$main"
        if ($comparison.status -cne 'ahead') {
            throw "Fixture main at $main does not descend from the published stable source at $baseline."
        }
    }
    $activity = 'opened'
    if ($label -cne '') {
        $encodedLabel = [uri]::EscapeDataString($label)
        $fixtureLabel = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/labels/$encodedLabel"
        if ($fixtureLabel.name -cne $label) {
            throw "Fixture label '$label' is not available."
        }
        $activity = 'labeled'
    }
    if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi) -cne $main) {
        throw 'Fixture main changed during setup. Start the case again.'
    }

    $branch = "release-fixture/$CaseId"
    if (-not $PSCmdlet.ShouldProcess("$fixtureRepo/$branch", 'Create a case branch, a commit, and a pull request')) {
        return
    }
    $null = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/git/refs" -Body @{
        ref = "refs/heads/$branch"
        sha = $main
    }
    $caseJson = ConvertTo-Json -InputObject @{ scenario = $Scenario; candidate = $Candidate } -Compress
    $created = Invoke-ReleaseFixtureRequest -Method PUT -Path "$fixtureApi/contents/tests/cases/$CaseId.json" -Body @{
        branch  = $branch
        message = "Add release fixture case $CaseId"
        content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$caseJson`n"))
    }
    $head = $created.commit.sha
    if ($head -cnotmatch $shaPattern -or $created.commit.parents.Count -ne 1 -or $created.commit.parents[0].sha -cne $main) {
        throw "The commit on $branch must have fixture main at $main as its only parent."
    }
    if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi) -cne $main) {
        throw "Fixture main changed before opening the pull request. The unmerged case branch is $branch."
    }
    $notes = @(
        "Synthetic fixture case $CaseId tests the '$Scenario' scenario with producer commit $Candidate."
        'This release also covers any fixture maintenance changes since the last stable release.'
        ''
        "<!-- release-range: $baseline...$main -->"
    ) -join "`n"
    $pull = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/pulls" -Body @{
        base  = 'main'
        head  = $branch
        title = "Test release fixture: $Scenario ($CaseId)"
        body  = $notes
    }
    if ($pull.number -notmatch '\A[1-9][0-9]*\z') {
        throw "GitHub did not return a pull request number for $branch."
    }
    $url = "$fixtureUrl/pull/$($pull.number)"
    if (-not (Test-ReleaseFixturePullRequest -PullRequest $pull) -or $pull.state -cne 'open' -or
        $pull.head.ref -cne $branch -or $pull.head.sha -cne $head -or $pull.base.sha -cne $main) {
        throw "The new fixture pull request does not match the selected base and case head: $url"
    }
    @{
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
    $body = @{ labels = @($Case.label) }
    $labels = @(Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/issues/$($Case.number)/labels" -Body $body)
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
        [string] $PullRequest
    )

    $pull = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls/$PullRequest"
    $url = "$fixtureUrl/pull/$PullRequest"
    if ($pull.number -ne $PullRequest -or -not (Test-ReleaseFixturePullRequest -PullRequest $pull)) {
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
    $commit = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/commits/$source"
    if ($commit.sha -cne $source -or $commit.parents.Count -ne 1 -or $commit.files.Count -ne 1 -or
        $commit.files[0].filename -cne $path -or $commit.files[0].status -cne 'added') {
        throw "Expected a squash commit at $source that only adds $path."
    }

    $original = Get-ReleaseFixtureJson -Path $path -Commit $head
    $merged = Get-ReleaseFixtureJson -Path $path -Commit $source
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
    @{
        number    = $pull.number
        url       = $url
        caseId    = $caseId
        candidate = $original.candidate
        scenario  = $original.scenario
        event     = 'push'
        head      = $head
        source    = $source
    }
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

    $reportPattern = '\A<!-- release-fixture-result -->[ \t]*\r?\n\s*```json[ \t]*\r?\n(?<json>[\s\S]+?)\r?\n```[ \t\r\n]*\z'
    $runPattern = "\A$([regex]::Escape($fixtureUrl))/actions/runs/[1-9][0-9]*\z"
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
            ($Case.event -ceq 'push' -and ($source -isnot [string] -or $source -cne $Case.source))) {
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
        $stableWrite = $Case.event -ceq 'push' -and $Case.scenario -cin 'staged', 'one-step', 'configured-default'
        if ($stableWrite) {
            if ($tag -isnot [string] -or $tag -cnotmatch "\A$versionCore\z") {
                throw "Fixture push report must include the published stable tag. See $run."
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

    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    $limit = [TimeSpan]::FromMinutes(10)
    while ($elapsed.Elapsed -lt $limit) {
        $comments = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/issues/$($Case.number)/comments" -Paged)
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

Export-ModuleMember -Function @(
    'Resolve-ReleaseFixtureCandidate'
    'Start-ReleaseFixtureCase'
    'Add-ReleaseFixtureLabel'
    'Get-MergedReleaseFixtureCase'
    'Find-ReleaseFixtureReport'
    'Wait-ReleaseFixtureReport'
)
