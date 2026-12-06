#Requires -Version 7.4

function Get-ReleaseFixtureRuntimeFile {
    <#
        .SYNOPSIS
        Get the producer-owned files to install for one published-action batch.

        .DESCRIPTION
        Reuse the published-action fixture files and the pre-merge checks for the existing test repository.
        The infrastructure README is not part of the installable files.

        .EXAMPLE
        Get-ReleaseFixtureRuntimeFile

        .INPUTS
        None

        .OUTPUTS
        System.Collections.Generic.Dictionary[string, byte[]]

        An ordinal, case-sensitive map of repository-relative paths to file bytes.
    #>
    [OutputType([System.Collections.Generic.Dictionary[string, byte[]]])]
    [CmdletBinding()]
    param()

    $ErrorActionPreference = 'Stop'
    $fixtureRoot = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'fixtures', 'release-fixture'
    $seed = Join-Path -Path $fixtureRoot -ChildPath 'seed'
    $runtime = Join-Path -Path $fixtureRoot -ChildPath 'runtime'
    $files = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)

    foreach ($path in @(
            '.github/workflows/Legacy-Release-Test.yml'
            'tests/FixtureContract.json'
            'tests/Invoke-LegacyFixture.ps1'
            'tests/LegacyCase.psm1'
            'tests/LegacyCase.Tests.ps1'
            'tests/ReleaseInventory.psm1'
            'tests/ReleaseInventory.Tests.ps1'
            'tests/config/legacy-auto-release.yml'
        )) {
        $files.Add($path, [IO.File]::ReadAllBytes((Join-Path -Path $seed -ChildPath $path)))
    }

    $workflow = Join-Path -Path $runtime -ChildPath 'Release-Test.yml'
    $selector = Join-Path -Path $runtime -ChildPath 'Select-ReleaseFixtureCase.ps1'
    $files.Add('.github/workflows/Release-Test.yml', [IO.File]::ReadAllBytes($workflow))
    $files.Add('tests/Select-ReleaseFixtureCase.ps1', [IO.File]::ReadAllBytes($selector))
    $files
}
