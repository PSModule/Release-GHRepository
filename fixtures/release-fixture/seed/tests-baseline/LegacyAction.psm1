function Invoke-LegacyAction {
    <#
    .SYNOPSIS
    Runs the pinned v2.0.3 src/main.ps1 unchanged against a synthetic event and gh/git doubles.

    .DESCRIPTION
    Nothing reaches GitHub. The doubles answer the two read calls the action makes and record every
    other call as a write. The real GitHub module supplies LogGroup and the notice commands.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $ActionPath,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $PullRequest,

        [System.Collections.IDictionary] $Inputs = @{},

        [object[]] $Releases = @(),

        [string] $Action = 'closed'
    )

    $defaults = @{
        AutoCleanup = 'true'; AutoPatching = 'true'; ConfigurationFile = '.github/auto-release.yml'
        CreateMajorTag = 'true'; CreateMinorTag = 'true'; DatePrereleaseFormat = ''; IgnoreLabels = 'NoRelease'
        IncrementalPrerelease = 'true'; MajorLabels = 'major, breaking'; MinorLabels = 'minor, feature'
        PatchLabels = 'patch, fix'; UsePRBodyAsReleaseNotes = 'true'; UsePRTitleAsReleaseName = 'false'
        UsePRTitleAsNotesHeading = 'true'; VersionPrefix = 'v'; WhatIf = 'false'
    }
    $workspace = Join-Path ([IO.Path]::GetTempPath()) "legacy-$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $workspace
    $eventPath = Join-Path $workspace 'event.json'
    @{ action = $Action; pull_request = $PullRequest } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $eventPath

    $saved = @{}
    $names = @($defaults.Keys | ForEach-Object { "PSMODULE_AUTO_RELEASE_INPUT_$_" }) + 'GITHUB_EVENT_PATH'
    foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
    $global:LegacyActionCalls = [System.Collections.Generic.List[string]]::new()
    $global:LegacyActionReleases = ConvertTo-Json -InputObject @($Releases) -Compress -AsArray
    Push-Location -LiteralPath $workspace
    try {
        foreach ($key in $defaults.Keys) {
            $value = if ($Inputs.Contains($key)) { $Inputs[$key] } else { $defaults[$key] }
            [Environment]::SetEnvironmentVariable("PSMODULE_AUTO_RELEASE_INPUT_$key", $value)
        }
        $env:GITHUB_EVENT_PATH = $eventPath

        function global:gh {
            $line = $args -join ' '
            $global:LASTEXITCODE = 0
            if ($line -like 'repo view *') { return '{"defaultBranchRef":{"name":"main"}}' }
            if ($line -like 'release list *') { return $global:LegacyActionReleases }
            $global:LegacyActionCalls.Add("gh $line")
        }
        function global:git {
            $global:LASTEXITCODE = 0
            $global:LegacyActionCalls.Add("git $($args -join ' ')")
        }
        function global:Install-PSResource { }

        $output = & (Join-Path $ActionPath 'src/main.ps1') *>&1 | Out-String
        [PSCustomObject]@{ Output = $output; Writes = @($global:LegacyActionCalls) }
    } finally {
        Pop-Location
        foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        Remove-Item -Path function:global:gh, function:global:git, function:global:Install-PSResource -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $workspace -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function New-LegacyPullRequest {
    <#
    .SYNOPSIS
    Builds the pull_request payload fields the pinned action reads, in the shape GitHub sends.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param(
        [string[]] $Label = @(),
        [bool] $Merged = $true,
        [string] $Base = 'main'
    )

    @{
        number = 3
        title  = 'Synthetic fixture change'
        body   = 'Synthetic body.'
        state  = 'closed'
        merged = $Merged
        labels = @($Label | ForEach-Object { @{ name = $_ } })
        base   = @{ ref = $Base }
        head   = @{ ref = 'release-fixture/1-1' }
    }
}

Export-ModuleMember -Function Invoke-LegacyAction, New-LegacyPullRequest
