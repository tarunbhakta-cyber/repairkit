Set-StrictMode -Version 2.0

function ConvertTo-ProcessArgument {
    param([string]$Argument)
    if ($Argument -eq '') { return '""' }
    if ($Argument -notmatch '[\s"]') { return $Argument }
    '"' + (($Argument -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function ConvertFrom-ToolOutput {
    param([AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return '' }
    $Text -replace "`0", ''
}

function Invoke-Tool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int]$TimeoutSec = 600
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (@($ArgumentList) | ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        try {
            [void]$proc.Start()
        } catch {
            return [pscustomobject]@{ ExitCode = -1; Output = "Failed to start ${FilePath}: $($_.Exception.Message)"; TimedOut = $false; Duration = $sw.Elapsed }
        }
        $stdout = $proc.StandardOutput.ReadToEndAsync()
        $stderr = $proc.StandardError.ReadToEndAsync()
        $timedOut = -not $proc.WaitForExit($TimeoutSec * 1000)
        if ($timedOut) {
            # Children that inherited the pipes would keep the reads below open, so kill the whole tree.
            Stop-ProcessTree -ProcessId $proc.Id
            try { $proc.Kill() } catch { }
            [void]$proc.WaitForExit(5000)
        }
        $text = ''
        $outDone = $stdout.Wait(5000)
        $errDone = $stderr.Wait(5000)
        if ($outDone) { $text += $stdout.Result }
        if ($errDone) { $text += $stderr.Result }
        if ($timedOut -or -not ($outDone -and $errDone)) { $text += '[output truncated: timed out]' }
        $exit = -1
        if (-not $timedOut) { $exit = $proc.ExitCode }
        [pscustomobject]@{
            ExitCode = $exit
            Output = (ConvertFrom-ToolOutput $text)
            TimedOut = $timedOut
            Duration = $sw.Elapsed
        }
    } finally {
        $proc.Dispose()
    }
}

function Stop-ProcessTree {
    param([int]$ProcessId)
    # Direct Process use (not Invoke-Tool) so the kill path cannot recurse into the timeout logic.
    try {
        $tk = New-Object System.Diagnostics.ProcessStartInfo
        $tk.FileName = 'taskkill.exe'
        $tk.Arguments = "/T /F /PID $ProcessId"
        $tk.UseShellExecute = $false
        $tk.RedirectStandardOutput = $true
        $tk.RedirectStandardError = $true
        $tk.CreateNoWindow = $true
        $tkProc = [System.Diagnostics.Process]::Start($tk)
        $null = $tkProc.StandardOutput.ReadToEndAsync()
        $null = $tkProc.StandardError.ReadToEndAsync()
        [void]$tkProc.WaitForExit(10000)
        $tkProc.Dispose()
    } catch { }
}

function Test-Internet {
    param([int]$TimeoutSec = 8)
    try {
        $r = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec $TimeoutSec
        return ([string]$r.Content -match 'Microsoft Connect Test')
    } catch {
        return $false
    }
}

function Get-InteractiveUser {
    $name = $null
    try { $name = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).UserName } catch { }
    if (-not $name) {
        try {
            $explorer = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction Stop | Select-Object -First 1
            if ($explorer) {
                $owner = Invoke-CimMethod -InputObject $explorer -MethodName GetOwner
                if ($owner.User) { $name = "$($owner.Domain)\$($owner.User)" }
            }
        } catch { }
    }
    if (-not $name) { return $null }
    try {
        $sid = (New-Object System.Security.Principal.NTAccount($name)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    } catch {
        return $null
    }
    $profilePath = $null
    $profileKey = Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" -ErrorAction SilentlyContinue
    if ($profileKey -and $profileKey.PSObject.Properties['ProfileImagePath']) { $profilePath = $profileKey.ProfileImagePath }
    [pscustomobject]@{ UserName = $name; Sid = $sid; ProfilePath = $profilePath }
}

function Get-ShellFolderValue {
    param([Parameter(Mandatory)][string]$Sid)
    $guid = '{374DE290-123F-4565-9164-39C4925E467B}'
    $key = "Registry::HKEY_USERS\$Sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
    $item = Get-ItemProperty -LiteralPath $key -Name $guid -ErrorAction SilentlyContinue
    if ($item) { return $item.$guid }
    return $null
}

function Get-UserDownloadsFolder {
    param($User)
    $public = Join-Path $env:PUBLIC 'Downloads'
    if (-not $User -or -not $User.Sid) { return $public }
    $path = $null
    $raw = Get-ShellFolderValue -Sid $User.Sid
    if ($raw) {
        if ($User.ProfilePath) { $raw = $raw -replace '%USERPROFILE%', $User.ProfilePath.Replace('$', '$$') }
        $path = [Environment]::ExpandEnvironmentVariables($raw)
    } elseif ($User.ProfilePath) {
        $path = Join-Path $User.ProfilePath 'Downloads'
    }
    if ($path -and (Test-Path -LiteralPath $path -PathType Container)) { return $path }
    return $public
}

Export-ModuleMember -Function Invoke-Tool, ConvertFrom-ToolOutput, Test-Internet, Get-InteractiveUser, Get-ShellFolderValue, Get-UserDownloadsFolder
