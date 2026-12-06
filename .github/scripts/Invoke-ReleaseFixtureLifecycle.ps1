#Requires -Version 7.4

<#
    .SYNOPSIS
    Run one stage of the protected fixture test workflow.

    .EXAMPLE
    ./Invoke-ReleaseFixtureLifecycle.ps1 -Stage Run
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    # Set up and test, verify cleanup evidence, or reset the runtime.
    [Parameter(Mandatory)]
    [ValidateSet('Run', 'Plan', 'Cleanup')]
    [string] $Stage,

    # The retained artifact ID from the evidence upload step.
    [Parameter()]
    [string] $ArtifactId
)

$ErrorActionPreference = 'Stop'
Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'ReleaseFixture.psm1')

$directory = Join-Path -Path $env:RUNNER_TEMP -ChildPath "release-fixture-$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
Invoke-ReleaseFixtureLifecycle @PSBoundParameters -Directory $directory
