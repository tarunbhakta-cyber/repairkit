BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    function New-Labor([bool]$ChargeFailed = $false) {
        [pscustomobject]@{
            chargeFailedAttempts = $ChargeFailed
            scan = [pscustomobject]@{ Quick = 30; Full = 60; None = 0 }
            fixes = [pscustomobject]@{
                'WU.Repair' = [pscustomobject]@{ 'Reset update cache' = 15; 'DISM RestoreHealth (online)' = 30 }
                'Net.Reset' = [pscustomobject]@{ default = 20 }
            }
        }
    }
    function New-ReportSession {
        [pscustomobject]@{
            Ticket = 'T-42'; Computer = 'DESK1'; ComputerModel = 'Dell OptiPlex 3060'
            StartedAt = '2026-12-16T10:00:00'; State = 'Completed'; ScanType = 'Full'
            Attention = @('Hard drive shows early signs of failure; replacement recommended.')
            CustomerReportPath = $null
            Results = @(
                [pscustomobject]@{ Id = 'WU.Repair'; Title = 'Repair Windows Update'; Summary = 'Repaired <Windows> update components.'; Status = 'Fixed'; Message = ''
                    Steps = @([pscustomobject]@{ Name = 'Reset update cache'; Status = 'Completed' }, [pscustomobject]@{ Name = 'DISM RestoreHealth (online)'; Status = 'Completed' }) },
                [pscustomobject]@{ Id = 'Net.Reset'; Title = 'Reset network'; Summary = 'Reset network settings.'; Status = 'Failed'; Message = 'still offline'
                    Steps = @([pscustomobject]@{ Name = 'Flush DNS'; Status = 'Failed' }) },
                [pscustomobject]@{ Id = 'Print.Spooler'; Title = 'Printing'; Summary = 'Restarted printing.'; Status = 'NotNeeded'; Message = 'fine'; Steps = @() }
            )
        }
    }
}

Describe 'Labor calculation' {
    It 'sums completed steps only by default' {
        $s = New-ReportSession
        Get-FixLaborMinutes -Result $s.Results[0] -LaborTable (New-Labor) | Should -Be 45
        Get-FixLaborMinutes -Result $s.Results[1] -LaborTable (New-Labor) | Should -Be 0
    }
    It 'charges failed attempts when the shop setting is on, using the fix default' {
        Get-FixLaborMinutes -Result (New-ReportSession).Results[1] -LaborTable (New-Labor $true) | Should -Be 20
    }
    It 'formats minutes' {
        Format-Labor 45 | Should -Be '45 min'
        Format-Labor 60 | Should -Be '1 h'
        Format-Labor 65 | Should -Be '1 h 5 min'
        Format-Labor 0 | Should -Be '0 min'
    }
}

Describe 'Write-CustomerReport' {
    It 'writes html and txt with labor per service and total labor' {
        $s = New-ReportSession
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $html | Should -Match 'PC Service Report - \d{4}-\d{2}-\d{2} \d{4}\.html$'
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -Match 'Labor'
        $content | Should -Match 'Total labor: 1 h 45 min'
        $content | Should -Match 'Full diagnostic scan'
        $content | Should -Match 'Hard drive shows early signs'
        $content | Should -Match '&lt;Windows&gt;'
        Test-Path ([System.IO.Path]::ChangeExtension($html, '.txt')) | Should -BeTrue
    }
    It 'never mentions how the work was performed or actual run time' {
        $s = New-ReportSession
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $all = (Get-Content -LiteralPath $html -Raw) + (Get-Content -LiteralPath ([System.IO.Path]::ChangeExtension($html, '.txt')) -Raw)
        $all | Should -Not -Match '(?i)automat|repairkit|claude|\bAI\b|script|robot|software tool|elapsed|seconds'
    }
    It 'keeps the same file name across rewrites' {
        $s = New-ReportSession
        $first = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive
        Start-Sleep -Seconds 1
        $second = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $second | Should -Be $first
    }
    It 'shows in-progress wording before the final write' {
        $s = New-ReportSession; $s.State = 'Running'
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive
        Get-Content -LiteralPath $html -Raw | Should -Match 'Service in progress'
    }
}
