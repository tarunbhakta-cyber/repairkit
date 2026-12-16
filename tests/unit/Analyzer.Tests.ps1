Describe 'Analyzer findings.json' {
    It 'emits finding keys and flags for the fix engine' {
        $out = Join-Path $TestDrive 'report.md'
        $analyzer = Join-Path $PSScriptRoot '..\..\engine\Analyze-RepairDiagnostics.ps1'
        $res = & $analyzer -Path (Join-Path $PSScriptRoot '..\fixtures\pkg-shutdown-hang') -OutputPath $out -PassThru 6>$null
        $res.FindingsPath | Should -Be (Join-Path $TestDrive 'report.findings.json')
        $f = Get-Content -LiteralPath $res.FindingsPath -Raw | ConvertFrom-Json
        @($f.findings | ForEach-Object { $_.Key }) | Should -Contain 'kp41-shutdown-hang'
        @($f.flags.BackupNow).Count | Should -Be 0
        $f.confidence | Should -Not -BeNullOrEmpty
    }
}
