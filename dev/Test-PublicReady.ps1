<#
.SYNOPSIS
    Checks that the repository is safe to make public: no customer data, keys, tokens or personal
    email addresses in tracked files, history or commit metadata. Exit code 1 when anything is found.
#>
[CmdletBinding()]
param([string]$RepoRoot, [switch]$PassThru)
$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
Import-Module (Join-Path $PSScriptRoot '..\engine\Common.psm1') -Force

$findings = New-Object System.Collections.Generic.List[object]
function Add-Finding { param([string]$Where, [string]$What, [string]$Line = '') $findings.Add([pscustomobject]@{ Where = $Where; What = $What; Line = $Line }) }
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

function Test-BadPath {
    param([string]$Path)
    $Path -match '^(output|diagnostic-output|config|cache|kit|release-out)/' -or
        $Path -match '\.(backup|pfx|pem|key|evtx|dmp)$' -or
        $Path -match '(^|/)(session\.json|actions\.jsonl)$' -or
        $Path -match 'PC Service Report'
}

# Reviewed allowlist of known fake sample lines (whole-line match, never a substring or pattern).
# Applies to content lines only; commit author/committer emails are never allowlisted.
$allowLines = New-Object System.Collections.Hashtable
$allowFile = Join-Path $RepoRoot 'dev\public-ready-allow.txt'
if (Test-Path -LiteralPath $allowFile -PathType Leaf) {
    foreach ($a in (Get-Content -LiteralPath $allowFile)) {
        $t = $a.Trim()
        if ($t -and -not $t.StartsWith('#')) { $allowLines[$t] = $true }
    }
}

# Applies the content and email rules to one line of text. -Diff strips one leading diff marker
# before the allowlist comparison.
function Test-TextLine {
    param([string]$Where, [string]$Line, [switch]$Diff)
    $cmp = $Line
    if ($Diff -and $cmp.Length -gt 0 -and '+- '.Contains($cmp.Substring(0, 1))) { $cmp = $cmp.Substring(1) }
    if ($allowLines.ContainsKey($cmp.Trim())) { return }
    foreach ($k in $contentPatterns.Keys) {
        if ($Line -match $contentPatterns[$k]) { Add-Finding $Where "$k found." $Line }
    }
    foreach ($m in [regex]::Matches($Line, $emailPattern)) {
        if ($m.Value -notmatch $allowedEmail) { Add-Finding $Where "Email address in content: $($m.Value)" $Line }
    }
}

# 1. Files that must never be tracked (current tree).
foreach ($f in Invoke-Git @('ls-files')) {
    if (-not $f) { continue }
    if (Test-BadPath $f) { Add-Finding $f 'This file must not be in a public repository.' }
}

# 1b. The same rules for every path that ever existed in history.
$seenPath = @{}
foreach ($f in Invoke-Git @('log', '--all', '--format=', '--name-only', '--diff-filter=AMR')) {
    if (-not $f -or $seenPath.ContainsKey($f)) { continue }
    $seenPath[$f] = $true
    if (Test-BadPath $f) { Add-Finding "history: $f" 'This file was committed once and is still in history.' }
}

# 2. Secrets and email addresses anywhere in history (added lines of every commit, merges and binaries included).
$commit = ''
foreach ($line in Invoke-Git @('log', '--all', '-p', '-m', '--text', '--no-color', '--format=commit %H')) {
    if ($line -match '^commit ([0-9a-f]{40})$') { $commit = $Matches[1].Substring(0, 7); continue }
    if (-not $line.StartsWith('+')) { continue }
    if ($line.StartsWith('+++ a/') -or $line.StartsWith('+++ b/') -or $line.StartsWith('+++ /dev/null')) { continue }
    Test-TextLine "commit $commit" $line -Diff
}

# 2b. Every commit message body.
$commit = ''
foreach ($line in Invoke-Git @('log', '--all', '--format=commit %H%n%B')) {
    if ($line -match '^commit ([0-9a-f]{40})$') { $commit = $Matches[1].Substring(0, 7); continue }
    Test-TextLine "commit $commit message" $line
}

# 2c. Annotated tag messages and tagger emails.
$tagName = ''
foreach ($line in Invoke-Git @('for-each-ref', 'refs/tags', '--format=@@TAG %(refname:short)%0a%(taggeremail)%0a%(contents)')) {
    if ($line -match '^@@TAG (.*)$') { $tagName = $Matches[1]; continue }
    Test-TextLine "tag $tagName" ($line -replace '[<>]', '')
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
