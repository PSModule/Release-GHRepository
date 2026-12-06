function Get-ReleaseFixtureCase {
    <#
    .SYNOPSIS
    Finds the case for a Shelly pull request or its exact squash commit.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [ValidateSet('pull_request', 'push')]
        [string] $EventName,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $Source,

        [Parameter(Mandatory)]
        [ValidateSet('main', 'release-fixture-runtime', IgnoreCase = $false)]
        [string] $DefaultBranch,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.IDictionary[]] $PullRequests
    )

    $associated = @(
        $PullRequests | Where-Object {
            $_.base.ref -ceq $DefaultBranch -and $_.base.repo.id -eq 1477027955 -and $_.head.repo.id -eq 1477027955 -and
            ($EventName -ceq 'pull_request' -or ($_.merged_at -and $_.merge_commit_sha -ceq $Source))
        }
    )
    if ($associated.Count -eq 0) { return }
    if ($associated.Count -ne 1) { throw 'Expected one fixture pull request for the run commit.' }

    $pullRequest = $associated[0]
    $branch = [string] $pullRequest.head.ref
    if (-not $branch.StartsWith('release-fixture/', [StringComparison]::Ordinal)) { return }
    if ($pullRequest.user.id -ne 314722336 -or $pullRequest.user.login -cne 'psmodule-s-shelly[bot]') {
        throw 'Only Shelly can open an integration case on a release-fixture branch.'
    }

    $caseRef = [regex]::Match($branch, '\Arelease-fixture/([1-9][0-9]*-[1-9][0-9]*)\z')
    if (-not $caseRef.Success -or $pullRequest.number -le 0 -or $pullRequest.head.sha -cnotmatch '\A[0-9a-f]{40}\z') {
        throw 'The case pull request must identify its run, attempt, number, and exact head SHA.'
    }

    $caseId = $caseRef.Groups[1].Value
    $casePath = Join-Path -Path $Path -ChildPath 'cases' -AdditionalChildPath "$caseId.json"
    $file = Get-Item -LiteralPath $casePath -ErrorAction Stop
    if ($file.PSIsContainer -or $file.LinkType -or $file.Length -gt 1024) {
        throw "Expected a small JSON case file for [$caseId]."
    }
    $case = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
    $contract = Get-Content -LiteralPath (Join-Path $Path 'FixtureContract.json') -Raw | ConvertFrom-Json -AsHashtable
    if ($contract.schema -ne 2 -or $contract.scenarios -isnot [System.Collections.IDictionary]) {
        throw 'The fixture contract must define schema 2 scenarios.'
    }
    if ($case -isnot [System.Collections.IDictionary] -or $case.Count -ne 2 -or $case.scenario -isnot [string]) {
        throw "Case [$caseId] must contain a supported scenario and a candidate SHA."
    }
    if ($case.candidate -isnot [string] -or $case.candidate -cnotmatch '\A[0-9a-f]{40}\z' -or $case.candidate -ceq ('0' * 40)) {
        throw "Case [$caseId] must pin a full lowercase candidate SHA."
    }
    # The published legacy action has no Mode or plan inputs. Legacy-Release-Test.yml owns these cases.
    if ($case.candidate -ceq '750abed0ecab02394554b610dc3aa191e75e3248') {
        if ($case.scenario -cne 'one-step' -and $case.scenario -cnotin $contract.legacyScenarios.Keys) {
            throw "Case [$caseId] must name a supported legacy scenario."
        }
        return
    }
    if ($case.scenario -cnotin $contract.scenarios.Keys) {
        throw "Case [$caseId] must name a supported candidate scenario."
    }
    if ($EventName -ceq 'push' -and $case.scenario -ceq 'missing-decision') {
        throw 'Close the missing-decision pull request without merging it.'
    }

    if ($pullRequest.labels -isnot [array]) { throw "GitHub did not return labels for case [$caseId]." }
    $labels = @($pullRequest.labels | ForEach-Object { $_.name } | Where-Object { $_ -like 'release:*' })
    $expectedLabel = $contract.scenarios[$case.scenario]
    if ($expectedLabel -and $labels.Count -eq 0 -and $EventName -ceq 'pull_request') {
        Write-Information "Case [$caseId] is waiting for [$expectedLabel]." -InformationAction Continue
        return
    }
    if ($expectedLabel) {
        if ($labels.Count -ne 1 -or $labels[0] -cne $expectedLabel) {
            throw "Case [$caseId] requires only the [$expectedLabel] release label."
        }
    } elseif ($labels.Count -ne 0) {
        throw "Case [$caseId] must have no release label."
    }

    [PSCustomObject]@{
        Id          = $caseId
        Scenario    = $case.scenario
        Candidate   = $case.candidate
        PullRequest = $pullRequest.number
        Head        = $pullRequest.head.sha
    }
}

Export-ModuleMember -Function Get-ReleaseFixtureCase
