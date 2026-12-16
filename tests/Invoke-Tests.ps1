param(
    [string[]]$Path = (Join-Path $PSScriptRoot 'unit')
)

# Repo-local Pester 5 (saved to .devmodules by Save-Module). Prepend so it wins over the built-in Pester 3.
$modules = (Resolve-Path (Join-Path $PSScriptRoot '..\.devmodules')).Path
$env:PSModulePath = $modules + ';' + $env:PSModulePath

Import-Module Pester -MinimumVersion 5.5 -MaximumVersion 5.99.99 -Force

$r = Invoke-Pester -Path $Path -Output Detailed -PassThru
exit $r.FailedCount
