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
    It 'round-trips an optional ReportNote and loads results without one' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'note'
        $s.Results = @([pscustomobject]@{ Id = 'A.One'; Status = 'Failed'; ReportNote = 'Two updates could not be installed.' }, [pscustomobject]@{ Id = 'B.Two'; Status = 'Fixed' })
        Save-RepairSession -Session $s
        $r = Read-RepairSession -Directory $s.Directory
        @($r.Results)[0].ReportNote | Should -Be 'Two updates could not be installed.'
        @($r.Results)[1].PSObject.Properties['ReportNote'] | Should -BeNullOrEmpty
        @($r.Results)[1].Status | Should -Be 'Fixed'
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
    It 'reads the tmp file when session.json is missing after a crash' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'crash'
        $s.State = 'Running'
        Save-RepairSession -Session $s
        Rename-Item -LiteralPath (Join-Path $s.Directory 'session.json') -NewName 'session.json.tmp'
        $r = Read-RepairSession -Directory $s.Directory
        $r.Ticket | Should -Be 'crash'
        $r.State | Should -Be 'Running'
    }
    It 'leaves no tmp file behind and keeps the latest save' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'twice'
        $s.State = 'Running'; Save-RepairSession -Session $s
        $s.State = 'Completed'; Save-RepairSession -Session $s
        Test-Path (Join-Path $s.Directory 'session.json.tmp') | Should -BeFalse
        (Read-RepairSession -Directory $s.Directory).State | Should -Be 'Completed'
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
    It 'does not add time to the caller hashtable' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'nomut'
        $rec = @{ fix = 'A.One'; step = 'z'; result = 'Completed' }
        Write-ActionLog -Session $s -Record $rec
        $rec.ContainsKey('time') | Should -BeFalse
    }
}

Describe 'Resume task' {
    It 'registers an elevated at-logon task that resumes this session' {
        # Only Register-ScheduledTask is mocked. The New-ScheduledTask* builders run for real (in-memory objects only).
        Mock Register-ScheduledTask -ModuleName Session { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'resume'
        Register-ResumeTask -Session $s -LauncherPath 'E:\RepairKit\RepairKit-Console.ps1'
        Should -Invoke Register-ScheduledTask -ModuleName Session -Times 1 -Exactly -ParameterFilter {
            $TaskName -eq 'RepairKit-Resume' -and
            $Action.Execute -eq 'powershell.exe' -and
            $Action.Arguments -match '-Resume' -and
            $Action.Arguments -match [regex]::Escape($s.Directory) -and
            $Trigger.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' -and
            $Principal.RunLevel -eq 'Highest' -and
            $Principal.GroupId -match 'Administrators' -and
            $Settings.DisallowStartIfOnBatteries -eq $false -and
            $Settings.StopIfGoingOnBatteries -eq $false
        }
    }
}

Describe 'Resume task paths' {
    It 'records the output and labor-times paths in session.json' {
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'out x') -Ticket 'paths' -LaborTimesPath 'E:\cfg\labor-times.json'
        $r = Read-RepairSession -Directory $s.Directory
        $r.OutputRoot | Should -Be (Join-Path $TestDrive 'out x')
        $r.LaborTimesPath | Should -Be 'E:\cfg\labor-times.json'
    }
    It 'puts both paths, quoted, on the resume task command line' {
        Mock Register-ScheduledTask -ModuleName Session { }
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'out y') -Ticket 'args' -LaborTimesPath 'E:\my cfg\labor-times.json'
        Register-ResumeTask -Session $s -LauncherPath 'E:\RepairKit\RepairKit-Console.ps1'
        Should -Invoke Register-ScheduledTask -ModuleName Session -Times 1 -Exactly -ParameterFilter {
            $Action.Arguments.Contains('-OutputRoot "' + (Join-Path $TestDrive 'out y') + '"') -and
            $Action.Arguments.Contains('-LaborTimesPath "E:\my cfg\labor-times.json"')
        }
    }
    It 'keeps a trailing backslash from escaping the closing quote' {
        Mock Register-ScheduledTask -ModuleName Session { }
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'out z') -Ticket 'bs'
        $s.OutputRoot = 'E:\'
        Register-ResumeTask -Session $s -LauncherPath 'E:\RepairKit\RepairKit-Console.ps1'
        Should -Invoke Register-ScheduledTask -ModuleName Session -Times 1 -Exactly -ParameterFilter {
            $Action.Arguments.Contains('-OutputRoot "E:\."') -and -not $Action.Arguments.Contains('E:\"')
        }
    }
}
