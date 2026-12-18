BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
}

Describe 'Invoke-Tool' {
    It 'captures output and exit code' {
        $r = Invoke-Tool -FilePath 'cmd.exe' -ArgumentList '/c', 'echo hello& exit 3' -TimeoutSec 20
        $r.ExitCode | Should -Be 3
        $r.Output | Should -Match 'hello'
        $r.TimedOut | Should -BeFalse
    }
    It 'kills the process and reports a timeout' {
        $r = Invoke-Tool -FilePath 'ping.exe' -ArgumentList '-n', '30', '127.0.0.1' -TimeoutSec 2
        $r.TimedOut | Should -BeTrue
        $r.ExitCode | Should -Be -1
        $r.Duration.TotalSeconds | Should -BeLessThan 15
    }
    It 'kills child processes that hold the output pipe' {
        $before = @(Get-Process -Name ping -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
        $r = Invoke-Tool -FilePath 'cmd.exe' -ArgumentList '/c', 'ping -n 60 127.0.0.1' -TimeoutSec 2
        $r.TimedOut | Should -BeTrue
        $r.ExitCode | Should -Be -1
        $r.Duration.TotalSeconds | Should -BeLessThan 20
        Start-Sleep -Seconds 2
        $after = @(Get-Process -Name ping -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
        $leaked = @($after | Where-Object { $before -notcontains $_ })
        $leaked.Count | Should -Be 0
    }
    It 'reports a tool that cannot start' {
        $r = Invoke-Tool -FilePath 'C:\nope\missing-tool.exe' -TimeoutSec 5
        $r.ExitCode | Should -Be -1
        $r.Output | Should -Match 'Failed to start'
    }
}

Describe 'ConvertFrom-ToolOutput' {
    It 'removes NUL padding from UTF-16 output' {
        ConvertFrom-ToolOutput -Text ("a" + [char]0 + "b") | Should -Be 'ab'
    }
}

Describe 'Get-UserDownloadsFolder' {
    It 'returns Public Downloads when no user is signed in' {
        Get-UserDownloadsFolder -User $null | Should -Be (Join-Path $env:PUBLIC 'Downloads')
    }
    It 'expands %USERPROFILE% with the customer profile, not the admin one' {
        $profileDir = Join-Path $TestDrive 'customer'
        New-Item -ItemType Directory -Path (Join-Path $profileDir 'Downloads') -Force | Out-Null
        Mock Get-ShellFolderValue -ModuleName Common { '%USERPROFILE%\Downloads' }
        $user = [pscustomobject]@{ UserName = 'PC\customer'; Sid = 'S-1-5-21-1'; ProfilePath = $profileDir }
        Get-UserDownloadsFolder -User $user | Should -Be (Join-Path $profileDir 'Downloads')
    }
    It 'follows a redirected (OneDrive) Downloads folder' {
        $redirected = Join-Path $TestDrive 'OneDrive\Downloads'
        New-Item -ItemType Directory -Path $redirected -Force | Out-Null
        Mock Get-ShellFolderValue -ModuleName Common { $redirected }
        $user = [pscustomobject]@{ UserName = 'PC\c'; Sid = 'S-1-5-21-2'; ProfilePath = $TestDrive }
        Get-UserDownloadsFolder -User $user | Should -Be $redirected
    }
    It 'falls back to Public Downloads when the folder does not exist' {
        Mock Get-ShellFolderValue -ModuleName Common { 'Z:\does-not-exist\Downloads' }
        $user = [pscustomobject]@{ UserName = 'PC\c'; Sid = 'S-1-5-21-3'; ProfilePath = $TestDrive }
        Get-UserDownloadsFolder -User $user | Should -Be (Join-Path $env:PUBLIC 'Downloads')
    }
}

Describe 'Test-Internet' {
    It 'returns false when the request fails' {
        Mock Invoke-WebRequest -ModuleName Common { throw 'offline' }
        Test-Internet | Should -BeFalse
    }
    It 'returns true on the expected probe content' {
        Mock Invoke-WebRequest -ModuleName Common { [pscustomobject]@{ Content = 'Microsoft Connect Test' } }
        Test-Internet | Should -BeTrue
    }
}

Describe 'Get-InteractiveUser profile path' {
    BeforeEach {
        $script:me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        Mock Get-CimInstance -ModuleName Common { [pscustomobject]@{ UserName = $script:me } }
    }
    It 'returns a null ProfilePath under StrictMode when the profile key has no ProfileImagePath' {
        Mock Get-ItemProperty -ModuleName Common { [pscustomobject]@{ Other = 1 } }
        $u = Get-InteractiveUser
        $u.UserName | Should -Be $script:me
        $u.Sid | Should -Not -BeNullOrEmpty
        $u.ProfilePath | Should -BeNullOrEmpty
    }
    It 'returns a null ProfilePath when the profile key is missing' {
        Mock Get-ItemProperty -ModuleName Common { $null }
        (Get-InteractiveUser).ProfilePath | Should -BeNullOrEmpty
    }
    It 'returns the ProfileImagePath when present' {
        Mock Get-ItemProperty -ModuleName Common { [pscustomobject]@{ ProfileImagePath = 'C:\Users\Someone' } }
        (Get-InteractiveUser).ProfilePath | Should -Be 'C:\Users\Someone'
    }
}
Describe 'Get-ArpEntry' {
    BeforeEach {
        $script:sid = 'S-1-5-21-1000-2000-3000-1001'
        Mock Get-LoadedUserSid -ModuleName Common { $script:sid }
        Mock Get-ChildItem -ModuleName Common {
            if ($LiteralPath -eq "Registry::HKEY_USERS\$script:sid\Software\Microsoft\Windows\CurrentVersion\Uninstall") {
                return @([pscustomobject]@{ PSPath = 'fake:user'; Name = "HKEY_USERS\$script:sid\Software\Microsoft\Windows\CurrentVersion\Uninstall\AnyDesk"; PSChildName = 'AnyDesk' })
            }
            if ($LiteralPath -eq 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
                return @([pscustomobject]@{ PSPath = 'fake:hkcu'; Name = 'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Uninstall\Admin'; PSChildName = 'Admin' })
            }
            if ($LiteralPath -eq 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall') {
                return @([pscustomobject]@{ PSPath = 'fake:machine'; Name = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\NoName'; PSChildName = 'NoName' })
            }
            @()
        }
        Mock Get-ItemProperty -ModuleName Common {
            switch ($LiteralPath) {
                'fake:user' { [pscustomobject]@{ DisplayName = 'AnyDesk'; Publisher = 'AnyDesk Software GmbH'; InstallDate = '20261210'; UninstallString = '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --uninstall' } }
                'fake:hkcu' { [pscustomobject]@{ DisplayName = 'Admin Tool' } }
                'fake:machine' { [pscustomobject]@{ Publisher = 'Nobody' } }
            }
        }
    }
    It 'reads every loaded user hive instead of HKCU with -AllUsers and returns the uninstall fields' {
        $e = @(Get-ArpEntry -AllUsers)
        $e.Count | Should -Be 1
        $e[0].DisplayName | Should -Be 'AnyDesk'
        $e[0].Publisher | Should -Be 'AnyDesk Software GmbH'
        $e[0].InstallDate | Should -Be '20261210'
        $e[0].QuietUninstallString | Should -Be ''
        $e[0].Scope | Should -Be "User:$script:sid"
        $e[0].KeyName | Should -Be 'AnyDesk'
    }
    It 'keeps reading HKCU without the switch' {
        @(Get-ArpEntry | ForEach-Object { $_.DisplayName }) | Should -Be @('Admin Tool')
    }
}

Describe 'Get-ShellFolderValue -Name' {
    It 'reads the named value from the user hive' {
        Mock Get-ItemProperty -ModuleName Common { [pscustomobject]@{ Desktop = '%USERPROFILE%\Desktop' } } -ParameterFilter { $Name -eq 'Desktop' }
        Get-ShellFolderValue -Sid 'S-1-5-21-1-2-3-1001' -Name 'Desktop' | Should -Be '%USERPROFILE%\Desktop'
    }
}

Describe 'Get-LoadedUserSid' {
    It 'accepts local, domain and Entra ID user hives and skips _Classes and well-known hives' {
        Mock Get-ChildItem -ModuleName Common { @(
            [pscustomobject]@{ PSChildName = 'S-1-5-21-1-2-3-1001' },
            [pscustomobject]@{ PSChildName = 'S-1-12-1-111-222-333-444' },
            [pscustomobject]@{ PSChildName = 'S-1-12-1-111-222-333-444_Classes' },
            [pscustomobject]@{ PSChildName = 'S-1-5-18' },
            [pscustomobject]@{ PSChildName = '.DEFAULT' }) }
        @(Get-LoadedUserSid) | Should -Be @('S-1-5-21-1-2-3-1001', 'S-1-12-1-111-222-333-444')
    }
}
