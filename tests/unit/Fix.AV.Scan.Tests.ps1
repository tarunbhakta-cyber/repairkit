BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Defender.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\AV.Scan.ps1'))
    $script:start = (Get-Date).AddMinutes(-30)
    function S { param([bool]$Available = $true, $Age = 1.0, $Quick = $null, $Full = $null)
        [pscustomobject]@{ Available = $Available; Reason = $(if ($Available) { '' } else { 'Microsoft Defender is not the active antivirus on this PC.' }); SignatureAgeHours = $Age; SignatureVersion = '1.4'; QuickScanEnd = $Quick; FullScanEnd = $Full } }
}

Describe 'AV.Scan' {
    BeforeEach {
        $script:ctx = @{ SessionDirectory = $TestDrive; TestInternet = { $true }; Mode = 'Repair'; SessionStartedAt = $script:start.ToString('o'); ToolCatalogPath = 'C:\cat.json'
            GetTool = { param($Id) [pscustomobject]@{ Id = $Id; Available = $true; Path = 'E:\cache\ms.defender-defs\mpam-fe.exe'; Sha256 = 'aa'; Reason = '' } } }
        Mock Get-DefenderActiveThreats { @() }
    }
    It 'has the three steps, full scan in Repair mode only' {
        @($script:fix.Steps).Name | Should -Be @('Update Defender definitions', 'Quick scan', 'Full scan')
        (& $script:fix.Steps[2].When $script:ctx) | Should -BeTrue
        $script:ctx.Mode = 'NewPC'
        (& $script:fix.Steps[2].When $script:ctx) | Should -BeFalse
    }
    It 'applies but is skipped by Precheck when Defender is not the active antivirus' {
        Mock Get-DefenderState { S -Available $false }
        $d = & $script:fix.Detect $script:ctx
        $d.Applies | Should -BeTrue; $d.Why | Should -Match 'not the active antivirus'
        $p = & $script:fix.Precheck $script:ctx
        $p.Ok | Should -BeFalse; $p.Reason | Should -Match 'not the active antivirus'
        $p.Report | Should -Be 'Microsoft Defender is not the active antivirus on this PC.'
    }
    It 'Precheck gives a customer sentence when the Defender status cannot be read' {
        Mock Get-DefenderState { [pscustomobject]@{ Available = $false; Reason = 'Microsoft Defender status is not available: RPC failed'; SignatureAgeHours = $null; SignatureVersion = ''; QuickScanEnd = $null; FullScanEnd = $null } }
        $p = & $script:fix.Precheck $script:ctx
        $p.Ok | Should -BeFalse
        $p.Report | Should -Be 'Microsoft Defender status could not be read on this PC.'
    }
    It 'Precheck passes when Defender is the active antivirus' {
        Mock Get-DefenderState { S }
        (& $script:fix.Precheck $script:ctx).Ok | Should -BeTrue
    }
    It 'applies when Defender is active and reports the definitions age and threats' {
        Mock Get-DefenderState { S -Age 30 }
        Mock Get-DefenderActiveThreats { @([pscustomobject]@{ ThreatName = 'Trojan:X'; IsActive = $true }) }
        $d = & $script:fix.Detect $script:ctx
        $d.Applies | Should -BeTrue; $d.Why | Should -Match '30 hour'; $d.Why | Should -Match '1 active threat'
    }
    It 'updates definitions with the offline package taken from a verified copy' {
        Mock Copy-KitToolForUse { Join-Path $Destination 'mpam-fe.exe' }
        Mock Update-DefenderSignatures { $script:pkg = & $GetPackage; [pscustomobject]@{ Source = 'offline package' } }
        $script:ctx.TestInternet = { $false }
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        Should -Invoke Update-DefenderSignatures -ParameterFilter { $Online -eq $false }
        Should -Invoke Copy-KitToolForUse -ParameterFilter { $Tool.Id -eq 'ms.defender-defs' -and $CatalogPath -eq 'C:\cat.json' -and $Destination -eq (Join-Path $TestDrive 'tools') }
        $script:pkg | Should -Be (Join-Path (Join-Path $TestDrive 'tools') 'mpam-fe.exe')
    }
    It 'reports a cached package that is not available' {
        $script:ctx.GetTool = { param($Id) [pscustomobject]@{ Id = $Id; Available = $false; Path = $null; Sha256 = $null; Reason = 'The tool is not available offline.' } }
        Mock Update-DefenderSignatures { & $GetPackage }
        { & $script:fix.Steps[0].Run $script:ctx } | Should -Throw '*not available offline*'
    }
    It 'runs the scans with long timeouts' {
        Mock Start-DefenderScan { [pscustomobject]@{ ExitCode = 0 } }
        & $script:fix.Steps[1].Run $script:ctx | Out-Null
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Start-DefenderScan -ParameterFilter { $Type -eq 'Quick' -and $TimeoutSec -eq 3600 }
        Should -Invoke Start-DefenderScan -ParameterFilter { $Type -eq 'Full' -and $TimeoutSec -eq 21600 }
    }
    It 'Verify in Repair mode needs a full scan in this session, fresh definitions and no active threats' {
        Mock Get-DefenderState { S -Quick (Get-Date) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
        Mock Get-DefenderState { S -Full (Get-Date) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
        Mock Get-DefenderState { S -Full ($script:start.AddHours(-1)) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
        Mock Get-DefenderState { S -Full (Get-Date) -Age 30 }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
        Mock Get-DefenderState { S -Full (Get-Date) }
        Mock Get-DefenderActiveThreats { @([pscustomobject]@{ ThreatName = 'Trojan:X'; IsActive = $true }) }
        $v = & $script:fix.Verify $script:ctx
        $v.Passed | Should -BeFalse; $v.Detail | Should -Match 'Trojan:X'
    }
    It 'Verify fails closed when the session start is unknown' {
        $script:ctx.Remove('SessionStartedAt')
        Mock Get-DefenderState { S -Full (Get-Date) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
    }
    It 'Verify in New-PC mode accepts a quick scan' {
        $script:ctx.Mode = 'NewPC'
        Mock Get-DefenderState { S -Quick (Get-Date) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
    }
    It 'has labor minutes for every step' {
        $l = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\labor-times.json') -Raw | ConvertFrom-Json
        foreach ($s in @($script:fix.Steps)) { $l.fixes.'AV.Scan'.($s.Name) | Should -BeGreaterThan 0 }
    }
}
