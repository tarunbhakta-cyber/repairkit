BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\Publish.psm1') -Force
    $script:ready = Join-Path $PSScriptRoot '..\..\dev\Test-PublicReady.ps1'
    function New-TempRepo {
        param([string]$Name, [string]$Email = 'dev@example.com')
        $d = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Path $d | Out-Null
        & git -C $d init -q 2>&1 | Out-Null
        & git -C $d config user.email $Email
        & git -C $d config user.name 'Dev'
        & git -C $d config commit.gpgsign false
        Set-Content -LiteralPath (Join-Path $d 'README.md') -Value 'hello' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $d 'VERSION') -Value '1.0.0' -Encoding ASCII
        & git -C $d add -A
        & git -C $d commit -q -m 'init' 2>&1 | Out-Null
        $d
    }
}

Describe 'Test-PublicReady' {
    It 'finds nothing in a clean repository' {
        $r = New-TempRepo 'clean'
        @(& $script:ready -RepoRoot $r -PassThru).Count | Should -Be 0
    }
    It 'finds a token in history even after it was deleted' {
        $r = New-TempRepo 'token'
        Set-Content -LiteralPath (Join-Path $r 'cfg.txt') -Value ('token=ghp_' + ('A' * 36)) -Encoding ASCII
        & git -C $r add -A; & git -C $r commit -q -m 'oops' 2>&1 | Out-Null
        Remove-Item -LiteralPath (Join-Path $r 'cfg.txt')
        & git -C $r add -A; & git -C $r commit -q -m 'remove' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.What -match 'GitHub token' }).Count | Should -BeGreaterThan 0
    }
    It 'finds a private key and session output in tracked files' {
        $r = New-TempRepo 'files'
        New-Item -ItemType Directory -Path (Join-Path $r 'output\T1') | Out-Null
        Set-Content -LiteralPath (Join-Path $r 'output\T1\session.json') -Value '{}' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $r 'key.xml') -Value '<RSAKeyValue><Modulus>x</Modulus><D>y</D></RSAKeyValue>' -Encoding ASCII
        & git -C $r add -A -f; & git -C $r commit -q -m 'bad' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.Where -eq 'output/T1/session.json' }).Count | Should -Be 1
        @($f | Where-Object { $_.What -match 'private key' }).Count | Should -BeGreaterThan 0
    }
    It 'flags personal email addresses in content and commit metadata, but allows noreply and example addresses' {
        $r = New-TempRepo 'email' -Email 'someone.private@gmail.com'
        Set-Content -LiteralPath (Join-Path $r 'notes.txt') -Value "Co-Authored-By: Bot <noreply@anthropic.com>`ncontact: a.person@hotmail.com" -Encoding ASCII
        & git -C $r add -A; & git -C $r commit -q -m 'notes' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.What -match 'a\.person@hotmail\.com' }).Count | Should -BeGreaterThan 0
        @($f | Where-Object { $_.What -match 'someone\.private@gmail\.com' }).Count | Should -BeGreaterThan 0
        @($f | Where-Object { $_.What -match 'noreply@anthropic\.com' }).Count | Should -Be 0
    }
    It 'exits 1 when there are findings' {
        $r = New-TempRepo 'exit' -Email 'x.y@gmail.com'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:ready -RepoRoot $r | Out-Null
        $LASTEXITCODE | Should -Be 1
    }
}

Describe 'Test-PublicReady allowlist' {
    BeforeAll {
        # Built from fragments so this file never contains a flaggable line itself.
        $script:pemLine = '-----BEGIN RSA ' + 'PRIVATE KEY-----'
        $script:fakeMail = 'x.y@' + 'hotmail.com'
        function Add-Allow {
            param([string]$Repo, [string[]]$Lines)
            New-Item -ItemType Directory -Path (Join-Path $Repo 'dev') -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $Repo 'dev\public-ready-allow.txt'), (($Lines -join "`n") + "`n"), [Text.Encoding]::ASCII)
        }
        function Save-Lines {
            param([string]$Repo, [string]$File, [string[]]$Lines)
            [IO.File]::WriteAllText((Join-Path $Repo $File), (($Lines -join "`n") + "`n"), [Text.Encoding]::ASCII)
            & git -C $Repo add -A; & git -C $Repo commit -q -m "add $File" 2>&1 | Out-Null
        }
    }
    It 'does not report an allowlisted fake line, even with different indentation' {
        $r = New-TempRepo 'allow1'
        Add-Allow $r @('# fake samples', '', "contact: $($script:fakeMail)")
        Save-Lines $r 'notes.txt' @("      contact: $($script:fakeMail)  ")
        @(& $script:ready -RepoRoot $r -PassThru).Count | Should -Be 0
    }
    It 'still reports the same email on a different line' {
        $r = New-TempRepo 'allow2'
        Add-Allow $r @("contact: $($script:fakeMail)")
        Save-Lines $r 'notes.txt' @("contact: $($script:fakeMail)", "mail me at $($script:fakeMail)")
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        $f.Count | Should -Be 1
        $f[0].What | Should -Match 'Email address in content'
    }
    It 'still reports a bare PEM header line that is not allowlisted' {
        $r = New-TempRepo 'allow3'
        Add-Allow $r @("echo '$($script:pemLine)'")
        Save-Lines $r 'real.txt' @($script:pemLine, 'abc')
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.What -match 'private key' }).Count | Should -Be 1
    }
    It 'does not allowlist a line by substring' {
        $r = New-TempRepo 'allow4'
        Add-Allow $r @($script:pemLine)
        Save-Lines $r 'real.txt' @("x $($script:pemLine) x")
        @(& $script:ready -RepoRoot $r -PassThru | Where-Object { $_.What -match 'private key' }).Count | Should -Be 1
    }
    It 'never allowlists commit metadata' {
        $r = New-TempRepo 'allow5' -Email ('x.y@' + 'gmail.com')
        Add-Allow $r @(('x.y@' + 'gmail.com'))
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.Where -eq 'commit metadata' }).Count | Should -Be 1
    }
    It 'does not report the allowlist file own content' {
        $r = New-TempRepo 'allow6'
        Add-Allow $r @('# comment', $script:pemLine, "contact: $($script:fakeMail)")
        & git -C $r add -A; & git -C $r commit -q -m 'allow' 2>&1 | Out-Null
        @(& $script:ready -RepoRoot $r -PassThru).Count | Should -Be 0
    }
    It 'runs with -File and no arguments from the repo root' {
        Push-Location (Join-Path $PSScriptRoot '..\..')
        try {
            $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:ready 2>&1 | Out-String
            $out | Should -Not -Match 'empty string'
            $LASTEXITCODE | Should -BeIn @(0, 1)
        } finally { Pop-Location }
    }
}

Describe 'Test-PublishPreconditions' {
    It 'reports a dirty tree and a missing upstream' {
        $r = New-TempRepo 'pre1'
        Set-Content -LiteralPath (Join-Path $r 'new.txt') -Value 'x' -Encoding ASCII
        $p = Test-PublishPreconditions -RepoRoot $r -Version '1.0.0'
        $p.Ok | Should -BeFalse
        ($p.Problems -join ' ') | Should -Match 'uncommitted'
        ($p.Problems -join ' ') | Should -Match 'upstream'
    }
    It 'passes when clean and pushed, and fails when the tag exists or commits are unpushed' {
        $bare = Join-Path $TestDrive 'remote.git'
        & git init -q --bare $bare 2>&1 | Out-Null
        $r = New-TempRepo 'pre2'
        & git -C $r remote add origin $bare
        & git -C $r push -q -u origin HEAD 2>&1 | Out-Null
        (Test-PublishPreconditions -RepoRoot $r -Version '1.0.0').Ok | Should -BeTrue
        & git -C $r tag v1.0.0
        ((Test-PublishPreconditions -RepoRoot $r -Version '1.0.0').Problems -join ' ') | Should -Match 'v1.0.0'
        Set-Content -LiteralPath (Join-Path $r 'more.txt') -Value 'x' -Encoding ASCII
        & git -C $r add -A; & git -C $r commit -q -m 'more' 2>&1 | Out-Null
        ((Test-PublishPreconditions -RepoRoot $r -Version '1.0.1').Problems -join ' ') | Should -Match 'not pushed'
    }
}

Describe 'New-GitHubRelease' {
    It 'creates the release and uploads every asset with the token' {
        $a1 = Join-Path $TestDrive 'manifest.json'; Set-Content -LiteralPath $a1 -Value '{}' -Encoding ASCII
        $a2 = Join-Path $TestDrive 'repairkit-1.0.0.zip'; Set-Content -LiteralPath $a2 -Value 'z' -Encoding ASCII
        Mock Invoke-RestMethod -ModuleName Publish {
            if ($Uri -like 'https://api.github.com/*') {
                [pscustomobject]@{ id = 7; upload_url = 'https://uploads.github.com/repos/o/r/releases/7/assets{?name,label}'; html_url = 'https://github.com/o/r/releases/tag/v1.0.0' }
            } else { [pscustomobject]@{ state = 'uploaded' } }
        }
        $url = New-GitHubRelease -Owner 'o' -Repo 'r' -Tag 'v1.0.0' -Commit 'abc123' -Name 'RepairKit 1.0.0' -Token 't0k' -Assets @($a1, $a2)
        $url | Should -Be 'https://github.com/o/r/releases/tag/v1.0.0'
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://api.github.com/repos/o/r/releases' -and $Method -eq 'Post' -and $Headers['Authorization'] -eq 'Bearer t0k' -and $Body -match '"tag_name":\s*"v1.0.0"' -and $Body -match 'abc123' -and $Body -match '"draft":\s*true' }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://uploads.github.com/repos/o/r/releases/7/assets?name=manifest.json' -and $InFile -eq $a1 }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://uploads.github.com/repos/o/r/releases/7/assets?name=repairkit-1.0.0.zip' -and $ContentType -eq 'application/octet-stream' }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://api.github.com/repos/o/r/releases/7' -and $Method -eq 'Patch' -and $Body -match '"draft":\s*false' }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 0 -ParameterFilter { $Method -eq 'Delete' }
    }
    It 'deletes the draft and throws when an upload fails' {
        $a1 = Join-Path $TestDrive 'm2.json'; Set-Content -LiteralPath $a1 -Value '{}' -Encoding ASCII
        $a2 = Join-Path $TestDrive 'z2.zip'; Set-Content -LiteralPath $a2 -Value 'z' -Encoding ASCII
        Mock Invoke-RestMethod -ModuleName Publish {
            if ($Method -eq 'Delete') { return $null }
            if ($Uri -eq 'https://api.github.com/repos/o/r/releases') {
                return [pscustomobject]@{ id = 7; upload_url = 'https://uploads.github.com/repos/o/r/releases/7/assets{?name,label}'; html_url = 'https://github.com/o/r/releases/tag/v1.0.0' }
            }
            if ($Uri -like '*name=z2.zip') { throw 'boom upload' }
            [pscustomobject]@{ state = 'uploaded' }
        }
        { New-GitHubRelease -Owner 'o' -Repo 'r' -Tag 'v1.0.0' -Commit 'abc123' -Name 'n' -Token 't' -Assets @($a1, $a2) } | Should -Throw '*publish failed*boom upload*'
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Method -eq 'Delete' -and $Uri -eq 'https://api.github.com/repos/o/r/releases/7' }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 0 -ParameterFilter { $Method -eq 'Patch' }
    }
    It 'throws a clear error when GitHub returns no upload_url' {
        $a1 = Join-Path $TestDrive 'm3.json'; Set-Content -LiteralPath $a1 -Value '{}' -Encoding ASCII
        Mock Invoke-RestMethod -ModuleName Publish { [pscustomobject]@{ html_url = 'x' } }
        { New-GitHubRelease -Owner 'o' -Repo 'r' -Tag 't' -Commit 'c' -Name 'n' -Token 't' -Assets @($a1) } | Should -Throw '*upload_url*'
    }
}

Describe 'Test-PublicReady history coverage' {
    It 'finds a session file that was committed and later deleted' {
        $r = New-TempRepo 'hist'
        New-Item -ItemType Directory -Path (Join-Path $r 'output\T1') | Out-Null
        Set-Content -LiteralPath (Join-Path $r 'output\T1\session.json') -Value '{}' -Encoding ASCII
        & git -C $r add -A -f; & git -C $r commit -q -m 'bad' 2>&1 | Out-Null
        & git -C $r rm -q -r -f output 2>&1 | Out-Null
        & git -C $r commit -q -m 'remove' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.Where -eq 'history: output/T1/session.json' }).Count | Should -Be 1
    }
    It 'flags an email only in a commit message body but allows a noreply trailer' {
        $r = New-TempRepo 'msg'
        Set-Content -LiteralPath (Join-Path $r 'a.txt') -Value 'a' -Encoding ASCII
        & git -C $r add -A
        & git -C $r commit -q -m 'add a' -m 'contact x.y@hotmail.com' -m 'Co-Authored-By: Bot <noreply@anthropic.com>' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.What -match 'x\.y@hotmail\.com' -and $_.Where -match 'message' }).Count | Should -BeGreaterThan 0
        @($f | Where-Object { $_.What -match 'noreply@anthropic\.com' }).Count | Should -Be 0
    }
    It 'finds a token that only appears in a merge conflict resolution' {
        $r = New-TempRepo 'merge'
        Set-Content -LiteralPath (Join-Path $r 'c.txt') -Value 'base' -Encoding ASCII
        & git -C $r add -A; & git -C $r commit -q -m 'base' 2>&1 | Out-Null
        $main = (& git -C $r rev-parse --abbrev-ref HEAD).Trim()
        & git -C $r checkout -q -b side 2>&1 | Out-Null
        Set-Content -LiteralPath (Join-Path $r 'c.txt') -Value 'side' -Encoding ASCII
        & git -C $r commit -q -am 'side' 2>&1 | Out-Null
        & git -C $r checkout -q $main 2>&1 | Out-Null
        Set-Content -LiteralPath (Join-Path $r 'c.txt') -Value 'main' -Encoding ASCII
        & git -C $r commit -q -am 'main' 2>&1 | Out-Null
        & git -C $r merge side 2>&1 | Out-Null
        Set-Content -LiteralPath (Join-Path $r 'c.txt') -Value ('resolved ghp_' + ('B' * 36)) -Encoding ASCII
        & git -C $r add -A; & git -C $r commit -q -m 'merge' 2>&1 | Out-Null
        (& git -C $r rev-list --merges --count HEAD).Trim() | Should -Be '1'
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.What -match 'GitHub token' -and $_.Where -match '^commit [0-9a-f]{7}$' }).Count | Should -BeGreaterThan 0
    }
    It 'finds a private key in an annotated tag message' {
        $r = New-TempRepo 'tag'
        & git -C $r tag -a v9 -m '-----BEGIN RSA PRIVATE KEY-----' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.Where -eq 'tag v9' -and $_.What -match 'private key' }).Count | Should -BeGreaterThan 0
    }
}
