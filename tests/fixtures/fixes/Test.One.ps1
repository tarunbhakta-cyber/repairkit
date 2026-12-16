@{
    Id = 'Test.One'
    Title = 'Test fix one'
    Summary = 'Set a harmless test value.'
    Area = 'Test'
    Risk = 'Low'
    Triggers = @('^test-trigger$')
    Detect = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Fixture' -ErrorAction SilentlyContinue | ForEach-Object { if ($_.PSObject.Properties['Value']) { $_.Value } })
        @{ Applies = ($v -ne 1); Why = "Value is '$v'." }
    }
    Snapshot = { param($Ctx) @(@{ Type = 'Registry'; Path = 'HKCU:\Software\RepairKitTest\Fixture'; Value = 'Value' }) }
    Steps = @(
        @{ Name = 'Set test value'; Run = { param($Ctx)
            New-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Force | Out-Null
            Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Fixture' -Name 'Value' -Value 1 -Type DWord
        } }
    )
    Verify = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Fixture' -ErrorAction SilentlyContinue | ForEach-Object { if ($_.PSObject.Properties['Value']) { $_.Value } })
        @{ Passed = ($v -eq 1); Detail = "Value is '$v'." }
    }
}
