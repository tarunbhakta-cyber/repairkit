BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Session.psm1') -Force
}

Describe 'Repair session' {
    It 'creates a ticket folder with session.json' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'T 1/2'
        $s.Directory | Should -Match 'T_1_2-\d{8}-\d{6}$'
        Test-Path (Join-Path $s.Directory 'session.json') | Should -BeTrue
        $s.State | Should -Be 'Created'
    }
    It 'round-trips results and plan through disk' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'rt'
        $s.Plan = @('A.One', 'B.Two')
        $s.Results = @([pscustomobject]@{ Id = 'A.One'; Status = 'Fixed' })
        Save-RepairSession -Session $s
        $r = Read-RepairSession -Directory $s.Directory
        @($r.Plan) | Should -Be @('A.One', 'B.Two')
        @($r.Results)[0].Status | Should -Be 'Fixed'
    }
    It 'finds the newest unfinished session' {
        $root = Join-Path $TestDrive 'unfinished'
        $done = New-RepairSession -OutputRoot $root -Ticket 'done'
        $done.State = 'Completed'; Save-RepairSession $done
        Start-Sleep -Milliseconds 1100
        $open = New-RepairSession -OutputRoot $root -Ticket 'open'
        $open.State = 'PendingReboot'; Save-RepairSession $open
        (Get-UnfinishedSession -OutputRoot $root).Ticket | Should -Be 'open'
    }
    It 'returns null when nothing is unfinished' {
        Get-UnfinishedSession -OutputRoot (Join-Path $TestDrive 'empty') | Should -BeNullOrEmpty
    }
    It 'appends JSON lines to actions.jsonl' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'log'
        Write-ActionLog -Session $s -Record @{ fix = 'A.One'; step = 'x'; result = 'Completed' }
        Write-ActionLog -Session $s -Record @{ fix = 'A.One'; step = 'y'; result = 'Failed' }
        $lines = Get-Content (Join-Path $s.Directory 'actions.jsonl')
        $lines.Count | Should -Be 2
        ($lines[1] | ConvertFrom-Json).result | Should -Be 'Failed'
        ($lines[0] | ConvertFrom-Json).time | Should -Not -BeNullOrEmpty
    }
}

Describe 'Resume task' {
    It 'registers an elevated at-logon task that resumes this session' {
        Mock Register-ScheduledTask -ModuleName Session { }
        # Builders delegate to the real ScheduledTasks cmdlets so the typed CIM objects bind to the mocked Register-ScheduledTask.
        Mock New-ScheduledTaskAction -ModuleName Session { param($Execute, $Argument) & (Get-Command New-ScheduledTaskAction -Module ScheduledTasks) -Execute $Execute -Argument $Argument }
        Mock New-ScheduledTaskTrigger -ModuleName Session { & (Get-Command New-ScheduledTaskTrigger -Module ScheduledTasks) -AtLogOn }
        Mock New-ScheduledTaskPrincipal -ModuleName Session { & (Get-Command New-ScheduledTaskPrincipal -Module ScheduledTasks) -GroupId 'BUILTIN\Administrators' -RunLevel Highest }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'resume'
        Register-ResumeTask -Session $s -LauncherPath 'E:\RepairKit\RepairKit-Console.ps1'
        Should -Invoke New-ScheduledTaskAction -ModuleName Session -ParameterFilter { $Argument -match '-Resume' -and $Argument -match [regex]::Escape($s.Directory) }
        Should -Invoke Register-ScheduledTask -ModuleName Session -ParameterFilter { $TaskName -eq 'RepairKit-Resume' }
    }
}
