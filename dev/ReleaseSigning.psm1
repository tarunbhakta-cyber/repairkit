Set-StrictMode -Version 2.0

$script:ProvRsaAes = 24   # PROV_RSA_AES: supports SHA-256 signatures.

function New-RsaProvider {
    param([string]$ContainerName, [switch]$UseExisting)
    $p = New-Object System.Security.Cryptography.CspParameters($script:ProvRsaAes)
    if ($ContainerName) {
        $p.KeyContainerName = $ContainerName
        # Exchange, not Signature: FromXmlString imports an exchange key; a Signature container silently keeps its auto-generated 1024-bit key.
        $p.KeyNumber = [int][System.Security.Cryptography.KeyNumber]::Exchange
        if ($UseExisting) { $p.Flags = [System.Security.Cryptography.CspProviderFlags]::UseExistingKey }
    }
    New-Object System.Security.Cryptography.RSACryptoServiceProvider -ArgumentList $p
}

function New-ReleaseKey {
    [CmdletBinding()]
    param([int]$KeySize = 3072)
    $p = New-Object System.Security.Cryptography.CspParameters($script:ProvRsaAes)
    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider -ArgumentList $KeySize, $p
    try {
        $rsa.PersistKeyInCsp = $false
        [pscustomobject]@{ PublicXml = $rsa.ToXmlString($false); PrivateXml = $rsa.ToXmlString($true) }
    } finally { $rsa.Clear() }
}

function Test-ReleaseKeyContainer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContainerName)
    try { $rsa = New-RsaProvider -ContainerName $ContainerName -UseExisting } catch { return $false }
    $rsa.Dispose()
    $true
}

function Import-ReleaseKey {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContainerName, [Parameter(Mandatory)][string]$PrivateXml)
    $rsa = New-RsaProvider -ContainerName $ContainerName
    try {
        $rsa.PersistKeyInCsp = $true
        $rsa.FromXmlString($PrivateXml)
    } finally { $rsa.Dispose() }
}

function Get-ReleasePublicKey {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContainerName)
    $rsa = New-RsaProvider -ContainerName $ContainerName -UseExisting
    try { $rsa.ToXmlString($false) } finally { $rsa.Dispose() }
}

function Remove-ReleaseKeyContainer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContainerName)
    try { $rsa = New-RsaProvider -ContainerName $ContainerName -UseExisting } catch { return }
    $rsa.PersistKeyInCsp = $false
    $rsa.Clear()
}

function ConvertTo-PlainText {
    param([Parameter(Mandatory)][Security.SecureString]$Secure)
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Get-BackupKeys {
    param([string]$Passphrase, [byte[]]$Salt, [int]$Iterations)
    $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes -ArgumentList $Passphrase, $Salt, $Iterations
    try {
        $all = $kdf.GetBytes(64)
        [pscustomobject]@{ Enc = [byte[]]$all[0..31]; Mac = [byte[]]$all[32..63] }
    } finally { $kdf.Dispose() }
}

function Get-BackupMac {
    param([byte[]]$Key, [byte[]]$Salt, [byte[]]$Iv, [byte[]]$Data)
    $h = New-Object System.Security.Cryptography.HMACSHA256 -ArgumentList (, $Key)
    try { $h.ComputeHash([byte[]]($Salt + $Iv + $Data)) } finally { $h.Dispose() }
}

function Protect-KeyBackup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PrivateXml, [Parameter(Mandatory)][Security.SecureString]$Passphrase, [Parameter(Mandatory)][string]$Path)
    $iterations = 200000
    $salt = New-Object byte[] 16; $iv = New-Object byte[] 16
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    try { $rng.GetBytes($salt); $rng.GetBytes($iv) } finally { $rng.Dispose() }
    $keys = Get-BackupKeys -Passphrase (ConvertTo-PlainText $Passphrase) -Salt $salt -Iterations $iterations
    $aes = New-Object System.Security.Cryptography.AesCryptoServiceProvider
    try {
        $aes.KeySize = 256; $aes.Key = $keys.Enc; $aes.IV = $iv
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
        $plain = [Text.Encoding]::UTF8.GetBytes($PrivateXml)
        $enc = $aes.CreateEncryptor().TransformFinalBlock($plain, 0, $plain.Length)
    } finally { $aes.Dispose() }
    $mac = Get-BackupMac -Key $keys.Mac -Salt $salt -Iv $iv -Data $enc
    $doc = [ordered]@{
        format = 'RepairKitKeyBackup'; version = 1; iterations = $iterations
        salt = [Convert]::ToBase64String($salt); iv = [Convert]::ToBase64String($iv)
        data = [Convert]::ToBase64String($enc); mac = [Convert]::ToBase64String($mac)
    }
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $doc), [Text.Encoding]::ASCII)
}

function Unprotect-KeyBackup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][Security.SecureString]$Passphrase)
    $doc = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($doc.format -ne 'RepairKitKeyBackup' -or $doc.version -ne 1) { throw 'This is not a RepairKit key backup file.' }
    $salt = [Convert]::FromBase64String($doc.salt); $iv = [Convert]::FromBase64String($doc.iv)
    $data = [Convert]::FromBase64String($doc.data); $mac = [Convert]::FromBase64String($doc.mac)
    $keys = Get-BackupKeys -Passphrase (ConvertTo-PlainText $Passphrase) -Salt $salt -Iterations ([int]$doc.iterations)
    $expected = Get-BackupMac -Key $keys.Mac -Salt $salt -Iv $iv -Data $data
    $diff = $expected.Length -bxor $mac.Length
    for ($i = 0; $i -lt [Math]::Min($expected.Length, $mac.Length); $i++) { $diff = $diff -bor ($expected[$i] -bxor $mac[$i]) }
    if ($diff -ne 0) { throw 'Wrong passphrase or damaged key backup.' }
    $aes = New-Object System.Security.Cryptography.AesCryptoServiceProvider
    try {
        $aes.KeySize = 256; $aes.Key = $keys.Enc; $aes.IV = $iv
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
        $plain = $aes.CreateDecryptor().TransformFinalBlock($data, 0, $data.Length)
    } finally { $aes.Dispose() }
    [Text.Encoding]::UTF8.GetString($plain)
}

function New-ReleaseSignature {
    [CmdletBinding(DefaultParameterSetName = 'Container')]
    param(
        [Parameter(Mandatory)][string]$DataPath,
        [Parameter(Mandatory)][string]$SignaturePath,
        [Parameter(Mandatory, ParameterSetName = 'Container')][string]$ContainerName,
        [Parameter(Mandatory, ParameterSetName = 'Xml')][string]$PrivateXml
    )
    if ($PSCmdlet.ParameterSetName -eq 'Container') {
        $rsa = New-RsaProvider -ContainerName $ContainerName -UseExisting
    } else {
        $rsa = New-RsaProvider
        $rsa.PersistKeyInCsp = $false
        $rsa.FromXmlString($PrivateXml)
    }
    try {
        $sig = $rsa.SignData([IO.File]::ReadAllBytes($DataPath), 'SHA256')
        [IO.File]::WriteAllBytes($SignaturePath, $sig)
    } finally {
        if ($PSCmdlet.ParameterSetName -eq 'Xml') { $rsa.Clear() } else { $rsa.Dispose() }
    }
}

Export-ModuleMember -Function New-ReleaseKey, Test-ReleaseKeyContainer, Import-ReleaseKey, Get-ReleasePublicKey, Remove-ReleaseKeyContainer, Protect-KeyBackup, Unprotect-KeyBackup, New-ReleaseSignature
