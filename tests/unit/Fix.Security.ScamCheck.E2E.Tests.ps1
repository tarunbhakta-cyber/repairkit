# End to end: the real Security.ScamCheck fix under the real Invoke-Fix. Registry, accounts and files are mocked.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ScamSigns.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Security.ScamCheck.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function Get-StatusText { param($Result) & (Get-Module CustomerReport) { param($x) Get-CustomerStatusText $x } $Result }
}

Describe 'Security.ScamCheck under Invoke-Fix' {
    BeforeEach {
        $script:dir = New-Dir
        $script:rdpOn = $true
        $script:extra = @()
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = $true
        $script:ctx = @{ SessionDirectory = $script:dir; TestInternet = { $true }; Unattended = $false; Confirm = { param($m) $script:asked.Add($m); $script:answer } }
        $script:scan = {
            $list = @()
            if ($script:rdpOn) { $list += [pscustomobject]@{ Key = 'rdp|rdp'; Rule = 'rdp'; Category = 'Accounts'; Severity = 'Warn'; Title = 'Remote Desktop is turned on'; Evidence = 'fDenyTSConnections = 0.'; Action = 'DisableRdp'; Target = 'rdp'; ReportText = ''; DoneText = 'Turned off Remote Desktop.' } }
            $list + @($script:extra)
        }
        Mock Get-ScamSign { & $script:scan }
        Mock Get-ScamSign -ModuleName ScamSigns { & $script:scan }
        Mock Get-ScamSnapshotItem { @() }
        Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = $null; AllowHelp = 1; AllowHelpPolicy = $null; EditionId = 'Professional' } }
        Mock New-Snapshot -ModuleName FixRunner { Join-Path $TestDrive 'manifest.json' }
        Mock Restore-Snapshot -ModuleName FixRunner { [pscustomobject]@{ Success = $true; Errors = @() } }
        Mock New-ItemProperty -ModuleName ScamSigns { if ($Name -eq 'fDenyTSConnections' -and $Value -eq 1) { $script:rdpOn = $false } }
        Mock Disable-LocalUser -ModuleName ScamSigns { throw 'no account change in these scenarios' }
        Mock Remove-NetFirewallRule -ModuleName ScamSigns { throw 'no firewall change in these scenarios' }
    }

    It 'turns off Remote Desktop when approved and ends Fixed' {
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Fixed'
        $script:asked.Count | Should -Be 1
        $script:asked[0] | Should -Match 'Turn off Remote Desktop\?$'
        Get-StatusText $r | Should -Be 'Completed'
        (Read-ScamCheckState -SessionDirectory $script:dir).items['rdp|rdp'].outcome | Should -Be 'Done'
    }
    It 'ends declined when the technician keeps the setting' {
        $script:answer = $false
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Skipped'
        Get-StatusText $r | Should -Be 'Not performed - declined by technician'
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 0
    }
    It 'asks nothing and changes nothing under -Yes' {
        $script:ctx.Unattended = $true
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Skipped'
        $script:asked.Count | Should -Be 0
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 0
    }
    It 'does not apply with report-only findings, asks nothing, and names only the rule' {
        $script:rdpOn = $false
        $script:extra = @([pscustomobject]@{ Key = 'bitlocker-recent|bitlocker'; Rule = 'bitlocker-recent'; Category = 'LockOut'; Severity = 'Warn'; Title = 'Drive encryption was turned on recently'; Evidence = 'x'; Action = ''; Target = 'bitlocker'; ReportText = 'Drive encryption (BitLocker) was turned on recently.'; DoneText = '' })
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'NotNeeded'
        $r.Message | Should -Match '1 note\(s\) to review \(bitlocker-recent\)'
        $r.Message | Should -Not -Match 'Drive encryption'
        $script:asked.Count | Should -Be 0
        $d = & $script:fix.Detect $script:ctx
        $d.TechNote | Should -Match 'Drive encryption was turned on recently'
    }
    It 'fails with a customer note when the change does not stick' {
        Mock New-ItemProperty -ModuleName ScamSigns { }
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        $r.ReportNote | Should -Be 'Some settings left by the scam could not be undone. Further service is recommended.'
    }
    It 'is not needed with only Windows-default notes' {
        $script:rdpOn = $false
        $script:extra = @([pscustomobject]@{ Key = 'remote-assistance|ra'; Rule = 'remote-assistance'; Category = 'Accounts'; Severity = 'Info'; Title = 'Remote Assistance is turned on'; Evidence = 'x'; Action = 'DisableRemoteAssistance'; Target = 'ra'; ReportText = ''; DoneText = 'Turned off Remote Assistance.' })
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'NotNeeded'
        $r.Message | Should -Match '\(remote-assistance\)'
    }
}
