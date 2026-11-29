#Requires -Version 7.2

<#
    .SYNOPSIS
    Run Release-GHRepository for the current GitHub Actions event.

    .DESCRIPTION
    Return Calculate outputs or execute the validated Publish plan.

    .EXAMPLE
    .\main.ps1 -Settings $releaseSettings

    Run the action in the mode selected by the resolved settings.

    .INPUTS
    None

    You can't pipe objects to main.ps1.

    .OUTPUTS
    System.String

    Operational logs for the current GitHub Actions run.
#>
[CmdletBinding()]
param(
    # The release policy resolved before GitHub-Script starts.
    [Parameter(Mandatory)]
    [ValidateNotNull()]
    [PSCustomObject] $Settings,

    # The unchanged, source-bound ReleasePlan from Calculate.
    [Parameter()]
    [string] $ReleasePlan
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

function Invoke-ReleaseGitHubWrite {
    <#
        .SYNOPSIS
        Submit an explicit write to the GitHub release repository.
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

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Body,

        [Parameter()]
        [ValidateSet('POST', 'PATCH')]
        [string] $Method = 'POST'
    )

    $requestPath = [IO.Path]::GetTempFileName()
    try {
        $payload = ConvertTo-Json -InputObject $Body -Depth 10 -Compress
        [IO.File]::WriteAllText($requestPath, $payload)
        $response = gh api $Endpoint --hostname $Hostname --method $Method --input $requestPath
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to write $Resource. gh exited with code [$LASTEXITCODE]."
        }
        $result = ConvertFrom-Json -InputObject ($response -join "`n") -NoEnumerate
        if ($null -eq $result) {
            throw "GitHub returned no response when writing $Resource."
        }
        $result
    } finally {
        [IO.File]::Delete($requestPath)
    }
}

$statePath = Join-Path -Path $PSScriptRoot -ChildPath 'Release-GHRepository.State.ps1'
. $statePath

$planParameters = @{ Settings = $Settings }
if ($ReleasePlan) {
    if ($Settings.Mode -cne 'publish') {
        throw 'ReleasePlan requires Mode: publish.'
    }
    $fields = $ReleasePlan.Split('|')
    if ($fields.Count -ne 2 -or $fields[0] -cnotmatch '\A[0-9A-F]{64}\z') {
        throw 'Invalid ReleasePlan. Pass the unchanged output from Calculate.'
    }
    $planParameters.PlanFingerprint = $fields[0]
    if ($fields[1]) {
        $calculationTime = [datetime]::MinValue
        $parsedTime = [datetime]::TryParseExact(
            $fields[1], 'o', [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref] $calculationTime
        )
        if (-not $parsedTime -or $calculationTime.Kind -ne [DateTimeKind]::Utc) {
            throw 'Invalid ReleasePlan calculation time. Pass the unchanged output from Calculate.'
        }
        $planParameters.CalculationTime = $calculationTime
    }
}

$helperModulePath = Join-Path -Path $PSScriptRoot -ChildPath 'Release-GHRepository.Helpers.psm1'
$planPath = Join-Path -Path $PSScriptRoot -ChildPath 'Get-EventReleasePlan.ps1'
Import-Module -Name $helperModulePath -Force

LogGroup 'Loading libraries' {
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try {
            Install-PSResource -Name PSSemVer -WarningAction SilentlyContinue -TrustRepository -Repository PSGallery
            break
        } catch {
            $installationError = $_
            Write-Warning "Installation of PSSemVer failed: $installationError"
            if ($attempt -eq 5) {
                throw $installationError
            }
            Start-Sleep -Seconds 10
        }
    }
    Import-Module -Name PSSemVer
}

if ($Settings.Mode -ceq 'calculate') {
    $plan = & $planPath @planParameters
    if ($env:PSMODULE_AUTO_RELEASE_CHECK_PUBLISHER -ceq 'true' -and $env:GITHUB_EVENT_NAME -ceq 'pull_request') {
        $contextCheck = Join-Path -Path $PSScriptRoot -ChildPath 'Test-ReleaseDecisionContext.ps1'
        $null = & $contextCheck -CurrentPullRequest $plan.PullRequest
    }
    Set-GitHubOutput -Name Decision -Value $plan.Decision
    Set-GitHubOutput -Name BumpSource -Value $plan.ReleaseDecision.BumpSource
    if ($plan.Decision -ceq 'release') {
        Set-GitHubOutput -Name ReleaseVersion -Value $plan.ReleaseVersion
        Set-GitHubOutput -Name ReleasePlan -Value $plan.ReleasePlan
        if ($plan.CalculatedAt) {
            Set-GitHubOutput -Name CalculatedAt -Value $plan.CalculatedAt
        }
    }
    return
}

$whatIf = $Settings.WhatIf
$eventName = $env:GITHUB_EVENT_NAME
$githubEvent = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($env:GITHUB_EVENT_PATH))
$isPullRequest = $eventName -ceq 'pull_request'
$isBranchPush = $eventName -ceq 'push' -and $githubEvent.deleted -ne $true -and $githubEvent.ref -cnotlike 'refs/tags/*'
if (-not $isPullRequest -and -not $isBranchPush) {
    if ($ReleasePlan) {
        throw 'ReleasePlan was supplied, but this event is not eligible for publication.'
    }
    Write-GitHubWarning 'This event is not eligible for publication or pull request cleanup.'
    return
}

$planParameters.GitHubEvent = $githubEvent
$plan = & $planPath @planParameters
if ($null -eq $plan) {
    Write-GitHubWarning 'No open pull request matches this branch push. No release will be published.'
    return
}

$pullRequest = $plan.PullRequest
$targetRepository = $plan.TargetRepository
$repositoryArgument = "$($plan.Hostname)/$targetRepository"
$writeParameters = @{ Hostname = $plan.Hostname }
$decision = $plan.ReleaseDecision
$intent = $plan.Intent
$createPrerelease = [bool] $intent.Prerelease

Write-Output "Auto cleanup enabled:           [$($Settings.AutoCleanup)]"
Write-Output "Default bump:                   [$($Settings.DefaultBump)]"
Write-Output "Default bump source:            [$($Settings.DefaultBumpSource)]"
Write-Output "Default bump applied:           [$($decision.DefaultBumpApplied)]"
Write-Output "Bump source:                    [$($decision.BumpSource)]"
Write-Output "Date-based prerelease format:   [$($Settings.DatePrereleaseFormat)]"
Write-Output "Use PR body as release notes:   [$($Settings.UsePRBodyAsReleaseNotes)]"
Write-Output "Version prefix:                 [$($Settings.VersionPrefix)]"
Write-Output "What if mode:                   [$whatIf]"
Write-Output "Skip release:                   [$($decision.Skip)]"
Write-Output "Create a prerelease:            [$createPrerelease]"

if ($isPullRequest) {
    foreach ($definition in Get-ReleaseLabelDefinition) {
        $arguments = @(
            'label', 'create', $definition.Name, '--repo', $repositoryArgument
            '--color', $definition.Color, '--description', $definition.Description, '--force'
        )
        if ($whatIf) {
            Write-Output "WhatIf: gh $($arguments -join ' ')"
        } else {
            gh @arguments
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to provision canonical label [$($definition.Name)]. gh exited with code [$LASTEXITCODE]."
            }
        }
    }
}

if ($intent) {
    $tag = $intent.Tag
    $target = $intent.SourceSha
    $aliases = [ordered]@{}
    if ($plan.Stable -and ($intent.CreateMajorTag -or $intent.CreateMinorTag)) {
        $version = [semver] $intent.Version
        $stableVersions = @($plan.History.CompletedStable) + [PSCustomObject]@{ Version = $version; SourceSha = $target }
        $stableVersions = $stableVersions | Sort-Object -Property Version -Descending
        if ($intent.CreateMajorTag) {
            $greatest = $stableVersions | Where-Object { $_.Version.Major -eq $version.Major } | Select-Object -First 1
            $aliases["$($intent.VersionPrefix)$($version.Major)"] = $greatest.SourceSha
        }
        if ($intent.CreateMinorTag) {
            $greatest = $stableVersions | Where-Object {
                $_.Version.Major -eq $version.Major -and $_.Version.Minor -eq $version.Minor
            } | Select-Object -First 1
            $aliases["$($intent.VersionPrefix)$($version.Major).$($version.Minor)"] = $greatest.SourceSha
        }
    }

    if (-not $plan.Reserved) {
        $generateNotes = [string]::IsNullOrWhiteSpace($intent.Notes)
        if ($whatIf) {
            Write-Output "WhatIf: reserve annotated release tag [$tag] at [$target]"
        } else {
            if ($generateNotes) {
                $request = @{ tag_name = $tag; target_commitish = $target }
                if ($intent.PublishedBaseTag) {
                    $request.previous_tag_name = $intent.PublishedBaseTag
                }
                $generated = Invoke-ReleaseGitHubWrite @writeParameters -Endpoint "repos/$targetRepository/releases/generate-notes" `
                    -Resource "generated notes for [$tag]" -Body $request
                if ($generated.body -isnot [string]) {
                    throw "GitHub did not return valid generated notes for [$tag]."
                }
                $intent.Notes = $generated.body
            }
            # The exact ref is the durable reservation. Create it without force.
            $annotation = @{
                tag     = $tag
                message = "Release-GHRepository intent v1`n$(ConvertTo-Json -InputObject $intent -Depth 10 -Compress)"
                object  = $target
                type    = 'commit'
            }
            $tagObject = Invoke-ReleaseGitHubWrite @writeParameters -Endpoint "repos/$targetRepository/git/tags" `
                -Resource "tag object [$tag]" -Body $annotation
            if ($tagObject.sha -cnotmatch '\A[0-9a-fA-F]{40}\z' -or $tagObject.tag -cne $tag -or
                $tagObject.object.type -cne 'commit' -or $tagObject.object.sha -ine $target) {
                throw "GitHub did not return the expected tag object for [$tag]."
            }
            $ref = @{ ref = "refs/tags/$tag"; sha = $tagObject.sha }
            $reservation = Invoke-ReleaseGitHubWrite @writeParameters -Endpoint "repos/$targetRepository/git/refs" `
                -Resource "release tag [$tag] at [$target]" -Body $ref
            if ($reservation.ref -cne $ref.ref -or $reservation.object.type -cne 'tag' -or $reservation.object.sha -ine $ref.sha) {
                throw "GitHub did not return the expected release tag [$tag] at [$target]."
            }
        }
    }

    if ($plan.Reserved.Complete) {
        Write-Output "Release [$tag] is already published at [$target]."
    } else {
        $releaseCreate = @('release', 'create', $tag, '--repo', $repositoryArgument, '--title', $intent.Title, '--verify-tag')
        if (-not $createPrerelease) {
            $releaseCreate += '--latest'
        }
        $releaseCreate += @('--target', $target)
        if ($createPrerelease) {
            $releaseCreate += '--prerelease'
        }

        if ($whatIf) {
            $releaseCreate += if ($generateNotes) { '--generate-notes' } else { '--notes-file <release-notes>' }
            Write-Output "WhatIf: gh $($releaseCreate -join ' ')"
            if ($createPrerelease) {
                Write-Output "WhatIf: gh pr comment $($pullRequest.number) --repo $repositoryArgument"
            }
        } else {
            $notesPath = [IO.Path]::GetTempFileName()
            try {
                [IO.File]::WriteAllText($notesPath, $intent.Notes)
                $releaseUrl = gh @releaseCreate --notes-file $notesPath
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed to create release [$tag]. gh exited with code [$LASTEXITCODE]."
                }
            } finally {
                [IO.File]::Delete($notesPath)
            }
            $encodedTag = [uri]::EscapeDataString($tag)
            $receipt = Invoke-ReleaseGitHubRead @writeParameters -Endpoint "repos/$targetRepository/releases/tags/$encodedTag" `
                -Resource "published release [$tag]"
            Assert-ReleaseReceipt -Release $receipt -Intent $intent
            if ($createPrerelease) {
                gh pr comment $pullRequest.number --repo $repositoryArgument --body "The release [$tag]($releaseUrl) has been created."
                if ($LASTEXITCODE -ne 0) {
                    Write-GitHubWarning "Release [$tag] is published, but the pull request comment failed. gh exited with code [$LASTEXITCODE]."
                }
            }
            Write-GitHubNotice -Title 'Release created' -Message $tag
        }
    }

    foreach ($alias in $aliases.Keys) {
        $aliasTarget = $aliases[$alias]
        $previousAlias = $plan.History.Tags[$alias]
        if ($previousAlias.commit.sha -ieq $aliasTarget) {
            continue
        }
        if ($whatIf) {
            Write-Output "WhatIf: set moving alias [$alias] to [$aliasTarget]"
        } elseif ($previousAlias) {
            $endpoint = "repos/$targetRepository/git/refs/tags/$([uri]::EscapeDataString($alias))"
            $null = Invoke-ReleaseGitHubWrite @writeParameters -Endpoint $endpoint -Method 'PATCH' `
                -Resource "moving alias [$alias]" -Body @{ sha = $aliasTarget; force = $true }
        } else {
            $null = Invoke-ReleaseGitHubWrite @writeParameters -Endpoint "repos/$targetRepository/git/refs" `
                -Resource "moving alias [$alias]" -Body @{ ref = "refs/tags/$alias"; sha = $aliasTarget }
        }
    }
} else {
    Write-Output 'Skipping release creation.'
}

foreach ($release in $plan.Cleanup) {
    $deleteArguments = @('release', 'delete', $release.tagName, '--yes', '--repo', $repositoryArgument)
    if ($whatIf) {
        Write-Output "WhatIf: gh $($deleteArguments -join ' ')"
    } else {
        gh @deleteArguments
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to clean up prerelease [$($release.tagName)]. gh exited with code [$LASTEXITCODE]."
        }
    }
}
