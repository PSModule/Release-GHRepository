#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.1.0'; MaximumVersion = '6.*' }

BeforeAll {
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $root -ChildPath '.github' -AdditionalChildPath 'scripts', 'ReleaseFixture.psm1') -Force
    $script:readme = Join-Path -Path $root -ChildPath 'fixtures' -AdditionalChildPath 'release-fixture', 'runtime', 'README.md'
    $script:originalOutput = $env:GITHUB_OUTPUT
}

AfterAll {
    $env:GITHUB_OUTPUT = $script:originalOutput
}

Describe 'The producer-owned fixture lifecycle' {
    BeforeEach {
        $env:GITHUB_OUTPUT = Join-Path -Path $TestDrive -ChildPath 'output'
        $script:folder = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $repo = 'PSModule/Release-GHRepository-Test'
        $api = "/repos/$repo"
        $init = 'a' * 40
        $setup = 'b' * 40
        $readmeBlob = git hash-object --no-filters -- $script:readme
        if ($LASTEXITCODE -ne 0) { throw 'Could not hash the runtime README.' }
        $file = Join-Path -Path $TestDrive -ChildPath 'fixture-content'
        [IO.File]::WriteAllText($file, 'the temporary fixture')
        $stagedBlob = git hash-object --no-filters -- $file
        if ($LASTEXITCODE -ne 0) { throw 'Could not hash the simulated transient file.' }
        $state = @{
            head = $init; run = '81'; capability = 'always'; bypass = 4528702; artifact = $false; caseRef = $null
            repoId      = 1477027955L
            initParents = @()
            oldRules    = $false
            updateRule  = @{ type = 'update'; ruleset_id = 95 }
            immutable   = $false
            releases    = [System.Collections.Generic.List[object]]::new()
            tags        = [System.Collections.Generic.List[object]]::new()
            labels      = [System.Collections.Generic.List[object]]::new()
            scenarios   = [System.Collections.Generic.List[string]]::new()
            writes      = [System.Collections.Generic.List[string]]::new()
            cases       = @{}
        }
        $state.labels.Add(@{ id = 1L; name = 'bug' })
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureRuntimeContext {
            @{
                init = $init; run = $state.run; attempt = '1'; artifact = "release-fixture-evidence-$($state.run)-1"
            }
        }
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureRuntimeFile {
            $files = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
            $files.Add('.github/workflows/Release-Test.yml', [Text.Encoding]::UTF8.GetBytes('the temporary fixture'))
            $files
        }
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureRequest {
            if ($Method -cin 'POST', 'PATCH', 'DELETE') { $state.writes.Add("$Method $Path") }
            $readmeEntry = @{ path = 'README.md'; sha = $readmeBlob; type = 'blob'; mode = '100644' }
            switch -Wildcard ($Path) {
                $api {
                    return @{ id = $state.repoId; full_name = $repo; default_branch = 'main'; fork = $false; allow_squash_merge = $true }
                }
                "$api/immutable-releases" { @{ enabled = $state.immutable } }
                "$api/rules/branches/main" {
                    if ($state.oldRules) {
                        @{ type = 'non_fast_forward'; ruleset_id = 28567988 }
                        @{ type = 'deletion'; ruleset_id = 28567988 }
                        return
                    }
                    $state.updateRule
                    @{ type = 'deletion'; ruleset_id = 95 }
                }
                "$api/rulesets/95" {
                    @{
                        id = 95; source_type = 'Repository'; source = $repo; enforcement = 'active'
                        current_user_can_bypass = $state.capability
                        conditions              = @{ ref_name = @{ include = @('refs/heads/main'); exclude = @() } }
                        bypass_actors           = @(@{ actor_type = 'Integration'; actor_id = $state.bypass; bypass_mode = 'always' })
                    }
                }
                "$api/git/ref/heads/main" { @{ ref = 'refs/heads/main'; object = @{ sha = $state.head; type = 'commit' } } }
                "$api/git/refs/heads/main" {
                    if ($Method -cne 'PATCH' -or $Body.sha -cne $setup -or $Body.force -or $state.head -cne $init) {
                        throw 'Setup attempted to move an unapproved ref or head.'
                    }
                    $state.head = $setup
                    @{ ref = 'refs/heads/main'; object = @{ sha = $setup; type = 'commit' } }
                }
                "$api/git/matching-refs/heads/" {
                    @{ ref = 'refs/heads/main'; object = @{ type = 'commit'; sha = $state.head } }
                    if ($state.caseRef) { $state.caseRef }
                }
                "$api/git/matching-refs/heads/release-fixture/" { if ($state.caseRef) { $state.caseRef } }
                "$api/pulls?state=open" {}
                "$api/pulls?state=closed&head=*" {
                    @{
                        state = 'closed'
                        base  = @{ repo = @{ id = 1477027955L; full_name = $repo }; ref = 'main' }
                        head  = @{
                            repo = @{ id = 1477027955L; full_name = $repo }
                            ref  = $state.caseRef.ref.Replace('refs/heads/', '')
                            sha  = $state.caseRef.object.sha
                        }
                        user  = @{ id = 314722336L; login = 'psmodule-s-shelly[bot]'; type = 'Bot' }
                    }
                }
                "$api/actions/runs?status=*" { @{ total_count = 0L; workflow_runs = @() } }
                "$api/git/trees/${init}?recursive=1" { return @{ sha = 'd' * 40; truncated = $false; tree = @($readmeEntry) } }
                "$api/git/trees/*?recursive=1" {
                    @{
                        sha = 'e' * 40; truncated = $false
                        tree = @($readmeEntry, @{ path = '.github/workflows/Release-Test.yml'; sha = $stagedBlob; type = 'blob'; mode = '100644' })
                    }
                }
                "$api/git/blobs" {
                    if ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Body.content)) -cne 'the temporary fixture') {
                        throw 'The installer attempted to overwrite the README or did not stage the owned test file.'
                    }
                    @{ sha = $stagedBlob }
                }
                "$api/git/trees" {
                    if ($Body.base_tree -cne ('d' * 40) -or $Body.tree.path -cne '.github/workflows/Release-Test.yml') {
                        throw 'The setup did not preserve the init tree or stage only the expected file.'
                    }
                    @{ sha = 'e' * 40 }
                }
                "$api/git/commits/$init" {
                    return @{ sha = $init; tree = @{ sha = 'd' * 40 }; parents = $state.initParents }
                }
                "$api/git/commits*" {
                    if ($Method -ceq 'POST' -and ($Body.parents -ne $init -or $Body.tree -cne ('e' * 40))) {
                        throw 'The installer did not use the approved parent and tree.'
                    }
                    @{ sha = $setup; tree = @{ sha = 'e' * 40 }; parents = @(@{ sha = $init }) }
                }
                "$api/releases" { $state.releases.ToArray() }
                "$api/releases/tags/*" { return $state.releases | Where-Object tag_name -CEQ ($Path -split '/')[-1] }
                "$api/releases/*" {
                    if (-not $state.artifact -or $Method -cne 'DELETE') { throw 'A release write was attempted before evidence.' }
                    $id = [long] ($Path -split '/')[-1]
                    $null = $state.releases.RemoveAll({ param($item) $item.id -eq $id })
                }
                "$api/git/matching-refs/tags" { $state.tags.ToArray() }
                "$api/git/refs/tags/*" {
                    if (-not $state.artifact -or $Method -cne 'DELETE') { throw 'A tag write was attempted before evidence.' }
                    $ref = 'refs/tags/' + ($Path -split '/')[-1]
                    $null = $state.tags.RemoveAll({ param($item) $item.ref -ceq $ref })
                }
                "$api/labels" {
                    if ($Method -ceq 'POST') {
                        $label = @{ id = [long] ($state.labels.Count + 100); name = $Body.name }
                        $state.labels.Add($label)
                        $label
                    } else {
                        $state.labels.ToArray()
                    }
                }
                "$api/labels/*" {
                    if (-not $state.artifact -or $Method -cne 'DELETE') { throw 'A label write was attempted before evidence.' }
                    $name = [uri]::UnescapeDataString(($Path -split '/')[-1])
                    $null = $state.labels.RemoveAll({ param($item) $item.name -ceq $name })
                }
                '/repos/PSModule/Release-GHRepository/actions/artifacts/*' {
                    @{
                        id = [long] $state.run; name = "release-fixture-evidence-$($state.run)-1"
                        expired = -not $state.artifact; workflow_run = @{ id = [long] $state.run }
                    }
                }
                default { throw "Unexpected fixture API request: $Method $Path" }
            }
        }
        Mock -ModuleName ReleaseFixture -CommandName Invoke-ReleaseFixtureLegacyScenario {
            if (-not $Runtime -or $ExpectedMain -cne $state.head -or $state.labels.Count -ne 6) {
                throw 'A case started before setup or from a different base.'
            }
            $state.scenarios.Add($Scenario)
            $number = [int] $state.run * 100 + $state.scenarios.Count
            $source = '{0:x40}' -f $number
            $case = @{
                number = $number; caseId = $CaseId; scenario = $Scenario; source = $source; head = $source; parent = $ExpectedMain
                candidate = '750abed0ecab02394554b610dc3aa191e75e3248'; url = "https://github.com/$repo/pull/$number"
                activity = if ($Scenario -ceq 'legacy-prerelease') { 'labeled' } else { 'closed' }
            }
            $tag = switch -CaseSensitive ($Scenario) {
                'one-step' { 'v0.0.1' }
                'legacy-patch' { 'v0.0.2' }
                'legacy-minor' { 'v0.1.0' }
                'legacy-auto-on' { 'v0.1.1' }
                'legacy-settings' { 'v0.1.2' }
                'legacy-major' { 'v1.0.0' }
                'legacy-prerelease' { "v1.0.1-releasefixture$($CaseId.Replace('-', '')).1" }
            }
            $id = $null
            $prerelease = $Scenario -ceq 'legacy-prerelease'
            if ($tag) {
                $id = [long] $number + 50000
                $state.releases.Add(@{ id = $id; tag_name = $tag; draft = $false; prerelease = $prerelease; immutable = $false; assets = @() })
                $state.tags.Add(@{ ref = "refs/tags/$tag"; object = @{ sha = $source; type = 'commit' } })
            }
            if ($prerelease) {
                $state.caseRef = @{ ref = "refs/heads/release-fixture/$CaseId"; object = @{ sha = $source; type = 'commit' } }
            } else {
                $state.head = $source
            }
            $report = @{ tag = $tag }
            $state.cases[$number] = @{ case = $case; report = $report; releaseId = $id; comment = @{ id = $number; body = 'verified' } }
            @{ case = $case; report = $report }
        }
        Mock -ModuleName ReleaseFixture -CommandName Get-ReleaseFixtureCleanupCase {
            $state.cases[[int] $Entry.pullRequest]
        }
        Mock -ModuleName ReleaseFixture -CommandName Reset-ReleaseFixtureRuntime {
            if ($ExpectedHead -cne $state.head -or $Cases.Count -ne 9 -or $state.releases.Count -or $state.tags.Count) {
                throw 'The reset did not follow verified release and tag cleanup.'
            }
            $state.head = $Init
            $state.caseRef = $null
        }
    }

    It 'sets up and cleans up two consecutive batches on the same README-only fixture' {
        $expected = 'one-step', 'legacy-no-release', 'legacy-auto-off', 'legacy-patch', 'legacy-minor', 'legacy-auto-on',
        'legacy-settings', 'legacy-major', 'legacy-prerelease'
        foreach ($runId in '81', '82') {
            $dir = Join-Path -Path $folder -ChildPath $runId
            $null = New-Item -ItemType Directory -Path $folder -Force
            $state.run = $runId
            $state.scenarios.Clear()
            $state.artifact = $false
            Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $dir -Confirm:$false
            $state.scenarios.ToArray() | Should -Be $expected
            Invoke-ReleaseFixtureLifecycle -Stage Plan -Directory $dir -Confirm:$false
            $plan = Get-Content -LiteralPath (Join-Path -Path $dir -ChildPath 'plan.json') -Raw | ConvertFrom-Json -AsHashtable
            $plan.remove.tag | Should -Be @(
                'v0.0.1', 'v0.0.2', 'v0.1.0', 'v0.1.1', 'v0.1.2', 'v1.0.0', "v1.0.1-releasefixture${runId}109.1"
            )
            $state.artifact = $true
            Invoke-ReleaseFixtureLifecycle -Stage Cleanup -Directory $dir -ArtifactId $runId -Confirm:$false
            $state.head | Should -BeExactly $init
            $state.caseRef | Should -BeNullOrEmpty
            $state.releases.Count | Should -Be 0
            $state.tags.Count | Should -Be 0
            $state.labels.name | Should -BeExactly 'bug'
        }
    }

    It 'refuses to write when the installer cannot bypass the runtime rule' {
        $state.capability = 'pull_requests_only'
        { Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*cannot bypass*'
        $state.writes.Count | Should -Be 0
    }

    It 'keeps the existing inventory intact when the inherited rules still block force pushes' {
        $state.oldRules = $true
        $state.releases.Add(@{ id = 469899766; tag_name = 'v0.0.1' })
        { Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*ruleset that restricts updates and deletion*'
        $state.writes.Count | Should -Be 0
        $state.releases[0].id | Should -Be 469899766
    }

    It 'rejects a replacement repository even if it has the same name' {
        $state.repoId = 1477027956L
        { Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*repository identity*'
        $state.writes.Count | Should -Be 0
    }

    It 'rejects a README-only starting commit that still has old history' {
        $state.initParents = @(@{ sha = 'f' * 40 })
        { Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*root commit without the old history*'
        $state.writes.Count | Should -Be 0
    }

    It 'refuses to write when the runtime rule permits another actor' {
        $state.bypass = 15368
        { Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*only fixture ruleset bypass actor*'
        $state.writes.Count | Should -Be 0
    }

    It 'refuses a runtime rule that allows updates through fetch and merge' {
        $state.updateRule.parameters = @{ update_allows_fetch_and_merge = $true }
        { Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*must not allow fetch and merge*'
        $state.writes.Count | Should -Be 0
    }

    It 'does not treat an existing release as part of setup or the batch' {
        $state.releases.Add(@{ id = 555; tag_name = 'v0.0.1' })
        { Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*inventory has unexpected*'
        $state.writes.Count | Should -Be 0
    }

    It 'refuses to create a batch when GitHub would prevent release cleanup' {
        $state.immutable = $true
        { Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false } |
            Should -Throw -ExpectedMessage '*must allow mutable releases*'
        $state.writes.Count | Should -Be 0
    }

    It 'does not delete or reset when cleanup sees <Problem>' -ForEach @(
        @{ Problem = 'no retained evidence'; Message = '*evidence artifact*'; Archive = $false }
        @{ Problem = 'an unknown publication'; Message = '*inventory has unexpected*'; Archive = $true }
    ) {
        Invoke-ReleaseFixtureLifecycle -Stage Run -Directory $folder -Confirm:$false
        Invoke-ReleaseFixtureLifecycle -Stage Plan -Directory $folder -Confirm:$false
        $state.artifact = $Archive
        if ($Archive) { $state.releases.Add(@{ id = 500; tag_name = 'v3.0.0' }) }
        $before = $state.head
        { Invoke-ReleaseFixtureLifecycle -Stage Cleanup -Directory $folder -ArtifactId $state.run -Confirm:$false } |
            Should -Throw -ExpectedMessage $Message
        @($state.writes | Where-Object { $_ -like 'DELETE *' }).Count | Should -Be 0
        $state.head | Should -BeExactly $before
    }
}

Describe 'The Git reset' {
    It 'keeps the README-only init and case refs intact on a stale lease, then atomically removes the batch refs and files' {
        $PSNativeCommandUseErrorActionPreference = $true
        $source = Join-Path -Path $TestDrive -ChildPath 'local-git'
        $remote = "$source-remote"
        git init --quiet --initial-branch=main $source
        Copy-Item -LiteralPath $script:readme -Destination (Join-Path -Path $source -ChildPath 'README.md')
        git -C $source add -- README.md
        git -C $source -c user.name=Test -c user.email=test@example.invalid commit --quiet -m 'Init'
        $init = git -C $source rev-parse HEAD
        Set-Content -LiteralPath (Join-Path -Path $source -ChildPath 'fixture.txt') -Value 'transient'
        git -C $source add -- fixture.txt
        git -C $source -c user.name=Test -c user.email=test@example.invalid commit --quiet -m 'Install'
        $head = git -C $source rev-parse HEAD
        git -C $source branch release-fixture/81-109 $head
        git clone --quiet --bare $source "$remote.git"

        InModuleScope ReleaseFixture -Parameters @{ Remote = $remote; Init = $init; Head = $head } {
            param($Remote, $Init, $Head)

            $url = $script:fixtureUrl
            $token = $env:GH_TOKEN
            try {
                $script:fixtureUrl = $Remote
                $env:GH_TOKEN = 'local-git-test'
                $params = @{ Init = $Init; Cases = @(@{ caseId = '81-109'; head = $Head }); Confirm = $false }
                { Reset-ReleaseFixtureRuntime @params -ExpectedHead ('d' * 40) } | Should -Throw
                (git "--git-dir=$Remote.git" rev-parse refs/heads/main) | Should -BeExactly $Head
                (git "--git-dir=$Remote.git" rev-parse refs/heads/release-fixture/81-109) | Should -BeExactly $Head
                Reset-ReleaseFixtureRuntime @params -ExpectedHead $Head
            } finally {
                $script:fixtureUrl = $url
                $env:GH_TOKEN = $token
            }
        }
        (git "--git-dir=$remote.git" rev-parse refs/heads/main) | Should -BeExactly $init
        @(git "--git-dir=$remote.git" for-each-ref --format='%(refname)' refs/heads) | Should -Be @('refs/heads/main')
        @(git "--git-dir=$remote.git" ls-tree -r --name-only refs/heads/main) | Should -Be @('README.md')
    }
}
