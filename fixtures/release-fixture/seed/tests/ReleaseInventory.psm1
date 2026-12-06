function Get-ReleaseInventoryFingerprint {
    <#
    .SYNOPSIS
    Fingerprints the observable tag targets and release identities in an inventory.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Inventory
    )

    $orderedInventory = [ordered]@{
        tags     = @(
            foreach ($tag in ($Inventory.tags | Sort-Object -Property name -CaseSensitive)) {
                if (-not $tag.name -or $tag.sha -cnotmatch '^[0-9a-f]{40}$') {
                    throw 'GitHub returned an invalid tag in the fixture inventory.'
                }
                [ordered]@{ name = $tag.name; sha = $tag.sha }
            }
        )
        releases = @(
            foreach ($release in ($Inventory.releases | Sort-Object -Property id)) {
                if (-not $release.tag -or $release.id -le 0 -or
                    $release.draft -isnot [bool] -or $release.prerelease -isnot [bool]) {
                    throw 'GitHub returned an invalid release in the fixture inventory.'
                }
                [ordered]@{ tag = $release.tag; id = $release.id; draft = $release.draft; prerelease = $release.prerelease }
            }
        )
    }

    $json = ConvertTo-Json -InputObject $orderedInventory -Compress -Depth 4
    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($json)))
}

function Assert-ReleaseInventory {
    <#
    .SYNOPSIS
    Verifies that only the expected release and exact tag were added.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Before,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $After,

        [Parameter(Mandatory)]
        [string] $Source,

        [string] $ExpectedTag,

        [switch] $Prerelease
    )

    if ($ExpectedTag) {
        $tags = @($After.tags | Where-Object name -CEQ $ExpectedTag)
        if ($tags.Count -ne 1 -or $tags[0].sha -cne $Source) {
            throw "Expected one tag [$ExpectedTag] at the tested commit [$Source]."
        }

        $releases = @($After.releases | Where-Object tag -CEQ $ExpectedTag)
        if ($releases.Count -ne 1 -or $releases[0].id -le 0 -or
            $releases[0].draft -ne $false -or $releases[0].prerelease -ne [bool] $Prerelease) {
            $recordKind = $Prerelease ? 'prerelease' : 'stable release'
            throw "Expected one $recordKind record for [$ExpectedTag]."
        }

        $After = @{
            tags     = @($After.tags | Where-Object name -CNE $ExpectedTag)
            releases = @($After.releases | Where-Object tag -CNE $ExpectedTag)
        }
    }

    if ((Get-ReleaseInventoryFingerprint -Inventory $After) -cne $Before) {
        throw 'The release or tag inventory changed outside the expected publication.'
    }
}

Export-ModuleMember -Function Get-ReleaseInventoryFingerprint, Assert-ReleaseInventory
