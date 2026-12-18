<#
.SYNOPSIS
    Publishes the current VERSION as a signed GitHub release.
    Requires: clean tree pushed to GitHub, a new VERSION, the signing key on this PC (dev\New-SigningKey.ps1),
    passing tests and a passing public-ready check. Uses gh if installed, otherwise a token
    (GITHUB_TOKEN environment variable or a prompt). The token is never saved.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Owner,
    [Parameter(Mandatory)][string]$Repo,
    [string]$ContainerName = 'RepairKit-Release'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'engine\Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Publish.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ReleaseSigning.psm1') -Force
Import-Module (Join-Path $root 'launcher\KitUpdate.psm1') -Force

$version = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw).Trim()
$pre = Test-PublishPreconditions -RepoRoot $root -Version $version
if (-not $pre.Ok) { $pre.Problems | ForEach-Object { Write-Host $_ -ForegroundColor Red }; exit 1 }
if (-not (Test-ReleaseKeyContainer -ContainerName $ContainerName)) { Write-Host "No signing key '$ContainerName' on this PC. Run dev\New-SigningKey.ps1 (or -Restore)." -ForegroundColor Red; exit 1 }

& (Join-Path $PSScriptRoot 'Test-PublicReady.ps1') -RepoRoot $root
if ($LASTEXITCODE -ne 0) { exit 1 }

Write-Host 'Running the test suite...' -ForegroundColor Cyan
$t = Invoke-Tool -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'tests\Invoke-Tests.ps1')) -TimeoutSec 3600
if ($t.ExitCode -ne 0) { Write-Host 'Tests failed. Not publishing.' -ForegroundColor Red; exit 1 }

$out = Join-Path $root "release-out\$version"
$b = & (Join-Path $PSScriptRoot 'Build-Release.ps1') -OutDir $out -Version $version -ContainerName $ContainerName
$publicKey = Get-Content -LiteralPath (Join-Path $root 'launcher\release-key.xml') -Raw
if (-not (Test-ManifestSignature -ManifestPath $b.ManifestPath -SignaturePath $b.SignaturePath -PublicKeyXml $publicKey)) {
    Write-Host 'The release was signed with a key that does not match launcher\release-key.xml. Not publishing.' -ForegroundColor Red
    exit 1
}
$commit = ([string](Invoke-Tool -FilePath 'git' -ArgumentList @('-C', $root, 'rev-parse', 'HEAD') -TimeoutSec 30).Output).Trim()
$assets = @($b.ManifestPath, $b.SignaturePath, $b.ZipPath)

if (Get-Command gh -ErrorAction SilentlyContinue) {
    $r = Invoke-Tool -FilePath 'gh' -ArgumentList (@('release', 'create', "v$version") + $assets + @('--repo', "$Owner/$Repo", '--target', $commit, '--title', "RepairKit $version", '--notes', "RepairKit $version", '--draft')) -TimeoutSec 900
    if ($r.ExitCode -ne 0) { Write-Host "gh release create failed: $($r.Output)" -ForegroundColor Red; exit 1 }
    $e = Invoke-Tool -FilePath 'gh' -ArgumentList @('release', 'edit', "v$version", '--repo', "$Owner/$Repo", '--draft=false') -TimeoutSec 120
    if ($e.ExitCode -ne 0) { Write-Host "The draft release v$version was created but could not be published: $($e.Output)" -ForegroundColor Red; exit 1 }
    # 'gh release create --draft' prints the draft URL; the published one comes from 'gh release edit'.
    $url = ([string]$e.Output).Trim()
    if ($url -notmatch '^https://') { $url = "https://github.com/$Owner/$Repo/releases/tag/v$version" }
    Write-Host "Published: $url" -ForegroundColor Green
} else {
    $token = $env:GITHUB_TOKEN
    if (-not $token) {
        $s = Read-Host 'GitHub token with contents:write on this repository' -AsSecureString
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
        try { $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
    $url = New-GitHubRelease -Owner $Owner -Repo $Repo -Tag "v$version" -Commit $commit -Name "RepairKit $version" -Token $token -Assets $assets
    Write-Host "Published: $url" -ForegroundColor Green
}
