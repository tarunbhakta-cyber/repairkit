<#
.SYNOPSIS
    Checks that the repository is safe to make public: no customer data, keys, tokens or personal
    email addresses in tracked files, history or commit metadata. Exit code 1 when anything is found.
#>
[CmdletBinding()]
param([string]$RepoRoot = (Split-Path -Parent $PSScriptRoot), [switch]$PassThru)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\engine\Common.psm1') -Force

$findings = New-Object System.Collections.Generic.List[object]
function Add-Finding { param([string]$Where, [string]$What) $findings.Add([pscustomobject]@{ Where = $Where; What = $What }) }
function Invoke-Git { param([string[]]$Arguments)
    $r = Invoke-Tool -FilePath 'git' -ArgumentList (@('-C', $RepoRoot) + $Arguments) -TimeoutSec 300
    if ($r.ExitCode -ne 0) { throw "git $($Arguments -join ' ') failed: $($r.Output)" }
    @(([string]$r.Output) -split "`r?`n") }

$allowedEmail = '@(anthropic\.com|example\.(com|org|net)|users\.noreply\.github\.com)$'
$emailPattern = '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
$contentPatterns = [ordered]@{
    'GitHub token' = 'gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}'
    'PEM private key' = '-----BEGIN [A-Z ]*PRIVATE KEY-----'
    'RSA private key (XML)' = '<RSAKeyValue>.*<D>'
}

# 1. Files that must never be tracked.
foreach ($f in Invoke-Git @('ls-files')) {
    if (-not $f) { continue }
    if ($f -match '^(output|diagnostic-output|config|cache|kit|release-out)/' -or
        $f -match '\.(backup|pfx|pem|key|evtx|dmp)$' -or
        $f -match '(^|/)(session\.json|actions\.jsonl)$' -or
        $f -match 'PC Service Report') {
        Add-Finding $f 'This file must not be in a public repository.'
    }
}

# 2. Secrets and email addresses anywhere in history (added lines of every commit).
$commit = ''
foreach ($line in Invoke-Git @('log', '--all', '-p', '--no-color', '--format=commit %H')) {
    if ($line -match '^commit ([0-9a-f]{40})$') { $commit = $Matches[1].Substring(0, 7); continue }
    if (-not $line.StartsWith('+') -or $line.StartsWith('+++')) { continue }
    foreach ($k in $contentPatterns.Keys) {
        if ($line -match $contentPatterns[$k]) { Add-Finding "commit $commit" "$k in history." }
    }
    foreach ($m in [regex]::Matches($line, $emailPattern)) {
        if ($m.Value -notmatch $allowedEmail) { Add-Finding "commit $commit" "Email address in content: $($m.Value)" }
    }
}

# 3. Commit author and committer emails become public with the repository.
$seen = @{}
foreach ($line in Invoke-Git @('log', '--all', '--format=%ae%n%ce')) {
    if (-not $line -or $seen.ContainsKey($line)) { continue }
    $seen[$line] = $true
    if ($line -notmatch $allowedEmail) { Add-Finding 'commit metadata' "Commit email will be public: $line (use your GitHub noreply address)" }
}

if ($PassThru) { return $findings.ToArray() }
if ($findings.Count -eq 0) { Write-Host 'Public-ready check passed.' -ForegroundColor Green; exit 0 }
foreach ($f in $findings) { Write-Host ("{0}: {1}" -f $f.Where, $f.What) -ForegroundColor Red }
Write-Host "$($findings.Count) problem(s). Fix them before making the repository public." -ForegroundColor Red
exit 1
