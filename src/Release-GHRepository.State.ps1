$ErrorActionPreference = 'Stop'

function Invoke-ReleaseGitHubRead {
    <#
        .SYNOPSIS
        Read a GitHub resource without treating errors as absence.
    #>
    [OutputType([PSCustomObject], [array])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Endpoint,

        [Parameter(Mandatory)]
        [string] $Hostname,

        [Parameter(Mandatory)]
        [string] $Resource,

        [Parameter()]
        [string[]] $ArgumentList = @('--method', 'GET')
    )

    $PSNativeCommandUseErrorActionPreference = $false
    $json = gh api $Endpoint --hostname $Hostname @ArgumentList
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to read $Resource. gh exited with code [$LASTEXITCODE]."
    }
    $response = ConvertFrom-Json -InputObject ($json -join "`n") -NoEnumerate
    if ($null -eq $response) {
        throw "GitHub returned no response when reading $Resource."
    }
    , $response
}

function Get-ReleaseGitHubList {
    <#
        .SYNOPSIS
        Read all records of a paginated GitHub list.
    #>
    [OutputType([PSCustomObject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Endpoint,

        [Parameter(Mandatory)]
        [string] $Hostname,

        [Parameter(Mandatory)]
        [string] $Resource,

        [Parameter()]
        [string[]] $Query = @()
    )

    $listArguments = @('--method', 'GET', '--paginate', '--slurp', '-f', 'per_page=100') + $Query
    $pages = Invoke-ReleaseGitHubRead -Hostname $Hostname -Endpoint $Endpoint -Resource $Resource -ArgumentList $listArguments
    if ($pages -isnot [array] -or $pages.Count -eq 0) {
        throw "GitHub returned an invalid response for $Resource."
    }
    foreach ($page in $pages) {
        if ($page -isnot [array]) {
            throw "GitHub returned an invalid page for $Resource."
        }
        foreach ($record in $page) {
            if ($record -isnot [PSCustomObject]) {
                throw "GitHub returned an invalid record for $Resource."
            }
            $record
        }
    }
}

function ConvertFrom-ReleaseTag {
    <#
        .SYNOPSIS
        Determine whether a tag is a full SemVer in the current or a legacy tag namespace.
    #>
    [OutputType([PSCustomObject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Tag,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $VersionPrefix
    )

    # A configured prefix can contain version-like text. Try it before the standard namespaces.
    $legacyPrefix = [regex]::Match($Tag, '\A[A-Za-z]+(?=[0-9])').Value
    foreach ($prefix in @($VersionPrefix, $legacyPrefix, '')) {
        if ($Tag.StartsWith($prefix, [StringComparison]::Ordinal)) {
            $text = $Tag.Substring($prefix.Length)
            $version = $null
            if ([semver]::TryParse($text, [ref] $version) -and $version.ToString() -ceq $text) {
                return [PSCustomObject]@{ Version = $version; Prefix = $prefix }
            }
        }
    }
}

function Get-ReleaseHistory {
    <#
        .SYNOPSIS
        Join published GitHub releases to exact tags and retain reserved version coordinates.
    #>
    [OutputType([PSCustomObject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Repository,

        [Parameter(Mandatory)]
        [string] $Hostname,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $VersionPrefix
    )

    $releases = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $releaseList = Get-ReleaseGitHubList -Hostname $Hostname -Endpoint "repos/$Repository/releases" -Resource "release history for $Repository"
    foreach ($release in $releaseList) {
        if (-not $release.tag_name -or $release.prerelease -isnot [bool] -or $release.draft -isnot [bool] -or
            -not $releases.TryAdd($release.tag_name, $release)) {
            throw "GitHub returned an invalid or duplicate release record for $Repository."
        }
    }
    $tags = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $tagList = Get-ReleaseGitHubList -Hostname $Hostname -Endpoint "repos/$Repository/tags" -Resource "release tag inventory for $Repository"
    foreach ($tag in $tagList) {
        if (-not $tag.name -or $tag.commit.sha -cnotmatch '\A[0-9a-fA-F]{40}\z' -or -not $tags.TryAdd($tag.name, $tag)) {
            throw "GitHub returned an invalid or duplicate tag for $Repository."
        }
    }
    $versions = foreach ($tag in $tags.Values) {
        $parsed = ConvertFrom-ReleaseTag -Tag $tag.name -VersionPrefix $VersionPrefix
        if ($null -eq $parsed) {
            continue
        }
        $release = $releases[$tag.name]
        $isPrerelease = [bool] $parsed.Version.PrereleaseLabel
        if ($release -and -not $release.draft -and $release.prerelease -ne $isPrerelease) {
            throw "Release [$($tag.name)] has a prerelease flag that does not match the tag version."
        }
        [PSCustomObject]@{
            Tag        = $tag.name
            SourceSha  = $tag.commit.sha
            Version    = $parsed.Version
            Prefix     = $parsed.Prefix
            Prerelease = $isPrerelease
            Release    = $release
            Complete   = [bool] ($release -and -not $release.draft)
        }
    }
    foreach ($release in $releases.Values) {
        if (-not $release.draft -and -not $tags.ContainsKey($release.tag_name) -and
            (ConvertFrom-ReleaseTag -Tag $release.tag_name -VersionPrefix $VersionPrefix)) {
            throw "Published release [$($release.tag_name)] has no exact tag."
        }
    }
    $orderedVersions = @($versions | Sort-Object -CaseSensitive -Property @{ Expression = 'Version'; Descending = $true }, 'Tag')
    [PSCustomObject]@{
        Versions        = $orderedVersions
        Stable          = @($orderedVersions | Where-Object { -not $_.Prerelease })
        CompletedStable = @($orderedVersions | Where-Object { -not $_.Prerelease -and $_.Complete })
        Releases        = $releases
        Tags            = $tags
    }
}

function Get-ReleaseTagIntent {
    <#
        .SYNOPSIS
        Read a frozen release intent from its annotated exact tag.
    #>
    [OutputType([PSCustomObject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject] $VersionRecord,

        [Parameter(Mandatory)]
        [string] $Repository,

        [Parameter(Mandatory)]
        [string] $Hostname
    )

    $tag = $VersionRecord.Tag
    $encoded = [uri]::EscapeDataString($tag)
    $refs = Invoke-ReleaseGitHubRead -Hostname $Hostname -Endpoint "repos/$Repository/git/matching-refs/tags/$encoded" -Resource "release tag [$tag]"
    if ($refs -isnot [array]) {
        throw "GitHub returned an invalid response for release tag [$tag]."
    }
    $exact = @($refs | Where-Object { $_.ref -ceq "refs/tags/$tag" })
    if ($exact.Count -ne 1 -or $exact[0].object.sha -cnotmatch '\A[0-9a-fA-F]{40}\z') {
        throw "Release tag [$tag] has no verifiable target."
    }
    $object = $exact[0].object
    if ($object.type -ceq 'commit' -and $object.sha -ieq $VersionRecord.SourceSha) {
        return
    }
    if ($object.type -cne 'tag') {
        throw "Release tag [$tag] has no verifiable commit target."
    }
    $annotation = Invoke-ReleaseGitHubRead -Hostname $Hostname -Endpoint "repos/$Repository/git/tags/$($object.sha)" -Resource "annotation for [$tag]"
    if ($annotation.tag -cne $tag -or $annotation.object.type -cne 'commit' -or $annotation.object.sha -ine $VersionRecord.SourceSha) {
        throw "Release tag [$tag] has no verifiable annotated commit target."
    }
    $header = "Release-GHRepository intent v1`n"
    if ($annotation.message -isnot [string] -or -not $annotation.message.StartsWith($header, [StringComparison]::Ordinal)) {
        return
    }
    $intent = ConvertFrom-Json -InputObject $annotation.message.Substring($header.Length) -NoEnumerate
    if ($intent -isnot [PSCustomObject] -or $intent.Repository -ine $Repository -or $intent.SourceSha -ine $VersionRecord.SourceSha -or
        $intent.Tag -cne $tag -or $intent.Version -cne $VersionRecord.Version.ToString() -or
        $intent.VersionPrefix -isnot [string] -or $intent.Tag -cne "$($intent.VersionPrefix)$($intent.Version)" -or
        $intent.Prerelease -isnot [bool] -or $intent.Prerelease -ne $VersionRecord.Prerelease -or
        $intent.DefaultBumpApplied -isnot [bool] -or $intent.CreateMajorTag -isnot [bool] -or $intent.CreateMinorTag -isnot [bool] -or
        $intent.KeepOnePrerelease -isnot [bool] -or $intent.CalculationTicks -isnot [long] -or
        $intent.CalculationTicks -lt 0 -or $intent.CalculationTicks -gt [datetime]::MaxValue.Ticks -or
        $intent.Fingerprint -cnotmatch '\A[0-9A-F]{64}\z' -or $intent.PullRequest -le 0 -or
        $intent.Title -isnot [string] -or $intent.Notes -isnot [string] -or
        $intent.Bump -cnotin @('Major', 'Minor', 'Patch') -or -not $intent.BumpSource) {
        throw "Release tag [$tag] has an invalid release intent."
    }
    $intent
}

function Assert-ReleaseReceipt {
    <#
        .SYNOPSIS
        Require the published record to match the frozen release.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object] $Release,

        [Parameter(Mandatory)]
        [PSCustomObject] $Intent
    )

    if ($Release -isnot [PSCustomObject] -or $Release.tag_name -cne $Intent.Tag -or
        $Release.draft -isnot [bool] -or $Release.draft -or
        $Release.prerelease -isnot [bool] -or $Release.prerelease -ne $Intent.Prerelease -or
        $Release.name -cne $Intent.Title -or [string] $Release.body -cne $Intent.Notes) {
        throw "Published release [$($Intent.Tag)] does not match its frozen tag, mode, title, and notes."
    }
}

function Get-ReleaseSourceRange {
    <#
        .SYNOPSIS
        Return the first-parent changes from a published source to a fixed candidate.
    #>
    [OutputType([PSCustomObject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Repository,

        [Parameter(Mandatory)]
        [string] $Hostname,

        [Parameter(Mandatory)]
        [string] $SourceSha,

        [Parameter()]
        [string] $BaselineSha
    )

    if ($SourceSha -ieq $BaselineSha) {
        return [PSCustomObject]@{ Covered = $true; Commits = @() }
    }
    $route = "repos/$Repository/commits"
    if ($BaselineSha) {
        $route = "repos/$Repository/compare/$BaselineSha...$SourceSha"
        $options = @('--method', 'GET', '--paginate', '--slurp', '-f', 'per_page=100')
        $pages = Invoke-ReleaseGitHubRead -Hostname $Hostname -Endpoint $route -Resource 'the stable source range' -ArgumentList $options
        if ($pages -isnot [array] -or $pages.Count -eq 0 -or $pages[0].status -cnotin @('ahead', 'behind', 'diverged')) {
            throw 'GitHub returned an invalid stable source comparison.'
        }
        if ($pages[0].status -ceq 'behind' -and $pages[0].merge_base_commit.sha -ieq $SourceSha) {
            return [PSCustomObject]@{ Covered = $true; Commits = @() }
        }
        if ($pages[0].status -cne 'ahead' -or $pages[0].merge_base_commit.sha -ine $BaselineSha) {
            throw "The published source [$BaselineSha] and candidate [$SourceSha] do not share an ordered stable release history."
        }
        $commits = foreach ($page in $pages) {
            if ($page.commits -isnot [array]) {
                throw 'GitHub returned an invalid page of stable source commits.'
            }
            $page.commits
        }
        if (@($commits).Count -ne $pages[0].total_commits) {
            throw 'GitHub did not return the full stable source range.'
        }
    } else {
        $commits = Get-ReleaseGitHubList -Hostname $Hostname -Endpoint $route -Resource 'initial source history' -Query @('-f', "sha=$SourceSha")
    }

    $bySha = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($commit in $commits) {
        if ($commit.sha -cnotmatch '\A[0-9a-fA-F]{40}\z' -or $commit.parents -isnot [array] -or -not $bySha.TryAdd($commit.sha, $commit)) {
            throw 'GitHub returned an invalid or duplicate commit in the stable source range.'
        }
    }
    $sha = $SourceSha
    $chain = while ($sha -and $sha -ine $BaselineSha) {
        $commit = $bySha[$sha]
        if (-not $commit -or -not $bySha.Remove($sha)) {
            throw "Cannot trace the first-parent release range through [$sha]."
        }
        $sha
        $sha = [string] $commit.parents[0].sha
        if ($sha -and $sha -cnotmatch '\A[0-9a-fA-F]{40}\z') {
            throw "GitHub returned an invalid first-parent SHA [$sha]."
        }
    }
    if ($BaselineSha -and $sha -ine $BaselineSha) {
        throw "The published source [$BaselineSha] is not on the candidate's first-parent release line."
    }
    [PSCustomObject]@{ Covered = $false; Commits = @($chain) }
}
