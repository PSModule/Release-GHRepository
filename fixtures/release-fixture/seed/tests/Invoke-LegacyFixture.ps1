#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Select', 'Gate', 'Recheck', 'Verify')]
    [string] $Stage
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleaseInventory.psm1')
Import-Module (Join-Path $PSScriptRoot 'FixtureEvent.psm1')
Import-Module (Join-Path $PSScriptRoot 'LegacyCase.psm1')

if ($env:GITHUB_REPOSITORY -cne 'PSModule/Release-GHRepository-Test' -or $env:GITHUB_REPOSITORY_ID -ne '1477027955' -or
    $env:GITHUB_EVENT_NAME -cne 'pull_request') {
    throw 'This suite runs only for pull requests in PSModule/Release-GHRepository-Test.'
}
$repository = $env:GITHUB_REPOSITORY

function Get-GitHubCollection {
    <#
    .SYNOPSIS
    Reads every page of a list, including lists nested in response objects.
    #>
    param(
        [string] $Resource,
        [string] $ItemsProperty
    )

    $response = gh api --paginate --slurp "${Resource}?per_page=100"
    if ($LASTEXITCODE -ne 0) { throw "GitHub API read failed for [$Resource]." }

    $pages = ConvertFrom-Json -InputObject ($response -join "`n") -AsHashtable -NoEnumerate
    if ($pages -isnot [array] -or $pages.Count -eq 0) { throw "GitHub returned no pages for [$Resource]." }
    foreach ($page in $pages) {
        $items = $page
        if ($ItemsProperty) {
            if ($page -isnot [System.Collections.IDictionary]) { throw "GitHub returned an invalid page for [$Resource]." }
            $items = $page[$ItemsProperty]
        }
        if ($items -isnot [array]) { throw "GitHub returned an invalid item list for [$Resource]." }
        $items
    }
}

function Get-ReleaseInventory {
    <#
    .SYNOPSIS
    Reads the tag targets and release identities of the legacy repository.
    #>
    @{
        tags     = @(
            Get-GitHubCollection -Resource "repos/$repository/tags" | ForEach-Object {
                @{ name = $_.name; sha = $_.commit.sha }
            }
        )
        releases = @(
            Get-GitHubCollection -Resource "repos/$repository/releases" | ForEach-Object {
                @{ tag = $_.tag_name; id = $_.id; draft = $_.draft; prerelease = $_.prerelease }
            }
        )
    }
}

function Get-DefaultBranchSha {
    <#
    .SYNOPSIS
    Reads the current commit of the event's default branch in the fixed fixture.
    #>
    $sha = gh api "repos/$repository/git/ref/heads/$defaultBranch" --jq .object.sha
    if ($LASTEXITCODE -ne 0 -or $sha -cnotmatch '\A[0-9a-f]{40}\z') {
        throw "Could not read the default branch [$defaultBranch]."
    }
    $sha
}

function Get-CaseFile {
    <#
    .SYNOPSIS
    Reads the exact source bytes of a case file at the selected commit.
    #>
    param([string] $Id, [string] $Ref)

    $content = gh api -H 'Accept: application/vnd.github.raw+json' "repos/$repository/contents/tests/cases/${Id}.json?ref=$Ref"
    if ($LASTEXITCODE -ne 0) { throw "Could not read case [$Id] at [$Ref]." }
    $content -join "`n"
}

function Get-LegacyPublishStepLog {
    <#
    .SYNOPSIS
    Reads the exact publish step log from this run and attempt.
    #>
    if ($env:GITHUB_RUN_ID -cnotmatch '\A[1-9][0-9]*\z' -or $env:GITHUB_RUN_ATTEMPT -cnotmatch '\A[1-9][0-9]*\z') {
        throw 'The duplicate-release case requires a valid workflow run and attempt.'
    }
    $runPath = "repos/$repository/actions/runs/$env:GITHUB_RUN_ID/attempts/$env:GITHUB_RUN_ATTEMPT/jobs"
    $jobs = @(Get-GitHubCollection -Resource $runPath -ItemsProperty 'jobs' |
            Where-Object { $_.name -ceq 'Run the legacy action on the squash' })
    if ($jobs.Count -ne 1 -or $jobs[0].id -le 0 -or $jobs[0].status -cne 'completed' -or $jobs[0].conclusion -cne 'success' -or
        $jobs[0].head_sha -cne $env:FIXTURE_HEAD -or $jobs[0].run_id -ne $env:GITHUB_RUN_ID -or $jobs[0].run_attempt -ne $env:GITHUB_RUN_ATTEMPT) {
        throw 'Could not identify the completed publishing job for this run, attempt, and head.'
    }
    $steps = @($jobs[0].steps | Where-Object { $_.name -ceq 'Run with explicit labels or caller configuration' })
    if ($steps.Count -ne 1 -or $steps[0].number -le 0 -or $steps[0].status -cne 'completed') {
        throw 'Could not identify the legacy action step in the publishing job.'
    }
    $logUrl = "https://api.github.com/repos/$repository/actions/jobs/$($jobs[0].id)/steps/$($steps[0].number)/logs"
    $headers = @{ Authorization = "Bearer $env:GH_TOKEN"; 'X-GitHub-Api-Version' = '2026-03-10' }
    # PowerShell drops Authorization when it follows the GitHub log download redirect.
    $response = Invoke-WebRequest -Uri $logUrl -Headers $headers -MaximumRedirection 1 -AllowInsecureRedirect:$false `
        -ConnectionTimeoutSeconds 20 -OperationTimeoutSeconds 20
    $response.Content
}

$eventPayload = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json -AsHashtable
$defaultBranch = Get-FixtureEventBranch -EventPayload $eventPayload -EventName pull_request
$pullRequest = $eventPayload.pull_request
$isPrerelease = $eventPayload.action -ceq 'labeled'
$expectedDefaultBranchSha = if ($isPrerelease) { $pullRequest.base.sha } else { $env:FIXTURE_SOURCE }

function Assert-OpenPrereleaseHead {
    <#
    .SYNOPSIS
    Requires the live pull request to match the approved labeled event.
    #>
    $pull = gh api "repos/$repository/pulls/$($pullRequest.number)" | ConvertFrom-Json -AsHashtable
    if ($LASTEXITCODE -ne 0) { throw 'Could not read the open prerelease pull request.' }
    $labels = @($pull.labels | ForEach-Object { $_.name })
    if ($pull.number -ne $pullRequest.number -or $pull.state -cne 'open' -or $pull.merged -ne $false -or
        $pull.head.ref -cne $pullRequest.head.ref -or $pull.head.sha -cne $env:FIXTURE_SOURCE -or
        $pull.base.ref -cne $defaultBranch -or $pull.base.sha -cne $expectedDefaultBranchSha -or
        $pull.head.repo.id -ne 1477027955 -or $pull.base.repo.id -ne 1477027955 -or
        $labels.Count -ne 1 -or $labels[0] -cne 'prerelease') {
        throw 'The open prerelease pull request no longer matches its head, base, and label.'
    }
}

if ($Stage -ceq 'Select') {
    $caseId = [regex]::Match([string] $pullRequest.head.ref, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z').Groups[1].Value
    $source = $isPrerelease ? $pullRequest.head.sha : $pullRequest.merge_commit_sha
    if (-not $caseId -or $source -cnotmatch '\A[0-9a-f]{40}\z') { throw 'The pull request does not identify a case and source commit.' }

    $sourceCase = Get-CaseFile -Id $caseId -Ref $source
    if (-not (Test-LegacyCase -CaseJson $sourceCase)) {
        Write-Information "Case [$caseId] is not pinned to the legacy action. The candidate lane owns it." -InformationAction Continue
        return
    }

    $commit = gh api "repos/$repository/commits/$source" | ConvertFrom-Json -AsHashtable
    if ($LASTEXITCODE -ne 0) { throw "Could not read the source commit [$source]." }
    $headCase = if ($isPrerelease) { $sourceCase } else { Get-CaseFile -Id $caseId -Ref $pullRequest.head.sha }
    $case = Get-LegacyFixtureCase -EventPayload $eventPayload -Repository $repository `
        -RepositoryId ([long] $env:GITHUB_REPOSITORY_ID) -Commit $commit -CommitFiles @($commit.files) `
        -HeadCase $headCase -SourceCase $sourceCase

    # v2.0.3 lets this file override the workflow inputs. The path uses a backslash by default.
    foreach ($configuration in '.github/auto-release.yml', '.github\auto-release.yml') {
        if (Test-Path -LiteralPath $configuration) { throw "The legacy configuration [$configuration] must not exist." }
    }

    Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value @(
        "caseId=$($case.Id)"
        "candidate=$($case.Candidate)"
        "scenario=$($case.Scenario)"
        "pullRequest=$($case.PullRequest)"
        "head=$($case.Head)"
        "source=$($case.Source)"
    )
    return
}

if ($Stage -cin 'Gate', 'Recheck') {
    $head = git rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $head -cne $env:FIXTURE_SOURCE) { throw 'The checkout does not match the tested source.' }
    if ($isPrerelease) { Assert-OpenPrereleaseHead }
    $inventory = Get-ReleaseInventory
    $latestTag = ''
    if (@($inventory.releases).Count -gt 0) {
        $latestTag = gh api "repos/$repository/releases/latest" --jq .tag_name
        if ($LASTEXITCODE -ne 0) { throw 'Could not read the latest release.' }
    }
    $tagParams = @{
        DefaultBranchSha = Get-DefaultBranchSha
        Source           = $expectedDefaultBranchSha
        Inventory        = $inventory
        LatestTag        = $latestTag
        Scenario         = $env:FIXTURE_SCENARIO
        CaseId           = $env:FIXTURE_CASE_ID
    }
    $expectedTag = Get-LegacyExpectedTag @tagParams
    $before = Get-ReleaseInventoryFingerprint -Inventory $inventory
    if ($Stage -ceq 'Recheck') {
        if ($env:FIXTURE_BEFORE -cnotmatch '\A[A-F0-9]{64}\z' -or $before -cne $env:FIXTURE_BEFORE -or
            [string] $expectedTag -cne [string] $env:FIXTURE_EXPECTED_TAG -or
            ($env:FIXTURE_SCENARIO -ceq 'legacy-auto-off' -and $latestTag -cne $env:FIXTURE_DUPLICATE_TAG)) {
            throw 'The release or tag inventory changed after the publication gate.'
        }
        if (-not $isPrerelease) {
            # Stable v2.0.3 force-pushes all local tags even with aliases disabled.
            $localTags = @(git tag --list)
            if ($LASTEXITCODE -ne 0 -or $localTags.Count -ne 0) { throw 'The publishing checkout must not have local tags.' }
        }
    } else {
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value @(
            "before=$before"
            "expectedTag=$expectedTag"
        )
        if ($env:FIXTURE_SCENARIO -ceq 'legacy-auto-off') {
            Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "duplicateTag=$latestTag"
        }
    }
    return
}

$report = [ordered]@{
    schema       = 2
    caseId       = $env:FIXTURE_CASE_ID
    candidate    = $env:FIXTURE_CANDIDATE
    scenario     = $env:FIXTURE_SCENARIO
    event        = $env:GITHUB_EVENT_NAME
    activity     = $eventPayload.action
    source       = $env:FIXTURE_SOURCE
    head         = $env:FIXTURE_HEAD
    run          = "$env:GITHUB_SERVER_URL/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID"
    attempt      = $env:GITHUB_RUN_ATTEMPT
    ci           = $env:FIXTURE_CI
    testedSource = $env:FIXTURE_TESTED_SHA
    publish      = $env:FIXTURE_PUBLISH
    tag          = $null
    oracle       = 'failure'
    verified     = $false
}

try {
    if ($report.ci -cne 'success' -or $report.testedSource -cne $report.source) {
        throw "Expected CI to pass at the exact commit [$($report.source)]."
    }
    $expectedOutcome = $report.scenario -ceq 'legacy-auto-off' ? 'failure' : 'success'
    if ($env:FIXTURE_PUBLISH_JOB -cne 'success' -or $report.publish -cne $expectedOutcome) {
        throw "Expected the action step to report [$expectedOutcome] in a successful publishing job, not [$($report.publish)]."
    }
    if ((Get-DefaultBranchSha) -cne $expectedDefaultBranchSha) { throw 'The default branch moved during the run.' }

    $after = Get-ReleaseInventory
    $tag = $env:FIXTURE_EXPECTED_TAG
    if ($report.scenario -cin 'legacy-no-release', 'legacy-auto-off') {
        if ($tag) { throw 'A no-write case cannot have an expected tag.' }
    } elseif (-not $tag) {
        throw 'The gate did not supply an expected tag.'
    }
    Assert-ReleaseInventory -Before $env:FIXTURE_BEFORE -After $after -Source $report.source -ExpectedTag $tag -Prerelease:$isPrerelease
    if ($report.scenario -ceq 'legacy-auto-off') {
        Assert-LegacyDuplicateReleaseRejection -Tag $env:FIXTURE_DUPLICATE_TAG -Log (Get-LegacyPublishStepLog)
        $report.duplicateTag = $env:FIXTURE_DUPLICATE_TAG
    }
    if ($isPrerelease) {
        Assert-OpenPrereleaseHead
        $body = "The release [$tag]($env:GITHUB_SERVER_URL/$repository/releases/tag/$tag) has been created."
        $comments = @(Get-GitHubCollection -Resource "repos/$repository/issues/$env:FIXTURE_PR/comments" | Where-Object {
                $_.user.id -eq 41898282 -and $_.user.login -ceq 'github-actions[bot]' -and ([string] $_.body).Trim() -ceq $body
            })
        if ($comments.Count -ne 1) { throw "Expected one action comment linking to prerelease [$tag]." }
    }
    if ($tag) { $report.tag = $tag }
    $report.oracle = 'success'
    $report.verified = $true
} finally {
    $body = @('<!-- release-fixture-result -->', '```json', (ConvertTo-Json $report -Compress), '```') -join "`n"
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $body

    gh api --method POST "repos/$repository/issues/$env:FIXTURE_PR/comments" -f "body=$body" --silent
    if ($LASTEXITCODE -ne 0) { throw "Could not report the fixture result on PR [$env:FIXTURE_PR]." }
}
