<#
.SYNOPSIS
    One-time setup of the RepairKit release signing key on the publisher's PC.
    Creates the key in this Windows user's key store, writes the public key into launcher\release-key.xml,
    and writes a passphrase-protected backup. Keep the backup offline (for example on a USB stick in a safe).
    -Restore re-imports the key from that backup on a new PC.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BackupPath,
    [string]$ContainerName = 'RepairKit-Release',
    [string]$PublicKeyPath,
    [Security.SecureString]$Passphrase,
    [ValidateRange(2048, 16384)][int]$KeySize = 3072,
    [switch]$Restore,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
if (-not $PublicKeyPath) { $PublicKeyPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'launcher\release-key.xml' }
Import-Module (Join-Path $PSScriptRoot 'ReleaseSigning.psm1') -Force

function ConvertTo-PlainText {
    param([Security.SecureString]$Secure)
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

function Test-PassphraseMatch {
    param([Security.SecureString]$First, [Security.SecureString]$Second)
    (ConvertTo-PlainText $First) -ceq (ConvertTo-PlainText $Second)
}

function Read-Passphrase {
    param([switch]$Confirm)
    $a = Read-Host 'Key backup passphrase (12+ characters)' -AsSecureString
    if ($Confirm) {
        $b = Read-Host 'Type it again' -AsSecureString
        if (-not (Test-PassphraseMatch $a $b)) { throw 'The passphrases do not match.' }
    }
    $a
}

if ((Test-ReleaseKeyContainer -ContainerName $ContainerName) -and -not $Force) {
    throw "A signing key named '$ContainerName' already exists in this user's key store. Use -Force to replace it."
}

if ($Restore) {
    if (-not $Passphrase) { $Passphrase = Read-Passphrase }
    $private = Unprotect-KeyBackup -Path $BackupPath -Passphrase $Passphrase
    Remove-ReleaseKeyContainer -ContainerName $ContainerName
    Import-ReleaseKey -ContainerName $ContainerName -PrivateXml $private
} else {
    if (-not $Passphrase) { $Passphrase = Read-Passphrase -Confirm }
    if ($Passphrase.Length -lt 12) { throw 'The passphrase must be at least 12 characters.' }
    if ((Test-Path -LiteralPath $BackupPath) -and -not $Force) { throw "$BackupPath already exists. Use -Force to overwrite it." }
    $key = New-ReleaseKey -KeySize $KeySize
    Protect-KeyBackup -PrivateXml $key.PrivateXml -Passphrase $Passphrase -Path $BackupPath
    Remove-ReleaseKeyContainer -ContainerName $ContainerName
    Import-ReleaseKey -ContainerName $ContainerName -PrivateXml $key.PrivateXml
}

$public = Get-ReleasePublicKey -ContainerName $ContainerName
$dir = Split-Path -Parent $PublicKeyPath
if ($dir) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
[IO.File]::WriteAllText($PublicKeyPath, $public, [Text.Encoding]::ASCII)
Write-Host "Signing key ready in key container '$ContainerName'." -ForegroundColor Green
Write-Host "Public key written to $PublicKeyPath (commit this file)."
if (-not $Restore) { Write-Host "Backup written to $BackupPath. Move it offline now; anyone with it and the passphrase can sign RepairKit releases." -ForegroundColor Yellow }
