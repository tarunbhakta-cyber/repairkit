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
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://api.github.com/repos/o/r/releases' -and $Method -eq 'Post' -and $Headers['Authorization'] -eq 'Bearer t0k' -and $Body -match '"tag_name":\s*"v1.0.0"' -and $Body -match 'abc123' }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://uploads.github.com/repos/o/r/releases/7/assets?name=manifest.json' -and $InFile -eq $a1 }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://uploads.github.com/repos/o/r/releases/7/assets?name=repairkit-1.0.0.zip' -and $ContentType -eq 'application/octet-stream' }
    }
}
