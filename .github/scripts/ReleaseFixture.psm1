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
Set-Variable -Name historicalTag -Value 'v0.0.1' -Option ReadOnly
Set-Variable -Name historicalReleaseId -Value 469899766L -Option ReadOnly
Set-Variable -Name historicalCommit -Value '85c5a611586dfaba8d646de475db82468b952048' -Option ReadOnly
Set-Variable -Name runtimeBranch -Value 'release-fixture-runtime' -Option ReadOnly
Set-Variable -Name initBranch -Value 'release-fixture-init' -Option ReadOnly
# The producer repository owns the trusted fixture files. Fixture main must match this seed before the driver writes a case.
$seedRoot = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'fixtures', 'release-fixture', 'seed'
$casePathPattern = '\Atests/cases/[1-9][0-9]*-[1-9][0-9]*\.json\z'
$fixtureMetadata = @(
    '.claude/CLAUDE.md'
    '.gitattributes'
    '.github/CODEOWNERS'
    '.github/CONTRIBUTING.md'
    '.github/copilot-instructions.md'
    '.github/dependabot.yml'
    '.gitignore'
    'AGENTS.md'
    'LICENSE'
    'README.md'
)
$shaPattern = '\A[0-9a-f]{40}\z'
# The fixture's pull request workflows run as GitHub Actions. Each check name below must succeed once per pull request event.
$actionsAppId = 15368
$requiredChecks = 'Select the case and record the inventory', 'Test the exact commit'
$failedConclusions = 'failure', 'cancelled', 'timed_out', 'action_required', 'stale', 'startup_failure'
# Only this fixture workflow's suites count as pre-merge evidence.
$prWorkflowFile = 'Release-Test.yml'
$prWorkflowPath = ".github/workflows/$prWorkflowFile"
# The unauthenticated REST limit is 60 requests per hour for each IP. One process may use at most this many of them.
$anonymousLimit = 50
$script:anonymousRequests = 0
$versionCore = 'v(?<major>0|[1-9][0-9]*)\.(?<minor>0|[1-9][0-9]*)\.(?<patch>0|[1-9][0-9]*)'
$patchReleaseScenarios = 'staged', 'one-step', 'configured-default'
$scenarioLabels = @{
    preview              = 'release:patch'
    staged               = 'release:patch'
    'one-step'           = 'release:patch'
    'configured-default' = ''
    'missing-decision'   = ''
    skip                 = 'release:skip'
    'ci-failure'         = 'release:patch'
}
$legacyScenarioLabels = @{
    'legacy-patch'      = 'release:patch'
    'legacy-minor'      = 'release:minor'
    'legacy-major'      = 'release:major'
    'legacy-no-release' = 'NoRelease'
    'legacy-auto-on'    = ''
    'legacy-auto-off'   = ''
    'legacy-settings'   = ''
    'legacy-prerelease' = 'prerelease'
}
$legacyNoWriteScenarios = 'legacy-no-release', 'legacy-auto-off'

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
        [string] $Name = 'Candidate',

        [Parameter()]
        [switch] $Runtime
    )

    @{
        Name          = $Name
        Repository    = $fixtureRepo
        Id            = $fixtureId
        Api           = $fixtureApi
        Url           = $fixtureUrl
        TokenVariable = 'GH_TOKEN'
        BaseBranch    = $Runtime ? $runtimeBranch : 'main'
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
        [ValidateSet('GET', 'POST', 'PUT', 'PATCH', 'DELETE')]
        [string] $Method = 'GET',

        [Parameter()]
        [hashtable] $Body,

        [Parameter()]
        [switch] $Paged,

        # Send no credentials. Only GET for one public fixture commit's check runs and its Release-Test.yml runs is allowed.
        [Parameter()]
        [switch] $Anonymous
    )

    $delete = $Method -ieq 'DELETE'
    if ($delete) {
        $api = [regex]::Escape($fixtureApi)
        $tag = "$versionCore(?:-releasefixture[1-9][0-9]*\.1)?"
        if ($Anonymous -or $Paged -or $null -ne $Body -or $TokenVariable -cne 'GH_TOKEN' -or
            $Path -cnotmatch "\A$api/(?:releases/[1-9][0-9]*|git/refs/tags/$tag)\z" -or
            $Path -cin "$fixtureApi/releases/$historicalReleaseId", "$fixtureApi/git/refs/tags/$historicalTag") {
            throw "Refusing DELETE outside the removable fixture release and tag paths: $Path"
        }
    }

    $headers = @{
        Accept                 = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2026-03-10'
    }
    if ($Anonymous) {
        $api = [regex]::Escape($fixtureApi)
        $workflowFile = [regex]::Escape($prWorkflowFile)
        $checkRuns = "$api/commits/[0-9a-f]{40}/check-runs\?per_page=100"
        $workflowRuns = "$api/actions/workflows/$workflowFile/runs\?event=pull_request&head_sha=[0-9a-f]{40}&per_page=100"
        if ($Method -cne 'GET' -or $null -ne $Body -or $Path -cnotmatch "\A(?:$checkRuns|$workflowRuns)\z") {
            throw "An anonymous request may only read the check runs and $prWorkflowFile runs of one fixture commit: $Method $Path"
        }
        if ($script:anonymousRequests -ge $anonymousLimit) {
            throw "This job used its budget of $anonymousLimit unauthenticated requests. Run it again later."
        }
        $script:anonymousRequests++
    } else {
        $value = [Environment]::GetEnvironmentVariable($TokenVariable)
        if ([string]::IsNullOrWhiteSpace($value)) {
            throw "$TokenVariable must be set for this step."
        }
        $headers.Authorization = "Bearer $value"
    }

    $request = @{
        Method                   = $Method
        Headers                  = $headers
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
    $success = if ($delete) { 204 } else { 200, 201 }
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
        if ([int] $response.StatusCode -notin $success) {
            throw "GitHub API $Method $Path returned HTTP $($response.StatusCode)."
        }
        if ($delete) {
            return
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
        Read the exact commit at a repository's selected base ref.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $RepositoryApi,

        [Parameter()]
        [string] $TokenVariable = 'GH_TOKEN',

        [Parameter()]
        [ValidateSet('main', 'release-fixture-runtime', 'release-fixture-init')]
        [string] $Branch = 'main'
    )

    $ref = Invoke-ReleaseFixtureRequest -Path "$RepositoryApi/git/ref/heads/$Branch" -TokenVariable $TokenVariable
    if ($ref['ref'] -cne "refs/heads/$Branch" -or
        $ref['object']['type'] -cne 'commit' -or $ref['object']['sha'] -cnotmatch $shaPattern) {
        throw "No valid commit was returned for $RepositoryApi at $Branch."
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
        [string] $PullRequest = '',

        # The producer commit from the dispatch event, used only when no pull request is selected.
        [Parameter()]
        [string] $DispatchSha,

        # Refuse to select a newer head for a queued pull request test.
        [Parameter()]
        [string] $ExpectedHead
    )

    if ($PSBoundParameters.ContainsKey('ExpectedHead') -and ($PullRequest -ceq '' -or $ExpectedHead -cnotmatch $shaPattern)) {
        throw 'An expected head requires a producer pull request number and a full lowercase SHA.'
    }

    if ($PullRequest -ceq '') {
        if ($DispatchSha -cnotmatch $shaPattern) {
            throw 'Supply the exact dispatch commit SHA (40 lowercase hexadecimal characters) when no producer pull request is selected.'
        }
        $candidate = $DispatchSha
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
        if ($ExpectedHead -and $pull.head.sha -cne $ExpectedHead) {
            throw "Producer pull request #$PullRequest has head $($pull.head.sha), not the expected head $ExpectedHead."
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
        throw "Fixture tag $Tag did not resolve to a commit."
    }
    $commit = Invoke-ReleaseFixtureRequest -Path "$api/git/commits/$($target.sha)" -TokenVariable $token
    if ($commit.sha -cne $target.sha) {
        throw "GitHub did not return the commit at fixture tag $Tag."
    }
    $commit.sha
}

function Get-ReleaseFixtureBaseline {
    <#
        .SYNOPSIS
        Find the greatest stable fixture release source and calculate the next patch tag.
    #>
    [OutputType([hashtable])]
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
        return @{ source = 'initial'; nextPatchTag = 'v0.0.1' }
    }
    @{
        source       = Resolve-ReleaseFixtureTagCommit -Tag $latest.Tag -Lane $Lane
        nextPatchTag = "v$($latest.Major).$($latest.Minor).$($latest.Patch + 1)"
    }
}

function Test-ReleaseFixturePullRequest {
    <#
        .SYNOPSIS
        Check that Shelly opened a same-repository fixture pull request to the selected base branch.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $PullRequest,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate',

        [Parameter()]
        [switch] $Runtime
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane -Runtime:$Runtime
    $base = $PullRequest.base
    $head = $PullRequest.head
    $author = $PullRequest.user
    $null -ne $base.repo -and $null -ne $head.repo -and $null -ne $author -and $base.ref -ceq $laneInfo.BaseBranch -and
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
        [string] $Lane = 'Candidate',

        [Parameter()]
        [switch] $Runtime
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane -Runtime:$Runtime
    $repository = Invoke-ReleaseFixtureRequest -Path $laneInfo.Api -TokenVariable $laneInfo.TokenVariable
    if ($repository.id -ne $laneInfo.Id -or $repository.full_name -cne $laneInfo.Repository -or
        $repository.default_branch -cne $laneInfo.BaseBranch) {
        throw "The fixture repository identity or default branch does not match the driver. Expected $($laneInfo.BaseBranch)."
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

function Get-ReleaseFixtureSeed {
    <#
        .SYNOPSIS
        Read the versioned seed of the trusted fixture files. Return each path with its git blob SHA.
    #>
    [OutputType([System.Collections.Generic.Dictionary[string, string]])]
    [CmdletBinding()]
    param()

    if (-not (Test-Path -LiteralPath $seedRoot -PathType Container)) {
        throw "The fixture seed directory is missing: $seedRoot"
    }
    $seed = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($file in Get-ChildItem -LiteralPath $seedRoot -Recurse -File -Force) {
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $prefix = [Text.Encoding]::ASCII.GetBytes("blob $($bytes.Length)`0")
        $hash = [Security.Cryptography.SHA1]::HashData([byte[]] ($prefix + $bytes))
        $seed[[IO.Path]::GetRelativePath($seedRoot, $file.FullName).Replace('\', '/')] = [Convert]::ToHexString($hash).ToLowerInvariant()
    }
    if ($seed.Count -eq 0) {
        throw "The fixture seed has no files: $seedRoot"
    }
    $seed
}

function Assert-ReleaseFixtureSeed {
    <#
        .SYNOPSIS
        Require the fixture tree to match the producer seed, except for known metadata and synthetic JSON cases.

        .EXAMPLE
        Assert-ReleaseFixtureSeed -Main ('a' * 40)
    #>
    [OutputType([System.Collections.IDictionary])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $Main,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate',

        # The init snapshot must not contain any runtime case files.
        [Parameter()]
        [switch] $WithoutCases,

        # Return the verified Git tree for init preparation.
        [Parameter()]
        [switch] $PassThru
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $seed = Get-ReleaseFixtureSeed
    $tree = Invoke-ReleaseFixtureRequest -Path "$($laneInfo.Api)/git/trees/${Main}?recursive=1" -TokenVariable $laneInfo.TokenVariable
    if ($tree['truncated'] -ne $false) {
        throw "The file list of fixture main at $Main is incomplete, so the trusted files cannot be checked."
    }
    $actual = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($entry in $tree['tree']) {
        if ($entry['type'] -ceq 'tree') {
            continue
        }
        $path = $entry['path']
        if (-not $seed.ContainsKey($path) -and $entry['type'] -ceq 'blob' -and $entry['mode'] -ceq '100644' -and
            ($path -cin $fixtureMetadata -or (-not $WithoutCases -and $path -cmatch $casePathPattern))) {
            continue
        }
        $actual[$path] = $entry
    }
    $missing = @($seed.Keys | Where-Object { -not $actual.ContainsKey($_) } | Sort-Object)
    $unexpected = @($actual.Keys | Where-Object { -not $seed.ContainsKey($_) } | Sort-Object)
    $drifted = @($seed.Keys | Where-Object {
            $actual.ContainsKey($_) -and ($actual[$_]['sha'] -cne $seed[$_] -or $actual[$_]['mode'] -cne '100644')
        } | Sort-Object)
    if ($missing.Count -or $unexpected.Count -or $drifted.Count) {
        $problems = @()
        if ($missing.Count) { $problems += "missing: $($missing -join ', ')" }
        if ($drifted.Count) { $problems += "drifted: $($drifted -join ', ')" }
        if ($unexpected.Count) { $problems += "unexpected: $($unexpected -join ', ')" }
        throw "The trusted files of fixture main at $Main do not match the versioned seed ($($problems -join '; '))."
    }
    if ($PassThru) {
        $tree
    }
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
        [string[]] $RequiredPath = @(),

        [Parameter()]
        [switch] $Runtime
    )

    $isLegacyScenario = $Scenario -cin $legacyScenarioLabels.Keys
    if (($Scenario -cnotin $scenarioLabels.Keys -and -not $isLegacyScenario) -or $Candidate -cnotmatch $shaPattern) {
        throw 'Supply a defined fixture scenario and a lowercase candidate SHA.'
    }
    if ($isLegacyScenario -and ($Lane -cne 'Legacy' -or $Candidate -cne $legacyBaseline)) {
        throw "Scenario '$Scenario' requires the pinned legacy action $legacyBaseline."
    }
    if ($ExpectedMain -cne '' -and $ExpectedMain -cnotmatch $shaPattern) {
        throw 'Supply the expected fixture main as a lowercase SHA.'
    }
    if ($Runtime) {
        $null = Get-ReleaseFixtureRuntimeContext
        if ($ExpectedMain -ceq '') {
            throw 'A runtime case requires the verified predecessor SHA.'
        }
    }
    $laneInfo = Get-ReleaseFixtureLane -Name $Lane -Runtime:$Runtime
    $token = $laneInfo.TokenVariable
    $fixtureApi = $laneInfo.Api
    $fixtureRepo = $laneInfo.Repository
    $fixtureUrl = $laneInfo.Url
    $baseBranch = $laneInfo.BaseBranch
    Assert-ReleaseFixtureRepository -Lane $Lane -Runtime:$Runtime
    foreach ($open in (Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls?state=open" -Paged -TokenVariable $token)) {
        if ($open.head.ref -clike 'release-fixture/*') {
            if (-not (Test-ReleaseFixturePullRequest -PullRequest $open -Runtime:$Runtime)) {
                continue
            }
            throw "Fixture pull request #$($open.number) is already open. Finish or close it before starting another case."
        }
    }

    $main = Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -TokenVariable $token -Branch $baseBranch
    if ($ExpectedMain -cne '' -and $main -cne $ExpectedMain) {
        throw "Fixture main at $main must be the expected commit $ExpectedMain."
    }
    Assert-ReleaseFixtureSeed -Main $main -Lane $Lane
    foreach ($requiredFile in $RequiredPath) {
        $null = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/contents/${requiredFile}?ref=$main" -TokenVariable $token
    }
    if ($RequireEmptyInventory) {
        Assert-ReleaseFixtureEmptyInventory -Lane $Lane
    }
    $contract = Get-ReleaseFixtureJson -Path 'tests/FixtureContract.json' -Commit $main -Lane $Lane
    $section = $isLegacyScenario ? 'legacyScenarios' : 'scenarios'
    $labels = $isLegacyScenario ? $legacyScenarioLabels : $scenarioLabels
    $contractLabels = $contract[$section]
    if ($contract.schema -isnot [long] -or $contract.schema -ne 2 -or
        $contractLabels -isnot [System.Collections.IDictionary] -or $contractLabels.Count -ne $labels.Count) {
        throw "The fixture contract at $main must use schema 2 with the supported '$section' map."
    }
    foreach ($name in $labels.Keys) {
        if ($name -cnotin $contractLabels.Keys -or $contractLabels[$name] -isnot [string] -or
            $contractLabels[$name] -cne $labels[$name]) {
            throw "The label for scenario '$name' in the fixture contract at $main does not match the driver."
        }
    }
    $label = $contractLabels[$Scenario]

    $baseline = Get-ReleaseFixtureBaseline -Lane $Lane
    $baseSource = $baseline.source
    if ($isLegacyScenario -and $baseSource -ceq 'initial') {
        throw "Scenario '$Scenario' requires an existing stable release."
    }
    if ($Scenario -cin 'configured-default', 'missing-decision' -and $baseSource -cne $main) {
        throw "Fixture main must match the published stable source before '$Scenario'. Publish an explicit patch case first."
    }
    if ($baseSource -cne 'initial' -and $baseSource -cne $main) {
        $comparison = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/compare/$baseSource...$main" -TokenVariable $token
        if ($comparison.status -cne 'ahead') {
            throw "Fixture main at $main does not descend from the published stable source at $baseSource."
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
    if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -TokenVariable $token -Branch $baseBranch) -cne $main) {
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
    if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -TokenVariable $token -Branch $baseBranch) -cne $main) {
        throw "Fixture main changed before opening the pull request. The unmerged case branch is $branch."
    }
    $notes = @(
        "Synthetic fixture case $CaseId tests the '$Scenario' scenario with producer commit $Candidate."
        'This release also covers any fixture maintenance changes since the last stable release.'
        ''
        "<!-- release-range: $baseSource...$main -->"
    ) -join "`n"
    $pull = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/pulls" -TokenVariable $token -Body @{
        base  = $baseBranch
        head  = $branch
        title = "Test release fixture: $Scenario ($CaseId)"
        body  = $notes
    }
    if ($pull.number -notmatch '\A[1-9][0-9]*\z') {
        throw "GitHub did not return a pull request number for $branch."
    }
    $url = "$fixtureUrl/pull/$($pull.number)"
    if (-not (Test-ReleaseFixturePullRequest -PullRequest $pull -Lane $Lane -Runtime:$Runtime) -or $pull.state -cne 'open' -or
        $pull.head.ref -cne $branch -or $pull.head.sha -cne $head -or $pull.base.sha -cne $main) {
        throw "The new fixture pull request does not match the selected base and case head: $url"
    }
    @{
        lane         = $Lane
        number       = $pull.number
        url          = $url
        caseId       = $CaseId
        candidate    = $Candidate
        scenario     = $Scenario
        event        = 'pull_request'
        activity     = $activity
        head         = $head
        label        = $label
        nextPatchTag = $baseline.nextPatchTag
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
        [string] $Lane = 'Candidate',

        [Parameter()]
        [switch] $Runtime
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $token = $laneInfo.TokenVariable
    $fixtureApi = $laneInfo.Api
    $fixtureUrl = $laneInfo.Url
    $pull = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls/$PullRequest" -TokenVariable $token
    $url = "$fixtureUrl/pull/$PullRequest"
    if ($pull.number -ne $PullRequest -or -not (Test-ReleaseFixturePullRequest -PullRequest $pull -Lane $Lane -Runtime:$Runtime)) {
        throw "Not a same-repository fixture pull request opened by Shelly: $url"
    }
    if ($pull.state -cne 'closed' -or $pull.merged -isnot [bool] -or -not $pull.merged) {
        throw "The fixture pull request has not been merged: $url"
    }
    $caseRef = [regex]::Match($pull.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
    if (-not $caseRef.Success -or $pull.commits -ne 1 -or $pull.head.sha -cnotmatch $shaPattern) {
        throw "The fixture pull request does not have the expected branch and single commit: $url"
    }
    $caseId = $caseRef.Groups[1].Value
    $head = $pull.head.sha
    # REST 2026-03-10 removed merge_commit_sha from the pull request, but its merge event still identifies the commit.
    $mergeEvents = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/issues/$PullRequest/timeline" -Paged -TokenVariable $token |
            Where-Object { $_['event'] -ceq 'merged' })
    if ($mergeEvents.Count -ne 1 -or $mergeEvents[0]['commit_id'] -isnot [string] -or $mergeEvents[0]['commit_id'] -cnotmatch $shaPattern) {
        throw "The fixture pull request timeline does not identify one exact merge commit: $url"
    }
    $source = $mergeEvents[0]['commit_id']
    $path = "tests/cases/$caseId.json"
    $commit = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/commits/$source" -TokenVariable $token
    if ($commit.sha -cne $source -or $commit.parents.Count -ne 1 -or $commit.files.Count -ne 1 -or
        $commit.files[0].filename -cne $path -or $commit.files[0].status -cne 'added') {
        throw "Expected a squash commit at $source that only adds $path."
    }

    $original = Get-ReleaseFixtureJson -Path $path -Commit $head -Lane $Lane
    $merged = Get-ReleaseFixtureJson -Path $path -Commit $source -Lane $Lane
    $legacyScenario = $original['scenario'] -cin $legacyScenarioLabels.Keys
    if ($original.Count -ne 2 -or $merged.Count -ne 2 -or
        $original.candidate -isnot [string] -or $original.candidate -cnotmatch $shaPattern -or
        $original.scenario -isnot [string] -or ($original.scenario -cnotin $scenarioLabels.Keys -and -not $legacyScenario) -or
        ($legacyScenario -and ($Lane -cne 'Legacy' -or $original.candidate -cne $legacyBaseline)) -or
        $merged.candidate -isnot [string] -or $merged.candidate -cne $original.candidate -or
        $merged.scenario -isnot [string] -or $merged.scenario -cne $original.scenario) {
        throw "The case payload at the merged source does not match the fixture pull request head: $url"
    }
    if ($original.scenario -cin 'missing-decision', 'legacy-prerelease') {
        throw "The $($original.scenario) case must be closed without merging: $url"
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
    [OutputType([System.Collections.IDictionary], [hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Comments,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Case,

        # Include the original GitHub comment in retained cleanup evidence.
        [Parameter()]
        [switch] $IncludeComment
    )

    $laneInfo = Get-ReleaseFixtureLane -Name ($Case['lane'] ?? 'Candidate')
    $reportPattern = '\A<!-- release-fixture-result -->[ \t]*\r?\n\s*```json[ \t]*\r?\n(?<json>[\s\S]+?)\r?\n```[ \t\r\n]*\z'
    $runPattern = "\A$([regex]::Escape($laneInfo.Url))/actions/runs/[1-9][0-9]*\z"
    $legacyScenario = $laneInfo.Name -ceq 'Legacy' -and $Case.scenario -cin $legacyScenarioLabels.Keys
    $closedPull = $Case.event -ceq 'pull_request' -and $Case['activity'] -ceq 'closed'
    $labeledPull = $Case.event -ceq 'pull_request' -and $Case['activity'] -ceq 'labeled'
    $prerelease = $legacyScenario -and $Case.scenario -ceq 'legacy-prerelease' -and $labeledPull
    $bindsSource = $Case.event -ceq 'push' -or $closedPull -or $prerelease
    $legacyStableWrite = $legacyScenario -and $closedPull -and $Case.scenario -cnotin $legacyNoWriteScenarios
    $stableWrite = ($bindsSource -and $Case.scenario -cin $patchReleaseScenarios) -or $legacyStableWrite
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
        if ($legacyScenario) {
            $expectedOutcome = $Case.scenario -ceq 'legacy-auto-off' ? 'failure' : 'success'
            if ($report['publish'] -cne $expectedOutcome) {
                throw "Expected legacy action outcome '$expectedOutcome'. See $run."
            }
        }
        if ($stableWrite) {
            if ($tag -isnot [string] -or $tag -cnotmatch "\A$versionCore\z") {
                throw "Fixture $($Case.event) report must include the published stable tag. See $run."
            }
        } elseif ($prerelease) {
            $series = $Case.caseId.Replace('-', '')
            if ($tag -isnot [string] -or $tag -cnotmatch "\A$versionCore-releasefixture$series\.1\z") {
                throw "Expected the first legacy prerelease tag for case $($Case.caseId). See $run."
            }
        } elseif (-not $report.Contains('tag') -or $null -ne $tag) {
            throw "A non-publishing fixture report must have a null tag. See $run."
        }
        if ($IncludeComment) {
            return @{ report = $report; comment = $Comments[$index] }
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

function Get-ReleaseFixtureOpenCase {
    <#
        .SYNOPSIS
        Validate an open fixture pull request and bind it to one exact head commit.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*\z')]
        [string] $PullRequest,

        # The head commit the caller approved. Any other head is stale.
        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $ExpectedHead,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate',

        # Accept only a case intended to be closed without merging. Without it, refuse such cases.
        [Parameter()]
        [switch] $ForClose,

        [Parameter()]
        [switch] $Runtime
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane -Runtime:$Runtime
    $token = $laneInfo.TokenVariable
    $api = $laneInfo.Api
    $url = "$($laneInfo.Url)/pull/$PullRequest"
    $pull = Invoke-ReleaseFixtureRequest -Path "$api/pulls/$PullRequest" -TokenVariable $token
    if ($pull.number -ne $PullRequest -or -not (Test-ReleaseFixturePullRequest -PullRequest $pull -Lane $Lane -Runtime:$Runtime)) {
        throw "Not a same-repository fixture pull request opened by Shelly: $url"
    }
    if ($pull.state -cne 'open' -or $pull.merged -isnot [bool] -or $pull.merged) {
        throw "The fixture pull request is not open and unmerged: $url"
    }
    $caseRef = [regex]::Match($pull.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
    if (-not $caseRef.Success -or $pull.commits -ne 1 -or $pull.head.sha -cnotmatch $shaPattern -or
        $pull.base.sha -cnotmatch $shaPattern) {
        throw "The fixture pull request does not have the expected branch and single commit: $url"
    }
    if ($pull.head.sha -cne $ExpectedHead) {
        throw "The fixture pull request head $($pull.head.sha) is not the approved head $ExpectedHead. See $url"
    }
    $caseId = $caseRef.Groups[1].Value
    $head = $pull.head.sha
    $base = $pull.base.sha
    $main = Get-ReleaseFixtureMain -RepositoryApi $api -TokenVariable $token -Branch $laneInfo.BaseBranch
    if ($base -cne $main) {
        throw "The fixture pull request base $base is stale. Fixture main is $main. See $url"
    }

    $path = "tests/cases/$caseId.json"
    $commit = Invoke-ReleaseFixtureRequest -Path "$api/commits/$head" -TokenVariable $token
    if ($commit.sha -cne $head -or $commit.parents.Count -ne 1 -or $commit.parents[0].sha -cne $base -or
        $commit.files.Count -ne 1 -or $commit.files[0].filename -cne $path -or $commit.files[0].status -cne 'added') {
        throw "Expected a head commit at $head with parent $base that only adds $path."
    }
    $payload = Get-ReleaseFixtureJson -Path $path -Commit $head -Lane $Lane
    $legacyScenario = $payload['scenario'] -cin $legacyScenarioLabels.Keys
    if ($payload.Count -ne 2 -or $payload.candidate -isnot [string] -or $payload.candidate -cnotmatch $shaPattern -or
        $payload.scenario -isnot [string] -or ($payload.scenario -cnotin $scenarioLabels.Keys -and -not $legacyScenario) -or
        ($legacyScenario -and ($Lane -cne 'Legacy' -or $payload.candidate -cne $legacyBaseline))) {
        throw "The case payload at the fixture pull request head is not valid: $url"
    }
    $closeOnly = $payload.scenario -cin 'missing-decision', 'legacy-prerelease'
    if ($closeOnly -and -not $ForClose) {
        throw "The $($payload.scenario) case must be closed without merging: $url"
    }
    if (-not $closeOnly -and $ForClose) {
        throw "Only a missing-decision or legacy-prerelease case may be closed without merging: $url"
    }
    $label = $legacyScenario ? $legacyScenarioLabels[$payload.scenario] : $scenarioLabels[$payload.scenario]
    $labels = @($pull.labels | ForEach-Object { $_['name'] })
    if (($labels -join ' ') -cne $label) {
        throw "The fixture pull request labels must be exactly '$label' for the $($payload.scenario) scenario. See $url"
    }
    $activity = 'opened'
    if ($label -cne '') {
        $activity = 'labeled'
    }
    @{
        lane      = $Lane
        number    = $pull.number
        url       = $url
        caseId    = $caseId
        candidate = $payload.candidate
        scenario  = $payload.scenario
        event     = 'pull_request'
        activity  = $activity
        head      = $head
        base      = $base
        label     = $label
    }
}

function Wait-ReleaseFixtureCheck {
    <#
        .SYNOPSIS
        Wait for the exact head commit's fixture checks. Fail on a failed check or a timeout.

        .DESCRIPTION
        A labeled case has two pull request events, opened and labeled. Each event must finish every required check with success.
    #>
    [OutputType([void])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Case,

        [Parameter()]
        [double] $TimeoutSeconds = 600,

        [Parameter()]
        [double] $PollSeconds = 30,

        [Parameter()]
        [switch] $Runtime
    )

    $laneInfo = Get-ReleaseFixtureLane -Name ($Case['lane'] ?? 'Candidate')
    $expectedSuites = 1
    if ($Case.label -cne '') {
        $expectedSuites = 2
    }
    $branch = "release-fixture/$($Case.caseId)"
    $read = if ($Runtime) { @{ TokenVariable = 'RELEASE_FIXTURE_READ_TOKEN' } } else { @{ Anonymous = $true } }
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    $missing = @()
    do {
        # First find the completed Release-Test.yml runs of this exact pull request and head. Their suites are the only trusted suites.
        $runsPath = "$($laneInfo.Api)/actions/workflows/$prWorkflowFile/runs?event=pull_request&head_sha=$($Case.head)&per_page=100"
        $runsResponse = Invoke-ReleaseFixtureRequest -Path $runsPath @read
        $workflowRuns = $runsResponse['workflow_runs']
        if ($workflowRuns -isnot [array] -or $runsResponse['total_count'] -ne $workflowRuns.Count -or $workflowRuns.Count -gt 100) {
            throw "GitHub did not return a complete $prWorkflowFile run list for $($Case.head)."
        }
        $running = $false
        $trustedSuites = @()
        foreach ($workflowRun in $workflowRuns) {
            $numbers = @($workflowRun['pull_requests'] | ForEach-Object { $_['number'] })
            if ($workflowRun['path'] -cne $prWorkflowPath -or $workflowRun['event'] -cne 'pull_request' -or
                $workflowRun['head_sha'] -cne $Case.head -or $workflowRun['head_branch'] -cne $branch -or
                $workflowRun['repository']?['id'] -ne $laneInfo.Id -or $workflowRun['head_repository']?['id'] -ne $laneInfo.Id -or
                $Case.number -notin $numbers -or $null -eq $workflowRun['check_suite_id']) {
                throw "Workflow run $($workflowRun['id']) is not a $prWorkflowFile run for pull request #$($Case.number) at $($Case.head)."
            }
            if ($workflowRun['status'] -cne 'completed') {
                $running = $true
            } elseif ($workflowRun['conclusion'] -cne 'success') {
                throw "Fixture workflow run $($workflowRun['id']) concluded $($workflowRun['conclusion']). See $($workflowRun['html_url'])"
            } else {
                $trustedSuites += $workflowRun['check_suite_id']
            }
        }
        $missing = @()
        if ($trustedSuites.Count -lt $expectedSuites) {
            $missing = @("$($trustedSuites.Count) of $expectedSuites successful $prWorkflowFile runs")
        }
        if (-not $running -and $missing.Count -eq 0) {
            # Then require the named jobs inside those trusted suites.
            $checkPath = "$($laneInfo.Api)/commits/$($Case.head)/check-runs?per_page=100"
            $response = Invoke-ReleaseFixtureRequest -Path $checkPath @read
            $runs = $response['check_runs']
            if ($runs -isnot [array] -or $response['total_count'] -ne $runs.Count -or $runs.Count -gt 100) {
                throw "GitHub did not return a complete check run list for $($Case.head)."
            }
            $pending = $false
            foreach ($run in $runs) {
                if ($run['head_sha'] -cne $Case.head) {
                    throw "Fixture check '$($run['name'])' belongs to $($run['head_sha']), not the approved head $($Case.head)."
                }
                if ($run['status'] -cne 'completed') {
                    $pending = $true
                } elseif ($run['conclusion'] -cin $failedConclusions) {
                    throw "Fixture check '$($run['name'])' concluded $($run['conclusion']) for $($Case.head). See $($run['html_url'])"
                } elseif ($run['conclusion'] -cnotin 'success', 'skipped', 'neutral') {
                    throw "Fixture check '$($run['name'])' has an unexpected conclusion for $($Case.head)."
                }
            }
            # A suite counts only when it is a trusted suite and holds every required job with success.
            $complete = 0
            $bySuite = @($runs | Where-Object { $_['app']['id'] -eq $actionsAppId -and $_['check_suite']['id'] -in $trustedSuites } |
                    Group-Object { $_['check_suite']['id'] })
            foreach ($suite in $bySuite) {
                $passed = @($suite.Group | Where-Object { $_['conclusion'] -ceq 'success' } | ForEach-Object { $_['name'] })
                $absent = @($requiredChecks | Where-Object { $_ -cnotin $passed })
                if ($absent.Count -eq 0) {
                    $complete++
                } else {
                    $missing += "suite $($suite.Name) lacks $($absent -join ', ')"
                }
            }
            if ($complete -lt $expectedSuites) {
                $missing += "$complete of $expectedSuites complete suites"
            } else {
                $missing = @()
            }
            $running = $pending
        }
        if (-not $running -and $missing.Count -eq 0) {
            return
        }
        if ($elapsed.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
            Start-Sleep -Milliseconds ([int] (1000 * [Math]::Min($PollSeconds, [Math]::Max(0, $TimeoutSeconds - $elapsed.Elapsed.TotalSeconds))))
        }
    } while ($elapsed.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    $detail = 'checks are still running'
    if (-not $running -and $missing.Count -gt 0) {
        $detail = "required successful checks are missing: $($missing -join ', ')"
    }
    throw "Fixture checks for $($Case.head) did not pass in time: $detail. See $($Case.url)."
}

function Merge-ReleaseFixtureCase {
    <#
        .SYNOPSIS
        Squash merge an open fixture pull request after its exact head passes the fixture checks.

        .DESCRIPTION
        The merge request carries the approved head SHA, so GitHub refuses it if the head moved. The result must be one squash commit
        that adds only the case file and has the validated base as its only parent.
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*\z')]
        [string] $PullRequest,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $ExpectedHead,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate',

        [Parameter()]
        [double] $TimeoutSeconds = 600,

        [Parameter()]
        [double] $PollSeconds = 30,

        [Parameter()]
        [switch] $Runtime
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $case = Get-ReleaseFixtureOpenCase -PullRequest $PullRequest -ExpectedHead $ExpectedHead -Lane $Lane -Runtime:$Runtime
    # The head holds the trusted files that run after the merge. This covers a resumed case as well as a new one.
    Assert-ReleaseFixtureSeed -Main $ExpectedHead -Lane $Lane
    Wait-ReleaseFixtureCheck -Case $case -TimeoutSeconds $TimeoutSeconds -PollSeconds $PollSeconds -Runtime:$Runtime
    # Read the pull request again so a push or a main change during the wait stops the merge.
    $case = Get-ReleaseFixtureOpenCase -PullRequest $PullRequest -ExpectedHead $ExpectedHead -Lane $Lane -Runtime:$Runtime
    if (-not $PSCmdlet.ShouldProcess($case.url, "Squash merge head $ExpectedHead")) {
        return
    }
    $mergePath = "$($laneInfo.Api)/pulls/$PullRequest/merge"
    $result = Invoke-ReleaseFixtureRequest -Method PUT -Path $mergePath -TokenVariable $laneInfo.TokenVariable -Body @{
        sha          = $ExpectedHead
        merge_method = 'squash'
    }
    if ($result['merged'] -isnot [bool] -or -not $result['merged'] -or $result['sha'] -cnotmatch $shaPattern) {
        throw "GitHub did not merge the fixture pull request: $($case.url)"
    }
    $merged = Get-MergedReleaseFixtureCase -PullRequest $PullRequest -Lane $Lane -Runtime:$Runtime
    if ($merged.source -cne $result['sha'] -or $merged.head -cne $ExpectedHead -or $merged.parent -cne $case.base -or
        $merged.caseId -cne $case.caseId -or $merged.candidate -cne $case.candidate -or $merged.scenario -cne $case.scenario) {
        throw "The merged fixture pull request does not match the approved case, head, and base: $($case.url)"
    }
    $merged
}

function Close-ReleaseFixtureCase {
    <#
        .SYNOPSIS
        Close an open missing-decision or legacy-prerelease case without merging it.

        .DESCRIPTION
        Validate the same case, head, base, scope, and labels as a merge first. Then send one request that only sets the state to closed.
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*\z')]
        [string] $PullRequest,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $ExpectedHead,

        [Parameter()]
        [ValidateSet('Candidate', 'Legacy')]
        [string] $Lane = 'Candidate',

        [Parameter()]
        [switch] $Runtime
    )

    $laneInfo = Get-ReleaseFixtureLane -Name $Lane
    $case = Get-ReleaseFixtureOpenCase -PullRequest $PullRequest -ExpectedHead $ExpectedHead -Lane $Lane -ForClose -Runtime:$Runtime
    if ($Lane -ceq 'Legacy') {
        Assert-ReleaseFixtureSeed -Main $ExpectedHead -Lane $Lane
    }
    if (-not $PSCmdlet.ShouldProcess($case.url, 'Close without merging')) {
        return
    }
    $result = Invoke-ReleaseFixtureRequest -Method PATCH -Path "$($laneInfo.Api)/pulls/$PullRequest" -TokenVariable $laneInfo.TokenVariable -Body @{
        state = 'closed'
    }
    if ($result['state'] -cne 'closed' -or $result['merged'] -isnot [bool] -or $result['merged']) {
        throw "GitHub did not close the fixture pull request without a merge: $($case.url)"
    }
    $case
}

function Invoke-ReleaseFixtureRun {
    <#
        .SYNOPSIS
        Run one ordinary scenario: open the case, verify the open report, then merge it and verify the push report.

        .DESCRIPTION
        A missing-decision case has no merge. After the open report is verified, close only that validated pull request.
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string] $Scenario,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $Candidate,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*-[1-9][0-9]*\z')]
        [string] $CaseId,

        # Receives one progress line for each completed step.
        [Parameter()]
        [scriptblock] $Progress = {},

        [Parameter()]
        [double] $TimeoutSeconds = 600,

        [Parameter()]
        [double] $PollSeconds = 30,

        [Parameter()]
        [AllowEmptyString()]
        [string] $ExpectedMain = '',

        [Parameter()]
        [switch] $Runtime
    )

    if (-not $PSCmdlet.ShouldProcess("Fixture case $CaseId", "Run the $Scenario scenario")) {
        return
    }
    $start = @{ Scenario = $Scenario; Candidate = $Candidate; CaseId = $CaseId; ExpectedMain = $ExpectedMain; Runtime = $Runtime }
    $case = Start-ReleaseFixtureCase @start -Confirm:$false
    Add-ReleaseFixtureLabel -Case $case -Confirm:$false
    & $Progress "Opened fixture pull request [#$($case.number)]($($case.url)) at head $($case.head)."
    $openReport = Wait-ReleaseFixtureReport -Case $case
    $publishesPatch = $case.scenario -cin $patchReleaseScenarios
    $expectedPatchTag = $case.nextPatchTag
    if ($publishesPatch -and "v$($openReport.version)" -cne $expectedPatchTag) {
        throw "The fixture plan reported version '$($openReport.version)', not the expected patch $expectedPatchTag. See $($openReport.run)."
    }
    & $Progress "Verified open report [$($openReport.run)]($($openReport.run))."

    if ($case.scenario -ceq 'missing-decision') {
        $null = Close-ReleaseFixtureCase -PullRequest ([string] $case.number) -ExpectedHead $case.head -Runtime:$Runtime -Confirm:$false
        & $Progress "Closed pull request #$($case.number) without merging."
        return @{ case = $case; openReport = $openReport; merged = $null; pushReport = $null }
    }

    $merged = Merge-ReleaseFixtureCase -PullRequest ([string] $case.number) -ExpectedHead $case.head -Lane 'Candidate' `
        -TimeoutSeconds $TimeoutSeconds -PollSeconds $PollSeconds -Runtime:$Runtime -Confirm:$false
    & $Progress "Checks passed and squash merged pull request #$($case.number) as $($merged.source)."
    $pushReport = Wait-ReleaseFixtureReport -Case $merged
    if ($publishesPatch -and ($pushReport.tag -cne $expectedPatchTag -or "v$($pushReport.version)" -cne $expectedPatchTag)) {
        $actualPatch = "version '$($pushReport.version)' and tag '$($pushReport.tag)'"
        throw "The fixture push reported $actualPatch, not the expected patch $expectedPatchTag. See $($pushReport.run)."
    }
    & $Progress "Verified push report [$($pushReport.run)]($($pushReport.run))."
    @{ case = $case; openReport = $openReport; merged = $merged; pushReport = $pushReport }
}

function Invoke-ReleaseFixtureLegacy {
    <#
        .SYNOPSIS
        Finish the legacy lane alone: open or resume the legacy case, merge it after its checks pass, and verify v0.0.1.

        .DESCRIPTION
        This needs no candidate. Without LegacyPullRequest, open a new legacy case. With LegacyPullRequest and LegacyHead, resume that
        open legacy pull request after validating its exact head, base, payload, labels, and the empty release inventory. Never write
        to a resumed pull request before its checks pass.
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*-[1-9][0-9]*\z')]
        [string] $CaseId,

        [Parameter()]
        [AllowEmptyString()]
        [ValidatePattern('\A(?:[1-9][0-9]*)?\z')]
        [string] $LegacyPullRequest = '',

        [Parameter()]
        [AllowEmptyString()]
        [ValidatePattern('\A(?:[0-9a-f]{40})?\z')]
        [string] $LegacyHead = '',

        # Receives one progress line for each completed step.
        [Parameter()]
        [scriptblock] $Progress = {},

        [Parameter()]
        [double] $TimeoutSeconds = 600,

        [Parameter()]
        [double] $PollSeconds = 30
    )

    if (($LegacyPullRequest -ceq '') -ne ($LegacyHead -ceq '')) {
        throw 'Supply both the legacy pull request number and its exact head SHA to resume, or neither to start a new legacy case.'
    }
    if (-not $PSCmdlet.ShouldProcess('Fixture repository', 'Run the legacy lane')) {
        return
    }

    if ($LegacyPullRequest -ceq '') {
        $legacyOpen = Start-ReleaseFixtureLegacyCase -CaseId $CaseId -Confirm:$false
        Add-ReleaseFixtureLabel -Case $legacyOpen -Confirm:$false
        $LegacyPullRequest = [string] $legacyOpen.number
        $LegacyHead = $legacyOpen.head
        & $Progress "Opened legacy fixture pull request [#$LegacyPullRequest]($($legacyOpen.url)) at head $LegacyHead."
    } else {
        $legacyOpen = Get-ReleaseFixtureOpenCase -PullRequest $LegacyPullRequest -ExpectedHead $LegacyHead -Lane 'Legacy'
        if ($legacyOpen.scenario -cne 'one-step' -or $legacyOpen.candidate -cne $legacyBaseline) {
            throw "The legacy case must use the one-step scenario with the pinned baseline $legacyBaseline. See $($legacyOpen.url)."
        }
        Assert-ReleaseFixtureRepository -Lane 'Legacy'
        Assert-ReleaseFixtureEmptyInventory -Lane 'Legacy'
        foreach ($open in (Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls?state=open" -Paged)) {
            if ($open.head.ref -clike 'release-fixture/*' -and $open.number -ne $legacyOpen.number -and
                (Test-ReleaseFixturePullRequest -PullRequest $open)) {
                throw "Fixture pull request #$($open.number) is also open. Finish or close it before the pair runs."
            }
        }
        & $Progress "Resumed legacy fixture pull request [#$LegacyPullRequest]($($legacyOpen.url)) at head $LegacyHead."
    }

    $merged = Merge-ReleaseFixtureCase -PullRequest $LegacyPullRequest -ExpectedHead $LegacyHead -Lane 'Legacy' `
        -TimeoutSeconds $TimeoutSeconds -PollSeconds $PollSeconds -Confirm:$false
    & $Progress "Checks passed and squash merged legacy pull request #$LegacyPullRequest as $($merged.source)."
    $report = Wait-ReleaseFixtureReport -Case $merged
    $evidence = Get-ReleaseFixtureLegacyEvidence -PullRequest $LegacyPullRequest
    & $Progress "Verified legacy bot report [$($report.run)]($($report.run)) and tag $($report.tag)."
    $evidence
}

function Invoke-ReleaseFixtureLegacyScenario {
    <#
        .SYNOPSIS
        Run one documented legacy case outside the baseline-first pair.
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string] $Scenario,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*-[1-9][0-9]*\z')]
        [string] $CaseId,

        [Parameter()]
        [scriptblock] $Progress = {},

        [Parameter()]
        [double] $TimeoutSeconds = 600,

        [Parameter()]
        [double] $PollSeconds = 30,

        [Parameter()]
        [AllowEmptyString()]
        [string] $ExpectedMain = '',

        [Parameter()]
        [switch] $Runtime
    )

    if ($Scenario -cnotin $legacyScenarioLabels.Keys) {
        throw "Unknown legacy scenario '$Scenario'."
    }
    if (-not $PSCmdlet.ShouldProcess("Fixture case $CaseId", "Run legacy scenario $Scenario")) {
        return
    }

    $start = @{ Scenario = $Scenario; Candidate = $legacyBaseline; CaseId = $CaseId; ExpectedMain = $ExpectedMain; Runtime = $Runtime }
    $case = Start-ReleaseFixtureCase @start -Lane Legacy -Confirm:$false
    & $Progress "Opened legacy fixture pull request [#$($case.number)]($($case.url)) at head $($case.head)."
    Add-ReleaseFixtureLabel -Case $case -Confirm:$false
    $pull = [string] $case.number
    $wait = @{ TimeoutSeconds = $TimeoutSeconds; PollSeconds = $PollSeconds; Runtime = $Runtime }
    if ($Scenario -ceq 'legacy-prerelease') {
        $case = Get-ReleaseFixtureOpenCase -PullRequest $pull -ExpectedHead $case.head -Lane Legacy -ForClose -Runtime:$Runtime
        $case.source = $case.head
        Wait-ReleaseFixtureCheck -Case $case @wait
    } else {
        $case = Merge-ReleaseFixtureCase -PullRequest $pull -ExpectedHead $case.head -Lane Legacy @wait -Confirm:$false
        & $Progress "Checks passed and squash merged legacy fixture pull request #$pull as $($case.source)."
    }

    $report = Wait-ReleaseFixtureReport -Case $case
    if ($report.tag -and (Resolve-ReleaseFixtureTagCommit -Tag $report.tag -Lane Legacy) -cne $case.source) {
        throw "Legacy fixture tag $($report.tag) does not point to the exact tested commit $($case.source). See $($report.run)."
    }
    & $Progress "Verified legacy bot report [$($report.run)]($($report.run))."
    if ($Scenario -ceq 'legacy-prerelease') {
        $null = Close-ReleaseFixtureCase -PullRequest $pull -ExpectedHead $case.head -Lane Legacy -Runtime:$Runtime -Confirm:$false
        & $Progress "Closed prerelease pull request #$pull without merging. Kept the prerelease as evidence."
    }
    @{ case = $case; report = $report }
}

function Invoke-ReleaseFixturePair {
    <#
        .SYNOPSIS
        Run the whole baseline-first pair: legacy, then candidate, with fixture merges and bot report checks.

        .DESCRIPTION
        Without LegacyPullRequest, open a new legacy case. With LegacyPullRequest and LegacyHead, resume that open legacy pull request
        after validating its exact head, base, payload, labels, and the empty release inventory. Never write to a resumed pull request
        before its checks pass.
    #>
    [OutputType([hashtable])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $Candidate,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*-[1-9][0-9]*\z')]
        [string] $LegacyCaseId,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[1-9][0-9]*-[1-9][0-9]*\z')]
        [string] $CandidateCaseId,

        [Parameter()]
        [AllowEmptyString()]
        [ValidatePattern('\A(?:[1-9][0-9]*)?\z')]
        [string] $LegacyPullRequest = '',

        [Parameter()]
        [AllowEmptyString()]
        [ValidatePattern('\A(?:[0-9a-f]{40})?\z')]
        [string] $LegacyHead = '',

        # Receives one progress line for each completed step.
        [Parameter()]
        [scriptblock] $Progress = {},

        [Parameter()]
        [double] $TimeoutSeconds = 600,

        [Parameter()]
        [double] $PollSeconds = 30
    )

    if ($LegacyPullRequest -ceq '' -and $LegacyHead -cne '') {
        throw 'A legacy head SHA needs the legacy pull request number.'
    }
    if (-not $PSCmdlet.ShouldProcess('Fixture repository', 'Run the baseline-first pair')) {
        return
    }
    $wait = @{ TimeoutSeconds = $TimeoutSeconds; PollSeconds = $PollSeconds }

    if ($LegacyPullRequest -cne '' -and $LegacyHead -ceq '') {
        # The legacy pull request is already merged. Verify it exactly and continue without a second merge.
        $legacy = Get-ReleaseFixtureLegacyEvidence -PullRequest $LegacyPullRequest
        & $Progress "Continued from verified merged legacy pull request #$LegacyPullRequest ($($legacy.case.source)), tag $($legacy.report.tag)."
    } else {
        $legacyParameters = @{
            CaseId            = $LegacyCaseId
            LegacyPullRequest = $LegacyPullRequest
            LegacyHead        = $LegacyHead
            Progress          = $Progress
        }
        $legacy = Invoke-ReleaseFixtureLegacy @legacyParameters @wait -Confirm:$false
        $LegacyPullRequest = [string] $legacy.case.number
    }

    $candidateOpen = Start-ReleaseFixturePairCandidate -LegacyPullRequest $LegacyPullRequest -Candidate $Candidate `
        -CaseId $CandidateCaseId -Confirm:$false
    Add-ReleaseFixtureLabel -Case $candidateOpen -Confirm:$false
    $candidatePullRequest = [string] $candidateOpen.number
    & $Progress "Opened candidate fixture pull request [#$candidatePullRequest]($($candidateOpen.url)) at head $($candidateOpen.head)."
    $openReport = Wait-ReleaseFixtureReport -Case $candidateOpen
    & $Progress "Verified candidate open report [$($openReport.run)]($($openReport.run))."
    $null = Merge-ReleaseFixtureCase -PullRequest $candidatePullRequest -ExpectedHead $candidateOpen.head -Lane 'Candidate' @wait -Confirm:$false
    & $Progress "Checks passed and squash merged candidate pull request #$candidatePullRequest."

    Get-ReleaseFixturePairEvidence -LegacyPullRequest $LegacyPullRequest -CandidatePullRequest $candidatePullRequest
}

function Get-ReleaseFixtureCleanupCase {
    <#
        .SYNOPSIS
        Recover a closed case and verify the origin and completion of its report.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Entry,

        [Parameter()]
        [switch] $Runtime
    )

    $number = $Entry.pullRequest
    $lane = $Entry.candidate -ceq $legacyBaseline ? 'Legacy' : 'Candidate'
    $pull = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls/$number"
    if ($pull.number -ne $number -or $pull.state -cne 'closed' -or $pull.merged -isnot [bool] -or
        -not (Test-ReleaseFixturePullRequest -PullRequest $pull -Lane $lane -Runtime:$Runtime)) {
        throw "Expected a closed same-repository fixture pull request from Shelly: $fixtureUrl/pull/$number"
    }

    if ($pull.merged) {
        $case = Get-MergedReleaseFixtureCase -PullRequest $number -Lane $lane -Runtime:$Runtime
        if ($case.head -cne $pull.head.sha -or $case.parent -cnotmatch $shaPattern) {
            throw "The recovered squash or head changed for $($case.url)."
        }
        $trustedSource = $case.source
    } else {
        $ref = [regex]::Match($pull.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
        $head = $pull.head.sha
        if (-not $ref.Success -or $head -cnotmatch $shaPattern -or $pull.commits -ne 1) {
            throw "Expected one commit on a fixture case branch for pull request #$number."
        }
        $caseId = $ref.Groups[1].Value
        $path = "tests/cases/$caseId.json"
        $commit = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/commits/$head"
        if ($commit.sha -cne $head -or $commit.parents.Count -ne 1 -or $commit.parents[0].sha -cnotmatch $shaPattern -or
            $commit.files.Count -ne 1 -or $commit.files[0].filename -cne $path -or $commit.files[0].status -cne 'added') {
            throw "Expected $head to add only $path for fixture pull request #$number."
        }
        $payload = Get-ReleaseFixtureJson -Path $path -Commit $head -Lane $lane
        $scenario = 'missing-decision'
        $activity = 'opened'
        $label = ''
        if ($lane -ceq 'Legacy') {
            $scenario = 'legacy-prerelease'
            $activity = 'labeled'
            $label = 'prerelease'
        }
        $labels = @($pull.labels | ForEach-Object { $_['name'] })
        if ($payload.Count -ne 2 -or $payload['scenario'] -cne $scenario -or ($labels -join ' ') -cne $label) {
            throw "Fixture pull request #$number does not match the $scenario case that can close without merging."
        }
        $case = @{
            lane = $lane; number = $number; url = "$fixtureUrl/pull/$number"; caseId = $caseId; candidate = $payload['candidate']
            scenario = $scenario; event = 'pull_request'; activity = $activity; head = $head; source = $head
            parent = $commit.parents[0].sha
        }
        $trustedSource = $head
    }
    if ($case.candidate -isnot [string] -or $case.candidate -cne $Entry.candidate) {
        throw "The producer SHA for $($case.url) does not match the batch."
    }
    Assert-ReleaseFixtureSeed -Main $trustedSource -Lane $lane

    $comments = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/issues/$number/comments" -Paged)
    $evidence = Find-ReleaseFixtureReport -Comments $comments -Case $case -IncludeComment
    if ($null -eq $evidence -or $evidence.comment['id'] -notmatch '\A[1-9][0-9]*\z' -or
        $evidence.comment['issue_url'] -cne "https://api.github.com$fixtureApi/issues/$number" -or
        $evidence.report['attempt'] -cnotmatch '\A[1-9][0-9]*\z') {
        throw "No verified report with a run attempt was found on $($case.url)."
    }

    $report = $evidence.report
    $runId = $report.run.Substring($report.run.LastIndexOf('/') + 1)
    $run = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/actions/runs/$runId" -TokenVariable 'RELEASE_FIXTURE_READ_TOKEN'
    $workflowPath = $lane -ceq 'Legacy' ? $legacyWorkflowPath : $prWorkflowPath
    $runSha = $case.event -ceq 'push' ? $case.source : $case.head
    $runBranch = $case.event -ceq 'push' ? $pull.base.ref : $pull.head.ref
    if ($run['id'] -ne $runId -or $run['html_url'] -cne $report.run -or $run['run_attempt'] -ne $report.attempt -or
        $run['status'] -cne 'completed' -or $run['path'] -cne $workflowPath -or $run['event'] -cne $case.event -or
        $run['head_sha'] -cne $runSha -or $run['head_branch'] -cne $runBranch -or
        $run['repository']?['id'] -ne $fixtureId -or $run['head_repository']?['id'] -ne $fixtureId) {
        throw "The report does not match a completed fixture workflow run and attempt: $($report.run)"
    }
    if ($null -ne $report.tag) {
        if ($report.tag -ceq $historicalTag -or $null -eq $Entry.releaseId -or $run['conclusion'] -cne 'success' -or
            $report['ci'] -cne 'success' -or $report['publish'] -cne 'success' -or
            ($lane -ceq 'Candidate' -and $report.tag -cne "v$($report['version'])")) {
            throw "Expected a successful, removable publication and a recorded release ID for $($case.url)."
        }
    } elseif ($null -ne $Entry.releaseId) {
        throw "Fixture pull request #$number did not publish a release. Its batch release ID must be null."
    }

    @{
        case      = $case
        report    = $report
        comment   = $evidence.comment
        releaseId = $Entry.releaseId
        createdAt = $pull['created_at']
        closedAt  = $pull['closed_at']
    }
}

function Assert-NoOpenReleaseFixtureCase {
    <#
        .SYNOPSIS
        Require every fixture case pull request to be closed.
    #>
    [CmdletBinding()]
    param()

    $open = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls?state=open" -Paged |
            Where-Object { $_.head.ref -like 'release-fixture/*' })
    if ($open.Count -ne 0) {
        throw "Finish or close open fixture case pull requests before cleanup: $($open.number -join ', ')."
    }
}

function Assert-ReleaseFixtureCleanupIdle {
    <#
        .SYNOPSIS
        Refuse cleanup while a fixture case, producer writer, or fixture workflow can still change the inventory.
    #>
    [CmdletBinding()]
    param(
        # The workflow already holds the producer fixture lock. Only the fixture writes can be active.
        [Parameter()]
        [switch] $Runtime
    )

    Assert-NoOpenReleaseFixtureCase
    $caseRefs = "$fixtureApi/git/matching-refs/heads/release-fixture"
    if ($Runtime) {
        $caseRefs += '/'
    }
    foreach ($ref in (Invoke-ReleaseFixtureRequest -Path $caseRefs -Paged)) {
        $refName = [regex]::Match($ref.ref, '\Arefs/heads/(release-fixture/[1-9][0-9]*-[1-9][0-9]*)\z')
        if (-not $refName.Success -or $ref.object.type -cne 'commit' -or $ref.object.sha -cnotmatch $shaPattern) {
            throw "Unexpected fixture case ref: $($ref.ref)"
        }
        $branch = $refName.Groups[1].Value
        $head = [uri]::EscapeDataString("PSModule:$branch")
        $closed = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/pulls?state=closed&head=$head" -Paged | Where-Object {
                $sameHead = $_.state -ceq 'closed' -and $_.head.ref -ceq $branch -and $_.head.sha -ceq $ref.object.sha
                $historic = Test-ReleaseFixturePullRequest -PullRequest $_
                $runtimeCase = $Runtime -and (Test-ReleaseFixturePullRequest -PullRequest $_ -Runtime)
                $sameHead -and ($historic -or $runtimeCase)
            })
        if ($closed.Count -ne 1) {
            throw "Fixture case ref $($ref.ref) must match one closed pull request at its exact head."
        }
    }

    $paths = @("$fixtureApi/actions/runs")
    if (-not $Runtime) {
        $paths += @(
            "$producerApi/actions/workflows/Fixture-Test.yml/runs"
            "$producerApi/actions/workflows/Fixture-Pair-Test.yml/runs"
            "$producerApi/actions/workflows/Fixture-Candidate-Request.yml/runs"
        )
    }
    $active = Get-ActiveReleaseFixtureRun -Path $paths
    if ($active) {
        throw "Fixture cleanup cannot continue with active or queued workflow runs: $active"
    }
}

function Get-ActiveReleaseFixtureRun {
    <#
        .SYNOPSIS
        Return the first query with active workflow runs.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]] $Path
    )

    foreach ($runsPath in $Path) {
        foreach ($status in 'queued', 'in_progress', 'requested', 'waiting', 'pending') {
            $query = "${runsPath}?status=$status&per_page=1"
            $runs = Invoke-ReleaseFixtureRequest -Path $query -TokenVariable 'RELEASE_FIXTURE_READ_TOKEN'
            if ($runs['total_count'] -isnot [long] -or $runs['workflow_runs'] -isnot [array]) {
                throw "GitHub did not return a workflow run list for $query."
            }
            if ($runs.total_count -ne 0 -or $runs.workflow_runs.Count -ne 0) {
                $query
                return
            }
        }
    }
}

function Get-ReleaseFixtureCleanupRollout {
    <#
        .SYNOPSIS
        Require the separate exact producer PR 109 check before resetting the original legacy matrix.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]] $Cases
    )

    $legacyMatrix = @($Cases | Where-Object { $_.case.number -in (10..17) })
    if ($legacyMatrix.Count -eq 0) {
        return
    }
    if ($legacyMatrix.Count -ne 8 -or @($legacyMatrix | Where-Object { $_.case.lane -cne 'Legacy' }).Count -ne 0) {
        throw 'The first fixture reset requires verified evidence from all eight legacy matrix pull requests (10 through 17).'
    }
    $producerPull = Invoke-ReleaseFixtureRequest -Path "$producerApi/pulls/109" -TokenVariable 'RELEASE_FIXTURE_READ_TOKEN'
    $head = $producerPull['head']
    $base = $producerPull['base']
    if ($producerPull['number'] -ne 109 -or ${base}?['ref'] -cne 'main' -or
        ${base}?['repo']?['full_name'] -cne $producerRepo -or ${head}?['repo']?['full_name'] -cne $producerRepo -or
        $null -eq ${base}?['repo']?['id'] -or ${head}?['repo']?['id'] -ne $base['repo']['id'] -or
        ${head}?['sha'] -cnotmatch $shaPattern) {
        throw 'Could not verify the exact producer head of PSModule/Release-GHRepository#109.'
    }
    $lastStable = $legacyMatrix | Where-Object { $_.case.number -eq 16 }
    $version = [regex]::Match($lastStable.report.tag, "\A$versionCore\z")
    if (-not $version.Success) {
        throw 'The original legacy matrix must end with a verified stable publication from fixture pull request #16.'
    }
    $nextPatch = "v$($version.Groups['major'].Value).$($version.Groups['minor'].Value).$([bigint] $version.Groups['patch'].Value + 1)"
    $prereleaseClose = ($legacyMatrix | Where-Object { $_.case.number -eq 17 }).closedAt
    $candidate = @($Cases | Where-Object {
            $_.case.lane -ceq 'Candidate' -and $_.case.scenario -ceq 'one-step' -and $_.case.candidate -ceq $head.sha -and
            $_.case.parent -ceq $lastStable.case.source -and $_.report.tag -ceq $nextPatch -and
            $null -ne $_.createdAt -and $null -ne $prereleaseClose -and
            [datetimeoffset] $_.createdAt -gt [datetimeoffset] $prereleaseClose
        })
    if ($candidate.Count -ne 1) {
        throw 'Verify the exact candidate from PSModule/Release-GHRepository#109 on the legacy matrix inventory before the first reset.'
    }
    $producerRunId, $attempt = $candidate[0].case.caseId -split '-', 2
    $path = "$producerApi/actions/runs/$producerRunId"
    $run = Invoke-ReleaseFixtureRequest -Path $path -TokenVariable 'RELEASE_FIXTURE_READ_TOKEN'
    if ($run['id'] -ne $producerRunId -or $run['run_attempt'] -ne $attempt -or
        $run['repository']?['id'] -ne $base['repo']['id'] -or $run['head_branch'] -cne 'main' -or
        $run['path'] -cne '.github/workflows/Fixture-Test.yml' -or $run['event'] -cne 'workflow_dispatch' -or
        $run['status'] -cne 'completed' -or $run['conclusion'] -cne 'success') {
        throw "Verify the exact candidate from PSModule/Release-GHRepository#109 in a successful manual Fixture Test run: $path"
    }
    @{
        pullRequest = "https://github.com/$producerRepo/pull/109"
        candidate   = $head.sha
        producerRun = "https://github.com/$producerRepo/actions/runs/$producerRunId"
        fixtureRun  = $candidate[0].report.run
    }
}

function Get-ReleaseFixtureCleanupInventory {
    <#
        .SYNOPSIS
        Require the complete fixture release and tag inventory to match the allowlist and retained baseline.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Main,

        [Parameter(Mandatory)]
        [object[]] $Release,

        [Parameter(Mandatory)]
        [object[]] $Tag,

        # Releases that remain in the fixture are not subject to the deletion checks.
        [Parameter()]
        [string[]] $RetainedTags = @($historicalTag),

        [Parameter()]
        [switch] $Runtime
    )

    Assert-ReleaseFixtureRepository -Runtime:$Runtime
    $branch = $Runtime ? $runtimeBranch : 'main'
    if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -Branch $branch) -cne $Main) {
        throw "Fixture $branch must remain at the recorded commit $Main."
    }
    Assert-NoOpenReleaseFixtureCase
    $releases = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/releases" -Paged)
    $refs = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/matching-refs/tags" -Paged)
    if ($releases.Count -ne $Release.Count -or $refs.Count -ne $Tag.Count) {
        throw 'The fixture release or tag inventory has unexpected or missing entries.'
    }
    foreach ($item in $Release) {
        $match = @($releases | Where-Object { $_.id -eq $item.releaseId -and $_.tag_name -ceq $item.tag })
        if ($match.Count -ne 1 -or $match[0]['draft'] -isnot [bool] -or $match[0].draft -or
            $match[0]['prerelease'] -isnot [bool] -or $match[0].prerelease -ne $item.prerelease) {
            throw "Expected release $($item.releaseId) for $($item.tag) with its recorded release type."
        }
        if ($item.tag -cnotin $RetainedTags -and ($match[0]['immutable'] -isnot [bool] -or $match[0].immutable -or
                $match[0]['assets'] -isnot [array] -or $match[0].assets.Count -ne 0)) {
            throw "Release $($item.releaseId) is immutable, has assets, or returned incomplete release metadata."
        }
    }
    foreach ($item in $Tag) {
        $expectedRef = "refs/tags/$($item.tag)"
        $match = @($refs | Where-Object { $_.ref -ceq $expectedRef })
        if ($match.Count -ne 1 -or $match[0].object.type -cne 'commit' -or $match[0].object.sha -cne $item.commit) {
            throw "Expected $expectedRef to point directly to $($item.commit)."
        }
    }
    @{ releases = $releases; tags = $refs }
}

function Invoke-ReleaseFixtureCleanup {
    <#
        .SYNOPSIS
        Preview or remove the verified releases and tags of one batch in the static release fixture.

        .DESCRIPTION
        Read the exact case reports and verify the full inventory against the batch and the historical v0.0.1.
        Apply requires exclusive use of the fixture. It saves a new evidence file before the first DELETE.

        .EXAMPLE
        Invoke-ReleaseFixtureCleanup -BatchPath .\batch.json

        .EXAMPLE
        Invoke-ReleaseFixtureCleanup -BatchPath .\batch.json -Apply -EvidencePath .\cleanup-evidence.json
    #>
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        # A local JSON file with fixture main and the exact case PR numbers, producer SHAs, and release IDs.
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $BatchPath,

        # A new local file outside the fixture for the evidence saved before apply.
        [Parameter()]
        [string] $EvidencePath,

        # Delete the verified batch inventory instead of returning a read-only preview.
        [Parameter()]
        [switch] $Apply,

        # Use the hosted lifecycle's own batch and its dedicated runtime ref.
        [Parameter()]
        [switch] $Runtime,

        # The plan saved in the producer run's evidence artifact.
        [Parameter()]
        [string] $ReviewedPlanPath
    )

    if ($Apply -and [string]::IsNullOrWhiteSpace($EvidencePath)) {
        throw 'Apply requires a new local evidence file path.'
    }
    if ($Runtime -and $Apply -and [string]::IsNullOrWhiteSpace($ReviewedPlanPath)) {
        throw 'Runtime cleanup requires the retained evidence plan.'
    }
    $batch = Get-Content -LiteralPath $BatchPath -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
    if ($batch -isnot [System.Collections.IDictionary] -or
        $batch['main'] -isnot [string] -or $batch.main -cnotmatch $shaPattern -or
        $batch['cases'] -isnot [array] -or (-not $Runtime -and ($batch.Count -ne 2 -or $batch.cases.Count -eq 0))) {
        throw 'The batch must contain the exact fixture base SHA and a valid cases array.'
    }

    $pullNumbers = [System.Collections.Generic.HashSet[long]]::new()
    $releaseIds = [System.Collections.Generic.HashSet[long]]::new()
    foreach ($entry in $batch.cases) {
        if ($entry -isnot [System.Collections.IDictionary] -or $entry.Count -ne 3 -or
            $entry['pullRequest'] -isnot [long] -or $entry.pullRequest -le 0 -or -not $pullNumbers.Add($entry.pullRequest) -or
            $entry['candidate'] -isnot [string] -or $entry.candidate -cnotmatch $shaPattern -or -not $entry.Contains('releaseId')) {
            throw 'Each case must have a unique fixture PR, an exact producer SHA, and a unique nonhistorical release ID or null.'
        }
        $id = $entry.releaseId
        if ($null -ne $id -and ($id -isnot [long] -or $id -le 0 -or $id -eq $historicalReleaseId -or -not $releaseIds.Add($id))) {
            throw "The release ID for fixture pull request #$($entry.pullRequest) is invalid, protected, or duplicated."
        }
    }

    if ($Runtime) {
        Assert-ReleaseFixtureRuntimeBatch -Batch $batch
    }
    Assert-ReleaseFixtureRepository -Runtime:$Runtime
    $branch = $Runtime ? $runtimeBranch : 'main'
    if ((Get-ReleaseFixtureMain -RepositoryApi $fixtureApi -Branch $branch) -cne $batch.main) {
        throw "Fixture $branch does not match the recorded commit $($batch.main)."
    }
    Assert-ReleaseFixtureSeed -Main $batch.main
    Assert-ReleaseFixtureCleanupIdle -Runtime:$Runtime
    $cases = @(foreach ($entry in $batch.cases) {
            Get-ReleaseFixtureCleanupCase -Entry $entry -Runtime:$Runtime
        })
    $rollout = if ($Runtime) {
        Assert-ReleaseFixtureRuntimeSeries -Batch $batch -Cases $cases
    } else {
        Get-ReleaseFixtureCleanupRollout -Cases $cases
    }
    $baseline = @{ releaseId = $historicalReleaseId; tag = $historicalTag; commit = $historicalCommit; prerelease = $false }
    $retained = @($baseline)
    if ($Runtime) {
        $retained = (Get-ReleaseFixtureRuntimeBaseline -Name $batch.baseline).releases
    }
    $tagNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $remove = @(foreach ($item in $cases) {
            if ($null -ne $item.report.tag) {
                if ($item.report.tag -cin $retained.tag -or $item.releaseId -in $retained.releaseId) {
                    throw "The batch cannot remove retained release $($item.releaseId) or tag $($item.report.tag)."
                }
                if (-not $tagNames.Add($item.report.tag)) {
                    throw "More than one case reports tag $($item.report.tag)."
                }
                @{
                    releaseId  = $item.releaseId
                    tag        = $item.report.tag
                    commit     = $item.case.source
                    prerelease = $item.case.scenario -ceq 'legacy-prerelease'
                }
            }
        })
    $remainingReleases = $retained + $remove
    $remainingTags = $remainingReleases
    $inventoryCheck = @{
        Main = $batch.main; Release = $remainingReleases; Tag = $remainingTags; RetainedTags = $retained.tag; Runtime = $Runtime
    }
    $inventory = Get-ReleaseFixtureCleanupInventory @inventoryCheck
    $plan = [ordered]@{
        repository   = $fixtureRepo
        repositoryId = $fixtureId
        main         = $batch.main
        baseline     = if ($Runtime) { $retained } else { $baseline }
        cases        = $cases
        rollout      = $rollout
        remove       = $remove
        inventory    = $inventory
    }
    if ($Runtime -and $Apply) {
        $reviewed = Get-Content -LiteralPath $ReviewedPlanPath -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
        $actualId = @(Get-ReleaseFixtureEvidenceIdentity -Plan $plan)
        $retainedId = @(Get-ReleaseFixtureEvidenceIdentity -Plan $reviewed)
        if (-not [System.Linq.Enumerable]::SequenceEqual([string[]] $actualId, [string[]] $retainedId, [StringComparer]::Ordinal)) {
            throw 'The current cleanup evidence does not match the retained plan. No deletion was started.'
        }
    }
    if (-not $Apply -or $remove.Count -eq 0 -or
        -not $PSCmdlet.ShouldProcess($fixtureRepo, "Archive evidence and remove $($remove.Count) verified release/tag pairs")) {
        return $plan
    }

    $provider = $null
    $drive = $null
    $path = $PSCmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($EvidencePath, [ref] $provider, [ref] $drive)
    if ($provider.Name -cne 'FileSystem' -or [IO.File]::Exists($path) -or [IO.Directory]::Exists($path)) {
        throw "The evidence path must be a new local file. It already exists or is not a file system path: $EvidencePath"
    }
    $json = ConvertTo-Json -InputObject $plan -Depth 30
    $bytes = [Text.Encoding]::UTF8.GetBytes("$json`n")
    $file = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $file.Write($bytes, 0, $bytes.Length)
        $file.Flush($true)
    } finally {
        $file.Dispose()
    }
    Write-Verbose -Message "Saved fixture evidence to $path. A failed cleanup can leave a partial batch."

    if ($Runtime) {
        Assert-ReleaseFixtureRuntimeBatch -Batch $batch
    } else {
        $null = Get-ReleaseFixtureCleanupRollout -Cases $cases
    }
    foreach ($item in $remove) {
        Assert-ReleaseFixtureCleanupIdle -Runtime:$Runtime
        $null = Get-ReleaseFixtureCleanupInventory @inventoryCheck
        Invoke-ReleaseFixtureRequest -Path "$fixtureApi/releases/$($item.releaseId)" -Method DELETE
        $inventoryCheck.Release = @($inventoryCheck.Release | Where-Object { $_.releaseId -ne $item.releaseId })

        # GitHub does not offer a conditional ref DELETE. Recheck the exact ref and inventory before the call.
        Assert-ReleaseFixtureCleanupIdle -Runtime:$Runtime
        $null = Get-ReleaseFixtureCleanupInventory @inventoryCheck
        Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/refs/tags/$($item.tag)" -Method DELETE
        $inventoryCheck.Tag = @($inventoryCheck.Tag | Where-Object { $_.tag -cne $item.tag })
    }
    $null = Get-ReleaseFixtureCleanupInventory @inventoryCheck

    $plan['evidencePath'] = $path
    $plan
}

. (Join-Path -Path $PSScriptRoot -ChildPath 'ReleaseFixture.Lifecycle.ps1')

Export-ModuleMember -Function @(
    'Invoke-ReleaseFixtureLifecycle'
    'Invoke-ReleaseFixtureCleanup'
    'Get-ReleaseFixtureOpenCase'
    'Close-ReleaseFixtureCase'
    'Invoke-ReleaseFixtureRun'
    'Wait-ReleaseFixtureCheck'
    'Merge-ReleaseFixtureCase'
    'Invoke-ReleaseFixturePair'
    'Invoke-ReleaseFixtureLegacy'
    'Invoke-ReleaseFixtureLegacyScenario'
    'Get-ReleaseFixtureLegacyEvidence'
    'Start-ReleaseFixtureLegacyCase'
    'Start-ReleaseFixturePairCandidate'
    'Get-ReleaseFixturePairEvidence'
    'Compare-ReleaseFixturePair'
    'Resolve-ReleaseFixtureCandidate'
    'Start-ReleaseFixtureCase'
    'Assert-ReleaseFixtureSeed'
    'Add-ReleaseFixtureLabel'
    'Get-MergedReleaseFixtureCase'
    'Find-ReleaseFixtureReport'
    'Wait-ReleaseFixtureReport'
)
