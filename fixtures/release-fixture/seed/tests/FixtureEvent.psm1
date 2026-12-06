$ErrorActionPreference = 'Stop'

function Get-FixtureEventBranch {
    <#
    .SYNOPSIS
    Returns the default branch only for a fixture pull request or an ordinary push to that branch.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $EventPayload,

        [Parameter(Mandatory)]
        [ValidateSet('pull_request', 'push', IgnoreCase = $false)]
        [string] $EventName,

        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $Source
    )

    $defaultBranch = $EventPayload.repository.default_branch
    if ($defaultBranch -isnot [string] -or $defaultBranch -cnotin @('main', 'release-fixture-runtime')) {
        throw 'The event must identify main or release-fixture-runtime as the default branch.'
    }

    if ($EventName -ceq 'push') {
        foreach ($flag in 'forced', 'created', 'deleted') {
            if ($EventPayload[$flag] -isnot [bool] -or $EventPayload[$flag]) {
                throw "The push event must report [$flag] as false."
            }
        }
        if ("refs/heads/$defaultBranch" -cne $EventPayload.ref -or -not $Source -or $Source -cne $EventPayload.after) {
            throw 'The push must identify the exact commit on the default branch.'
        }
    } elseif ($defaultBranch -cne $EventPayload.pull_request.base.ref) {
        throw 'The pull request must target the default branch.'
    }

    $defaultBranch
}

Export-ModuleMember -Function Get-FixtureEventBranch
