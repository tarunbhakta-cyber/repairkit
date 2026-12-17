BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    function New-FakeUpdate {
        param([string]$Id, [string]$Title, [string[]]$Cats = @('Security Updates'), [bool]$BrowseOnly = $false, [bool]$Downloaded = $true, [string]$DriverClass)
        $u = [pscustomobject]@{
            Title = $Title; Identity = [pscustomobject]@{ UpdateID = $Id }; KBArticleIDs = @('5000001')
            Categories = @($Cats | ForEach-Object { [pscustomobject]@{ Name = $_ } }); BrowseOnly = $BrowseOnly
            IsDownloaded = $Downloaded; EulaAccepted = $false; InstallationBehavior = [pscustomobject]@{ RebootBehavior = 1 }
        }
        if ($DriverClass) { $u | Add-Member NoteProperty DriverClass $DriverClass }
        $u | Add-Member ScriptMethod AcceptEula { $this.EulaAccepted = $true }
        $u
    }
    function New-FakeWuSession {
        param([object[]]$Updates = @(), [object[]]$History = @(), [int[]]$ResultCodes = @(), [bool]$Reboot = $false)
        $script:calls = @{ criteria = @(); downloaded = 0; installed = @() }
        $searcher = [pscustomobject]@{ U = $Updates; H = $History }
        $searcher | Add-Member ScriptMethod Search { param($c) $script:calls.criteria += $c; [pscustomobject]@{ Updates = $this.U } }
        $searcher | Add-Member ScriptMethod GetTotalHistoryCount { @($this.H).Count }
        $searcher | Add-Member ScriptMethod QueryHistory { param($start, $n) @($this.H)[$start..($start + $n - 1)] }
        $downloader = [pscustomobject]@{ Updates = $null }
        $downloader | Add-Member ScriptMethod Download { $script:calls.downloaded++ }
        $installer = [pscustomobject]@{ Updates = $null; Codes = $ResultCodes; Reboot = $Reboot }
        $installer | Add-Member ScriptMethod Install {
            $script:calls.installed = @($this.Updates | ForEach-Object { $_.Identity.UpdateID })
            $res = [pscustomobject]@{ RebootRequired = $this.Reboot; Codes = $this.Codes }
            $res | Add-Member ScriptMethod GetUpdateResult { param($i) [pscustomobject]@{ ResultCode = $this.Codes[$i]; HResult = $(if ($this.Codes[$i] -eq 4) { -2145124318 } else { 0 }) } }
            $res
        }
        $s = [pscustomobject]@{ S = $searcher; D = $downloader; I = $installer }
        $s | Add-Member ScriptMethod CreateUpdateSearcher { $this.S }
        $s | Add-Member ScriptMethod CreateUpdateDownloader { $this.D }
        $s | Add-Member ScriptMethod CreateUpdateInstaller { $this.I }
        $s
    }
    $script:list = { New-Object System.Collections.ArrayList }
}

Describe 'Windows Update COM layer' {
    It 'searches with the spec criteria and returns plain records' {
        $s = New-FakeWuSession -Updates @((New-FakeUpdate 'a' '2026-12 Cumulative Update'), (New-FakeUpdate 'd' 'Intel - Display - 31.0' -Cats @('Drivers') -DriverClass 'Display'))
        $r = @(Find-WuUpdates -WuSession $s -Type Driver)
        $script:calls.criteria[0] | Should -Be "IsInstalled=0 and IsHidden=0 and Type='Driver'"
        $r.Count | Should -Be 2
        $r[0].Id | Should -Be 'a'; $r[0].KBs | Should -Be @('5000001'); $r[0].Categories | Should -Be @('Security Updates')
        $r[0].DriverClass | Should -Be ''; $r[1].DriverClass | Should -Be 'Display'; $r[0].RebootBehavior | Should -Be 1
    }
    It 'installs only the requested ids, accepts EULAs, skips download when already downloaded' {
        $a = New-FakeUpdate 'a' 'A'; $b = New-FakeUpdate 'b' 'B'
        $s = New-FakeWuSession -Updates @($a, $b) -ResultCodes @(2) -Reboot $true
        $r = Install-WuUpdates -WuSession $s -Type Software -Ids @('b') -NewCollection $script:list
        $script:calls.installed | Should -Be @('b')
        $script:calls.downloaded | Should -Be 0
        $b.EulaAccepted | Should -BeTrue; $a.EulaAccepted | Should -BeFalse
        $r.RebootRequired | Should -BeTrue
        $r.Results[0].Id | Should -Be 'b'; $r.Results[0].ResultCode | Should -Be 2
    }
    It 'downloads when needed and reports per-update failures' {
        $s = New-FakeWuSession -Updates @((New-FakeUpdate 'a' 'A' -Downloaded $false), (New-FakeUpdate 'b' 'B')) -ResultCodes @(2, 4)
        $r = Install-WuUpdates -WuSession $s -Type Software -Ids @('a', 'b') -NewCollection $script:list
        $script:calls.downloaded | Should -Be 1
        $r.Results[1].ResultCode | Should -Be 4
        $r.Results[1].HResult | Should -Be -2145124318
    }
    It 'returns no results when no requested id is offered' {
        $s = New-FakeWuSession -Updates @((New-FakeUpdate 'a' 'A'))
        $r = Install-WuUpdates -WuSession $s -Type Software -Ids @('zzz') -NewCollection $script:list
        @($r.Results).Count | Should -Be 0; $r.RebootRequired | Should -BeFalse
    }
    It 'reads update history' {
        $h = @([pscustomobject]@{ Title = 'A'; UpdateIdentity = [pscustomobject]@{ UpdateID = 'a' }; ResultCode = 2; HResult = 0; Operation = 1; Date = [datetime]'2026-12-17T10:00:00' })
        $s = New-FakeWuSession -History $h
        $r = @(Get-WuHistory -WuSession $s -Count 50)
        $r.Count | Should -Be 1; $r[0].Id | Should -Be 'a'; $r[0].ResultCode | Should -Be 2
        @(Get-WuHistory -WuSession (New-FakeWuSession) -Count 50).Count | Should -Be 0
    }
}

Describe 'Invoke-WuaWorker' {
    BeforeAll {
        $script:fake = Join-Path $TestDrive 'fake-worker.ps1'
        Set-Content -LiteralPath $script:fake -Encoding ASCII -Value @'
param([string]$Action, [string]$Type, [string]$InFile, [string]$OutFile)
$ids = @((Get-Content -LiteralPath $InFile -Raw | ConvertFrom-Json).ids)
if ($Action -eq 'History') { Start-Sleep -Seconds 30 }
if ($Action -eq 'Install') { [IO.File]::WriteAllText($OutFile, '{"ok":false,"error":"boom (0x80240022)"}'); exit 0 }
$data = @(@{ Id = 'x'; Title = "T-$Type-$($ids -join ',')" })
[IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject @{ ok = $true; data = $data } -Depth 5))
'@
    }
    It 'runs the worker in a child process and returns its data' {
        $r = @(Invoke-WuaWorker -Action Search -Type Driver -Ids @('p', 'q') -WorkerPath $script:fake -TimeoutSec 60)
        $r[0].Title | Should -Be 'T-Driver-p,q'
    }
    It 'throws the worker error' {
        { Invoke-WuaWorker -Action Install -WorkerPath $script:fake -TimeoutSec 60 } | Should -Throw '*boom (0x80240022)*'
    }
    It 'throws on timeout' {
        { Invoke-WuaWorker -Action History -WorkerPath $script:fake -TimeoutSec 2 } | Should -Throw '*did not answer*'
    }
    It 'throws when the worker writes nothing' {
        $bad = Join-Path $TestDrive 'bad-worker.ps1'; Set-Content -LiteralPath $bad -Value 'exit 3' -Encoding ASCII
        { Invoke-WuaWorker -Action Search -WorkerPath $bad -TimeoutSec 60 } | Should -Throw '*exit 3*'
    }
}

Describe 'WuaWorker.ps1' {
    It 'parses' {
        $errs = $null
        [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\..\engine\WuaWorker.ps1'), [ref]$null, [ref]$errs)
        @($errs).Count | Should -Be 0
    }
}
