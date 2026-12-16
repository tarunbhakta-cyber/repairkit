Describe 'RepairKit-Console end to end' {
    BeforeAll {
        Remove-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Recurse -Force -ErrorAction SilentlyContinue
        $script:root = Join-Path $PSScriptRoot '..\..'
    }
    AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

    It 'runs an approved fix, writes the session and the customer report' {
        $out = Join-Path $TestDrive 'out'; $reports = Join-Path $TestDrive 'Downloads'
        New-Item -ItemType Directory $reports | Out-Null
        $console = Join-Path $script:root 'RepairKit-Console.ps1'
        $fixtures = Join-Path $PSScriptRoot '..\fixtures\fixes'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $console -Ticket 'E2E' -Scan None -Fix 'Test.One' -Yes -SkipRestorePoint -NoAdminCheck -FixesPath $fixtures -OutputRoot $out -ReportFolder $reports | Out-Null
        $LASTEXITCODE | Should -Be 0
        $sessionDir = (Get-ChildItem $out -Directory | Select-Object -First 1).FullName
        $session = Get-Content (Join-Path $sessionDir 'session.json') -Raw | ConvertFrom-Json
        $session.State | Should -Be 'Completed'
        @($session.Results)[0].Status | Should -Be 'Fixed'
        $html = Get-ChildItem $reports -Filter 'PC Service Report - *.html' | Select-Object -First 1
        $html | Should -Not -BeNullOrEmpty
        $text = Get-Content $html.FullName -Raw
        $text | Should -Match 'Test fix one'
        $text | Should -Match 'Service completed'
        $text | Should -Match 'Total labor'
        Test-Path (Join-Path $sessionDir 'actions.jsonl') | Should -BeTrue
    }

    It 'lists fixes without admin rights' {
        $console = Join-Path $script:root 'RepairKit-Console.ps1'
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $console -ListFixes -FixesPath (Join-Path $PSScriptRoot '..\fixtures\fixes')
        ($output -join "`n") | Should -Match 'Test.One'
    }
}
