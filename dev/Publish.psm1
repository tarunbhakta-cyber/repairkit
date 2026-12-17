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
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'Authorization' = "Bearer $Token"; 'Accept' = 'application/vnd.github+json'; 'User-Agent' = 'RepairKit-Publisher' }
    $body = ConvertTo-Json -InputObject ([ordered]@{ tag_name = $Tag; target_commitish = $Commit; name = $Name; body = $Name; draft = $false; prerelease = $false })
    $rel = Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Owner/$Repo/releases" -Headers $headers -Body $body -ContentType 'application/json' -TimeoutSec 60 -UseBasicParsing
    $upload = ([string]$rel.upload_url) -replace '\{.*\}$', ''
    foreach ($a in $Assets) {
        $name = Split-Path -Leaf $a
        Invoke-RestMethod -Method Post -Uri ($upload + '?name=' + [uri]::EscapeDataString($name)) -Headers $headers -InFile $a -ContentType 'application/octet-stream' -TimeoutSec 600 -UseBasicParsing | Out-Null
    }
    [string]$rel.html_url
}

Export-ModuleMember -Function Test-PublishPreconditions, New-GitHubRelease
