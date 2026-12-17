Set-StrictMode -Version 2.0
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'engine\Common.psm1')

function Invoke-Git {
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string[]]$Arguments)
    Invoke-Tool -FilePath 'git' -ArgumentList (@('-C', $RepoRoot) + $Arguments) -TimeoutSec 60
}

function Test-PublishPreconditions {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string]$Version)
    $problems = New-Object System.Collections.Generic.List[string]
    $status = Invoke-Git $RepoRoot @('status', '--porcelain')
    if ([string]$status.Output -match '\S') { $problems.Add('The working tree has uncommitted changes.') }
    $up = Invoke-Git $RepoRoot @('rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{u}')
    if ($up.ExitCode -ne 0) {
        $problems.Add('This branch has no upstream. Push it to GitHub first.')
    } else {
        $ahead = Invoke-Git $RepoRoot @('rev-list', '--count', '@{u}..HEAD')
        if (([string]$ahead.Output).Trim() -ne '0') { $problems.Add('Some commits are not pushed to GitHub.') }
    }
    $tag = Invoke-Git $RepoRoot @('tag', '-l', "v$Version")
    if (([string]$tag.Output).Trim()) { $problems.Add("Tag v$Version already exists. Bump VERSION first.") }
    [pscustomobject]@{ Ok = ($problems.Count -eq 0); Problems = @($problems) }
}

function Get-JsonProp {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

function New-GitHubRelease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Owner,
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Tag,
        [Parameter(Mandatory)][string]$Commit,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string[]]$Assets
    )
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'Authorization' = "Bearer $Token"; 'Accept' = 'application/vnd.github+json'; 'User-Agent' = 'RepairKit-Publisher' }
    $base = "https://api.github.com/repos/$Owner/$Repo/releases"
    # Create as a draft so a failed upload never leaves a half-published release.
    $body = ConvertTo-Json -InputObject ([ordered]@{ tag_name = $Tag; target_commitish = $Commit; name = $Name; body = $Name; draft = $true; prerelease = $false })
    $rel = Invoke-RestMethod -Method Post -Uri $base -Headers $headers -Body $body -ContentType 'application/json' -TimeoutSec 60 -UseBasicParsing
    $id = Get-JsonProp $rel 'id'
    $uploadUrl = [string](Get-JsonProp $rel 'upload_url')
    if ($null -eq $id -or -not $uploadUrl) { throw 'GitHub did not return a release id and upload_url.' }
    $relUrl = "$base/$id"
    try {
        $upload = $uploadUrl -replace '\{.*\}$', ''
        foreach ($a in $Assets) {
            $leaf = Split-Path -Leaf $a
            Invoke-RestMethod -Method Post -Uri ($upload + '?name=' + [uri]::EscapeDataString($leaf)) -Headers $headers -InFile $a -ContentType 'application/octet-stream' -TimeoutSec 600 -UseBasicParsing | Out-Null
        }
        $pub = Invoke-RestMethod -Method Patch -Uri $relUrl -Headers $headers -Body (ConvertTo-Json -InputObject ([ordered]@{ draft = $false })) -ContentType 'application/json' -TimeoutSec 60 -UseBasicParsing
        $url = [string](Get-JsonProp $pub 'html_url')
        if (-not $url) { $url = [string](Get-JsonProp $rel 'html_url') }
        $url
    } catch {
        $err = $_.Exception.Message
        try { Invoke-RestMethod -Method Delete -Uri $relUrl -Headers $headers -TimeoutSec 60 -UseBasicParsing | Out-Null } catch { $null = $_ }
        throw "publish failed: $err"
    }
}

Export-ModuleMember -Function Test-PublishPreconditions, New-GitHubRelease
