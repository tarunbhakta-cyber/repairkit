# End to end: both scam fixes under the real Invoke-Fix, logging through the real Write-ActionLog.
# Sign titles, account names, SIDs, paths and hosts values must never reach actions.jsonl.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Session.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ScamSigns.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    $script:scamFix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Security.ScamCheck.ps1'))
    $script:remoteFix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Security.RemoteAccess.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function Assert-LogClean {
        param([string]$Directory)
        $p = Join-Path $Directory 'actions.jsonl'
        Test-Path -LiteralPath $p | Should -BeTrue
        $raw = [IO.File]::ReadAllText($p)
        # JSON doubles backslashes: undo that so a path is seen as written.
        $plain = $raw.Replace('\\', '\')
        @(Get-Content -LiteralPath $p | Where-Object { $_ -match '"event":"finish"' }).Count | Should -BeGreaterThan 0
        $plain | Should -Not -Match '\\Users\\'
        $plain | Should -Not -Match 'S-1-5-21|S-1-12-1'
        $plain | Should -Not -Match "'Jane Doe'|Jane"
        $plain | Should -Not -Match 'mybank\.example\.com|10\.1\.2\.3'
        $plain
    }
}

Describe 'Scam fixes keep private data out of the action log' {
    BeforeEach {
        $script:dir = New-Dir
        $script:session = [pscustomobject]@{ Directory = $script:dir }
        $script:ctx = @{
            SessionDirectory = $script:dir; TestInternet = { $true }; Unattended = $false
            Confirm = { param($m) $true }
            Log = { param($r) Write-ActionLog -Session $script:session -Record $r }
            ServiceWaitMs = 50; ServicePollMs = 10
        }
        Mock New-Snapshot -ModuleName FixRunner { Join-Path $TestDrive 'manifest.json' }
        Mock Restore-Snapshot -ModuleName FixRunner { [pscustomobject]@{ Success = $true; Errors = @() } }
    }

    It 'Security.ScamCheck: Detect, the round and Verify log counts and rule ids only' {
        $sign = { param($Rule, $Title, $Action, $Target, $Severity = 'Warn')
            [pscustomobject]@{ Key = "$Rule|$Target"; Rule = $Rule; Category = 'x'; Severity = $Severity; Title = $Title; Evidence = "$Title at $Target"; Action = $Action; Target = $Target; ReportText = ''; DoneText = 'Done.' } }
        $script:signs = @(
            (& $sign 'recent-admin' "Recently added administrator 'Jane Doe'" 'DisableAccount' 'S-1-5-21-111-222-333-1001'),
            (& $sign 'hosts' 'Hosts file redirects mybank.example.com' 'RemoveHostsEntry' '10.1.2.3 mybank.example.com'),
            (& $sign 'support-file' "Possible fake support file 'Call Jane.txt'" 'QuarantineFile' 'C:\Users\Jane Doe\Desktop\Call Jane.txt'),
            (& $sign 'quick-assist' 'Quick Assist was used recently' '' 'C:\Users\Jane Doe\AppData\Local\Temp\QuickAssist'),
            (& $sign 'proxy' 'Web proxy is set' '' 'Registry::HKEY_USERS\S-1-12-1-5-6-7-8\Software' 'Info'))
        Mock Get-ScamSign { $script:signs }
        Mock Get-ScamSign -ModuleName ScamSigns { $script:signs }
        Mock Get-ScamSnapshotItem { @() }
        Mock Invoke-ScamAction -ModuleName ScamSigns { throw "Access to 'C:\Users\Jane Doe\Desktop\Call Jane.txt' is denied for S-1-5-21-111-222-333-1001." }
        $r = Invoke-Fix -Fix $script:scamFix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        $plain = Assert-LogClean -Directory $script:dir
        $plain | Should -Match 'Not undone: 3 \(hosts, recent-admin, support-file\)'
        # The detail stays in the session's state file for the technician.
        (Read-ScamCheckState -SessionDirectory $script:dir).items['recent-admin|S-1-5-21-111-222-333-1001'].title | Should -Match 'Jane Doe'

        # Only report-only signs: NotNeeded, and its Why is logged too.
        $script:dir = New-Dir
        $script:session = [pscustomobject]@{ Directory = $script:dir }
        $script:ctx.SessionDirectory = $script:dir
        $script:signs = @($script:signs | Where-Object { -not $_.Action })
        $r = Invoke-Fix -Fix $script:scamFix -Context $script:ctx
        $r.Status | Should -Be 'NotNeeded'
        $null = Assert-LogClean -Directory $script:dir
    }
    It 'Security.RemoteAccess: a failed removal logs catalog tool names only' {
        $exe = 'C:\Users\Jane Doe\AppData\Local\AnyDesk\AnyDesk.exe'
        $entry = [pscustomobject]@{ Kind = 'Installed'; Scope = 'User'; Source = 'Uninstall entry'; Path = 'HKEY_USERS\S-1-5-21-111-222-333-1001\x\AnyDesk'; KeyName = 'AnyDesk'; DisplayName = 'AnyDesk'
            UninstallString = ('"{0}" --uninstall' -f $exe); QuietUninstallString = ''; InstallLocation = '' }
        $script:tool = [pscustomobject]@{ Id = 'anydesk'; Name = 'AnyDesk'; Trusted = $false; Kinds = @('Installed', 'Portable'); InstallDate = '2026-12-10'; Running = $true
            Signer = 'Jane Doe Signing'; Entries = @($entry); Services = @(); ProcessIds = @(); ProcessInfo = @(); PortableFiles = @('C:\Users\Jane Doe\Downloads\AnyDesk.exe')
            Evidence = @("File in a user folder: file name 'AnyDesk.exe' (C:\Users\Jane Doe\Downloads\AnyDesk.exe)")
            Hits = @($entry, [pscustomobject]@{ Kind = 'Portable'; Source = 'File in a user folder'; Path = 'C:\Users\Jane Doe\Downloads\AnyDesk.exe' }) }
        Mock Get-RemoteAccessTool { @($script:tool) }
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { @($script:tool) }
        Mock Test-Path -ModuleName RemoteAccess { $true } -ParameterFilter { $LiteralPath -like 'C:\Users\Jane Doe\*' }
        Mock Get-RaFileFacts -ModuleName RemoteAccess { [pscustomobject]@{ Product = ''; OriginalName = ''; Signer = ''; SignatureStatus = 'NotSigned' } }
        Mock Move-ItemToQuarantine -ModuleName RemoteAccess { throw "Access to the path 'C:\Users\Jane Doe\Downloads\AnyDesk.exe' is denied." }
        Mock Invoke-Tool -ModuleName RemoteAccess { throw 'nothing is run' }
        $r = Invoke-Fix -Fix $script:remoteFix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        $plain = Assert-LogClean -Directory $script:dir
        $plain | Should -Match 'Still present: AnyDesk\.'
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].text | Should -Match 'Jane Doe'
    }
}
