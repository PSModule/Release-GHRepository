function Get-TestSeedTree {
    <#
        .SYNOPSIS
        Describe the trusted seed files as a fixture tree response, using an independent git blob hash.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param()

    $seedPath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'fixtures', 'release-fixture', 'seed'
    $root = (Resolve-Path -LiteralPath $seedPath).Path
    $entries = foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -File -Force) {
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $prefix = [Text.Encoding]::ASCII.GetBytes("blob $($bytes.Length)`0")
        $hash = [Security.Cryptography.SHA1]::HashData([byte[]] ($prefix + $bytes))
        @{
            type = 'blob'
            mode = '100644'
            path = [IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
            sha  = [Convert]::ToHexString($hash).ToLowerInvariant()
        }
    }
    @{ truncated = $false; tree = @($entries) }
}
