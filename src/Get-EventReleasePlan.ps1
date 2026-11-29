#Requires -Version 7.2

<#
    .SYNOPSIS
    Resolve the current release decision, version, and target.

    .DESCRIPTION
    Read the matching pull request and stable release baseline for Calculate
    and Publish. In Publish mode, check eligibility, an optional exact
    source-bound handoff, and existing tags before any write.

    .EXAMPLE
    .\Get-EventReleasePlan.ps1 -Settings $releaseSettings

    Return the plan for the current GitHub Actions event.

    .INPUTS
    None

    You can't pipe objects to Get-EventReleasePlan.ps1.

    .OUTPUTS
    System.Management.Automation.PSCustomObject

    The release plan and exact pull request snapshot used for the decision.
#>
[OutputType([PSCustomObject])]
[CmdletBinding()]
param(
    # The validated release settings from the action's startup step.
    [Parameter(Mandatory)]
    [ValidateNotNull()]
    [PSCustomObject] $Settings,

    # The event read by Publish. Calculate reads it from the runner by default.
    [Parameter()]
    [PSCustomObject] $GitHubEvent,

    # The unchanged Calculate fingerprint to verify before publication.
    [Parameter()]
    [string] $PlanFingerprint,

    # The original UTC instant for an exact date-dependent version.
    [Parameter()]
    [datetime] $CalculationTime
)

$ErrorActionPreference = 'Stop'

function Test-ReleasePullRequest {
    <#
        .SYNOPSIS
        Test whether a pull request matches the exact calculation context.

        .DESCRIPTION
        For a stable calculation, require the exact merged commit and base
        branch. For a prerelease, require an open pull request with the exact head.

        .EXAMPLE
        Test-ReleasePullRequest -PullRequest $pullRequest -Context $context

        Return true only if the pull request matches the event.

        .INPUTS
        None

        You can't pipe objects to Test-ReleasePullRequest.

        .OUTPUTS
        System.Boolean

        Whether the pull request matches the event.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        # A pull request returned from the target repository.
        [Parameter(Mandatory)]
        [PSCustomObject] $PullRequest,

        # The target repository, refs, and exact commit from the event.
        [Parameter(Mandatory)]
        [PSCustomObject] $Context,

        # Require a closed pull request when checking cleanup.
        [Parameter()]
        [switch] $Closed
    )

    if ($PullRequest.base.repo.full_name -ine $Context.TargetRepository -or
        [string]::IsNullOrWhiteSpace($PullRequest.base.ref) -or
        ($Context.BaseRef -and $PullRequest.base.ref -cne $Context.BaseRef)) {
        return $false
    }
    if ($Context.Stable) {
        return ($PullRequest.state -ceq 'closed' -and $PullRequest.merged_at -and
            $PullRequest.merge_commit_sha -ieq $Context.CommitSha)
    }
    $headMatches = $PullRequest.head.ref -ceq $Context.HeadRef -and $PullRequest.head.sha -ieq $Context.CommitSha
    $state = if ($Closed) { 'closed' } else { 'open' }
    $PullRequest.state -ceq $state -and $PullRequest.head.repo.full_name -ieq $Context.SourceRepository -and $headMatches
}

function Get-ReleaseRangeEvidence {
    <#
        .SYNOPSIS
        Validate the bump and reviewed notes for preceding unreleased changes.
    #>
    [OutputType([PSCustomObject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $PrecedingCommits,

        [Parameter(Mandatory)]
        [PSCustomObject] $Context,

        [Parameter(Mandatory)]
        [PSCustomObject] $PullRequest,

        [Parameter(Mandatory)]
        [PSCustomObject] $Decision,

        [Parameter(Mandatory)]
        [string] $Hostname,

        [Parameter()]
        [string] $BaselineSha
    )

    if ($PrecedingCommits.Count -eq 0) {
        return
    }
    $lowerBound = if ($BaselineSha) { $BaselineSha } else { 'initial' }
    $marker = "<!-- release-range: $lowerBound...$($PrecedingCommits[0]) -->"
    if ($marker -cnotin ($PullRequest.body -split '\r?\n' | ForEach-Object { $_.Trim() })) {
        throw "Release notes must include reviewed coverage of the unreleased changes. Add [$marker] on its own line in the PR coverage evidence."
    }

    $rank = @{ None = 0; Patch = 1; Minor = 2; Major = 3 }
    $hasUnknownChange = $false
    $rangeContext = [PSCustomObject]@{
        Stable           = $true
        BaseRef          = $Context.BaseRef
        TargetRepository = $Context.TargetRepository
        CommitSha        = ''
    }
    $pending = foreach ($sha in $PrecedingCommits) {
        $rangeContext.CommitSha = $sha
        $project = $Context.TargetRepository
        $pulls = @(Get-ReleaseGitHubList -Hostname $Hostname -Endpoint "repos/$project/commits/$sha/pulls" `
                -Resource "pull requests associated with [$sha]")
        $matching = @($pulls | Where-Object { Test-ReleasePullRequest -PullRequest $_ -Context $rangeContext })
        if ($matching.Count -gt 1) {
            throw "More than one merged pull request matches unreleased source [$sha]."
        }
        $prior = $matching[0]
        if ($prior -and ($prior.number -le 0 -or $prior.labels -isnot [array])) {
            throw "GitHub returned an invalid pull request for unreleased source [$sha]."
        }
        $bump = 'None'
        $labels = @($prior.labels.name)
        if ($labels -ccontains 'release:skip' -or
            $labels -ccontains 'release:patch' -or $labels -ccontains 'release:minor' -or $labels -ccontains 'release:major') {
            $bump = (Resolve-ReleaseDecision -Labels $labels -DefaultBump 'none').Bump
        }
        if ($rank[$bump] -gt $rank[$Decision.Bump]) {
            throw "The aggregate bump [$($Decision.Bump)] cannot cover [$bump] from unreleased pull request #$($prior.number)."
        }
        if ($bump -ceq 'None') {
            $hasUnknownChange = $true
        }
        [PSCustomObject]@{ SourceSha = $sha; PullRequest = $prior.number; Bump = $bump }
    }
    if ($hasUnknownChange -and $Decision.DefaultBumpApplied) {
        throw 'Prior unreleased changes have no known bump. Review their complete impact and apply an explicit aggregate release label.'
    }
    $pending
}

$repository = [Environment]::GetEnvironmentVariable('GITHUB_REPOSITORY')
$eventName = [Environment]::GetEnvironmentVariable('GITHUB_EVENT_NAME')
if ($null -eq $GitHubEvent) {
    $eventPath = [Environment]::GetEnvironmentVariable('GITHUB_EVENT_PATH')
    $GitHubEvent = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($eventPath))
}
$repositoryPattern = '\A[A-Za-z0-9][A-Za-z0-9-]*/(?!\.{1,2}\z)[A-Za-z0-9_.-]+\z'
if ($repository -cnotmatch $repositoryPattern -or $GitHubEvent.repository.full_name -ine $repository) {
    throw 'The event repository must match GITHUB_REPOSITORY.'
}
$server = $null
if (-not [uri]::TryCreate($env:GITHUB_SERVER_URL, [UriKind]::Absolute, [ref] $server) -or
    $server.Scheme -cne 'https' -or -not $server.Host) {
    throw 'GITHUB_SERVER_URL must identify the GitHub host.'
}
$publishing = $Settings.Mode -ceq 'publish'
$closedPullRequest = $GitHubEvent.action -ceq 'closed' -or $GitHubEvent.pull_request.state -ceq 'closed'
$cleanupOnly = $publishing -and $eventName -ceq 'pull_request' -and $closedPullRequest
if ($cleanupOnly -and $PlanFingerprint) {
    throw 'ReleasePlan was supplied, but a closed pull request is not eligible for publication.'
}
$readParameters = @{ Hostname = $server.Host }
$shaPattern = '\A[0-9a-fA-F]{40}\z'
$context = [PSCustomObject]@{
    SourceRepository = $repository
    TargetRepository = $repository
    BaseRef          = ''
    HeadRef          = ''
    CommitSha        = ''
    Stable           = $false
}
$number = 0

switch -CaseSensitive ($eventName) {
    'pull_request' {
        if ($Settings.PullRequest) {
            throw 'PullRequest can only select a pull request for a branch push.'
        }
        $eventPullRequest = $GitHubEvent.pull_request
        $context.SourceRepository = [string] $eventPullRequest.head.repo.full_name
        $context.BaseRef = [string] $eventPullRequest.base.ref
        $context.HeadRef = [string] $eventPullRequest.head.ref
        $context.CommitSha = [string] $eventPullRequest.head.sha
        if (-not [int]::TryParse([string] $eventPullRequest.number, [ref] $number) -or $number -le 0 -or
            $eventPullRequest.base.repo.full_name -ine $repository -or -not $context.BaseRef -or
            $context.SourceRepository -cnotmatch $repositoryPattern -or -not $context.HeadRef -or
            $context.CommitSha -cnotmatch $shaPattern -or $context.CommitSha -ceq ('0' * 40)) {
            throw 'The pull request event must identify the target repository and the exact source repository, branch, and commit.'
        }
        if ($publishing -and -not $Settings.WhatIf -and $context.SourceRepository -ine $repository) {
            throw 'Publish cannot write for a fork pull request. Use Calculate for read-only validation.'
        }
    }
    'push' {
        $ref = [string] $GitHubEvent.ref
        $context.CommitSha = [string] $GitHubEvent.after
        if ($GitHubEvent.deleted -isnot [bool] -or $GitHubEvent.deleted -or $ref -cnotmatch '\Arefs/heads/\S+\z' -or
            $context.CommitSha -cnotmatch $shaPattern -or $context.CommitSha -ceq ('0' * 40)) {
            throw 'Release planning requires a branch push with a full commit SHA, not a tag push or a deleted branch.'
        }
        $context.HeadRef = $ref.Substring('refs/heads/'.Length)
        if ([string]::IsNullOrWhiteSpace($GitHubEvent.repository.default_branch) -or $GitHubEvent.repository.fork -isnot [bool]) {
            throw 'The push event must identify the default branch and whether the repository is a fork.'
        }
        if ($Settings.PullRequest) {
            $context.TargetRepository, $selectedNumber = $Settings.PullRequest.Split('#', 2)
            $number = [int] $selectedNumber
            if ($publishing -and $context.TargetRepository -ine $repository) {
                throw 'Publish must run in the target repository. Use Calculate for a pull request selection from a fork.'
            }
        } elseif ($GitHubEvent.repository.fork) {
            if ($publishing) {
                if ($PlanFingerprint) {
                    throw 'ReleasePlan was supplied, but a fork push is not eligible for publication to its upstream repository.'
                }
                return
            }
            throw 'For a fork push, set PullRequest to the target OWNER/REPO#NUMBER.'
        }

        $context.Stable = ($context.TargetRepository -ieq $repository -and
            $context.HeadRef -ceq $GitHubEvent.repository.default_branch)
        if ($context.Stable) {
            $context.BaseRef = $context.HeadRef
            if ($publishing) {
                $currentRepository = Invoke-ReleaseGitHubRead @readParameters -Endpoint "repos/$repository" -Resource "repository $repository"
                if ($currentRepository.full_name -ine $repository -or $currentRepository.default_branch -cne $context.BaseRef) {
                    throw "The push branch [$($context.BaseRef)] no longer matches the repository default branch."
                }
            }
        }
    }
    default { throw 'Calculate requires a pull_request or branch push event.' }
}

if ($number -eq 0) {
    $lookupOptions = @('--method', 'GET', '--paginate', '--slurp')
    if ($context.Stable) {
        $route = "repos/$repository/commits/$($context.CommitSha)/pulls"
        $resource = 'pull requests associated with the pushed commit'
    } else {
        $sourceOwner = $context.SourceRepository.Split('/')[0]
        $route = "repos/$repository/pulls"
        $resource = 'open pull requests for the pushed branch'
        $lookupOptions += @('-f', 'state=open', '-f', "head=${sourceOwner}:$($context.HeadRef)")
    }
    $pages = Invoke-ReleaseGitHubRead @readParameters -Endpoint $route -Resource $resource -ArgumentList $lookupOptions
    if ($pages -isnot [array] -or $pages.Count -eq 0) {
        throw "GitHub returned an invalid response for $resource."
    }
    $matchesByNumber = [Collections.Generic.HashSet[int]]::new()
    foreach ($page in $pages) {
        if ($page -isnot [array]) {
            throw "GitHub returned an invalid page for $resource."
        }
        foreach ($candidate in $page) {
            if ($candidate -isnot [PSCustomObject] -or [int] $candidate.number -le 0 -or
                $candidate.state -cnotin @('open', 'closed') -or -not $candidate.base.repo.full_name -or -not $candidate.base.ref) {
                throw "GitHub returned an invalid pull request for $resource."
            }
            if (Test-ReleasePullRequest -PullRequest $candidate -Context $context) {
                $null = $matchesByNumber.Add($candidate.number)
            }
        }
    }
    if ($matchesByNumber.Count -gt 1) {
        if ($context.Stable) {
            throw 'More than one merged pull request matches this push. Set PullRequest to select the correct one.'
        }
        throw 'More than one open pull request matches this push. Set PullRequest to select the correct one.'
    }
    if ($matchesByNumber.Count -eq 1) {
        $number = $matchesByNumber | Select-Object -First 1
    } elseif (-not $context.Stable) {
        if ($publishing) {
            if ($PlanFingerprint) {
                throw 'ReleasePlan was supplied, but no open pull request matches this push. The event is not eligible for publication.'
            }
            return
        }
        throw 'No open pull request matches the source repository, branch, and exact pushed SHA.'
    }
}

$targetRepository = $context.TargetRepository
$labels = @()
$pullRequest = $null
if ($number -gt 0) {
    $pullRequestParameters = @{
        Endpoint = "repos/$targetRepository/pulls/$number"
        Resource = "pull request $targetRepository#$number"
    }
    $pullRequest = Invoke-ReleaseGitHubRead @readParameters @pullRequestParameters
    if ($pullRequest -isnot [PSCustomObject] -or $pullRequest.number -ne $number -or
        -not (Test-ReleasePullRequest -PullRequest $pullRequest -Context $context -Closed:$cleanupOnly)) {
        throw "Pull request $targetRepository#$number no longer matches the event repository, state, branch, and exact commit."
    }
    $context.BaseRef = $pullRequest.base.ref
    if (-not $cleanupOnly) {
        if ($pullRequest.labels -isnot [array]) {
            throw "GitHub did not return the current labels for pull request $targetRepository#$number."
        }
        $labels = foreach ($label in $pullRequest.labels) {
            if ([string]::IsNullOrWhiteSpace($label.name)) {
                throw "GitHub returned an invalid label for pull request $targetRepository#$number."
            }
            $label.name
        }
    }
}

$series = $null
if ($pullRequest -and -not $context.Stable) {
    $branchName = $context.HeadRef -creplace '[^a-zA-Z0-9]'
    $series = if ($branchName) { "$branchName-pr$number" } else { "pr-$number" }
}
$historyParameters = $readParameters + @{ Repository = $targetRepository; VersionPrefix = [string] $Settings.VersionPrefix }
$intentParameters = $readParameters + @{ Repository = $targetRepository }
$history = $null
$reserved = $null
$intent = $null
$alreadyCovered = $false
if ($context.Stable -and $pullRequest) {
    $history = Get-ReleaseHistory @historyParameters
    $sameSource = @($history.Stable | Where-Object { $_.SourceSha -ieq $context.CommitSha })
    foreach ($record in $sameSource) {
        $previous = Get-ReleaseTagIntent @intentParameters -VersionRecord $record
        if ($previous) {
            if ($intent -or $previous.PullRequest -ne $number -or $previous.BaseRef -cne $context.BaseRef) {
                throw "Stable source [$($context.CommitSha)] has more than one or a conflicting release intent."
            }
            $intent = $previous
            $reserved = $record
        } elseif ($record.Complete) {
            $alreadyCovered = $true
        } else {
            throw "Stable release tag [$($record.Tag)] already reserves the pushed source without a recoverable intent."
        }
    }
    if ($intent -and $alreadyCovered) {
        throw "Stable source [$($context.CommitSha)] has conflicting published release records."
    }
    if ($intent -and -not $reserved.Complete -and $history.CompletedStable.Count -gt 0 -and
        $reserved.Version -le $history.CompletedStable[0].Version) {
        throw "Stable release [$($intent.Tag)] is incomplete but a later stable release exists. Review the release history before retrying."
    }
}

$decision = if ($intent) {
    [PSCustomObject]@{
        Bump               = $intent.Bump
        Prerelease         = $false
        Skip               = $false
        DefaultBumpApplied = $intent.DefaultBumpApplied
        BumpSource         = $intent.BumpSource
    }
} elseif ($alreadyCovered) {
    Write-Information 'The stable source already has a published release.' -InformationAction Continue
    [PSCustomObject]@{ Bump = 'None'; Prerelease = $false; Skip = $true; DefaultBumpApplied = $false; BumpSource = 'already-released' }
} elseif ($cleanupOnly -or ($context.Stable -and -not $pullRequest)) {
    if ($PlanFingerprint) {
        throw 'ReleasePlan cannot publish a stable release without an exact matching merged pull request.'
    }
    if (-not $cleanupOnly) {
        Write-Warning 'No merged pull request matches the pushed commit. No stable release will be published.'
    }
    [PSCustomObject]@{
        Bump               = 'None'
        Prerelease         = $false
        Skip               = $true
        DefaultBumpApplied = $false
        BumpSource         = if ($cleanupOnly) { 'pull-request-closed' } else { 'no-reviewed-pull-request' }
    }
} else {
    $decisionParameters = @{
        Labels            = $labels
        DefaultBump       = $Settings.DefaultBump
        DefaultBumpSource = $Settings.DefaultBumpSource
    }
    Resolve-ReleaseDecision @decisionParameters
}
Write-Information "Release bump source: [$($decision.BumpSource)]." -InformationAction Continue
$eligible = if ($publishing -and -not $context.Stable) {
    Test-PrereleaseCreation -ReleaseDecision $decision -PullRequestClosed:$cleanupOnly
} else {
    -not $decision.Skip
}
if ($PlanFingerprint -and -not $eligible -and -not $alreadyCovered) {
    if ($decision.Skip) {
        throw 'Do not supply ReleasePlan with release:skip.'
    }
    throw 'ReleasePlan cannot publish a prerelease without release:prerelease on the pull request.'
}

$seriesRecords = @()
$completedBaseline = $null
$pending = @()
if ($eligible) {
    if (-not $history) {
        $history = Get-ReleaseHistory @historyParameters
    }
    $completedBaseline = $history.CompletedStable[0]
    if (-not $context.Stable) {
        $seriesPattern = '\A{0}\.[1-9][0-9]*(?:\.|\z)' -f [regex]::Escape($series)
        $seriesRecords = @(
            $history.Versions | Where-Object {
                $_.Prefix -ceq $Settings.VersionPrefix -and $_.Version.PrereleaseLabel -cmatch $seriesPattern
            }
        )
        foreach ($record in $seriesRecords) {
            if ($record.SourceSha -ieq $context.CommitSha) {
                $previous = Get-ReleaseTagIntent @intentParameters -VersionRecord $record
                if ($previous -and $previous.PullRequest -eq $number -and $previous.BaseRef -ceq $context.BaseRef -and
                    $previous.Bump -ceq $decision.Bump) {
                    $intent = $previous
                    $reserved = $record
                    break
                }
            }
        }
    }

    $rangeSource = if ($context.Stable) {
        $context.CommitSha
    } elseif (-not $GitHubEvent.repository.fork -and $context.BaseRef -ceq $GitHubEvent.repository.default_branch) {
        if ($pullRequest.base.sha -cnotmatch $shaPattern) {
            throw 'GitHub did not return the exact pull request base SHA for stable coverage validation.'
        }
        $pullRequest.base.sha
    }

    if ($rangeSource -and -not $intent) {
        foreach ($record in ($history.Stable | Where-Object { -not $_.Complete })) {
            if (Get-ReleaseTagIntent @intentParameters -VersionRecord $record) {
                throw "Stable release [$($record.Tag)] is incomplete. Resume its original source before releasing later changes."
            }
        }
        $sourceRange = Get-ReleaseSourceRange @intentParameters -SourceSha $rangeSource -BaselineSha $completedBaseline.SourceSha
        if ($sourceRange.Covered -and $rangeSource -ine $completedBaseline.SourceSha) {
            if (-not $context.Stable) {
                throw 'The pull request base is older than the current published source. Recheck the pull request.'
            }
            Write-Warning 'A later stable release already covers this pushed commit.'
            $decision = [PSCustomObject]@{
                Bump               = 'None'
                Prerelease         = $false
                Skip               = $true
                DefaultBumpApplied = $false
                BumpSource         = 'already-released'
            }
            $eligible = $false
        } else {
            $preceding = if ($context.Stable) {
                $sourceRange.Commits | Select-Object -Skip 1
            } else {
                $sourceRange.Commits
            }
            $rangeParameters = @{
                PrecedingCommits = @($preceding | Where-Object { $_ })
                Context          = $context
                PullRequest      = $pullRequest
                Decision         = $decision
                BaselineSha      = $completedBaseline.SourceSha
            }
            $pending = @(Get-ReleaseRangeEvidence @readParameters @rangeParameters)
        }
    }
}

if ($eligible -and -not $intent) {
    $hasCalculationTime = $PSBoundParameters.ContainsKey('CalculationTime')
    $usesDate = -not $context.Stable -and $Settings.DatePrereleaseFormat
    if ($hasCalculationTime -and -not $usesDate) {
        throw 'CalculatedAt applies only to a date-dependent prerelease.'
    }
    if ($PlanFingerprint -and $usesDate -and -not $hasCalculationTime) {
        throw 'ReleasePlan is missing its calculation time. Pass the unchanged output from Calculate.'
    }
    $versionParameters = @{
        ReleaseDecision     = $decision
        Settings            = $Settings
        BaselineTag         = [string] $history.Stable[0].Version
        PrereleaseName      = $series
        ReservedPrereleases = $seriesRecords
    }
    if ($usesDate) {
        $versionParameters.CalculationTime = if ($hasCalculationTime) { $CalculationTime } else { Get-Date -AsUTC }
    }
    $versionPlan = Get-ReleaseVersionPlan @versionParameters
    $tag = $versionPlan.TagVersion.ToString()
    if ($history.Releases.ContainsKey($tag) -or $history.Tags.ContainsKey($tag)) {
        throw "Release tag [$tag] is already reserved by another release or tag."
    }

    $policy = [ordered]@{}
    foreach ($setting in ($Settings.PSObject.Properties | Sort-Object -Property Name)) {
        if ($setting.Name -cnotin @('Mode', 'WhatIf')) {
            $policy[$setting.Name] = $setting.Value
        }
    }
    $supportedLabels = (Get-ReleaseLabelDefinition).Name
    $snapshot = [ordered]@{
        Hostname       = $server.Host
        Repository     = $targetRepository
        EventName      = $eventName
        Source         = $context
        PullRequest    = $number
        Labels         = @($labels | Where-Object { $_ -cin $supportedLabels } | Sort-Object -CaseSensitive)
        Title          = $pullRequest.title
        Body           = $pullRequest.body
        Policy         = $policy
        BumpSource     = $decision.BumpSource
        Baseline       = $versionParameters.BaselineTag
        PublishedBase  = [ordered]@{
            Tag       = $completedBaseline.Tag
            ReleaseId = $completedBaseline.Release.id
            SourceSha = $completedBaseline.SourceSha
        }
        Pending        = $pending
        ReleaseVersion = $versionPlan.ReleaseVersion
        CalculatedAt   = $versionPlan.CalculatedAt
    }
    $json = ConvertTo-Json -InputObject $snapshot -Depth 10 -Compress
    $title = if ($Settings.UsePRTitleAsReleaseName) { [string] $pullRequest.title } else { $tag }
    $notes = if ($Settings.UsePRTitleAsNotesHeading) { "# $($pullRequest.title) (#$number)`n`n" } else { '' }
    if ($Settings.UsePRBodyAsReleaseNotes) {
        $notes += $pullRequest.body
    }
    $intent = [PSCustomObject]@{
        Repository         = $targetRepository
        SourceSha          = $context.CommitSha
        BaseRef            = $context.BaseRef
        PullRequest        = $number
        Prerelease         = -not $context.Stable
        Version            = $versionPlan.ReleaseVersion
        Tag                = $tag
        VersionPrefix      = [string] $Settings.VersionPrefix
        Fingerprint        = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json)))
        CalculationTicks   = if ($usesDate) { $versionParameters.CalculationTime.ToUniversalTime().Ticks } else { 0 }
        Bump               = $decision.Bump
        BumpSource         = $decision.BumpSource
        DefaultBumpApplied = $decision.DefaultBumpApplied
        VersionBase        = $versionParameters.BaselineTag
        PublishedBaseTag   = $completedBaseline.Tag
        PublishedBaseId    = $completedBaseline.Release.id
        PublishedBaseSha   = $completedBaseline.SourceSha
        PrecedingChanges   = $pending
        Title              = $title
        Notes              = $notes
        CreateMajorTag     = $Settings.CreateMajorTag
        CreateMinorTag     = $Settings.CreateMinorTag
        KeepOnePrerelease  = -not $Settings.IncrementalPrerelease
    }
}

$calculatedAt = $null
$releasePlan = if ($eligible) {
    $tag = $intent.Tag
    $PSNativeCommandUseErrorActionPreference = $false
    $null = git check-ref-format "refs/tags/$tag"
    if ($LASTEXITCODE -ne 0 -or $tag.StartsWith('-', [StringComparison]::Ordinal)) {
        throw "VersionPrefix produces an invalid release tag [$tag]."
    }
    if ($context.Stable) {
        $stableVersion = [semver] $intent.Version
        $aliasNames = @(
            if ($intent.CreateMajorTag) { "$($intent.VersionPrefix)$($stableVersion.Major)" }
            if ($intent.CreateMinorTag) { "$($intent.VersionPrefix)$($stableVersion.Major).$($stableVersion.Minor)" }
        )
        foreach ($alias in $aliasNames) {
            if ($history.Releases.ContainsKey($alias) -or (ConvertFrom-ReleaseTag -Tag $alias -VersionPrefix $intent.VersionPrefix)) {
                throw "Moving alias [$alias] overlaps an exact version tag namespace."
            }
        }
    }
    if ($intent.CalculationTicks) {
        $calculatedAt = [datetime]::new($intent.CalculationTicks, [DateTimeKind]::Utc).ToString('o', [cultureinfo]::InvariantCulture)
    }
    # Bind the handoff to this workflow without making the workflow run part of the durable identity.
    $handoff = "$eventName`n$env:GITHUB_RUN_ID`n$($intent.Fingerprint)"
    $fingerprint = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($handoff)))
    if ($PlanFingerprint -and ($fingerprint -cne $PlanFingerprint -or
            ($PSBoundParameters.ContainsKey('CalculationTime') -ne [bool] $calculatedAt) -or
            ($calculatedAt -and $CalculationTime.Ticks -ne $intent.CalculationTicks))) {
        throw 'ReleasePlan does not match the current source, settings, or release inputs. Run Calculate again.'
    }
    if ($reserved.Release.draft) {
        throw "Release tag [$tag] has a draft GitHub release. Resolve the draft before retrying."
    }
    if ($reserved.Complete) {
        Assert-ReleaseReceipt -Release $reserved.Release -Intent $intent
    }
    "$fingerprint|$calculatedAt"
}

$cleanup = @()
if (($cleanupOnly -and $Settings.AutoCleanup) -or ($publishing -and $eligible -and $intent.Prerelease -and $intent.KeepOnePrerelease)) {
    $records = Get-ReleaseGitHubList @readParameters -Endpoint "repos/$targetRepository/releases" -Resource "prereleases for $targetRepository"
    $prereleaseRecords = @($records | Where-Object { $_.prerelease -eq $true -and $_.draft -eq $false } |
            ForEach-Object { [PSCustomObject]@{ tagName = $_.tag_name; isPrerelease = $true } })
    $cleanup = @(Get-PrereleaseCleanupCandidate -Releases $prereleaseRecords -PrereleaseName $series -VersionPrefix $Settings.VersionPrefix |
            Where-Object { $_.tagName -cne $intent.Tag })
}

[PSCustomObject]@{
    Decision         = if ($eligible) { 'release' } elseif ($decision.Skip) { 'skip' }
    ReleaseVersion   = $intent.Version
    ReleasePlan      = $releasePlan
    CalculatedAt     = $calculatedAt
    ReleaseDecision  = $decision
    PullRequest      = $pullRequest
    Hostname         = $server.Host
    TargetRepository = $targetRepository
    Stable           = $context.Stable
    Intent           = $intent
    Reserved         = $reserved
    History          = $history
    Cleanup          = $cleanup
}
