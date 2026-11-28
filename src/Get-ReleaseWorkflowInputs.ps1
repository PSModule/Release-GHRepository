#Requires -Version 7.2
#Requires -Modules powershell-yaml

<#
    .SYNOPSIS
    Read the supported inputs from the local release workflow.

    .DESCRIPTION
    Select the stable publisher for the target branch. Read literal policy inputs
    and verify any ReleasePlan handoff without evaluating workflow expressions.

    .OUTPUTS
    System.Collections.IDictionary
#>
[OutputType([System.Collections.IDictionary])]
[CmdletBinding()]
param(
    # The candidate publisher workflow file.
    [Parameter(Mandatory)]
    [string] $Path,

    # The pull request target branch, without refs/heads/.
    [Parameter(Mandatory)]
    [string] $TargetBranch,

    # The settings supported by the same action that publishes.
    [Parameter(Mandatory)]
    [string[]] $SettingNames
)

$ErrorActionPreference = 'Stop'
$workflow = ConvertFrom-Yaml -Yaml ([IO.File]::ReadAllText($Path)) -Ordered
$trigger = $workflow.on.push
if ($trigger -isnot [System.Collections.IDictionary]) {
    throw 'The release workflow must have a supported push trigger for stable publication.'
}
foreach ($filter in $trigger.GetEnumerator()) {
    if ($filter.Key -cne 'branches') {
        throw "The release workflow has an unsupported push filter [$($filter.Key)]."
    }
}
if ($trigger.branches -isnot [System.Collections.IList] -or
    @($trigger.branches | Where-Object { $_ -isnot [string] -or $_ -match '[!+*?\[\]\\]' }).Count -gt 0) {
    throw 'The release workflow has an unsupported branch filter. List the target branch names literally.'
}
if ($trigger.branches -cnotcontains $TargetBranch) {
    throw "The release workflow does not handle [$TargetBranch] with an explicit push branch filter."
}

$job = $workflow.jobs.PublishStable
if ($job -isnot [System.Collections.IDictionary]) {
    throw 'The release workflow must define a PublishStable job.'
}
$publisher = @($job.steps | Where-Object { $_.uses -ceq './' })
if ($publisher.Count -ne 1) {
    throw 'The release workflow must have exactly one local action invocation in the PublishStable job.'
}
$usesPlan = $job.needs -ccontains 'Plan'
$condition = "github.event_name == 'push' && github.ref_name == github.event.repository.default_branch"
if ($usesPlan) {
    $condition += " && needs.Plan.outputs.Decision == 'release'"
}
if ($job.if -isnot [string] -or ($job.if.Trim() -replace '\s+', ' ') -cnotin @($condition, ('${{ ' + $condition + ' }}'))) {
    throw ('The release check cannot resolve the conditional stable publisher. ' +
        'Require a default-branch push and, when staged, a release decision from Plan.')
}
if ($publisher[0].Contains('if') -or $job.Contains('strategy')) {
    throw 'The release check cannot resolve a conditional publisher step or a matrix of publisher inputs.'
}

$checkouts = @(foreach ($step in $job.steps) {
        if ([object]::ReferenceEquals($step, $publisher[0])) {
            break
        }
        if ($step.uses -clike 'actions/checkout@*') {
            $step
        }
    })
if ($checkouts.Count -ne 1 -or $checkouts[0].Contains('if')) {
    throw 'The release check requires one unconditional checkout before the local publisher.'
}
if ($checkouts[0].Contains('with')) {
    $checkoutInputs = $checkouts[0].with
    if ($checkoutInputs -isnot [System.Collections.IDictionary]) {
        throw 'The publisher checkout with block must contain a mapping.'
    }
    if ($checkoutInputs.Contains('repository') -and
        ($checkoutInputs.repository -isnot [string] -or $checkoutInputs.repository -cne '${{ github.repository }}')) {
        throw 'The publisher checkout must use the current repository.'
    }
    if (($checkoutInputs.Contains('path') -and $checkoutInputs.path -cnotin @('.', './')) -or $checkoutInputs.Contains('sparse-checkout')) {
        throw 'The publisher checkout must use the workspace root without a sparse checkout.'
    }
    if ($checkoutInputs.Contains('ref') -and
        ($checkoutInputs.ref -isnot [string] -or $checkoutInputs.ref -cne '${{ github.sha }}')) {
        throw 'The publisher checkout ref must be the exact pushed commit.'
    }
}

$inputs = @{}
$overrides = if ($publisher[0].Contains('with')) { $publisher[0].with } else { @{} }
if ($overrides -isnot [System.Collections.IDictionary]) {
    throw 'The publisher with block must contain a mapping of inputs.'
}
if ($usesPlan -and -not $overrides.Contains('ReleasePlan')) {
    throw 'The staged publisher must take ReleasePlan from the Plan job.'
}
foreach ($override in $overrides.GetEnumerator()) {
    $key = $override.Key
    $value = $override.Value
    if ($key -ceq 'ReleasePlan') {
        if (-not $usesPlan -or $value -cne '${{ needs.Plan.outputs.ReleasePlan }}') {
            throw 'The staged publisher must take ReleasePlan from the Plan job.'
        }
        continue
    }
    $name = @($SettingNames + 'SettingsFilePath').Where({ $_ -eq $key }, 'First')[0]
    if (-not $name) {
        throw "The publisher has an unsupported workflow input [$key]."
    }
    if ($inputs.ContainsKey($name)) {
        throw "The publisher specifies workflow input [$name] more than once."
    }

    if ($value -is [bool]) {
        $inputs[$name] = $value.ToString().ToLowerInvariant()
    } elseif ($value -is [string] -and -not $value.Contains('${{')) {
        $inputs[$name] = $value
    } else {
        throw "Use a literal string or Boolean for publisher input [$name]."
    }
}
$inputs
