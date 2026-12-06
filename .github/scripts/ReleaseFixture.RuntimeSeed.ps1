#Requires -Version 7.4

function Get-ReleaseFixtureRuntimeFiles {
    <#
        .SYNOPSIS
        Get the producer-owned files to install for one published-action batch.

        .DESCRIPTION
        Reuse the legacy fixture seed with the runtime repository and App identity.
        The infrastructure README is not part of the installable files.

        .EXAMPLE
        Get-ReleaseFixtureRuntimeFiles -RepositoryId 123 -BotId 456 -BotLogin 'release-fixture[bot]'

        .INPUTS
        None

        .OUTPUTS
        System.Collections.Generic.Dictionary[string, byte[]]

        An ordinal, case-sensitive map of repository-relative paths to file bytes.
    #>
    [OutputType([System.Collections.Generic.Dictionary[string, byte[]]])]
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'The producer lifecycle calls this private function by its agreed name.')]
    param(
        [Parameter(Mandatory)]
        [ValidateRange('Positive')]
        [long] $RepositoryId,

        # The numeric user ID of the App bot, not the App ID.
        [Parameter(Mandatory)]
        [ValidateRange('Positive')]
        [long] $BotId,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\[bot\]\z', Options = 'None')]
        [string] $BotLogin
    )

    $ErrorActionPreference = 'Stop'
    $fixtureRoot = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'fixtures', 'release-fixture'
    $seed = Join-Path -Path $fixtureRoot -ChildPath 'seed'
    $runtime = Join-Path -Path $fixtureRoot -ChildPath 'runtime'
    $runtimeName = 'Release-GHRepository-Test-Runtime'
    $repositoryIdText = $RepositoryId.ToString([Globalization.CultureInfo]::InvariantCulture)
    $botIdText = $BotId.ToString([Globalization.CultureInfo]::InvariantCulture)
    $legacyTokens = @{
        'Release-GHRepository-Test'       = $runtimeName
        '1477027955'                      = $repositoryIdText
        '314722336'                       = $botIdText
        'psmodule-s-shelly[bot]'          = $BotLogin
        'Only Shelly can open'            = 'Only the fixture App can open'
        'Shelly pull request'             = 'fixture App pull request'
        'merged Shelly case'              = 'merged fixture App case'
        'candidate lane concurrency'      = 'fixture workflow concurrency'
        'The candidate lane owns it.'     = 'This fixture tests only the published action.'
        '[main, release-fixture-runtime]' = '[main]'
    }
    # Replace the source tokens in one pass so a configured value is never substituted again.
    $legacyPattern = ($legacyTokens.Keys | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $replaceLegacy = [System.Text.RegularExpressions.MatchEvaluator] {
        param($match)
        $legacyTokens[$match.Value]
    }
    $encoding = [System.Text.UTF8Encoding]::new($false, $true)
    $files = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)

    $legacyPaths = @(
        '.github/workflows/Legacy-Release-Test.yml'
        'tests/Invoke-LegacyFixture.ps1'
        'tests/LegacyCase.psm1'
        'tests/LegacyCase.Tests.ps1'
    )
    foreach ($path in $legacyPaths) {
        $bytes = [IO.File]::ReadAllBytes((Join-Path -Path $seed -ChildPath $path))
        $text = [regex]::Replace($encoding.GetString($bytes), $legacyPattern, $replaceLegacy)
        $files.Add($path, $encoding.GetBytes($text))
    }

    foreach ($path in @(
            'tests/FixtureContract.json'
            'tests/ReleaseInventory.psm1'
            'tests/ReleaseInventory.Tests.ps1'
            'tests/config/legacy-auto-release.yml'
        )) {
        $files.Add($path, [IO.File]::ReadAllBytes((Join-Path -Path $seed -ChildPath $path)))
    }

    # The original main-only seed did not need a separate event module.
    $eventPath = 'tests/FixtureEvent.psm1'
    $eventSource = Join-Path -Path $seed -ChildPath $eventPath
    if (Test-Path -LiteralPath $eventSource -PathType Leaf) {
        $files.Add($eventPath, [IO.File]::ReadAllBytes($eventSource))
    }

    $markers = @{
        '__FIXTURE_NAME__'       = $runtimeName
        '__FIXTURE_REPOSITORY__' = "PSModule/$runtimeName"
        '__FIXTURE_REPO_ID__'    = $repositoryIdText
        '__FIXTURE_BOT_ID__'     = $botIdText
        '__FIXTURE_BOT_LOGIN__'  = $BotLogin
    }
    $markerPattern = ($markers.Keys | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $replaceMarker = [System.Text.RegularExpressions.MatchEvaluator] {
        param($match)
        $markers[$match.Value]
    }
    $templates = [ordered]@{
        'Release-Test.yml'              = '.github/workflows/Release-Test.yml'
        'Select-ReleaseFixtureCase.ps1' = 'tests/Select-ReleaseFixtureCase.ps1'
    }
    foreach ($template in $templates.GetEnumerator()) {
        $bytes = [IO.File]::ReadAllBytes((Join-Path -Path $runtime -ChildPath $template.Key))
        $text = [regex]::Replace($encoding.GetString($bytes), $markerPattern, $replaceMarker)
        $files.Add($template.Value, $encoding.GetBytes($text))
    }
    $files
}
