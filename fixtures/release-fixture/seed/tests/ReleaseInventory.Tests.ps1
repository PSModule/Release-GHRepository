BeforeAll {
    Import-Module (Join-Path $PSScriptRoot 'ReleaseInventory.psm1') -Force

    $script:oldSource = 'a' * 40
    $script:testedSource = 'b' * 40
    $script:before = @{
        tags     = @(@{ name = 'v0.0.1'; sha = $oldSource })
        releases = @(@{ tag = 'v0.0.1'; id = 1; draft = $false; prerelease = $false })
    }
    $script:fingerprint = Get-ReleaseInventoryFingerprint -Inventory $before
}

Describe 'The release fixture inventory oracle' {
    It 'accepts an unchanged inventory after a case that must not publish' {
        { Assert-ReleaseInventory -Before $fingerprint -After $before -Source $testedSource } |
            Should -Not -Throw
    }

    It 'detects an unintended tag even when it points to an earlier commit' {
        $after = @{ tags = $before.tags + @{ name = 'v0.0.2'; sha = $oldSource }; releases = $before.releases }
        { Assert-ReleaseInventory -Before $fingerprint -After $after -Source $testedSource } |
            Should -Throw '*inventory changed*'
    }

    It 'accepts one stable release and one tag for the tested commit' {
        $after = @{
            tags     = @(@{ name = 'v0.0.2'; sha = $testedSource }) + $before.tags
            releases = @(@{ tag = 'v0.0.2'; id = 2; draft = $false; prerelease = $false }) + $before.releases
        }
        { Assert-ReleaseInventory -Before $fingerprint -After $after -Source $testedSource -ExpectedTag 'v0.0.2' } |
            Should -Not -Throw
    }

    It 'rejects a matching version tag at the wrong commit' {
        $after = @{
            tags     = $before.tags + @{ name = 'v0.0.2'; sha = $oldSource }
            releases = $before.releases + @{ tag = 'v0.0.2'; id = 2; draft = $false; prerelease = $false }
        }
        { Assert-ReleaseInventory -Before $fingerprint -After $after -Source $testedSource -ExpectedTag 'v0.0.2' } |
            Should -Throw '*tested commit*'
    }

    It 'requires one prerelease record and its exact head tag, without changing the stable inventory' {
        $tag = 'v0.0.2-releasefixture12.1'
        $release = @{ tag = $tag; id = 2; draft = $false; prerelease = $true }
        $after = @{
            tags     = $before.tags + @{ name = $tag; sha = $testedSource }
            releases = $before.releases + $release
        }
        { Assert-ReleaseInventory -Before $fingerprint -After $after -Source $testedSource -ExpectedTag $tag -Prerelease } |
            Should -Not -Throw
        $release.prerelease = $false
        { Assert-ReleaseInventory -Before $fingerprint -After $after -Source $testedSource -ExpectedTag $tag -Prerelease } |
            Should -Throw '*prerelease record*'
    }

    It 'rejects a reserved tag without a stable release record' {
        $after = @{ tags = $before.tags + @{ name = 'v0.0.2'; sha = $testedSource }; releases = $before.releases }
        { Assert-ReleaseInventory -Before $fingerprint -After $after -Source $testedSource -ExpectedTag 'v0.0.2' } |
            Should -Throw '*stable release record*'
    }

    It 'rejects an alias as an unexpected extra write' {
        $after = @{
            tags     = $before.tags + @(@{ name = 'v0.0.2'; sha = $testedSource }, @{ name = 'v0'; sha = $testedSource })
            releases = $before.releases + @{ tag = 'v0.0.2'; id = 2; draft = $false; prerelease = $false }
        }
        { Assert-ReleaseInventory -Before $fingerprint -After $after -Source $testedSource -ExpectedTag 'v0.0.2' } |
            Should -Throw '*inventory changed*'
    }
}
