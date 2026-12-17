BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    $script:hosts = @('go.microsoft.com', 'definitionupdates.microsoft.com')
}

Describe 'Save-ToolDownload' {
    BeforeEach { $script:out = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.exe') }

    It 'follows allowed redirects and returns the final URL' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache -ParameterFilter { $Url -like 'https://go.microsoft.com/*' } {
            [pscustomobject]@{ StatusCode = 302; Location = 'https://definitionupdates.microsoft.com/download/x/mpam-fe.exe' } }
        Mock Send-ToolHttpRequest -ModuleName ToolCache -ParameterFilter { $Url -like 'https://definitionupdates.microsoft.com/*' } {
            Set-Content -LiteralPath $OutFile -Value 'payload' -Encoding ASCII
            [pscustomobject]@{ StatusCode = 200; Location = $null } }
        $final = Save-ToolDownload -Url 'https://go.microsoft.com/fwlink/?LinkID=121721&arch=x64' -Hosts $script:hosts -OutFile $script:out -TimeoutSec 30
        $final | Should -Be 'https://definitionupdates.microsoft.com/download/x/mpam-fe.exe'
        Get-Content -LiteralPath $script:out -Raw | Should -Match 'payload'
        Should -Invoke Send-ToolHttpRequest -ModuleName ToolCache -Times 2 -ParameterFilter { $TimeoutSec -eq 30 }
    }
    It 'resolves a relative Location against the current URL' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache -ParameterFilter { $Url -eq 'https://go.microsoft.com/a' } {
            [pscustomobject]@{ StatusCode = 301; Location = '/b/file.exe' } }
        Mock Send-ToolHttpRequest -ModuleName ToolCache -ParameterFilter { $Url -eq 'https://go.microsoft.com/b/file.exe' } {
            Set-Content -LiteralPath $OutFile -Value 'x' -Encoding ASCII; [pscustomobject]@{ StatusCode = 200; Location = $null } }
        Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out | Should -Be 'https://go.microsoft.com/b/file.exe'
    }
    It 'refuses a redirect to a host that is not allowed, and leaves no file' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { [pscustomobject]@{ StatusCode = 302; Location = 'https://evil.example.com/mpam-fe.exe' } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*Download refused*evil.example.com*'
        Should -Invoke Send-ToolHttpRequest -ModuleName ToolCache -Times 1
        Test-Path -LiteralPath $script:out | Should -BeFalse
    }
    It 'refuses a redirect to plain http' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { [pscustomobject]@{ StatusCode = 302; Location = 'http://definitionupdates.microsoft.com/f.exe' } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*Download refused*'
    }
    It 'refuses a starting URL that is not allowed without sending anything' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { throw 'should not be called' }
        { Save-ToolDownload -Url 'https://evil.example.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*Download refused*'
        Should -Invoke Send-ToolHttpRequest -ModuleName ToolCache -Times 0
    }
    It 'stops after too many redirects' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { [pscustomobject]@{ StatusCode = 302; Location = 'https://go.microsoft.com/loop' } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out -MaxRedirects 3 } | Should -Throw '*too many redirects*'
        Should -Invoke Send-ToolHttpRequest -ModuleName ToolCache -Times 4
    }
    It 'refuses a redirect with no Location and an error status, deleting partial output' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { [pscustomobject]@{ StatusCode = 302; Location = '' } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*no Location*'
        Mock Send-ToolHttpRequest -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value 'partial' -Encoding ASCII; [pscustomobject]@{ StatusCode = 404; Location = $null } }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*HTTP 404*'
        Test-Path -LiteralPath $script:out | Should -BeFalse
    }
    It 'deletes partial output when the sender throws' {
        Mock Send-ToolHttpRequest -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value 'partial' -Encoding ASCII; throw 'connection reset' }
        { Save-ToolDownload -Url 'https://go.microsoft.com/a' -Hosts $script:hosts -OutFile $script:out } | Should -Throw '*connection reset*'
        Test-Path -LiteralPath $script:out | Should -BeFalse
    }
}
