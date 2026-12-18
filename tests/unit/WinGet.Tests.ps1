BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WinGet.psm1') -Force
    function New-Pkg { param([string]$Id, [string]$Name = $Id, [string]$Source = 'winget') [pscustomobject]@{ Id = $Id; Name = $Name; InstalledVersion = '1.0'; AvailableVersion = '2.0'; Source = $Source } }
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
}

Describe 'Get-WinGetResult' {
    It 'maps the documented return codes' {
        $cases = @(
            @(0, 'Updated', $true, $false),
            @(-1978334967, 'UpdatedRestart', $true, $true),
            @(-1978335189, 'NotApplicable', $true, $false),
            @(-1978334975, 'InUse', $false, $false),
            @(-1978334966, 'RestartFirst', $false, $false),
            @(-1978335128, 'Pinned', $false, $false),
            @(-1978335174, 'Blocked', $false, $false)
        )
        foreach ($c in $cases) {
            $r = Get-WinGetResult -ExitCode $c[0]
            $r.Outcome | Should -Be $c[1]
            $r.Ok | Should -Be $c[2]
            $r.Reboot | Should -Be $c[3]
        }
        (Get-WinGetResult -ExitCode -1978335189).Hex | Should -Be '0x8A15002B'
    }
    It 'gives plain texts to the install failures' {
        $r = Get-WinGetResult -ExitCode -1978334971
        $r.Outcome | Should -Be 'Failed'
        $r.Ok | Should -BeFalse
        $r.Text | Should -Match 'no more space'
        (Get-WinGetResult -ExitCode -1978334956).Text | Should -Match 'does not support upgrading'
        (Get-WinGetResult -ExitCode -1978335152).Text | Should -Match 'version is unknown'
    }
    It 'reports unknown codes in hex' {
        $r = Get-WinGetResult -ExitCode -2147024891
        $r.Outcome | Should -Be 'Failed'
        $r.Text | Should -Match '0x80070005'
    }
}

Describe 'Test-RunningAsSystem' {
    It 'is false in a normal test session' { Test-RunningAsSystem | Should -BeFalse }
}

Describe 'Find-WinGetExe' {
    BeforeEach {
        Mock Get-Command -ModuleName WinGet { $null }
        Mock Get-InteractiveUser -ModuleName WinGet { $null }
        Mock Get-AppxPackage -ModuleName WinGet { @() }
        Mock Test-Path -ModuleName WinGet { $true }
    }
    It 'returns the first candidate that answers --version' {
        Mock Get-Command -ModuleName WinGet { [pscustomobject]@{ Source = 'C:\broken\winget.exe' } }
        Mock Invoke-Tool -ModuleName WinGet {
            if ($FilePath -like 'C:\broken\*') { [pscustomobject]@{ ExitCode = -1; Output = 'Failed to start'; TimedOut = $false } }
            else { [pscustomobject]@{ ExitCode = 0; Output = "v1.29.290`r`n"; TimedOut = $false } }
        }
        $w = Find-WinGetExe
        $w.Path | Should -Be (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe')
        $w.Version | Should -Be 'v1.29.290'
        Should -Invoke Invoke-Tool -ModuleName WinGet -ParameterFilter { ($ArgumentList -join ' ') -eq '--version' -and $TimeoutSec -eq 60 }
    }
    It 'falls back to the App Installer folder' {
        Mock Test-Path -ModuleName WinGet { $LiteralPath -like 'C:\Program Files\WindowsApps\*' }
        Mock Get-AppxPackage -ModuleName WinGet { @([pscustomobject]@{ Version = '1.29.290.0'; InstallLocation = 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_1.29.290.0_x64__8wekyb3d8bbwe' }) }
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 0; Output = 'v1.29.290'; TimedOut = $false } }
        (Find-WinGetExe).Path | Should -Be 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_1.29.290.0_x64__8wekyb3d8bbwe\winget.exe'
    }
    It 'returns nothing when no candidate runs' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 1; Output = ''; TimedOut = $false } }
        Find-WinGetExe | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-WinGetWorker and Get-WinGetUpgradable' {
    BeforeAll {
        $script:fake = Join-Path $TestDrive 'fake-winget-worker.ps1'
        Set-Content -LiteralPath $script:fake -Encoding ASCII -Value @'
param([string]$Action, [string]$ModulePath, [string]$OutFile)
if ($Action -eq 'Repair') { [IO.File]::WriteAllText($OutFile, '{"ok":false,"error":"repair blocked"}'); exit 0 }
$data = @(@{ Id = 'Git.Git'; Name = 'Git'; InstalledVersion = '2.40.0'; AvailableVersion = '2.47.1'; Source = 'winget' }, @{ Id = $ModulePath; Name = 'echo'; InstalledVersion = '1'; AvailableVersion = '2'; Source = 'winget' })
[IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject @{ ok = $true; data = $data } -Depth 4))
'@
    }
    It 'runs the worker in a child process and returns its data' {
        $r = @(Invoke-WinGetWorker -Action List -ModulePath 'C:\m\x.psd1' -WorkerPath $script:fake -TimeoutSec 60)
        $r.Count | Should -Be 2
        $r[0].Id | Should -Be 'Git.Git'
        $r[1].Id | Should -Be 'C:\m\x.psd1'
    }
    It 'throws the worker error' {
        { Invoke-WinGetWorker -Action Repair -ModulePath 'x' -WorkerPath $script:fake -TimeoutSec 60 } | Should -Throw '*repair blocked*'
    }
    It 'throws when the worker writes nothing' {
        $bad = Join-Path $TestDrive 'bad-winget-worker.ps1'
        Set-Content -LiteralPath $bad -Value 'exit 4' -Encoding ASCII
        { Invoke-WinGetWorker -Action List -ModulePath 'x' -WorkerPath $bad -TimeoutSec 60 } | Should -Throw '*exit 4*'
    }
    It 'turns worker rows into records and drops rows without an id' {
        Mock Invoke-WinGetWorker -ModuleName WinGet { @([pscustomobject]@{ Id = 'A.A'; Name = 'A'; InstalledVersion = '1'; AvailableVersion = '2'; Source = 'winget' }, [pscustomobject]@{ Id = ''; Name = 'x'; InstalledVersion = ''; AvailableVersion = ''; Source = '' }) }
        $r = @(Get-WinGetUpgradable -ModulePath 'm')
        $r.Count | Should -Be 1
        $r[0].Id | Should -Be 'A.A'
        Should -Invoke Invoke-WinGetWorker -ModuleName WinGet -ParameterFilter { $Action -eq 'List' -and $ModulePath -eq 'm' }
    }
    It 'the real worker parses' {
        $errs = $null
        [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\..\engine\WinGetWorker.ps1'), [ref]$null, [ref]$errs)
        @($errs).Count | Should -Be 0
    }
}

Describe 'Get-WinGetClientModulePath' {
    It 'extracts the verified module once per destination and reuses it' {
        $dest = Join-Path (New-Dir) 'modules'
        Mock Import-KitToolModule -ModuleName WinGet { [pscustomobject]@{ ModuleBase = 'x' } }
        $get = { param($Id) [pscustomobject]@{ Id = $Id; Available = $true; Path = 'p'; Sha256 = 's'; Reason = '' } }
        $want = Join-Path $dest 'Microsoft.WinGet.Client\Microsoft.WinGet.Client.psd1'
        Get-WinGetClientModulePath -GetTool $get -Destination $dest | Should -Be $want
        Get-WinGetClientModulePath -GetTool $get -Destination $dest | Should -Be $want
        Should -Invoke Import-KitToolModule -ModuleName WinGet -Times 1 -ParameterFilter { $ModuleName -eq 'Microsoft.WinGet.Client' -and $Destination -eq $dest -and $Tool.Id -eq 'ms.winget-client' }
    }
    It 'throws when the module is not available' {
        { Get-WinGetClientModulePath -GetTool { param($Id) [pscustomobject]@{ Id = $Id; Available = $false; Reason = 'not cached' } } -Destination (Join-Path (New-Dir) 'm') } | Should -Throw '*not available*not cached*'
    }
}

Describe 'Repair-WinGet' {
    BeforeEach {
        $script:dir = New-Dir
        $script:findCalls = 0
        $script:okAfter = 1
        $script:get = { param($Id) [pscustomobject]@{ Id = $Id; Available = $true; Path = "C:\cache\$Id"; Sha256 = 'x'; Reason = '' } }
        Mock Find-WinGetExe -ModuleName WinGet { $script:findCalls++; if ($script:findCalls -ge $script:okAfter) { [pscustomobject]@{ Path = 'C:\w\winget.exe'; Version = 'v1.30.320' } } }
        Mock Get-WinGetClientModulePath -ModuleName WinGet { 'C:\m\Microsoft.WinGet.Client.psd1' }
        Mock Invoke-WinGetWorker -ModuleName WinGet { @() }
        Mock Copy-KitToolForUse -ModuleName WinGet { 'C:\s\tools\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle' }
        Mock Add-AppxPackage -ModuleName WinGet { }
    }
    It 'repairs with Repair-WinGetPackageManager first' {
        $w = Repair-WinGet -GetTool $script:get -SessionDirectory $script:dir -CatalogPath 'c.json'
        $w.Method | Should -Be 'Repair-WinGetPackageManager'
        $w.Path | Should -Be 'C:\w\winget.exe'
        Should -Invoke Invoke-WinGetWorker -ModuleName WinGet -Times 1 -ParameterFilter { $Action -eq 'Repair' -and $ModulePath -eq 'C:\m\Microsoft.WinGet.Client.psd1' }
        Should -Invoke Add-AppxPackage -ModuleName WinGet -Times 0
    }
    It 'falls back to the verified App Installer package' {
        Mock Invoke-WinGetWorker -ModuleName WinGet { throw 'winget error (Repair): no internet' }
        $w = Repair-WinGet -GetTool $script:get -SessionDirectory $script:dir -CatalogPath 'c.json'
        $w.Method | Should -Be 'App Installer package'
        Should -Invoke Copy-KitToolForUse -ModuleName WinGet -ParameterFilter { $Tool.Id -eq 'ms.appinstaller' -and $Destination -eq (Join-Path $script:dir 'tools') -and $CatalogPath -eq 'c.json' }
        Should -Invoke Add-AppxPackage -ModuleName WinGet -Times 1 -ParameterFilter { $Path -like '*.msixbundle' }
    }
    It 'throws with both reasons when neither works' {
        $script:okAfter = 99
        Mock Invoke-WinGetWorker -ModuleName WinGet { throw 'winget error (Repair): no internet' }
        $none = { param($Id) [pscustomobject]@{ Id = $Id; Available = $false; Path = $null; Sha256 = $null; Reason = 'The tool is not available offline.' } }
        Mock Get-WinGetClientModulePath -ModuleName WinGet { throw 'The Microsoft.WinGet.Client module is not available.' }
        { Repair-WinGet -GetTool $none -SessionDirectory $script:dir -CatalogPath 'c.json' } | Should -Throw '*could not be repaired*Microsoft.WinGet.Client module is not available*not available offline*'
        Should -Invoke Add-AppxPackage -ModuleName WinGet -Times 0
    }
}

Describe 'Get-WinGetPinnedIds' {
    It 'queries each id alone and finds a pinned id whatever the language' {
        Mock Invoke-Tool -ModuleName WinGet {
            if (($ArgumentList -join ' ') -like '*--id Git.Git *') { [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = "Name      ID               Version  Quelle  Pin-Typ`r`n-----------------------------------------------`r`nGit       Git.Git          2.40.0   winget  Pinning`r`n" } }
            else { [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = "Name      ID               Version  Quelle  Pin-Typ`r`n-----------------------------------------------`r`n" } }
        }
        $r = @(Get-WinGetPinnedIds -Exe 'C:\w\winget.exe' -Ids @('Git.Git', 'Mozilla.Firefox', 'Git.Gi'))
        $r | Should -Be @('Git.Git')
        Should -Invoke Invoke-Tool -ModuleName WinGet -Times 3 -Exactly
        Should -Invoke Invoke-Tool -ModuleName WinGet -Times 1 -ParameterFilter { $FilePath -eq 'C:\w\winget.exe' -and ($ArgumentList -join ' ') -eq 'pin list --id Mozilla.Firefox --exact --accept-source-agreements --disable-interactivity' }
    }
    It 'detects an id that winget shortened with an ellipsis' {
        $moji = ([string][char]0xE2) + [char]0x20AC + [char]0xA6
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = "Name  Id  Version`r`n------`r`nBuild Tools  Microsoft.VisualStudio.2022.Bu$moji  17.1  winget  Pinning`r`n" } }
        @(Get-WinGetPinnedIds -Exe 'w.exe' -Ids @('Microsoft.VisualStudio.2022.BuildTools')) | Should -Be @('Microsoft.VisualStudio.2022.BuildTools')
    }
    It 'does not treat a header-only table as pinned' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = "Name Id Version`r`n" } }
        @(Get-WinGetPinnedIds -Exe 'w.exe' -Ids @('Microsoft.Edge')).Count | Should -Be 0
    }
    It 'treats the documented no-pin result as not pinned' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = -1978335133; TimedOut = $false; Output = 'There is no pin for the package.' } }
        @(Get-WinGetPinnedIds -Exe 'w.exe' -Ids @('A.A')).Count | Should -Be 0
    }
    It 'throws when the pin list cannot be read' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 1; TimedOut = $false; Output = 'error' } }
        { Get-WinGetPinnedIds -Exe 'w.exe' -Ids @('A.A') } | Should -Throw '*pin list*'
    }
}

Describe 'Get-RunningAppIds' {
    BeforeEach {
        Mock Get-ArpEntry -ModuleName WinGet { @(
            [pscustomobject]@{ DisplayName = 'Google Chrome'; InstallLocation = 'C:\Program Files\Google\Chrome\Application'; DisplayIcon = '' },
            [pscustomobject]@{ DisplayName = 'Notepad++ (64-bit x64)'; InstallLocation = ''; DisplayIcon = '"C:\Program Files\Notepad++\notepad++.exe",0' },
            [pscustomobject]@{ DisplayName = 'Bad Icon App'; InstallLocation = ''; DisplayIcon = (Join-Path $env:SystemRoot 'System32\msiexec.exe') }
        ) }
        Mock Get-Process -ModuleName WinGet { @(
            [pscustomobject]@{ Path = 'C:\Program Files\Google\Chrome\Application\chrome.exe' },
            [pscustomobject]@{ Path = (Join-Path $env:SystemRoot 'System32\svchost.exe') }
        ) }
    }
    It 'flags an app whose process runs from its install folder' {
        $r = @(Get-RunningAppIds -Packages @((New-Pkg 'Google.Chrome' 'Google Chrome'), (New-Pkg 'Notepad++.Notepad++' 'Notepad++ (64-bit x64)')))
        $r.Count | Should -Be 1
        $r[0] | Should -Be 'Google.Chrome'
    }
    It 'uses the folder of the display icon when there is no install location' {
        Mock Get-Process -ModuleName WinGet { @([pscustomobject]@{ Path = 'C:\Program Files\Notepad++\notepad++.exe' }) }
        @(Get-RunningAppIds -Packages @(New-Pkg 'Notepad++.Notepad++' 'Notepad++ (64-bit x64)')) | Should -Be @('Notepad++.Notepad++')
    }
    It 'never matches on Windows folders' {
        @(Get-RunningAppIds -Packages @(New-Pkg 'Bad.App' 'Bad Icon App')).Count | Should -Be 0
    }
    It 'ignores apps with no uninstall entry' {
        @(Get-RunningAppIds -Packages @(New-Pkg 'X.Y' 'Unknown')).Count | Should -Be 0
    }
    It 'never matches on shared Common Files folders (Office ClickToRun service)' {
        $script:c2r = Join-Path $env:CommonProgramFiles 'Microsoft Shared\ClickToRun'
        Mock Get-ArpEntry -ModuleName WinGet { @([pscustomobject]@{ DisplayName = 'Microsoft 365'; InstallLocation = ''; DisplayIcon = "$script:c2r\OfficeClickToRun.exe,0" }) }
        Mock Get-Process -ModuleName WinGet { @([pscustomobject]@{ Path = "$script:c2r\OfficeClickToRun.exe" }) }
        @(Get-RunningAppIds -Packages @(New-Pkg 'Microsoft.Office' 'Microsoft 365')).Count | Should -Be 0
    }
    It 'never matches on a profile root, the profiles folder or the per-user Programs root (any case)' {
        $script:prog = Join-Path $env:LOCALAPPDATA 'Programs'
        $script:profilesDir = Split-Path -Parent $env:USERPROFILE
        Mock Get-ArpEntry -ModuleName WinGet { @(
            [pscustomobject]@{ DisplayName = 'Per User'; InstallLocation = $script:prog.ToUpperInvariant(); DisplayIcon = '' },
            [pscustomobject]@{ DisplayName = 'Profile App'; InstallLocation = ''; DisplayIcon = (Join-Path $env:USERPROFILE 'app.exe') },
            [pscustomobject]@{ DisplayName = 'Users App'; InstallLocation = $script:profilesDir; DisplayIcon = '' }
        ) }
        Mock Get-Process -ModuleName WinGet { @([pscustomobject]@{ Path = (Join-Path $script:prog 'Other\other.exe') }) }
        @(Get-RunningAppIds -Packages @((New-Pkg 'Per.User' 'Per User'), (New-Pkg 'Profile.App' 'Profile App'), (New-Pkg 'Users.App' 'Users App'))).Count | Should -Be 0
        Mock Get-Process -ModuleName WinGet { @([pscustomobject]@{ Path = (Join-Path $script:prog 'PerUser\peruser.exe') }) }
        Mock Get-ArpEntry -ModuleName WinGet { @([pscustomobject]@{ DisplayName = 'Per User'; InstallLocation = (Join-Path $script:prog 'PerUser'); DisplayIcon = '' }) }
        @(Get-RunningAppIds -Packages @(New-Pkg 'Per.User' 'Per User')) | Should -Be @('Per.User')
    }
}

Describe 'Update-WinGetApp' {
    It 'updates one app silently by exact id from its source' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = -1978334967; Output = ''; TimedOut = $false } }
        $r = Update-WinGetApp -Exe 'C:\w\winget.exe' -Id 'Git.Git' -Source 'winget'
        $r.Outcome | Should -Be 'UpdatedRestart'
        $r.Reboot | Should -BeTrue
        Should -Invoke Invoke-Tool -ModuleName WinGet -ParameterFilter {
            $FilePath -eq 'C:\w\winget.exe' -and $TimeoutSec -eq 1800 -and
            ($ArgumentList -join ' ') -eq 'upgrade --id Git.Git --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity --source winget'
        }
    }
    It 'includes the launch error text when the program could not start' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = -1; Output = 'Failed to start: access denied'; TimedOut = $false } }
        (Update-WinGetApp -Exe 'w.exe' -Id 'A.A').Text | Should -Match 'access denied'
    }
    It 'reports a timeout as a failure' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        $r = Update-WinGetApp -Exe 'w.exe' -Id 'A.A' -TimeoutSec 60
        $r.Outcome | Should -Be 'Failed'
        $r.Ok | Should -BeFalse
        $r.Text | Should -Match 'did not finish'
    }
}

Describe 'Invoke-WinGetAppRound' {
    BeforeEach {
        $script:dir = New-Dir
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:yes = @('Git.Git', 'Google.Chrome')
        $script:confirm = { param($m) $script:asked.Add($m); foreach ($y in $script:yes) { if ($m -like "*($y)*") { return $true } }; $false }
        Mock Get-WinGetUpgradable -ModuleName WinGet { @((New-Pkg 'Git.Git' 'Git'), (New-Pkg 'Google.Chrome' 'Google Chrome'), (New-Pkg '7zip.7zip' '7-Zip'), (New-Pkg 'Mozilla.Firefox' 'Mozilla Firefox')) }
        Mock Get-WinGetPinnedIds -ModuleName WinGet { @('7zip.7zip') }
        Mock Get-RunningAppIds -ModuleName WinGet { @() }
        Mock Update-WinGetApp -ModuleName WinGet { [pscustomobject]@{ Id = $Id; ExitCode = 0; Outcome = 'Updated'; Ok = $true; Reboot = $false; Text = 'updated' } }
    }
    It 'asks per app, never offers pinned apps and updates only the approved ones' {
        $r = Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm
        $script:asked.Count | Should -Be 3
        ($script:asked -join ' ') | Should -Not -Match '7zip'
        $script:asked[0] | Should -Be 'Update app: Git 1.0 -> 2.0 (Git.Git)?'
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 2
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 1 -ParameterFilter { $Id -eq 'Git.Git' -and $Source -eq 'winget' -and $Exe -eq 'w.exe' }
        $r.NeedsReboot | Should -BeFalse
        $r.Updated | Should -Be 2
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.asked | Should -BeTrue
        @($s.approved) | Should -Be @('Git.Git', 'Google.Chrome')
        $s.excluded['7zip.7zip'] | Should -Be 'pinned'
        $s.excluded['Mozilla.Firefox'] | Should -Be 'not chosen'
        $s.results['Git.Git'].outcome | Should -Be 'Updated'
        $s.titles['Google.Chrome'] | Should -Be 'Google Chrome'
    }
    It 'returns Declined when the technician approves nothing' {
        $script:yes = @()
        $r = Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Declined | Should -BeTrue
        $r.Detail | Should -Match 'No app was chosen'
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 0
    }
    It 'returns normally, not Declined, when every chosen app was still open' {
        Mock Get-RunningAppIds -ModuleName WinGet { @('Git.Git', 'Google.Chrome') }
        $r = Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm
        $r.ContainsKey('Declined') | Should -BeFalse
        $r.Updated | Should -Be 0
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 0
    }
    It 'drops last round exclusions when a later round updates the app' {
        Mock Get-RunningAppIds -ModuleName WinGet { @('Google.Chrome') }
        Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm | Out-Null
        (Read-AppsState -SessionDirectory $script:dir).excluded['Google.Chrome'] | Should -Be 'still running'
        Mock Get-RunningAppIds -ModuleName WinGet { @() }
        Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm | Out-Null
        (Read-AppsState -SessionDirectory $script:dir).excluded.ContainsKey('Google.Chrome') | Should -BeFalse
        Mock Get-WinGetUpgradable -ModuleName WinGet { @() }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Report | Should -Not -Match 'Google Chrome'
        $v.Detail | Should -Not -Match 'open'
    }
    It 'does not repeat the pins note every round' {
        Mock Get-WinGetPinnedIds -ModuleName WinGet { throw 'winget pin list failed (exit 1).' }
        1..2 | ForEach-Object { Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm | Out-Null }
        @((Read-AppsState -SessionDirectory $script:dir).notes).Count | Should -Be 1
    }
    It 'tells the technician to close a running app and skips it while it is still open' {
        Mock Get-RunningAppIds -ModuleName WinGet { @('Google.Chrome') }
        Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm | Out-Null
        @($script:asked | Where-Object { $_ -like '*(Google.Chrome)*' })[0] | Should -Match 'close it first'
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 1 -ParameterFilter { $Id -eq 'Git.Git' }
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 0 -ParameterFilter { $Id -eq 'Google.Chrome' }
        (Read-AppsState -SessionDirectory $script:dir).excluded['Google.Chrome'] | Should -Be 'still running'
    }
    It 'asks for a restart when an update needs one' {
        Mock Update-WinGetApp -ModuleName WinGet { [pscustomobject]@{ Id = $Id; ExitCode = -1978334967; Outcome = 'UpdatedRestart'; Ok = $true; Reboot = ($Id -eq 'Git.Git'); Text = 'updated; a restart finishes the install' } }
        (Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm).NeedsReboot | Should -BeTrue
    }
    It 'still offers every app when pins cannot be read, and notes it' {
        Mock Get-WinGetPinnedIds -ModuleName WinGet { throw 'winget pin list failed (exit 1).' }
        Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm | Out-Null
        $script:asked.Count | Should -Be 4
        ((Read-AppsState -SessionDirectory $script:dir).notes -join ' ') | Should -Match 'Pins could not be read'
    }
    It 'returns normally when every app is up to date' {
        Mock Get-WinGetUpgradable -ModuleName WinGet { @() }
        $r = Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm
        $r.ContainsKey('Declined') | Should -BeFalse
        $r.Updated | Should -Be 0
        (Read-AppsState -SessionDirectory $script:dir).asked | Should -BeTrue
    }
    It 'records the installed version seen when each app was offered' {
        Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm | Out-Null
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.seen['Git.Git'] | Should -Be '1.0'
        $s.seen['Mozilla.Firefox'] | Should -Be '1.0'
    }
    It 'stops the round after an installer that started a restart (0x8A15010B)' {
        Mock Update-WinGetApp -ModuleName WinGet { [pscustomobject]@{ Id = $Id; ExitCode = -1978334965; Outcome = 'UpdatedRestart'; Ok = $true; Reboot = $true; Text = 'updated; the installer started a restart' } }
        $r = Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm
        $r.NeedsReboot | Should -BeTrue
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 1
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 0 -ParameterFilter { $Id -eq 'Google.Chrome' }
    }
}

Describe 'Test-WinGetAppsDone' {
    BeforeEach {
        $script:dir = New-Dir
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.asked = $true
        $s.approved = @('Git.Git')
        $s.titles['Git.Git'] = 'Git'
        $s.titles['Google.Chrome'] = 'Google Chrome'
        $s.results['Git.Git'] = @{ outcome = 'InUse'; text = 'the app is in use; close it and try again'; code = -1978334975 }
        Save-AppsState -SessionDirectory $script:dir -State $s
    }
    It 'passes when no approved app is still upgradable' {
        Mock Get-WinGetUpgradable -ModuleName WinGet { @(New-Pkg 'Mozilla.Firefox') }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Detail | Should -Match 'Updated 1 of 1 chosen app'
    }
    It 'fails and names the apps still outdated, with a customer note' {
        Mock Get-WinGetUpgradable -ModuleName WinGet { @(New-Pkg 'Git.Git' 'Git') }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match 'Still outdated: Git \(the app is in use'
        $v.Report | Should -Be 'App updates that could not be installed: Git.'
    }
    It 'tells the customer which apps were left because they were open' {
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.excluded['Google.Chrome'] = 'still running'
        Save-AppsState -SessionDirectory $script:dir -State $s
        Mock Get-WinGetUpgradable -ModuleName WinGet { @() }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Report | Should -Match 'not updated because they were in use: Google Chrome'
        $v.Report | Should -Not -Match '(?i)winget|RepairKit|automat|script'
    }
    It 'fails before the apps were reviewed, without listing' {
        Mock Get-WinGetUpgradable -ModuleName WinGet { throw 'must not list' }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory (New-Dir)
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match 'not been reviewed'
    }
    It 'fails, naming the open apps, when nothing was updated because every chosen app was open' {
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.approved = @(); $s.results = @{}
        $s.excluded['Google.Chrome'] = 'still running'
        Save-AppsState -SessionDirectory $script:dir -State $s
        Mock Get-WinGetUpgradable -ModuleName WinGet { @(New-Pkg 'Google.Chrome' 'Google Chrome') }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match 'No app was updated'
        $v.Detail | Should -Not -Match 'Updated 0 of 0'
        $v.Report | Should -Be 'Apps not updated because they were in use: Google Chrome.'
    }
    It 'passes, saying nothing was offered, when the list was empty when the apps were reviewed' {
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.approved = @(); $s.results = @{}
        Save-AppsState -SessionDirectory $script:dir -State $s
        Mock Get-WinGetUpgradable -ModuleName WinGet { @() }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Detail | Should -Match 'No app was offered'
    }
    It 'counts a reported update as done when the app is still listed with a new installed version' {
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.results['Git.Git'] = @{ outcome = 'Updated'; text = 'updated'; code = 0 }
        $s.seen['Git.Git'] = '1.0'
        Save-AppsState -SessionDirectory $script:dir -State $s
        Mock Get-WinGetUpgradable -ModuleName WinGet { @([pscustomobject]@{ Id = 'Git.Git'; Name = 'Git'; InstalledVersion = '2.0'; AvailableVersion = '2.0.1'; Source = 'winget' }) }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Detail | Should -Match 'Updated 1 of 1'
        $v.Detail | Should -Match 'a newer version is still listed: Git'
        $v.Report | Should -BeNullOrEmpty
    }
    It 'keeps a reported update not done when the installed version did not change' {
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.results['Git.Git'] = @{ outcome = 'Updated'; text = 'updated'; code = 0 }
        $s.seen['Git.Git'] = '1.0'
        Save-AppsState -SessionDirectory $script:dir -State $s
        Mock Get-WinGetUpgradable -ModuleName WinGet { @(New-Pkg 'Git.Git' 'Git') }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match 'Still outdated: Git'
    }
    It 'reads an older session file without the seen versions' {
        $p = Join-Path $script:dir 'apps-Update.Apps.json'
        [IO.File]::WriteAllText($p, '{"asked":true,"approved":["Git.Git"],"titles":{"Git.Git":"Git"},"results":{"Git.Git":{"outcome":"Updated","text":"updated","code":0}},"excluded":{},"notes":[]}')
        (Read-AppsState -SessionDirectory $script:dir).seen.Count | Should -Be 0
        Mock Get-WinGetUpgradable -ModuleName WinGet { @(New-Pkg 'Git.Git' 'Git') }
        (Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir).Passed | Should -BeFalse
    }
}
