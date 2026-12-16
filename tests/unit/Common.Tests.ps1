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
