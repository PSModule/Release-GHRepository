Set-Variable -Name runtimeRepo -Value 'PSModule/Release-GHRepository-Test-Runtime' -Option ReadOnly
$runtimeScenarios = @(
    'one-step', 'legacy-no-release', 'legacy-auto-off', 'legacy-patch', 'legacy-minor', 'legacy-auto-on',
    'legacy-settings', 'legacy-major', 'legacy-prerelease'
)

function Get-ReleaseFixtureRuntimeContext {
    <#
        .SYNOPSIS
        Read the identity registered for the protected producer workflow.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param()

    $workflow = "$producerRepo/.github/workflows/Fixture-Lifecycle.yml@refs/heads/main"
    if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_WORKFLOW_REF -cne $workflow -or
        $env:GITHUB_REPOSITORY -cne $producerRepo -or $env:GITHUB_REF -cne 'refs/heads/main' -or
        $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
        $env:GITHUB_RUN_ID -cnotmatch '\A[1-9][0-9]*\z' -or $env:GITHUB_RUN_ATTEMPT -cnotmatch '\A[1-9][0-9]*\z') {
        throw 'Run Fixture Lifecycle only by manual dispatch on protected producer main.'
    }
    $id = 0L
    $appId = 0L
    $botId = 0L
    if (-not [long]::TryParse($env:RELEASE_FIXTURE_RUNTIME_ID, [ref] $id) -or $id -le 0 -or $id -eq 1477027955 -or
        -not [long]::TryParse($env:RELEASE_FIXTURE_APP_ID, [ref] $appId) -or $appId -le 0 -or $appId -eq 4528702 -or
        -not [long]::TryParse($env:RELEASE_FIXTURE_BOT_ID, [ref] $botId) -or $botId -le 0 -or
        $env:RELEASE_FIXTURE_APP_SLUG -cnotmatch '\A[a-z0-9]+(?:-[a-z0-9]+)*\z' -or
        $env:RELEASE_FIXTURE_INIT -cnotmatch $shaPattern) {
        throw 'Register the dedicated fixture repository, installation, bot, and README-only init commit first.'
    }
    @{
        repositoryId = $id
        appId        = $appId
        botId        = $botId
        botLogin     = "$env:RELEASE_FIXTURE_APP_SLUG[bot]"
        init         = $env:RELEASE_FIXTURE_INIT
        run          = $env:GITHUB_RUN_ID
        attempt      = $env:GITHUB_RUN_ATTEMPT
        artifact     = "release-fixture-evidence-$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
    }
}

function Assert-ReleaseFixtureRuntimeProtection {
    <#
        .SYNOPSIS
        Verify that only the registered App can move the runtime default branch.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Context
    )

    $rules = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/rules/branches/main" -Paged)
    $ids = @($rules | ForEach-Object { $_['ruleset_id'] } | Sort-Object -Unique)
    $updates = @($rules | Where-Object { $_['type'] -ceq 'update' })
    if ($ids.Count -ne 1 -or $ids[0] -notmatch '\A[1-9][0-9]*\z' -or
        $updates.Count -ne 1 -or $updates[0]['parameters']?['update_allows_fetch_and_merge'] -cne $false -or
        'deletion' -cnotin $rules.type) {
        throw 'The runtime main branch must have one active ruleset that restricts updates and deletion.'
    }
    $path = "$fixtureApi/rulesets/$($ids[0])"
    $owner = Invoke-ReleaseFixtureRequest -Path $path
    $condition = $owner['conditions']?['ref_name']
    if ($owner['source_type'] -cne 'Repository' -or $owner['source'] -cne $fixtureRepo -or
        $owner['enforcement'] -cne 'active' -or $owner['current_user_can_bypass'] -cne 'always' -or
        ${condition}?['include'] -isnot [array] -or $condition.include.Count -ne 1 -or
        $condition.include[0] -cne 'refs/heads/main') {
        throw 'The fixture installation cannot bypass the active runtime ruleset for both setup and reset.'
    }
    $policy = $owner
    if ($owner['bypass_actors'] -isnot [array] -and $env:RELEASE_FIXTURE_RULES_TOKEN) {
        $policy = Invoke-ReleaseFixtureRequest -Path $path -TokenVariable 'RELEASE_FIXTURE_RULES_TOKEN'
    }
    $actors = $policy['bypass_actors']
    if ($policy['id'] -ne $ids[0] -or $actors -isnot [array] -or $actors.Count -ne 1 -or
        $actors[0]['actor_type'] -cne 'Integration' -or $actors[0]['actor_id'] -ne $Context.appId -or
        $actors[0]['bypass_mode'] -cne 'always') {
        throw 'The dedicated fixture App must be the only runtime ruleset bypass actor, in always mode.'
    }
}

function Get-ReleaseFixtureInitTree {
    <#
        .SYNOPSIS
        Require the registered init commit to contain only the versioned infrastructure README.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Init
    )

    $tree = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/trees/${Init}?recursive=1"
    $expected = Get-ReleaseFixtureSeed
    if ($tree['sha'] -cnotmatch $shaPattern -or $tree['truncated'] -cne $false -or
        $tree['tree'] -isnot [array] -or $tree.tree.Count -ne 1 -or $tree.tree[0]['path'] -cne 'README.md' -or
        $tree.tree[0]['mode'] -cne '100644' -or $tree.tree[0]['type'] -cne 'blob' -or
        $tree.tree[0]['sha'] -cne $expected['README.md']) {
        throw "Fixture init $Init must contain only the versioned README.md."
    }
    $tree.sha
}

function Assert-ReleaseFixtureRuntimeRefInventory {
    <#
        .SYNOPSIS
        Require main and allow only remaining exact heads of verified cases.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Main,

        [Parameter()]
        [AllowEmptyCollection()]
        [object[]] $Cases = @()
    )

    $expected = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $expected.Add('refs/heads/main', $Main)
    foreach ($item in $Cases) {
        $expected.Add("refs/heads/release-fixture/$($item.case.caseId)", $item.case.head)
    }
    $refs = @(Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/matching-refs/heads/" -Paged)
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($ref in $refs) {
        if ($ref['ref'] -isnot [string] -or -not $seen.Add($ref.ref) -or -not $expected.ContainsKey($ref.ref) -or
            $ref['object']?['type'] -cne 'commit' -or $ref['object']?['sha'] -cne $expected[$ref.ref]) {
            throw "Unexpected fixture branch or head: $($ref['ref'])"
        }
    }
    if (-not $seen.Contains('refs/heads/main')) { throw 'GitHub did not return the expected runtime main ref.' }
}

function Get-ReleaseFixtureRuntimeLabel {
    <#
        .SYNOPSIS
        Read label identities for an exact inventory comparison.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param()

    $ids = [System.Collections.Generic.HashSet[long]]::new()
    foreach ($label in (Invoke-ReleaseFixtureRequest -Path "$fixtureApi/labels" -Paged)) {
        if ($label['id'] -isnot [long] -or $label.id -le 0 -or -not $ids.Add($label.id) -or
            $label['name'] -isnot [string] -or [string]::IsNullOrWhiteSpace($label.name)) {
            throw 'GitHub did not return a unique label identity.'
        }
        @{ name = $label.name; id = $label.id }
    }
}

function Assert-ReleaseFixtureRuntimeLabelInventory {
    <#
        .SYNOPSIS
        Check the original label inventory plus only the recorded batch labels.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Batch,

        [Parameter()]
        [switch] $InitialOnly
    )

    $expected = @($Batch.initialLabels)
    if (-not $InitialOnly) { $expected += $Batch.labels }
    $actual = @(Get-ReleaseFixtureRuntimeLabel)
    if ($actual.Count -ne $expected.Count) { throw 'The fixture label inventory changed.' }
    foreach ($label in $expected) {
        if (@($actual | Where-Object { $_.id -eq $label['id'] -and $_.name -ceq $label['name'] }).Count -ne 1) {
            throw "The fixture label $($label['name']) no longer has its recorded identity."
        }
    }
}

function New-ReleaseFixtureSetupCommit {
    <#
        .SYNOPSIS
        Build a commit with the producer-owned runtime files without changing a ref.
    #>
    [OutputType([string])]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string] $Init,

        [Parameter(Mandatory)]
        [string] $Tree
    )

    if (-not $PSCmdlet.ShouldProcess($fixtureRepo, 'Stage transient test files')) { return }
    $expected = Get-ReleaseFixtureSeed
    $files = @(foreach ($entry in $runtimeFiles.GetEnumerator()) {
            if ($entry.Key -ceq 'README.md') { continue }
            $blob = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/git/blobs" -Body @{
                content  = [Convert]::ToBase64String($entry.Value)
                encoding = 'base64'
            }
            if ($blob['sha'] -cne $expected[$entry.Key]) { throw "GitHub did not stage the expected blob for $($entry.Key)." }
            @{ path = $entry.Key; type = 'blob'; mode = '100644'; sha = $blob.sha }
        })
    $setupTree = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/git/trees" -Body @{ base_tree = $Tree; tree = $files }
    if ($setupTree['sha'] -cnotmatch $shaPattern) { throw 'GitHub did not create the setup tree.' }
    $commit = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/git/commits" -Body @{
        message = 'Install the transient release fixture'
        tree    = $setupTree.sha
        parents = @($Init)
    }
    if ($commit['sha'] -cnotmatch $shaPattern -or $commit['tree']?['sha'] -cne $setupTree.sha -or
        $commit['parents'] -isnot [array] -or $commit.parents.Count -ne 1 -or $commit.parents[0]['sha'] -cne $Init) {
        throw 'GitHub did not create setup as a child of the initialized fixture.'
    }
    Assert-ReleaseFixtureSeed -Main $commit.sha -WithoutCases
    $commit.sha
}

function Assert-ReleaseFixtureRuntimeBatch {
    <#
        .SYNOPSIS
        Bind the recorded batch to the registered fixture and this workflow attempt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Batch
    )

    $context = Get-ReleaseFixtureRuntimeContext
    if ($null -eq $runtimeFiles -or $fixtureRepo -cne $runtimeRepo -or $Batch.Count -ne 8 -or
        $Batch['init'] -cne $context.init -or $Batch['run'] -cne $context.run -or $Batch['attempt'] -cne $context.attempt -or
        $Batch['setup'] -isnot [string] -or $Batch.setup -cnotmatch $shaPattern -or $Batch.setup -ceq $Batch.init -or
        $Batch['main'] -isnot [string] -or $Batch.main -cnotmatch $shaPattern -or
        $Batch['cases'] -isnot [array] -or $Batch.cases.Count -gt $runtimeScenarios.Count -or
        $Batch['initialLabels'] -isnot [array] -or $Batch['labels'] -isnot [array]) {
        throw 'The batch does not match the registered runtime and this workflow attempt.'
    }
    $allowed = $legacyScenarioLabels.Values | Where-Object { $_ }
    $labels = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($label in $Batch.initialLabels) {
        if ($label['name'] -in $allowed -or -not $labels.Add($label['name'])) { throw 'Invalid initial label inventory.' }
    }
    foreach ($label in $Batch.labels) {
        if ($label['name'] -cnotin $allowed -or -not $labels.Add($label['name'])) { throw 'Invalid batch-owned label inventory.' }
    }
    Assert-ReleaseFixtureRepository -Runtime
    Assert-ReleaseFixtureRuntimeProtection -Context $context
    $null = Get-ReleaseFixtureInitTree -Init $Batch.init
    $commit = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/commits/$($Batch.setup)"
    if ($commit['sha'] -cne $Batch.setup -or $commit['parents'] -isnot [array] -or
        $commit.parents.Count -ne 1 -or $commit.parents[0]['sha'] -cne $Batch.init) {
        throw 'The setup commit does not have the registered init as its only parent.'
    }
    Assert-ReleaseFixtureSeed -Main $Batch.setup -WithoutCases
}

function Get-ReleaseFixtureRuntimeCaseId {
    <#
        .SYNOPSIS
        Bind each case branch to its workflow attempt and position in the batch.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Batch,

        [Parameter(Mandatory)]
        [int] $Index
    )

    "$($Batch.run)-$(([bigint] $Batch.attempt * 100) + $Index + 1)"
}

function Assert-ReleaseFixtureRuntimeSeries {
    <#
        .SYNOPSIS
        Prove that only the verified batch prefix advanced main since setup.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Batch,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Cases
    )

    $head = $Batch.setup
    for ($index = 0; $index -lt $Cases.Count; $index++) {
        $case = $Cases[$index].case
        if ($case.caseId -cne (Get-ReleaseFixtureRuntimeCaseId -Batch $Batch -Index $index) -or
            $case.scenario -cne $runtimeScenarios[$index] -or $case.candidate -cne $legacyBaseline -or $case.parent -cne $head) {
            throw "Fixture pull request $($case.url) is not the next verified case after $head."
        }
        if ($case['activity'] -ceq 'closed') { $head = $case.source }
    }
    if ($head -cne $Batch.main) { throw "The runtime head must be the end of the verified case series at $head." }
}

function Wait-ReleaseFixtureIdle {
    <#
        .SYNOPSIS
        Wait for fixture workflows to finish after their last report.
    #>
    [CmdletBinding()]
    param()

    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    while ($active = Get-ActiveReleaseFixtureRun -Path "$fixtureApi/actions/runs") {
        if ($elapsed.Elapsed.TotalMinutes -ge 10) { throw "Fixture workflows did not finish: $active" }
        Start-Sleep -Seconds 10
    }
}

function Get-ReleaseFixtureEvidenceIdentity {
    <#
        .SYNOPSIS
        Identify the archive's exact reports and removable resources.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Plan
    )

    "$($Plan.repositoryId):$($Plan.init):$($Plan.setup):$($Plan.main)"
    foreach ($item in $Plan.cases) {
        $body = [Text.Encoding]::UTF8.GetBytes($item.comment.body)
        "$($item.case.number):$($item.comment.id):$([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($body)))"
    }
    foreach ($item in $Plan.remove) { "$($item.releaseId):$($item.tag):$($item.commit):$($item.prerelease)" }
    foreach ($label in $Plan.labels) { "label:$($label.id):$($label.name)" }
}

function Reset-ReleaseFixtureRuntime {
    <#
        .SYNOPSIS
        Restore only runtime main and remove the exact batch branch heads.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string] $ExpectedHead,

        [Parameter(Mandatory)]
        [string] $Init,

        [Parameter()]
        [AllowEmptyCollection()]
        [object[]] $Cases = @()
    )

    if ($ExpectedHead -cnotmatch $shaPattern -or $Init -cnotmatch $shaPattern) {
        throw 'Runtime reset requires exact commit SHAs.'
    }
    if (-not $PSCmdlet.ShouldProcess($fixtureRepo, "Reset main to $Init and remove verified case refs")) { return }
    $heads = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($case in $Cases) {
        if ($case.caseId -cnotmatch '\A[1-9][0-9]*-[1-9][0-9]*\z' -or $case.head -cnotmatch $shaPattern) {
            throw 'Fixture ref cleanup requires an exact case ID and head SHA.'
        }
        $heads.Add("refs/heads/release-fixture/$($case.caseId)", $case.head)
    }
    $token = [Environment]::GetEnvironmentVariable('GH_TOKEN')
    if ([string]::IsNullOrWhiteSpace($token)) { throw 'GH_TOKEN must be set for fixture ref reset.' }
    $gitDirectory = [IO.Directory]::CreateTempSubdirectory('release-fixture-git-').FullName
    $ref = 'refs/heads/main'
    $authorization = [Environment]::GetEnvironmentVariable('RELEASE_FIXTURE_GIT_AUTH')
    $terminal = [Environment]::GetEnvironmentVariable('GIT_TERMINAL_PROMPT')
    try {
        $credentials = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("x-access-token:$token"))
        $env:RELEASE_FIXTURE_GIT_AUTH = "Authorization: Basic $credentials"
        $env:GIT_TERMINAL_PROMPT = '0'
        $PSNativeCommandUseErrorActionPreference = $true
        $null = git init --bare --quiet $gitDirectory
        $git = @("--git-dir=$gitDirectory", '--config-env=http.https://github.com/.extraheader=RELEASE_FIXTURE_GIT_AUTH')
        $null = git @git fetch --quiet --depth=1 --no-tags "$fixtureUrl.git" $Init
        if ((git @git rev-parse FETCH_HEAD) -cne $Init) { throw "Git did not fetch the registered init $Init." }
        $leases = [System.Collections.Generic.List[string]]::new()
        $updates = [System.Collections.Generic.List[string]]::new()
        $leases.Add("--force-with-lease=${ref}:$ExpectedHead")
        $updates.Add("${Init}:$ref")
        if ($heads.Count -gt 0) {
            $names = @($heads.Keys)
            foreach ($line in (git @git ls-remote --refs "$fixtureUrl.git" @names)) {
                $sha, $name = $line -split "`t", 2
                if (-not $name -or -not $heads.ContainsKey($name) -or $sha -cne $heads[$name]) {
                    throw "A fixture case ref changed after verification: $name"
                }
                $leases.Add("--force-with-lease=${name}:$sha")
                $updates.Add(":$name")
            }
        }
        $null = git @git push --quiet --no-follow-tags --atomic @leases "$fixtureUrl.git" @updates
        $verify = @($ref) + @($heads.Keys)
        $actual = @(git @git ls-remote --refs "$fixtureUrl.git" @verify)
        if ($actual.Count -ne 1 -or $actual[0] -cne "$Init`t$ref") {
            throw 'Git did not confirm the init ref and removal of the batch case refs.'
        }
    } finally {
        $env:RELEASE_FIXTURE_GIT_AUTH = $authorization
        $env:GIT_TERMINAL_PROMPT = $terminal
        Remove-Item -LiteralPath $gitDirectory -Recurse -Force
    }
}

function Invoke-ReleaseFixtureRuntimeStage {
    <#
        .SYNOPSIS
        Install, exercise, archive, or clean the registered fixture under the producer lock.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Run', 'Plan', 'Cleanup')]
        [string] $Stage,

        [Parameter(Mandatory)]
        [string] $Directory,

        [Parameter(Mandatory)]
        [hashtable] $Context,

        [Parameter()]
        [AllowEmptyString()]
        [string] $ArtifactId
    )

    if (-not $PSCmdlet.ShouldProcess($fixtureRepo, "Run fixture lifecycle stage '$Stage'")) { return }
    $batchPath = Join-Path -Path $Directory -ChildPath 'batch.json'
    $planPath = Join-Path -Path $Directory -ChildPath 'plan.json'
    if ($Stage -ceq 'Run') {
        Assert-ReleaseFixtureRepository -Runtime
        Assert-ReleaseFixtureRuntimeProtection -Context $Context
        $releases = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/immutable-releases"
        if ($releases['enabled'] -isnot [bool] -or $releases.enabled) {
            throw 'The fixture must allow mutable releases so the batch can be removed.'
        }
        $init = $Context.init
        $tree = Get-ReleaseFixtureInitTree -Init $init
        Wait-ReleaseFixtureIdle
        Assert-ReleaseFixtureRuntimeRefInventory -Main $init
        $null = Get-ReleaseFixtureCleanupInventory -Main $init -Release @() -Tag @()
        $labels = @($legacyScenarioLabels.Values | Where-Object { $_ } | Sort-Object -Unique)
        $original = @(Get-ReleaseFixtureRuntimeLabel)
        if (@($original | Where-Object { $_.name -in $labels }).Count -ne 0) {
            throw 'A reserved test label already exists. Inspect the previous fixture run.'
        }
        if (Test-Path -LiteralPath $Directory) { throw "The batch evidence directory already exists: $Directory" }
        $null = New-Item -Path $Directory -ItemType Directory
        $setup = New-ReleaseFixtureSetupCommit -Init $init -Tree $tree -Confirm:$false
        $batch = @{
            init = $init; setup = $setup; main = $setup; run = $Context.run; attempt = $Context.attempt
            cases = @(); initialLabels = $original; labels = @()
        }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding utf8
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value 'initialized=true' -Encoding utf8
        Assert-ReleaseFixtureRuntimeRefInventory -Main $init
        $ref = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/git/refs/heads/main" -Method PATCH -Body @{ sha = $setup; force = $false }
        if ($ref['ref'] -cne 'refs/heads/main' -or $ref['object']?['sha'] -cne $setup) {
            throw 'GitHub did not install the transient fixture at the expected setup commit.'
        }
        foreach ($name in $labels) {
            $label = Invoke-ReleaseFixtureRequest -Method POST -Path "$fixtureApi/labels" -Body @{ name = $name; color = 'eeeeee' }
            if ($label['name'] -cne $name -or $label['id'] -isnot [long] -or $label.id -le 0) {
                throw "Could not verify the identity of fixture label $name."
            }
            $batch.labels += @{ name = $label.name; id = $label.id }
            $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding utf8
        }
        Assert-ReleaseFixtureRuntimeLabelInventory -Batch $batch
    } else {
        $batch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
        Assert-ReleaseFixtureRuntimeBatch -Batch $batch
    }
    if ($Stage -ceq 'Plan') {
        Wait-ReleaseFixtureIdle
        Invoke-ReleaseFixtureCleanup -BatchPath $batchPath | ConvertTo-Json -Depth 30 |
            Set-Content -LiteralPath $planPath -Encoding utf8
        return
    }
    if ($Stage -ceq 'Cleanup') {
        if ($ArtifactId -cnotmatch '\A[1-9][0-9]*\z' -or -not (Test-Path -LiteralPath $planPath -PathType Leaf)) {
            throw 'Cleanup requires the retained evidence artifact and a verified plan.'
        }
        $artifact = Invoke-ReleaseFixtureRequest -Path "$producerApi/actions/artifacts/$ArtifactId" `
            -TokenVariable 'RELEASE_FIXTURE_PRODUCER_TOKEN'
        if ($artifact['id'] -ne $ArtifactId -or $artifact['expired'] -cne $false -or $artifact['name'] -cne $Context.artifact -or
            $artifact['workflow_run']?['id'] -ne $Context.run) {
            throw 'The evidence artifact is not retained for this workflow attempt.'
        }
        $evidencePath = Join-Path -Path $Directory -ChildPath 'apply-evidence.json'
        $remove = @{ BatchPath = $batchPath; ReviewedPlanPath = $planPath; EvidencePath = $evidencePath; Apply = $true }
        $completed = Invoke-ReleaseFixtureCleanup @remove -Confirm:$false
        Assert-ReleaseFixtureRuntimeProtection -Context $Context
        Assert-ReleaseFixtureCleanupIdle
        Assert-ReleaseFixtureRuntimeRefInventory -Main $batch.main -Cases $completed.cases
        $cases = @($completed.cases | ForEach-Object { $_.case })
        Reset-ReleaseFixtureRuntime -ExpectedHead $batch.main -Init $batch.init -Cases $cases -Confirm:$false
        foreach ($label in @($batch.labels)) {
            Assert-ReleaseFixtureRuntimeLabelInventory -Batch $batch
            $encoded = [uri]::EscapeDataString($label.name)
            Invoke-ReleaseFixtureRequest -Method DELETE -Path "$fixtureApi/labels/$encoded"
            $batch.labels = @($batch.labels | Where-Object { $_.id -ne $label.id })
        }
        $null = Get-ReleaseFixtureCleanupInventory -Main $batch.init -Release @() -Tag @()
        $null = Get-ReleaseFixtureInitTree -Init $batch.init
        Assert-ReleaseFixtureRuntimeRefInventory -Main $batch.init
        Assert-ReleaseFixtureRuntimeLabelInventory -Batch $batch -InitialOnly
        Write-Information -MessageData "Reset the fixture to the README-only init $($batch.init). No releases or tags remain." `
            -InformationAction Continue
        return
    }

    $progress = {
        param($Line)
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value "- $Line" -Encoding utf8
        Write-Information -MessageData $Line -InformationAction Continue
    }
    for ($index = 0; $index -lt $runtimeScenarios.Count; $index++) {
        $run = @{
            Scenario     = $runtimeScenarios[$index]
            CaseId       = Get-ReleaseFixtureRuntimeCaseId -Batch $batch -Index $index
            ExpectedMain = $batch.main
            Runtime      = $true
            Progress     = $progress
        }
        $result = Invoke-ReleaseFixtureLegacyScenario @run -Confirm:$false
        $report = $result.report
        $case = $result.case
        if ($index -eq 0 -and $report.tag -cne 'v0.0.1') {
            throw 'The first case must publish v0.0.1 in the empty fixture.'
        }
        $releaseId = $null
        if ($report.tag) {
            $tag = [uri]::EscapeDataString($report.tag)
            $release = Invoke-ReleaseFixtureRequest -Path "$fixtureApi/releases/tags/$tag"
            if ($release['id'] -isnot [long] -or $release.id -le 0 -or $release['tag_name'] -cne $report.tag) {
                throw "Could not verify the release ID for $($report.tag)."
            }
            $releaseId = $release.id
        }
        $caseEvidence = Join-Path -Path $Directory -ChildPath "$($run.CaseId).json"
        $result | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $caseEvidence -Encoding utf8
        $batch.cases += @{ pullRequest = $case.number; candidate = $case.candidate; releaseId = $releaseId }
        if ($case['activity'] -ceq 'closed') { $batch.main = $case.source }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding utf8
    }
}

function Invoke-ReleaseFixtureLifecycle {
    <#
        .SYNOPSIS
        Limit one hosted lifecycle stage to the approved README-only runtime.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Run', 'Plan', 'Cleanup')]
        [string] $Stage,

        [Parameter(Mandatory)]
        [string] $Directory,

        [Parameter()]
        [AllowEmptyString()]
        [string] $ArtifactId
    )

    $context = Get-ReleaseFixtureRuntimeContext
    if (-not $PSCmdlet.ShouldProcess($runtimeRepo, "Run fixture lifecycle stage '$Stage'")) { return }
    $scope = 'fixtureRepo', 'fixtureApi', 'fixtureUrl', 'fixtureId', 'fixtureBotId', 'fixtureBotLogin', 'runtimeFiles'
    $saved = @(Get-Variable -Name $scope -Scope Script | ForEach-Object { @{ Name = $_.Name; Value = $_.Value } })
    try {
        $script:fixtureRepo = $runtimeRepo
        $script:fixtureApi = "/repos/$runtimeRepo"
        $script:fixtureUrl = "https://github.com/$runtimeRepo"
        $script:fixtureId = $context.repositoryId
        $script:fixtureBotId = $context.botId
        $script:fixtureBotLogin = $context.botLogin
        $script:runtimeFiles = Get-ReleaseFixtureRuntimeFiles -RepositoryId $fixtureId -BotId $fixtureBotId -BotLogin $fixtureBotLogin
        $readme = Join-Path -Path (Split-Path -Path $seedRoot -Parent) -ChildPath 'runtime' -AdditionalChildPath 'README.md'
        $runtimeFiles.Add('README.md', [IO.File]::ReadAllBytes($readme))
        Invoke-ReleaseFixtureRuntimeStage -Stage $Stage -Directory $Directory -Context $context -ArtifactId $ArtifactId -Confirm:$false
    } finally {
        foreach ($variable in $saved) { Set-Variable @variable -Scope Script }
    }
}
