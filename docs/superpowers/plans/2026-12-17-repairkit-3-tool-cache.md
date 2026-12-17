# RepairKit Tool Cache Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** RepairKit downloads, verifies, caches and hands out outside tools (PC-maker updaters, Defender definitions, winget parts). A tool runs only if it is signed by the expected publisher, or matches a pinned hash, and was downloaded only from allowed hosts. Cached copies work offline.

**Architecture:**
- A tool catalog, `engine\tool-catalog.json`, ships inside each signed release, so the release signature covers it.
- `engine\ToolCache.psm1` reads the catalog and downloads over https. It follows redirects by hand and checks every hop's host against the tool's allowlist.
- It verifies each file by Authenticode signer or pinned SHA-256, both at download and at every use. It writes a sidecar `.json` for each file and decides freshness.
- The console adds `-CacheRoot` and `-RefreshCache`. Fixes get the cache through their context. The launcher passes the stick's cache folder.

**Tech Stack:** Windows PowerShell 5.1, `System.Net.HttpWebRequest`, `Get-AuthenticodeSignature`, Pester 5.9.2 (repo-local).

**Spec:**
- `docs/superpowers/specs/2026-12-17-repairkit-updates-and-newpc-design.md`, section B and build-order step 2.
- Base spec: `docs/superpowers/specs/2026-12-16-repairkit-design.md`.

## Global Constraints

- **PowerShell:** Must run on Windows PowerShell 5.1.
  - Do not use `?:`, `??`, `?.` or `&&`/`||`.
  - Modules start with `Set-StrictMode -Version 2.0`.
  - Read optional JSON properties null-safely, through `PSObject.Properties[...]`.
  - Note: `[string]` of an empty pipeline is `$null` in PS 5.1.
- **Files:** Source files are ASCII-only. Line endings are LF, except `RepairKit.cmd`, which is CRLF.
- **Trust rules (spec B.1, verbatim intent):**
  - A downloaded tool runs only when both of these hold:
    1. `Get-AuthenticodeSignature` reports `Valid` and the signer is the publisher named for that tool.
    2. The download URL's host, at every redirect hop, is in that tool's allowlist.
  - Items with no Authenticode signature must match a SHA-256 pinned in the catalog.
- **Freshness (spec B.3):**
  - Defender definitions refresh when older than 24 hours.
  - Other tools refresh when the catalog names a different version, or, for rolling links, when older than their `maxAgeHours` (default 24, "checked at most daily").
  - Every cached file has a sidecar `.json` with version, sha256, signer and download time.
- **Offline:** with no internet, cached tools are used if they still verify. Otherwise the result is "tool not available offline".
- **Network:**
  - Downloads use https only.
  - Redirects are followed by hand: at most 5 hops, each https, each host allowed.
  - Every request has a timeout.
  - Tests never touch the network. The HTTP sender is mocked.
- **Tests and commits:**
  - Run tests with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path <file>` from the repo root.
  - Commit messages are conventional, ending with a blank line and a `Co-Authored-By:` trailer naming the model that wrote the commit.

## Rulings made while planning

- **P1 Catalog location.** Tool entries live in `engine\tool-catalog.json`, not in `manifest.json`'s `tools` array.
  - The release manifest hashes every file, so the catalog is signed with the release. Updates to tool entries ship as kit releases.
  - `manifest.json`'s `tools` stays `[]`.
- **P2 Publisher match.** The signer certificate's `O=` value must equal the publisher exactly, ignoring case. This is stricter than "contains", so `O=Evil, OU=Dell Inc` cannot pass.
- **P3 First catalog contents.**
  - This plan ships `ms.defender-defs` (official link `go.microsoft.com/fwlink/?LinkID=121721&arch=x64`) and `lenovo.lsuclient` (the shop owner asked for the Lenovo utility now, 2026-12-17).
  - `lenovo.lsuclient` was checked live on 2026-12-17:
    - Version 1.8.2, the latest, MIT license.
    - `https://www.powershellgallery.com/api/v2/package/LSUClient/1.8.2` answers 302 to `https://cdn.powershellgallery.com/packages/lsuclient.1.8.2.nupkg`.
    - SHA-256 `a69ea83adb53a9c4361b96734b901d8051c78d4817d1b4988c1d662b2b39eb96`. Its SHA-512 equals the Gallery's published PackageHash.
  - The Dell, HP and winget entries come in the plans that use them (Plan 4: Microsoft fixes; Plan 5: Vendor.Updates). Those plans check real URLs, hosts and hashes with `dev\Add-ToolCatalogEntry.ps1` from this plan.
- **P5 LSUClient is downloaded, not bundled.** The spec prefers bundling when the license allows, and MIT does. The shop owner asked for the kit to download the utility. The pinned hash in the signed catalog gives the same trust, and a newer LSUClient ships as a catalog change only. Cost if wrong: a Lenovo job with no internet and an empty cache has no LSUClient; `-RefreshCache` before going offline covers it.
- **P6 Loading a module tool.** `Import-KitToolModule` reads the verified `.nupkg` into memory, re-checks its SHA-256 against the value `Get-KitTool` verified, and extracts it from memory, with a zip-slip check, into a folder the caller names. A file swapped after verification is never loaded.
- **P4 Install on the PC.** Spec B.4 (install/uninstall of PC-maker tools) moves to Plan 5. Only PC-maker tools are installed, and Plan 5 needs the vendor details.

## File Structure

| File | Responsibility |
| --- | --- |
| `engine\tool-catalog.json` | Signed list of tools: id, url, fileName, hosts, verify rule, version, maxAgeHours. |
| `engine\ToolCache.psm1` | Catalog reading and validation, host and publisher checks, redirect-checked download, file verification, sidecars, freshness, `Get-KitTool`, `Update-KitToolCache`. |
| `RepairKit-Console.ps1` (modify) | `-CacheRoot`, `-RefreshCache`. Passes `CacheRoot` and `ToolCatalogPath` in the fix context. Stores `CacheRoot` in the session for resume. |
| `engine\Session.psm1` (modify) | `New-RepairSession -CacheRoot`. The resume task passes `-CacheRoot`. |
| `launcher\Start-RepairKit.ps1` (modify) | Passes `-CacheRoot`: the stick's `cache\`, or `<LocalRoot>\cache` on read-only media. |
| `dev\Add-ToolCatalogEntry.ps1` | Publisher helper. Downloads a URL with the same checks, reports signer and hash, and writes or updates a catalog entry. |
| `README.md` (modify) | Tool cache section. |
| `tests\unit\ToolCache.Catalog.Tests.ps1`, `ToolCache.Download.Tests.ps1`, `ToolCache.Get.Tests.ps1`, `ToolCache.Console.Tests.ps1`, `ToolCatalogEntry.Tests.ps1`, `ToolCache.Module.Tests.ps1` | Tests. |

---

### Task 1: Catalog, host and publisher rules

**Files:**
- Create: `engine\tool-catalog.json`, `engine\ToolCache.psm1`, `tests\unit\ToolCache.Catalog.Tests.ps1`

**Interfaces:**
- Produces:
  - `Read-ToolCatalog -Path <string>`
    - Returns the catalog object.
    - Throws `"Tool catalog is invalid: <reason>"` on any schema problem.
  - `Get-ToolEntry -Catalog <obj> -Id <string>`
    - Returns the entry.
    - Throws `"Unknown tool '<id>'"` if the id is not in the catalog.
  - `Test-ToolHost -Url <string> -Hosts <string[]>`
    - Returns `[bool]`.
    - Requires https.
    - Each pattern is either an exact host or `*.suffix`. `*.suffix` matches subdomains only, not the bare suffix.
  - `Test-ToolPublisher -Subject <string> -Publisher <string>`
    - Returns `[bool]`.
    - True when the certificate subject's `O=` value equals the publisher, ignoring case.
- Catalog schema (`schema` must be 1). Each tool has:
  - `id`: matches `^[a-z0-9]+(\.[a-z0-9-]+)+$`, and is unique.
  - `title`: non-empty.
  - `url`: https.
  - `fileName`: matches `^[A-Za-z0-9][A-Za-z0-9._-]*$`.
  - `hosts`: non-empty array. The `url` host itself must be allowed.
  - `verify`:
    - `{ "type": "authenticode", "publisher": "<name>" }`, or
    - `{ "type": "sha256", "sha256": "<64 hex>" }`.
  - `version`: string or null.
  - `maxAgeHours`: integer 1-720.

- [ ] **Step 1: Write the failing tests**

`tests\unit\ToolCache.Catalog.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    function New-Catalog {
        param([hashtable]$Override = @{}, [object[]]$Tools)
        $tool = [ordered]@{
            id = 'ms.defender-defs'; title = 'Defender definitions'
            url = 'https://go.microsoft.com/fwlink/?LinkID=121721&arch=x64'; fileName = 'mpam-fe.exe'
            hosts = @('go.microsoft.com', 'definitionupdates.microsoft.com', '*.download.microsoft.com')
            verify = [ordered]@{ type = 'authenticode'; publisher = 'Microsoft Corporation' }
            version = $null; maxAgeHours = 24
        }
        foreach ($k in $Override.Keys) { $tool[$k] = $Override[$k] }
        if (-not $Tools) { $Tools = @($tool) }
        $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        Set-Content -LiteralPath $p -Value (ConvertTo-Json -InputObject ([ordered]@{ schema = 1; tools = $Tools }) -Depth 6) -Encoding ASCII
        $p
    }
}

Describe 'Read-ToolCatalog' {
    It 'reads the shipped catalog' {
        $c = Read-ToolCatalog -Path (Join-Path $PSScriptRoot '..\..\engine\tool-catalog.json')
        (Get-ToolEntry -Catalog $c -Id 'ms.defender-defs').fileName | Should -Be 'mpam-fe.exe'
        $l = Get-ToolEntry -Catalog $c -Id 'lenovo.lsuclient'
        $l.verify.type | Should -Be 'sha256'
        $l.version | Should -Be '1.8.2'
        Test-ToolHost -Url 'https://cdn.powershellgallery.com/packages/lsuclient.1.8.2.nupkg' -Hosts @($l.hosts) | Should -BeTrue
    }
    It 'reads a valid catalog and finds tools by id' {
        $c = Read-ToolCatalog -Path (New-Catalog)
        (Get-ToolEntry -Catalog $c -Id 'ms.defender-defs').verify.publisher | Should -Be 'Microsoft Corporation'
        { Get-ToolEntry -Catalog $c -Id 'nope.tool' } | Should -Throw "*Unknown tool 'nope.tool'*"
    }
    It 'rejects bad entries' -TestCases @(
        @{ Key = 'url'; Value = 'http://go.microsoft.com/x' },
        @{ Key = 'url'; Value = 'https://evil.example.com/x' },
        @{ Key = 'fileName'; Value = '..\x.exe' },
        @{ Key = 'fileName'; Value = '' },
        @{ Key = 'id'; Value = 'Bad Id' },
        @{ Key = 'hosts'; Value = @() },
        @{ Key = 'verify'; Value = [ordered]@{ type = 'sha256'; sha256 = 'abc' } },
        @{ Key = 'verify'; Value = [ordered]@{ type = 'authenticode'; publisher = '' } },
        @{ Key = 'verify'; Value = [ordered]@{ type = 'none' } },
        @{ Key = 'maxAgeHours'; Value = 0 },
        @{ Key = 'title'; Value = '' }
    ) {
        param($Key, $Value)
        { Read-ToolCatalog -Path (New-Catalog @{ $Key = $Value }) } | Should -Throw '*Tool catalog is invalid*'
    }
    It 'rejects duplicate ids and an unknown schema' {
        $t = [ordered]@{ id = 'a.b'; title = 't'; url = 'https://x.example.com/f.exe'; fileName = 'f.exe'; hosts = @('x.example.com'); verify = [ordered]@{ type = 'sha256'; sha256 = ('a' * 64) }; version = '1.0'; maxAgeHours = 24 }
        { Read-ToolCatalog -Path (New-Catalog -Tools @($t, $t)) } | Should -Throw '*duplicate*'
        $p = Join-Path $TestDrive 's2.json'
        Set-Content -LiteralPath $p -Value '{"schema":2,"tools":[]}' -Encoding ASCII
        { Read-ToolCatalog -Path $p } | Should -Throw '*schema*'
    }
}

Describe 'Test-ToolHost' {
    It 'allows exact and wildcard-subdomain hosts over https only' {
        $h = @('go.microsoft.com', '*.download.microsoft.com')
        Test-ToolHost -Url 'https://go.microsoft.com/fwlink/?x=1' -Hosts $h | Should -BeTrue
        Test-ToolHost -Url 'https://GO.Microsoft.com/a' -Hosts $h | Should -BeTrue
        Test-ToolHost -Url 'https://a.download.microsoft.com/f.exe' -Hosts $h | Should -BeTrue
        Test-ToolHost -Url 'https://x.y.download.microsoft.com/f.exe' -Hosts $h | Should -BeTrue
        Test-ToolHost -Url 'https://download.microsoft.com/f.exe' -Hosts $h | Should -BeFalse
        Test-ToolHost -Url 'https://evildownload.microsoft.com/f.exe' -Hosts $h | Should -BeFalse
        Test-ToolHost -Url 'https://go.microsoft.com.evil.com/f.exe' -Hosts $h | Should -BeFalse
        Test-ToolHost -Url 'http://go.microsoft.com/f.exe' -Hosts $h | Should -BeFalse
        Test-ToolHost -Url 'not a url' -Hosts $h | Should -BeFalse
    }
}

Describe 'Test-ToolPublisher' {
    It 'matches the O= value exactly, ignoring case' {
        Test-ToolPublisher -Subject 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' -Publisher 'Microsoft Corporation' | Should -BeTrue
        Test-ToolPublisher -Subject 'CN=HP Inc., O=HP Inc., L=Palo Alto, S=California, C=US' -Publisher 'hp inc.' | Should -BeTrue
        Test-ToolPublisher -Subject 'CN="Dell Inc", O="Dell Inc", L=Round Rock, C=US' -Publisher 'Dell Inc' | Should -BeTrue
        Test-ToolPublisher -Subject 'CN=Dell Inc, O=Evil Ltd, OU=Dell Inc, C=US' -Publisher 'Dell Inc' | Should -BeFalse
        Test-ToolPublisher -Subject 'CN=Microsoft Corporation, O=Microsoft Corporation Fake, C=US' -Publisher 'Microsoft Corporation' | Should -BeFalse
        Test-ToolPublisher -Subject '' -Publisher 'Dell Inc' | Should -BeFalse
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ToolCache.Catalog.Tests.ps1`
Expected: FAIL (module not found).

- [ ] **Step 3: Implement**

`engine\tool-catalog.json`:

```json
{
  "schema": 1,
  "tools": [
    {
      "id": "ms.defender-defs",
      "title": "Microsoft Defender security intelligence (x64)",
      "url": "https://go.microsoft.com/fwlink/?LinkID=121721&arch=x64",
      "fileName": "mpam-fe.exe",
      "hosts": [ "go.microsoft.com", "definitionupdates.microsoft.com", "download.microsoft.com", "*.download.microsoft.com" ],
      "verify": { "type": "authenticode", "publisher": "Microsoft Corporation" },
      "version": null,
      "maxAgeHours": 24
    },
    {
      "id": "lenovo.lsuclient",
      "title": "LSUClient PowerShell module (Lenovo updates)",
      "url": "https://www.powershellgallery.com/api/v2/package/LSUClient/1.8.2",
      "fileName": "lsuclient.1.8.2.nupkg",
      "hosts": [ "www.powershellgallery.com", "cdn.powershellgallery.com" ],
      "verify": { "type": "sha256", "sha256": "a69ea83adb53a9c4361b96734b901d8051c78d4817d1b4988c1d662b2b39eb96" },
      "version": "1.8.2",
      "maxAgeHours": 24
    }
  ]
}
```

`engine\ToolCache.psm1`:

```powershell
Set-StrictMode -Version 2.0

function Get-TcProp {
    param($Obj, [Parameter(Mandatory)][string]$Name)
    if ($null -ne $Obj -and $Obj.PSObject.Properties[$Name]) { $Obj.$Name }
}

function Test-ToolHost {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Url, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Hosts)
    $u = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$u)) { return $false }
    if ($u.Scheme -ne 'https') { return $false }
    $h = $u.Host.ToLowerInvariant()
    foreach ($p in @($Hosts)) {
        $pat = ([string]$p).ToLowerInvariant()
        if ($pat.StartsWith('*.')) {
            $suffix = $pat.Substring(1)
            if ($h.EndsWith($suffix) -and $h.Length -gt $suffix.Length) { return $true }
        } elseif ($h -eq $pat) {
            return $true
        }
    }
    $false
}

function Test-ToolPublisher {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Subject, [Parameter(Mandatory)][string]$Publisher)
    if (-not $Subject) { return $false }
    foreach ($m in [regex]::Matches($Subject, '(?:^|,)\s*O=(?:"([^"]*)"|([^,]*))')) {
        $value = $m.Groups[1].Value
        if (-not $m.Groups[1].Success) { $value = $m.Groups[2].Value }
        if ([string]::Equals($value.Trim(), $Publisher.Trim(), [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    $false
}

function Read-ToolCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $bad = { param($r) throw "Tool catalog is invalid: $r" }
    try { $c = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch { & $bad "cannot read ${Path}: $($_.Exception.Message)" }
    if ((Get-TcProp $c 'schema') -ne 1) { & $bad 'unsupported schema' }
    $seen = @{}
    foreach ($t in @(Get-TcProp $c 'tools')) {
        $id = [string](Get-TcProp $t 'id')
        if ($id -notmatch '^[a-z0-9]+(\.[a-z0-9-]+)+$') { & $bad "bad id '$id'" }
        if ($seen.ContainsKey($id)) { & $bad "duplicate id '$id'" }
        $seen[$id] = $true
        if (-not [string](Get-TcProp $t 'title')) { & $bad "$id has no title" }
        $url = [string](Get-TcProp $t 'url')
        $hosts = @(Get-TcProp $t 'hosts' | Where-Object { $_ })
        if ($hosts.Count -eq 0) { & $bad "$id has no hosts" }
        if (-not (Test-ToolHost -Url $url -Hosts $hosts)) { & $bad "$id url is not https or its host is not in hosts" }
        if ([string](Get-TcProp $t 'fileName') -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { & $bad "$id has a bad fileName" }
        $v = Get-TcProp $t 'verify'
        $type = [string](Get-TcProp $v 'type')
        if ($type -eq 'authenticode') {
            if (-not [string](Get-TcProp $v 'publisher')) { & $bad "$id has no publisher" }
        } elseif ($type -eq 'sha256') {
            if ([string](Get-TcProp $v 'sha256') -notmatch '\A[0-9a-fA-F]{64}\z') { & $bad "$id has a bad sha256" }
        } else {
            & $bad "$id has an unknown verify type '$type'"
        }
        $age = Get-TcProp $t 'maxAgeHours'
        if (-not ($age -is [int] -or $age -is [long]) -or $age -lt 1 -or $age -gt 720) { & $bad "$id has a bad maxAgeHours" }
    }
    $c
}

function Get-ToolEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$Id)
    $e = @(Get-TcProp $Catalog 'tools') | Where-Object { [string](Get-TcProp $_ 'id') -eq $Id } | Select-Object -First 1
    if (-not $e) { throw "Unknown tool '$Id'" }
    $e
}

Export-ModuleMember -Function Read-ToolCatalog, Get-ToolEntry, Test-ToolHost, Test-ToolPublisher
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/tool-catalog.json engine/ToolCache.psm1 tests/unit/ToolCache.Catalog.Tests.ps1
git commit -m "feat(tools): signed tool catalog with host allowlist and exact publisher rules"
```

---

### Task 2: Redirect-checked download

**Files:**
- Modify: `engine\ToolCache.psm1` (add functions and export them)
- Create: `tests\unit\ToolCache.Download.Tests.ps1`

**Interfaces:**
- Consumes: `Test-ToolHost` (Task 1).
- Produces:
  - `Send-ToolHttpRequest -Url <string> -OutFile <string> -TimeoutSec <int>`
    - Returns `{ StatusCode:int; Location:string }`.
    - Makes one GET with no automatic redirect.
    - On a 2xx status it streams the body to `OutFile`.
  - `Save-ToolDownload -Url <string> -Hosts <string[]> -OutFile <string> [-TimeoutSec 600] [-MaxRedirects 5]`
    - Returns the final URL as a string.
    - Throws `"Download refused: <reason>"` for these cases:
      - a disallowed host or a non-https hop;
      - too many redirects;
      - a redirect with no Location header;
      - an HTTP error status.
    - On any failure it deletes a partial `OutFile`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\ToolCache.Download.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    $script:hosts = @('go.microsoft.com', 'definitionupdates.microsoft.com')
}

Describe 'Save-ToolDownload' {
    BeforeEach { $script:out = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.exe') }

    It 'follows allowed redirects and returns the final URL' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache -ParameterFilter { $Url -like 'https://go.microsoft.com/*' } {
            [pscustomobject]@{ StatusCode = 302; Location = 'https://definitionupdates.microsoft.com/download/x/mpam-fe.exe' } }
        Mock Send-ToolHttpRequest -ModuleName ToolCache -ParameterFilter { $Url -like 'https://definitionupdates.microsoft.com/*' } {
            Set-Content -LiteralPath $OutFile -Value 'payload' -Encoding ASCII
            [pscustomobject]@{ StatusCode = 200; Location = $null } }
        $final = Save-ToolDownload -Url 'https://go.microsoft.com/fwlink/?LinkID=121721&arch=x64' -Hosts $script:hosts -OutFile $script:out -TimeoutSec 30
        $final | Should -Be 'https://definitionupdates.microsoft.com/download/x/mpam-fe.exe'
        Get-Content -LiteralPath $script:out -Raw | Should -Match 'payload'
        Should -Invoke Send-ToolHttpRequest -ModuleName ToolCache -Times 2 -ParameterFilter { $TimeoutSec -eq 30 }
    }
    It 'resolves a relative Location against the current URL' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache -ParameterFilter { $Url -eq 'https://go.microsoft.com/a' } {
            [pscustomobject]@{ StatusCode = 301; Location = '/b/file.exe' } }
        Mock Send-ToolHttpRequest -ModuleName ToolCache -ParameterFilter { $Url -eq 'https://go.microsoft.com/b/file.exe' } {
            Set-Content -LiteralPath $OutFile -Value 'x' -Encoding ASCII; [pscustomobject]@{ StatusCode = 200; Location = $null } }
        Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out | Should -Be 'https://go.microsoft.com/b/file.exe'
    }
    It 'refuses a redirect to a host that is not allowed, and leaves no file' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { [pscustomobject]@{ StatusCode = 302; Location = 'https://evil.example.com/mpam-fe.exe' } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*Download refused*evil.example.com*'
        Should -Invoke Send-ToolHttpRequest -ModuleName ToolCache -Times 1
        Test-Path -LiteralPath $script:out | Should -BeFalse
    }
    It 'refuses a redirect to plain http' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { [pscustomobject]@{ StatusCode = 302; Location = 'http://definitionupdates.microsoft.com/f.exe' } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*Download refused*'
    }
    It 'refuses a starting URL that is not allowed without sending anything' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { throw 'should not be called' }
        { Save-ToolDownload -Url 'https://evil.example.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*Download refused*'
        Should -Invoke Send-ToolHttpRequest -ModuleName ToolCache -Times 0
    }
    It 'stops after too many redirects' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { [pscustomobject]@{ StatusCode = 302; Location = 'https://go.microsoft.com/loop' } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out -MaxRedirects 3 } | Should -Throw '*too many redirects*'
        Should -Invoke Send-ToolHttpRequest -ModuleName ToolCache -Times 4
    }
    It 'refuses a redirect with no Location and an error status, deleting partial output' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { [pscustomobject]@{ StatusCode = 302; Location = '' } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*no Location*'
        Mock Send-ToolHttpRequest -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value 'partial' -Encoding ASCII; [pscustomobject]@{ StatusCode = 404; Location = $null } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*HTTP 404*'
        Test-Path -LiteralPath $script:out | Should -BeFalse
    }
    It 'deletes partial output when the sender throws' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value 'partial' -Encoding ASCII; throw 'connection reset' }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*connection reset*'
        Test-Path -LiteralPath $script:out | Should -BeFalse
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ToolCache.Download.Tests.ps1`
Expected: FAIL (functions not found).

- [ ] **Step 3: Implement (add to `engine\ToolCache.psm1` and export `Send-ToolHttpRequest, Save-ToolDownload`)**

```powershell
function Send-ToolHttpRequest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$OutFile, [int]$TimeoutSec = 600)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $req = [Net.HttpWebRequest]::Create($Url)
    $req.Method = 'GET'
    $req.AllowAutoRedirect = $false
    $req.UserAgent = 'RepairKit-ToolCache'
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $resp = $null
    try {
        try {
            $resp = $req.GetResponse()
        } catch [Net.WebException] {
            if ($_.Exception.Response) { $resp = $_.Exception.Response } else { throw }
        }
        $code = [int]$resp.StatusCode
        $location = $resp.Headers['Location']
        if ($code -ge 200 -and $code -lt 300) {
            $in = $resp.GetResponseStream()
            $fs = [IO.File]::Create($OutFile)
            try { $in.CopyTo($fs) } finally { $fs.Dispose(); $in.Dispose() }
        }
        [pscustomobject]@{ StatusCode = $code; Location = $location }
    } finally {
        if ($resp) { $resp.Close() }
    }
}

function Save-ToolDownload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string[]]$Hosts,
        [Parameter(Mandatory)][string]$OutFile,
        [int]$TimeoutSec = 600,
        [int]$MaxRedirects = 5
    )
    $current = $Url
    try {
        for ($hop = 0; $hop -le $MaxRedirects; $hop++) {
            if (-not (Test-ToolHost -Url $current -Hosts $Hosts)) { throw "Download refused: $current is not https or its host is not allowed for this tool." }
            $r = Send-ToolHttpRequest -Url $current -OutFile $OutFile -TimeoutSec $TimeoutSec
            $code = [int]$r.StatusCode
            if ($code -ge 200 -and $code -lt 300) { return $current }
            if (@(301, 302, 303, 307, 308) -contains $code) {
                if (-not $r.Location) { throw "Download refused: redirect from $current has no Location." }
                $current = ([uri]::new([uri]$current, [string]$r.Location)).AbsoluteUri
                continue
            }
            throw "Download refused: HTTP $code from $current."
        }
        throw "Download refused: too many redirects (more than $MaxRedirects)."
    } catch {
        if (Test-Path -LiteralPath $OutFile) { Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue }
        throw
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, then `tests\unit\ToolCache.Catalog.Tests.ps1`. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/ToolCache.psm1 tests/unit/ToolCache.Download.Tests.ps1
git commit -m "feat(tools): https download that checks every redirect hop against the allowlist"
```

---

### Task 3: Verification, sidecars, freshness and `Get-KitTool`

**Files:**
- Modify: `engine\ToolCache.psm1` (add functions and export them)
- Create: `tests\unit\ToolCache.Get.Tests.ps1`

**Interfaces:**
- Consumes:
  - From Task 1: `Read-ToolCatalog`, `Get-ToolEntry`, `Test-ToolPublisher`.
  - From Task 2: `Save-ToolDownload`.
- Produces:
  - `Test-ToolFile -Entry <obj> -Path <string>`
    - Returns `{ Ok:bool; Signer:string; Sha256:string; Reason:string }`.
    - Authenticode entries: `Get-AuthenticodeSignature` must report Status `Valid` and the signer's `O=` must match.
    - Sha256 entries: the file hash must equal the pinned value.
    - Never throws.
  - `Get-ToolSidecar -Path <string>`
    - Returns the sidecar object or `$null`.
    - The sidecar lives at `<file>.json`.
  - `Test-ToolFresh -Entry <obj> -Sidecar <obj> [-Now <datetime>]`
    - Returns `[bool]`.
    - With no sidecar, the tool is stale.
    - If the entry has a `version`: fresh exactly when `sidecar.version` equals it.
    - Otherwise: fresh when `downloadedAt` is within `maxAgeHours` of now.
  - `Get-KitTool -Id <string> -CacheRoot <string> [-CatalogPath <string>] [-Offline] [-Force] [-TimeoutSec 600]`
    - Returns `{ Id; Available:bool; Path; Version; Signer; Sha256; Source:'cache'|'download'|'none'; Reason }`. `Sha256` is the lowercase hash of the file as verified (null when not available).
    - Never throws, except for an unknown id or an invalid catalog.
    - `CatalogPath` defaults to `tool-catalog.json` next to the module.
    - The cached file is `<CacheRoot>\<id>\<fileName>`; its sidecar is the same path plus `.json`.
  - `Update-KitToolCache -CacheRoot <string> [-CatalogPath] [-Offline]`
    - Emits one `Get-KitTool` result per catalog tool.
- Sidecar fields:
  - `id`
  - `version` (the entry's version, or for Authenticode files the file's ProductVersion, or null)
  - `sha256`
  - `signer`
  - `downloadedAt` (UTC, ISO 8601 `o` format)
  - `url`
  - `finalUrl`

- [ ] **Step 1: Write the failing tests**

`tests\unit\ToolCache.Get.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    $script:subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US'
    function New-TestCatalog {
        param([string]$Version = $null, [int]$MaxAge = 24, [string]$PinnedSha)
        $verify = [ordered]@{ type = 'authenticode'; publisher = 'Microsoft Corporation' }
        if ($PinnedSha) { $verify = [ordered]@{ type = 'sha256'; sha256 = $PinnedSha } }
        $t = [ordered]@{ id = 'ms.defender-defs'; title = 'Defs'; url = 'https://go.microsoft.com/fwlink/?LinkID=121721&arch=x64'; fileName = 'mpam-fe.exe'
            hosts = @('go.microsoft.com', 'definitionupdates.microsoft.com'); verify = $verify; version = $Version; maxAgeHours = $MaxAge }
        $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        Set-Content -LiteralPath $p -Value (ConvertTo-Json -InputObject ([ordered]@{ schema = 1; tools = @($t) }) -Depth 6) -Encoding ASCII
        $p
    }
    function Set-ValidSignature {
        Mock Get-AuthenticodeSignature -ModuleName ToolCache {
            [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $script:subject } } }
    }
    function Set-DownloadWrites { param([string]$Content = 'payload-new')
        $script:dlContent = $Content
        Mock Save-ToolDownload -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value $script:dlContent -Encoding ASCII -NoNewline; 'https://definitionupdates.microsoft.com/f/mpam-fe.exe' } }
    function New-CachedTool { param([string]$Root, [string]$Content = 'payload-old', [datetime]$At = (Get-Date).ToUniversalTime(), [string]$Version)
        $d = Join-Path $Root 'ms.defender-defs'; New-Item -ItemType Directory -Path $d -Force | Out-Null
        $f = Join-Path $d 'mpam-fe.exe'; Set-Content -LiteralPath $f -Value $Content -Encoding ASCII -NoNewline
        $sc = [ordered]@{ id = 'ms.defender-defs'; version = $Version; sha256 = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant(); signer = $script:subject; downloadedAt = $At.ToString('o'); url = 'u'; finalUrl = 'u' }
        Set-Content -LiteralPath "$f.json" -Value (ConvertTo-Json -InputObject $sc) -Encoding ASCII
        $f }
}

Describe 'Test-ToolFile' {
    It 'accepts a valid signature from the named publisher' {
        Set-ValidSignature
        $f = Join-Path $TestDrive 'a.exe'; Set-Content -LiteralPath $f -Value 'x' -Encoding ASCII
        $e = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog)) -Id 'ms.defender-defs'
        $r = Test-ToolFile -Entry $e -Path $f
        $r.Ok | Should -BeTrue; $r.Signer | Should -Be $script:subject
    }
    It 'rejects an invalid signature and a different publisher' {
        $f = Join-Path $TestDrive 'b.exe'; Set-Content -LiteralPath $f -Value 'x' -Encoding ASCII
        $e = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog)) -Id 'ms.defender-defs'
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = [pscustomobject]@{ Subject = $script:subject } } }
        (Test-ToolFile -Entry $e -Path $f).Reason | Should -Match 'HashMismatch'
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Evil, O=Evil Ltd' } } }
        $r = Test-ToolFile -Entry $e -Path $f
        $r.Ok | Should -BeFalse; $r.Reason | Should -Match 'not signed by Microsoft Corporation'
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'NotSigned'; SignerCertificate = $null } }
        (Test-ToolFile -Entry $e -Path $f).Ok | Should -BeFalse
    }
    It 'checks a pinned SHA-256 and reports a missing file' {
        $f = Join-Path $TestDrive 'c.bin'; Set-Content -LiteralPath $f -Value 'pinned' -Encoding ASCII -NoNewline
        $sha = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant()
        $e = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog -PinnedSha $sha)) -Id 'ms.defender-defs'
        (Test-ToolFile -Entry $e -Path $f).Ok | Should -BeTrue
        Set-Content -LiteralPath $f -Value 'changed' -Encoding ASCII -NoNewline
        (Test-ToolFile -Entry $e -Path $f).Reason | Should -Match 'does not match the pinned SHA-256'
        (Test-ToolFile -Entry $e -Path (Join-Path $TestDrive 'missing.bin')).Reason | Should -Match 'missing'
    }
}

Describe 'Test-ToolFresh' {
    It 'uses age for rolling links and the version when one is pinned' {
        $now = [datetime]'2026-12-17T12:00:00Z'
        $rolling = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog -MaxAge 24)) -Id 'ms.defender-defs'
        Test-ToolFresh -Entry $rolling -Sidecar ([pscustomobject]@{ downloadedAt = $now.AddHours(-23).ToString('o') }) -Now $now | Should -BeTrue
        Test-ToolFresh -Entry $rolling -Sidecar ([pscustomobject]@{ downloadedAt = $now.AddHours(-25).ToString('o') }) -Now $now | Should -BeFalse
        Test-ToolFresh -Entry $rolling -Sidecar $null -Now $now | Should -BeFalse
        Test-ToolFresh -Entry $rolling -Sidecar ([pscustomobject]@{ downloadedAt = 'garbage' }) -Now $now | Should -BeFalse
        $pinned = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog -Version '5.7.0')) -Id 'ms.defender-defs'
        Test-ToolFresh -Entry $pinned -Sidecar ([pscustomobject]@{ version = '5.7.0'; downloadedAt = $now.AddDays(-90).ToString('o') }) -Now $now | Should -BeTrue
        Test-ToolFresh -Entry $pinned -Sidecar ([pscustomobject]@{ version = '5.6.0'; downloadedAt = $now.ToString('o') }) -Now $now | Should -BeFalse
    }
}

Describe 'Get-KitTool' {
    BeforeEach { $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); $script:cat = New-TestCatalog }

    It 'downloads, verifies, caches and writes a sidecar' {
        Set-ValidSignature; Set-DownloadWrites
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Available | Should -BeTrue; $r.Source | Should -Be 'download'
        $r.Path | Should -Be (Join-Path $script:root 'ms.defender-defs\mpam-fe.exe')
        Get-Content -LiteralPath $r.Path -Raw | Should -Be 'payload-new'
        $sc = Get-ToolSidecar -Path $r.Path
        $sc.sha256 | Should -Be (Get-FileHash -LiteralPath $r.Path -Algorithm SHA256).Hash.ToLowerInvariant()
        $sc.signer | Should -Be $script:subject
        $sc.finalUrl | Should -Be 'https://definitionupdates.microsoft.com/f/mpam-fe.exe'
        $r.Sha256 | Should -Be $sc.sha256
        @(Get-ChildItem -LiteralPath (Join-Path $script:root 'ms.defender-defs') -Directory).Count | Should -Be 0
    }
    It 'uses a fresh cached copy without downloading' {
        Set-ValidSignature; Mock Save-ToolDownload -ModuleName ToolCache { throw 'no download expected' }
        New-CachedTool -Root $script:root | Out-Null
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Source | Should -Be 'cache'; $r.Available | Should -BeTrue
        Should -Invoke Save-ToolDownload -ModuleName ToolCache -Times 0
    }
    It 'refreshes a stale copy, and -Force refreshes a fresh one' {
        Set-ValidSignature; Set-DownloadWrites
        New-CachedTool -Root $script:root -At ((Get-Date).ToUniversalTime().AddHours(-30)) | Out-Null
        (Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat).Source | Should -Be 'download'
        (Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat -Force).Source | Should -Be 'download'
        Should -Invoke Save-ToolDownload -ModuleName ToolCache -Times 2
    }
    It 'offline: uses a stale but valid cached copy, otherwise reports not available offline' {
        Set-ValidSignature; Mock Save-ToolDownload -ModuleName ToolCache { throw 'no download offline' }
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat -Offline
        $r.Available | Should -BeFalse; $r.Source | Should -Be 'none'; $r.Reason | Should -Match 'not available offline'
        New-CachedTool -Root $script:root -At ((Get-Date).ToUniversalTime().AddDays(-10)) | Out-Null
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat -Offline
        $r.Available | Should -BeTrue; $r.Source | Should -Be 'cache'; $r.Reason | Should -Match 'offline'
        Should -Invoke Save-ToolDownload -ModuleName ToolCache -Times 0
    }
    It 'never hands out a cached file that no longer verifies' {
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = $null } }
        Mock Save-ToolDownload -ModuleName ToolCache { throw 'offline' }
        New-CachedTool -Root $script:root | Out-Null
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat -Offline
        $r.Available | Should -BeFalse; $r.Path | Should -BeNullOrEmpty
    }
    It 'keeps the old copy when a fresh download fails verification' {
        Set-DownloadWrites -Content 'tampered'
        $script:calls = 0
        Mock Get-AuthenticodeSignature -ModuleName ToolCache {
            if ((Get-Content -LiteralPath $FilePath -Raw) -eq 'tampered') { [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = $null } }
            else { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $script:subject } } } }
        $f = New-CachedTool -Root $script:root -At ((Get-Date).ToUniversalTime().AddHours(-30))
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Available | Should -BeTrue; $r.Source | Should -Be 'cache'; $r.Reason | Should -Match 'HashMismatch'
        Get-Content -LiteralPath $f -Raw | Should -Be 'payload-old'
        @(Get-ChildItem -LiteralPath (Join-Path $script:root 'ms.defender-defs') -Directory).Count | Should -Be 0
    }
    It 'reports a failed download with no cache as unavailable' {
        Mock Save-ToolDownload -ModuleName ToolCache { throw 'Download refused: HTTP 404 from x.' }
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Available | Should -BeFalse; $r.Reason | Should -Match 'HTTP 404'
    }
    It 'throws on an unknown tool id' {
        { Get-KitTool -Id 'nope.tool' -CacheRoot $script:root -CatalogPath $script:cat } | Should -Throw "*Unknown tool*"
    }
    It 'Update-KitToolCache returns one result per catalog tool' {
        Set-ValidSignature; Set-DownloadWrites
        $all = @(Update-KitToolCache -CacheRoot $script:root -CatalogPath $script:cat)
        $all.Count | Should -Be 1
        $all[0].Id | Should -Be 'ms.defender-defs'; $all[0].Available | Should -BeTrue
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ToolCache.Get.Tests.ps1`
Expected: FAIL (functions not found).

- [ ] **Step 3: Implement (add to `engine\ToolCache.psm1` and export `Test-ToolFile, Get-ToolSidecar, Test-ToolFresh, Get-KitTool, Update-KitToolCache`)**

```powershell
function Test-ToolFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Path)
    $res = [pscustomobject]@{ Ok = $false; Signer = $null; Sha256 = $null; Reason = '' }
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { $res.Reason = "The file is missing: $Path"; return $res }
        $res.Sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
        $v = Get-TcProp $Entry 'verify'
        if ([string](Get-TcProp $v 'type') -eq 'sha256') {
            if ($res.Sha256 -ne ([string](Get-TcProp $v 'sha256')).ToLowerInvariant()) { $res.Reason = 'The file does not match the pinned SHA-256.'; return $res }
            $res.Ok = $true
            return $res
        }
        $publisher = [string](Get-TcProp $v 'publisher')
        $sig = Get-AuthenticodeSignature -FilePath $Path
        $status = [string](Get-TcProp $sig 'Status')
        $cert = Get-TcProp $sig 'SignerCertificate'
        $subject = [string](Get-TcProp $cert 'Subject')
        $res.Signer = $subject
        if ($status -ne 'Valid') { $res.Reason = "The signature is not valid ($status)."; return $res }
        if (-not (Test-ToolPublisher -Subject $subject -Publisher $publisher)) { $res.Reason = "The file is not signed by $publisher (signer: $subject)."; return $res }
        $res.Ok = $true
        $res
    } catch {
        $res.Reason = "Could not verify the file: $($_.Exception.Message)"
        $res
    }
}

function Get-ToolSidecar {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $p = "$Path.json"
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    try { Get-Content -LiteralPath $p -Raw | ConvertFrom-Json } catch { $null }
}

function Test-ToolFresh {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Entry, [AllowNull()]$Sidecar, [datetime]$Now = (Get-Date).ToUniversalTime())
    if ($null -eq $Sidecar) { return $false }
    $want = [string](Get-TcProp $Entry 'version')
    if ($want) { return ([string](Get-TcProp $Sidecar 'version') -eq $want) }
    $at = [datetime]::MinValue
    $styles = [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal
    if (-not [datetime]::TryParse([string](Get-TcProp $Sidecar 'downloadedAt'), [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$at)) { return $false }
    $age = $Now.ToUniversalTime() - $at
    ($age.TotalHours -ge 0 -and $age.TotalHours -lt [double](Get-TcProp $Entry 'maxAgeHours'))
}

function Get-KitTool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$CacheRoot,
        [string]$CatalogPath = (Join-Path $PSScriptRoot 'tool-catalog.json'),
        [switch]$Offline,
        [switch]$Force,
        [int]$TimeoutSec = 600
    )
    $entry = Get-ToolEntry -Catalog (Read-ToolCatalog -Path $CatalogPath) -Id $Id
    $dir = Join-Path $CacheRoot $Id
    $path = Join-Path $dir ([string]$entry.fileName)
    $res = [pscustomobject]@{ Id = $Id; Available = $false; Path = $null; Version = $null; Signer = $null; Sha256 = $null; Source = 'none'; Reason = '' }
    $cachedOk = $false
    $cachedSha = $null
    $sidecar = $null
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $check = Test-ToolFile -Entry $entry -Path $path
        if ($check.Ok) { $cachedOk = $true; $cachedSha = $check.Sha256; $sidecar = Get-ToolSidecar -Path $path } else { $res.Reason = "Cached copy rejected: $($check.Reason)" }
    }
    $useCache = {
        param([string]$Why)
        $res.Available = $true; $res.Path = $path; $res.Source = 'cache'; $res.Reason = $Why; $res.Sha256 = $cachedSha
        $res.Version = [string](Get-TcProp $sidecar 'version'); $res.Signer = [string](Get-TcProp $sidecar 'signer')
        $res
    }
    if ($cachedOk -and -not $Force -and (Test-ToolFresh -Entry $entry -Sidecar $sidecar)) { return (& $useCache '') }
    if ($Offline) {
        if ($cachedOk) { return (& $useCache 'Offline: using the cached copy, which may be out of date.') }
        $res.Reason = (@($res.Reason, 'The tool is not available offline.') | Where-Object { $_ }) -join ' '
        return $res
    }
    $stage = Join-Path $dir ('download-' + [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        $tmp = Join-Path $stage ([string]$entry.fileName)
        $finalUrl = Save-ToolDownload -Url ([string]$entry.url) -Hosts @($entry.hosts) -OutFile $tmp -TimeoutSec $TimeoutSec
        $check = Test-ToolFile -Entry $entry -Path $tmp
        if (-not $check.Ok) { throw "The download was rejected: $($check.Reason)" }
        $version = [string](Get-TcProp $entry 'version')
        if (-not $version -and [string]$entry.verify.type -eq 'authenticode') {
            $pv = (Get-Item -LiteralPath $tmp).VersionInfo.ProductVersion
            if ($pv) { $version = ([string]$pv).Trim() }
        }
        $sc = [ordered]@{
            id = $Id; version = $(if ($version) { $version } else { $null }); sha256 = $check.Sha256; signer = $check.Signer
            downloadedAt = (Get-Date).ToUniversalTime().ToString('o'); url = [string]$entry.url; finalUrl = $finalUrl
        }
        Move-Item -LiteralPath $tmp -Destination $path -Force
        [IO.File]::WriteAllText("$path.json", (ConvertTo-Json -InputObject $sc), [Text.Encoding]::ASCII)
        $res.Available = $true; $res.Path = $path; $res.Source = 'download'; $res.Reason = ''
        $res.Version = $sc.version; $res.Signer = $check.Signer; $res.Sha256 = $check.Sha256
        return $res
    } catch {
        $why = $_.Exception.Message
        if ($cachedOk) { return (& $useCache "Refresh failed, using the cached copy: $why") }
        $res.Reason = $why
        return $res
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Update-KitToolCache {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$CacheRoot, [string]$CatalogPath = (Join-Path $PSScriptRoot 'tool-catalog.json'), [switch]$Offline)
    $catalog = Read-ToolCatalog -Path $CatalogPath
    foreach ($t in @($catalog.tools)) {
        Get-KitTool -Id ([string]$t.id) -CacheRoot $CacheRoot -CatalogPath $CatalogPath -Offline:$Offline
    }
}
```

If `Move-Item -Force` cannot replace a cached file that is in use, the catch branch keeps the old copy (the test "keeps the old copy" covers the reject path; replacing is covered by "refreshes a stale copy").

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, then the two earlier ToolCache test files. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/ToolCache.psm1 tests/unit/ToolCache.Get.Tests.ps1
git commit -m "feat(tools): verified tool cache with sidecars, freshness and offline fallback"
```

---

### Task 4: Console, session, launcher wiring and `-RefreshCache`

**Files:**
- Modify:
  - `RepairKit-Console.ps1`: the param block, the resume path block, the `-ListFixes` area and the `$context` hashtable.
  - `engine\Session.psm1`: `New-RepairSession`, `Register-ResumeTask`.
  - `launcher\Start-RepairKit.ps1`: the child args block near the `-OutputRoot` and `-LaborTimesPath` handling.
  - `README.md`
- Create: `tests\unit\ToolCache.Console.Tests.ps1`

**Interfaces:**
- Consumes: `Update-KitToolCache` and `Get-KitTool` (Task 3); `Test-Internet` (`engine\Common.psm1`).
- Produces:
  - Console `-CacheRoot <string>`:
    - Default is `<console folder>\cache`.
    - On `-Resume`, the value comes from session.json unless it was passed.
    - It is stored as `CacheRoot` in the session.
  - Console `-RefreshCache`:
    - Runs after `-ListFixes` and before the admin check.
    - Checks the internet once with `Test-Internet`; offline means `-Offline`.
    - Prints `Id`, `Status` (`Ready` or `Not available`), `Version` and `Note` for each tool.
    - Exits 0 when every tool is available, otherwise 1.
  - Fix context gains:
    - `CacheRoot`
    - `ToolCatalogPath` (`<console folder>\engine\tool-catalog.json`)
    - `GetTool`, a scriptblock `param($Id) Get-KitTool -Id $Id -CacheRoot <CacheRoot> -CatalogPath <ToolCatalogPath> -Offline:(-not (Test-Internet))`
  - `New-RepairSession ... [-CacheRoot <string>]` stores `CacheRoot`.
  - `Register-ResumeTask` adds `-CacheRoot "<path>"`, using the same trailing-backslash rule.
  - The launcher passes `-CacheRoot`:
    - `$layout.Cache` when the kit is writable or copied local;
    - `Join-Path $LocalRoot 'cache'` on read-only media without `-CopyToLocal`;
    - nothing if `-CacheRoot` is already in ConsoleArgs.

- [ ] **Step 1: Write the failing tests**

`tests\unit\ToolCache.Console.Tests.ps1`:

```powershell
BeforeAll {
    $script:root = Join-Path $PSScriptRoot '..\..'
    Import-Module (Join-Path $script:root 'engine\Session.psm1') -Force
}

Describe 'Session and resume carry the cache folder' {
    It 'stores CacheRoot in session.json' {
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'out') -Ticket 'c' -CacheRoot 'E:\cache'
        (Get-Content -LiteralPath (Join-Path $s.Directory 'session.json') -Raw | ConvertFrom-Json).CacheRoot | Should -Be 'E:\cache'
    }
    It 'passes -CacheRoot on the resume task command line' {
        Mock New-ScheduledTaskAction -ModuleName Session { [pscustomobject]@{ Argument = $Argument } }
        Mock New-ScheduledTaskTrigger -ModuleName Session { 'trigger' }
        Mock New-ScheduledTaskPrincipal -ModuleName Session { 'principal' }
        Mock New-ScheduledTaskSettingsSet -ModuleName Session { 'settings' }
        Mock Register-ScheduledTask -ModuleName Session { }
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'out2') -Ticket 'c' -CacheRoot 'E:\'
        Register-ResumeTask -Session $s -LauncherPath 'C:\kit\RepairKit-Console.ps1'
        Should -Invoke New-ScheduledTaskAction -ModuleName Session -ParameterFilter { $Argument -match '-CacheRoot "E:\\\."' }
    }
}

Describe 'Console -RefreshCache' {
    It 'refreshes the cache offline and reports a tool that is not cached' {
        $cache = Join-Path $TestDrive 'cache'
        $probe = Join-Path $TestDrive 'probe.ps1'
        # Run the real console with Test-Internet forced offline through a wrapper that pre-defines it.
        Set-Content -LiteralPath $probe -Encoding ASCII -Value @"
`$console = '$((Join-Path $script:root 'RepairKit-Console.ps1'))'
`$env:RK_TEST = '1'
& `$console -RefreshCache -CacheRoot '$cache' -OfflineForTest
exit `$LASTEXITCODE
"@
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $probe 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $out | Should -Match 'ms\.defender-defs'
        $out | Should -Match 'Not available'
        $out | Should -Match 'not available offline'
    }
}

Describe 'Launcher passes the cache folder' {
    It 'adds -CacheRoot for the stick cache' {
        $text = Get-Content -LiteralPath (Join-Path $script:root 'launcher\Start-RepairKit.ps1') -Raw
        $text | Should -Match "-CacheRoot"
    }
}
```

The console test needs a way to force offline without a network. Add a hidden switch `-OfflineForTest` to the console. It is honored only when `$env:RK_TEST -eq '1'`, or when the test sets it in the probe; it skips `Test-Internet` and behaves as offline. Since it only *reduces* what the console does (no downloads), it is not a security switch. The probe script sets `$env:RK_TEST = '1'` in its own child process, so the test process is unchanged. Replace the last `Describe` with a real end-to-end launcher check if Task 7's `Launcher.Tests.ps1` helpers make that simple. Otherwise keep the text check and add an assertion in the existing launcher test `'updates at startup, then runs the new version'` that the console received `-CacheRoot`. For example, run a stick with `-ListFixes` and assert that `kit\..\cache` exists, because the launcher creates it.

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ToolCache.Console.Tests.ps1`
Expected: FAIL.

- [ ] **Step 3: Implement**

`engine\Session.psm1`:
- Add `[string]$CacheRoot` to `New-RepairSession`'s params and `CacheRoot = $CacheRoot` to the session object, after `LaborTimesPath`.
- In `Register-ResumeTask`, change the pair list to `@(@('OutputRoot', '-OutputRoot'), @('LaborTimesPath', '-LaborTimesPath'), @('CacheRoot', '-CacheRoot'))`.

`RepairKit-Console.ps1`:
- Add `[string]$CacheRoot`, `[switch]$RefreshCache` and `[switch]$OfflineForTest` to the param block.
- Add `'ToolCache'` to the module import list.
- In the `-Resume` peek block, add the same pattern for `CacheRoot`.
- After the `LaborTimesPath` default, add:

```powershell
if (-not $CacheRoot) { $CacheRoot = Join-Path $here 'cache' }
$toolCatalog = Join-Path $here 'engine\tool-catalog.json'
```

- After the `if ($ListFixes) { ... }` block, add:

```powershell
if ($RefreshCache) {
    $offline = $true
    if (-not ($OfflineForTest -and $env:RK_TEST -eq '1')) { $offline = -not (Test-Internet) }
    if ($offline) { Write-Host 'No internet: checking the cached tools only.' -ForegroundColor Yellow }
    New-Item -ItemType Directory -Path $CacheRoot -Force | Out-Null
    $results = @(Update-KitToolCache -CacheRoot $CacheRoot -CatalogPath $toolCatalog -Offline:$offline)
    $results | ForEach-Object {
        $status = 'Not available'
        if ($_.Available) { $status = 'Ready' }
        [pscustomobject]@{ Id = $_.Id; Status = $status; Version = $_.Version; Note = $_.Reason }
    } | Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Output
    if (@($results | Where-Object { -not $_.Available }).Count -gt 0) { exit 1 }
    exit 0
}
```

- In the `New-RepairSession` call, add `-CacheRoot $CacheRoot`.
- In `$context`, add:

```powershell
        CacheRoot = $CacheRoot
        ToolCatalogPath = $toolCatalog
        GetTool = { param($Id) Get-KitTool -Id $Id -CacheRoot $CacheRoot -CatalogPath $toolCatalog -Offline:(-not (Test-Internet)) }
```

`launcher\Start-RepairKit.ps1`:
- Next to where `$outputRoot` is decided, compute `$cacheRoot`. It is `$layout.Cache` by default, which also covers the copied-local layout. In the read-only branch without `-CopyToLocal`, it is `Join-Path $LocalRoot 'cache'`.
- Create the folder with `New-Item -ItemType Directory -Force`.
- In the child args block, add:

```powershell
if (-not ($ConsoleArgs -contains '-CacheRoot')) { $childArgs += @('-CacheRoot', $cacheRoot) }
```

`README.md`: add under the updates section:

```markdown
### Tool cache

RepairKit downloads outside tools (Defender definitions and the LSUClient module for Lenovo updates now; Dell, HP and winget parts as their fixes arrive) into `cache\` on the stick. A tool is used only if it is signed by its maker (or matches a pinned hash) and came only from that maker's servers. Run `RepairKit.cmd -RefreshCache` while online to fill the cache for offline jobs. Offline, cached tools are used if they still verify; otherwise the fix says the tool is not available offline.
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, `tests\unit\Session.Tests.ps1`, `tests\unit\Console.Tests.ps1`, `tests\unit\Launcher.Tests.ps1`, then the full suite.
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add RepairKit-Console.ps1 engine/Session.psm1 launcher/Start-RepairKit.ps1 README.md tests/unit/ToolCache.Console.Tests.ps1
git commit -m "feat(tools): console -RefreshCache, cache folder through session, resume and launcher"
```

---

### Task 5: Publisher helper `dev\Add-ToolCatalogEntry.ps1`

**Files:**
- Create: `dev\Add-ToolCatalogEntry.ps1`, `tests\unit\ToolCatalogEntry.Tests.ps1`

**Interfaces:**
- Consumes: `Save-ToolDownload`, `Test-ToolFile`, `Read-ToolCatalog` (`engine\ToolCache.psm1`).
- Produces `dev\Add-ToolCatalogEntry.ps1`. Parameters:
  - `-Id`, `-Title`, `-Url`, `-FileName`, `-Hosts <string[]>`
  - `-Publisher <string>` or `-PinSha256` (switch)
  - `[-Version]`, `[-MaxAgeHours 24]`
  - `[-CatalogPath engine\tool-catalog.json]`
  - `[-TimeoutSec 600]`

  What it does:
  1. Downloads `-Url` to a temp folder with `Save-ToolDownload`, using the same hop checks.
  2. With `-Publisher`, it verifies with `Test-ToolFile`, then prints the signer and SHA-256.
  3. With `-PinSha256`, it records the downloaded file's SHA-256.
  4. It inserts or replaces the entry by id and writes the catalog, ASCII, through a `.tmp` and rename. It validates the result with `Read-ToolCatalog` before replacing the file.
  5. It deletes the temp folder.
  6. It prints the final URL. If a hop host was missing from `-Hosts`, it fails with the hop shown, so the publisher learns the real redirect chain.

- [ ] **Step 1: Write the failing tests**

`tests\unit\ToolCatalogEntry.Tests.ps1`:

```powershell
BeforeAll {
    $script:script = Join-Path $PSScriptRoot '..\..\dev\Add-ToolCatalogEntry.ps1'
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    function New-EmptyCatalog { $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json'); Set-Content -LiteralPath $p -Value '{"schema":1,"tools":[]}' -Encoding ASCII; $p }
}

Describe 'Add-ToolCatalogEntry' {
    It 'adds a pinned-hash entry from a download and keeps the catalog valid' {
        Mock Save-ToolDownload -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value 'module-bytes' -Encoding ASCII -NoNewline; 'https://cdn.example.com/x.nupkg' }
        $cat = New-EmptyCatalog
        & $script:script -Id 'lenovo.lsuclient' -Title 'LSUClient' -Url 'https://www.example.com/api/v2/package/LSUClient/1.8.2' -FileName 'lsuclient.1.8.2.nupkg' -Hosts @('www.example.com', 'cdn.example.com') -PinSha256 -Version '1.8.2' -CatalogPath $cat | Out-Null
        $c = Read-ToolCatalog -Path $cat
        $e = Get-ToolEntry -Catalog $c -Id 'lenovo.lsuclient'
        $e.verify.type | Should -Be 'sha256'
        $e.verify.sha256 | Should -Be ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::ASCII.GetBytes('module-bytes'))).Replace('-', '').ToLowerInvariant())
        $e.version | Should -Be '1.8.2'
    }
    It 'replaces an existing entry with the same id' {
        Mock Save-ToolDownload -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value 'v1' -Encoding ASCII -NoNewline; 'https://www.example.com/f' }
        $cat = New-EmptyCatalog
        & $script:script -Id 'a.b' -Title 'T' -Url 'https://www.example.com/f' -FileName 'f.bin' -Hosts @('www.example.com') -PinSha256 -Version '1' -CatalogPath $cat | Out-Null
        Mock Save-ToolDownload -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value 'v2' -Encoding ASCII -NoNewline; 'https://www.example.com/f' }
        & $script:script -Id 'a.b' -Title 'T' -Url 'https://www.example.com/f' -FileName 'f.bin' -Hosts @('www.example.com') -PinSha256 -Version '2' -CatalogPath $cat | Out-Null
        $c = Read-ToolCatalog -Path $cat
        @($c.tools).Count | Should -Be 1
        (Get-ToolEntry -Catalog $c -Id 'a.b').version | Should -Be '2'
    }
    It 'refuses a signed entry whose signer does not match, and leaves the catalog unchanged' {
        Mock Save-ToolDownload -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value 'x' -Encoding ASCII; 'https://www.example.com/f.exe' }
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Evil, O=Evil Ltd' } } }
        $cat = New-EmptyCatalog
        $before = Get-Content -LiteralPath $cat -Raw
        { & $script:script -Id 'dell.dcu' -Title 'DCU' -Url 'https://www.example.com/f.exe' -FileName 'f.exe' -Hosts @('www.example.com') -Publisher 'Dell Inc' -CatalogPath $cat } | Should -Throw '*not signed by Dell Inc*'
        Get-Content -LiteralPath $cat -Raw | Should -Be $before
    }
    It 'shows the refused hop when a redirect host is missing' {
        Mock Save-ToolDownload -ModuleName ToolCache { throw 'Download refused: https://cdn.other.com/f.exe is not https or its host is not allowed for this tool.' }
        { & $script:script -Id 'a.b' -Title 'T' -Url 'https://www.example.com/f' -FileName 'f.bin' -Hosts @('www.example.com') -PinSha256 -CatalogPath (New-EmptyCatalog) } | Should -Throw '*cdn.other.com*'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ToolCatalogEntry.Tests.ps1`
Expected: FAIL (script not found).

- [ ] **Step 3: Implement `dev\Add-ToolCatalogEntry.ps1`**

```powershell
<#
.SYNOPSIS
    Publisher helper: downloads a tool with the same checks the kit uses, then adds or updates its
    entry in engine\tool-catalog.json. Use -Publisher for Authenticode-signed tools, -PinSha256 for
    unsigned items (pins the hash of what was downloaded now). Commit the catalog and publish a release.
#>
[CmdletBinding(DefaultParameterSetName = 'Signed')]
param(
    [Parameter(Mandatory)][string]$Id,
    [Parameter(Mandatory)][string]$Title,
    [Parameter(Mandatory)][string]$Url,
    [Parameter(Mandatory)][string]$FileName,
    [Parameter(Mandatory)][string[]]$Hosts,
    [Parameter(Mandatory, ParameterSetName = 'Signed')][string]$Publisher,
    [Parameter(Mandatory, ParameterSetName = 'Pinned')][switch]$PinSha256,
    [string]$Version,
    [int]$MaxAgeHours = 24,
    [string]$CatalogPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'engine\tool-catalog.json'),
    [int]$TimeoutSec = 600
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'engine\ToolCache.psm1')
$temp = Join-Path ([IO.Path]::GetTempPath()) ('rk-tool-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $file = Join-Path $temp $FileName
    $final = Save-ToolDownload -Url $Url -Hosts $Hosts -OutFile $file -TimeoutSec $TimeoutSec
    Write-Host "Downloaded from $final"
    if ($PSCmdlet.ParameterSetName -eq 'Signed') {
        $verify = [ordered]@{ type = 'authenticode'; publisher = $Publisher }
    } else {
        $verify = [ordered]@{ type = 'sha256'; sha256 = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
    $entry = [ordered]@{
        id = $Id; title = $Title; url = $Url; fileName = $FileName; hosts = @($Hosts); verify = $verify
        version = $(if ($Version) { $Version } else { $null }); maxAgeHours = $MaxAgeHours
    }
    $check = Test-ToolFile -Entry ([pscustomobject]@{ verify = [pscustomobject]$verify }) -Path $file
    if (-not $check.Ok) { throw "Refusing to add ${Id}: $($check.Reason)" }
    Write-Host "SHA-256: $($check.Sha256)"
    if ($check.Signer) { Write-Host "Signer:  $($check.Signer)" }

    $doc = Get-Content -LiteralPath $CatalogPath -Raw | ConvertFrom-Json
    $tools = @(@($doc.tools) | Where-Object { [string]$_.id -ne $Id }) + @([pscustomobject]$entry)
    $out = [ordered]@{ schema = 1; tools = @($tools | Sort-Object { [string]$_.id }) }
    $tmp = "$CatalogPath.tmp"
    [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $out -Depth 6), [Text.Encoding]::ASCII)
    try { Read-ToolCatalog -Path $tmp | Out-Null } catch { Remove-Item -LiteralPath $tmp -Force; throw }
    Move-Item -LiteralPath $tmp -Destination $CatalogPath -Force
    Write-Host "Catalog updated: $CatalogPath" -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
```

`Test-ToolFile` reads `verify.type` and the pinned value. A pinned entry built from the file just downloaded always passes. That is intended: the check exists for the signed case.

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, then the full suite. Then run the ASCII and parse checks:

```bash
cd /c/Users/Tarun/project/repair && LC_ALL=C grep -rn '[^[:print:][:space:]]' engine/ToolCache.psm1 engine/tool-catalog.json dev/Add-ToolCatalogEntry.ps1 RepairKit-Console.ps1 launcher/Start-RepairKit.ps1 engine/Session.psm1 tests/unit/ToolCache*.ps1 tests/unit/ToolCatalogEntry.Tests.ps1; echo checks-done
```

Expected: all PASS; the checks print only `checks-done`.

- [ ] **Step 5: Commit**

```bash
git add dev/Add-ToolCatalogEntry.ps1 tests/unit/ToolCatalogEntry.Tests.ps1
git commit -m "feat(tools): publisher helper that verifies a download and writes its catalog entry"
```

---

### Task 6: Load a module tool safely (`Import-KitToolModule`)

**Files:**
- Modify: `engine\ToolCache.psm1` (add the function and export it)
- Create: `tests\unit\ToolCache.Module.Tests.ps1`

**Interfaces:**
- Consumes: a `Get-KitTool` result (Task 3), with `Available`, `Path`, `Sha256` and `Id`.
- Produces `Import-KitToolModule -Tool <obj> -ModuleName <string> -Destination <string>`:
  - Returns the imported `PSModuleInfo`. The module is imported `-Global`.
  - Throws if:
    - the tool is not available;
    - the module name does not match `^[A-Za-z0-9._-]+$`;
    - the bytes' SHA-256 differs from `Tool.Sha256` ("changed since it was verified");
    - an entry would land outside `<Destination>\<ModuleName>` ("Unsafe path in package");
    - `<ModuleName>.psd1` is missing.
  - It skips NuGet metadata: `_rels\`, `package\`, `[Content_Types].xml`, and a root-level `*.nuspec`.
  - `<Destination>\<ModuleName>` is emptied first.

- [ ] **Step 1: Write the failing tests**

`tests\unit\ToolCache.Module.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Add-Type -AssemblyName System.IO.Compression
    function New-FakeNupkg {
        param([string]$Path, [hashtable]$Entries)
        $fs = [IO.File]::Create($Path)
        try {
            $zip = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
            try {
                foreach ($k in $Entries.Keys) {
                    $w = New-Object IO.StreamWriter($zip.CreateEntry($k).Open())
                    try { $w.Write([string]$Entries[$k]) } finally { $w.Dispose() }
                }
            } finally { $zip.Dispose() }
        } finally { $fs.Dispose() }
        [pscustomobject]@{ Id = 'test.module'; Available = $true; Path = $Path; Sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant(); Reason = '' }
    }
    $script:good = @{
        'RkFakeModule.psd1' = "@{ RootModule = 'RkFakeModule.psm1'; ModuleVersion = '1.0.0'; FunctionsToExport = @('Get-RkFake') }"
        'RkFakeModule.psm1' = "function Get-RkFake { 'fake-ok' }"
        'Private/Helper.ps1' = '# helper'
        'RkFakeModule.nuspec' = '<package/>'
        '_rels/.rels' = '<rels/>'
        'package/services/metadata/core-properties/x.psmdcp' = '<x/>'
        '[Content_Types].xml' = '<types/>'
    }
}
AfterAll { Remove-Module RkFakeModule -Force -ErrorAction SilentlyContinue }

Describe 'Import-KitToolModule' {
    It 'extracts the module without NuGet metadata and imports it' {
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'good.nupkg') -Entries $script:good
        $dest = Join-Path $TestDrive 'mods1'
        $m = Import-KitToolModule -Tool $tool -ModuleName 'RkFakeModule' -Destination $dest
        $m.Name | Should -Be 'RkFakeModule'
        Get-RkFake | Should -Be 'fake-ok'
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\Private\Helper.ps1') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\_rels') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\package') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\RkFakeModule.nuspec') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\[Content_Types].xml') | Should -BeFalse
    }
    It 'refuses a file that changed after it was verified' {
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'changed.nupkg') -Entries $script:good
        $tool.Sha256 = ('0' * 64)
        { Import-KitToolModule -Tool $tool -ModuleName 'RkFakeModule' -Destination (Join-Path $TestDrive 'mods2') } | Should -Throw '*changed since it was verified*'
        Test-Path -LiteralPath (Join-Path $TestDrive 'mods2\RkFakeModule\RkFakeModule.psm1') | Should -BeFalse
    }
    It 'refuses an unavailable tool and a bad module name' {
        { Import-KitToolModule -Tool ([pscustomobject]@{ Id = 'x.y'; Available = $false; Path = $null; Sha256 = $null; Reason = 'The tool is not available offline.' }) -ModuleName 'RkFakeModule' -Destination $TestDrive } | Should -Throw '*not available offline*'
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'name.nupkg') -Entries $script:good
        { Import-KitToolModule -Tool $tool -ModuleName '..\evil' -Destination $TestDrive } | Should -Throw '*Bad module name*'
    }
    It 'refuses a package entry that escapes the module folder' {
        $e = $script:good.Clone(); $e['../../evil.ps1'] = 'bad'
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'slip.nupkg') -Entries $e
        { Import-KitToolModule -Tool $tool -ModuleName 'RkFakeModule' -Destination (Join-Path $TestDrive 'mods3\a') } | Should -Throw '*Unsafe path in package*'
        Test-Path -LiteralPath (Join-Path $TestDrive 'evil.ps1') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $TestDrive 'mods3\evil.ps1') | Should -BeFalse
    }
    It 'refuses a package without the module manifest' {
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'nomani.nupkg') -Entries @{ 'Other.psm1' = '#' }
        { Import-KitToolModule -Tool $tool -ModuleName 'RkFakeModule' -Destination (Join-Path $TestDrive 'mods4') } | Should -Throw '*has no RkFakeModule.psd1*'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ToolCache.Module.Tests.ps1`
Expected: FAIL (function not found).

- [ ] **Step 3: Implement (add to `engine\ToolCache.psm1` and export `Import-KitToolModule`)**

```powershell
function Import-KitToolModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Tool, [Parameter(Mandatory)][string]$ModuleName, [Parameter(Mandatory)][string]$Destination)
    if (-not (Get-TcProp $Tool 'Available') -or -not (Get-TcProp $Tool 'Path')) { throw "Tool $(Get-TcProp $Tool 'Id') is not available: $(Get-TcProp $Tool 'Reason')" }
    if ($ModuleName -notmatch '^[A-Za-z0-9._-]+$') { throw "Bad module name '$ModuleName'." }
    # Hash and extract the same bytes, so a file swapped after verification is never loaded.
    $bytes = [IO.File]::ReadAllBytes([string]$Tool.Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() } finally { $sha.Dispose() }
    if ($hash -ne ([string](Get-TcProp $Tool 'Sha256')).ToLowerInvariant()) { throw "The package for $($Tool.Id) changed since it was verified." }
    $target = Join-Path $Destination $ModuleName
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    $root = [IO.Path]::GetFullPath($target).TrimEnd('\') + '\'
    Add-Type -AssemblyName System.IO.Compression
    $ms = New-Object IO.MemoryStream(, $bytes)
    $zip = New-Object IO.Compression.ZipArchive($ms, [IO.Compression.ZipArchiveMode]::Read)
    try {
        foreach ($e in $zip.Entries) {
            if (-not $e.Name) { continue }
            $name = [Uri]::UnescapeDataString($e.FullName).Replace('/', '\')
            if ($name -match '^(_rels|package)\\' -or $name -eq '[Content_Types].xml' -or ($name -like '*.nuspec' -and $name -notmatch '\\')) { continue }
            $dest = [IO.Path]::GetFullPath((Join-Path $target $name))
            if (-not $dest.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw "Unsafe path in package: $($e.FullName)" }
            New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
            $in = $e.Open()
            try {
                $out = [IO.File]::Create($dest)
                try { $in.CopyTo($out) } finally { $out.Dispose() }
            } finally { $in.Dispose() }
        }
    } catch {
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
        throw
    } finally {
        $zip.Dispose(); $ms.Dispose()
    }
    $psd1 = Join-Path $target "$ModuleName.psd1"
    if (-not (Test-Path -LiteralPath $psd1)) { throw "The package has no $ModuleName.psd1." }
    Import-Module $psd1 -Force -Global -PassThru
}
```

`Join-Path` with a name containing `[` is fine because `-LiteralPath` is used for every file call. The metadata file `[Content_Types].xml` is skipped before any path call.

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, then the full suite. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/ToolCache.psm1 tests/unit/ToolCache.Module.Tests.ps1
git commit -m "feat(tools): load a verified module package (LSUClient) from memory with a zip-slip guard"
```

---

## After the plan (not tasks for subagents)

- With approval, run one live check: `RepairKit.cmd -RefreshCache` on a PC with internet. It confirms the real Defender redirect chain stays within the allowed hosts. If it doesn't, fix the hosts with `dev\Add-ToolCatalogEntry.ps1`.
- Plan 5's Lenovo path calls `Get-KitTool -Id lenovo.lsuclient`, then `Import-KitToolModule -ModuleName LSUClient -Destination <session>\modules`.
- Plans 4 and 5 add the winget, Dell and HP entries with `dev\Add-ToolCatalogEntry.ps1`, using verified real URLs.
