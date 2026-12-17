# Dot-source in BeforeAll. Builds a signed release from this repo with a test key.
function New-TestRelease {
    param(
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)][string]$OutDir,
        [Parameter(Mandatory)]$Key,
        [string]$LauncherVersion,
        [string]$MinLauncher = '1.0.0'
    )
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    $pub = Join-Path $OutDir 'test-release-key.xml'
    [IO.File]::WriteAllText($pub, $Key.PublicXml, [Text.Encoding]::ASCII)
    $build = Join-Path $PSScriptRoot '..\..\dev\Build-Release.ps1'
    $buildArgs = @{ OutDir = $OutDir; Version = $Version; PrivateKeyXml = $Key.PrivateXml; PublicKeyPath = $pub; MinLauncher = $MinLauncher }
    if ($LauncherVersion) { $buildArgs.LauncherVersion = $LauncherVersion }
    & $build @buildArgs
}
