param(
    [string[]]$Path = (Join-Path $PSScriptRoot 'unit')
)

# Repo-local Pester 5 (saved to .devmodules by Save-Module). Prepend so it wins over the built-in Pester 3.
$devModules = Join-Path $PSScriptRoot '..\.devmodules'
if (-not (Test-Path -LiteralPath $devModules)) {
    Write-Host "Pester 5 not found at $devModules. Run: Save-Module Pester -MaximumVersion 5.99.99 -Path .devmodules" -ForegroundColor Red
    exit 1
}
$modules = (Resolve-Path -LiteralPath $devModules).Path
$env:PSModulePath = $modules + ';' + $env:PSModulePath

Import-Module Pester -MinimumVersion 5.5 -MaximumVersion 5.99.99 -Force

$r = Invoke-Pester -Path $Path -Output Detailed -PassThru

# Discovery/parse failures in a test file do not count as failed tests, so check containers and overall result too.
if ($r.Result -eq 'Failed' -or $r.FailedContainersCount -gt 0) {
    exit ([Math]::Max(1, $r.FailedCount))
}
if ($r.FailedCount -gt 0) {
    exit $r.FailedCount
}
exit 0
