# Static checks with PSScriptAnalyzer (saved to .devmodules: Save-Module PSScriptAnalyzer -Path .devmodules).
# Fails on Windows PowerShell 5.1 syntax breaks and a short list of rules that point at real bugs.
# Style rules (Write-Host, singular nouns, ShouldProcess) are not checked.
[CmdletBinding()]
param([string[]]$Path)
Set-StrictMode -Version 2.0
$root = Split-Path -Parent $PSScriptRoot
$devModules = Join-Path $root '.devmodules'
$env:PSModulePath = $devModules + ';' + $env:PSModulePath
if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
    Write-Host "PSScriptAnalyzer not found. Run: Save-Module PSScriptAnalyzer -Path .devmodules" -ForegroundColor Red
    exit 2
}
Import-Module PSScriptAnalyzer
# powershell.exe -File passes "a,b" as one string: split it here.
$Path = @($Path | ForEach-Object { $_ -split ',' } | Where-Object { $_ } | ForEach-Object { $_.Trim() })
if ($Path.Count -eq 0) {
    $Path = @(git -C $root ls-files '*.ps1' '*.psm1' | ForEach-Object { Join-Path $root $_ })
}
$rules = @(
    'PSUseCompatibleSyntax',
    'PSAvoidAssignmentToAutomaticVariable',
    'PSPossibleIncorrectComparisonWithNull',
    'PSPossibleIncorrectUsageOfAssignmentOperator',
    'PSPossibleIncorrectUsageOfRedirectionOperator',
    'PSUseDeclaredVarsMoreThanAssignments',
    'PSAvoidUsingCmdletAliases',
    'PSMisleadingBacktick',
    'PSAvoidDefaultValueSwitchParameter',
    'PSReservedCmdletChar',
    'PSReservedParams'
)
$settings = @{
    IncludeRules = $rules
    Rules = @{ PSUseCompatibleSyntax = @{ Enable = $true; TargetVersions = @('5.1') } }
}
$found = @(foreach ($f in $Path) { Invoke-ScriptAnalyzer -Path $f -Settings $settings })
foreach ($d in $found) {
    $rel = $d.ScriptPath
    if ($rel -and $rel.StartsWith($root)) { $rel = $rel.Substring($root.Length + 1) }
    Write-Host ("{0}:{1} {2} {3}" -f $rel, $d.Line, $d.RuleName, $d.Message)
}
if ($found.Count -gt 0) {
    Write-Host "$($found.Count) lint finding(s)." -ForegroundColor Red
    exit 1
}
Write-Host "Lint passed ($(@($Path).Count) files)." -ForegroundColor Green
