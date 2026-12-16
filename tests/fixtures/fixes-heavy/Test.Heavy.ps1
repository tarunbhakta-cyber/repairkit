@{
    Id = 'Test.Heavy'
    Title = 'Test heavy fix'
    Summary = 'Set a harmless test value.'
    Area = 'Test'
    Risk = 'Low'
    Triggers = @('^test-heavy-trigger$')
    DiskHeavy = $true
    Detect = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Heavy' -ErrorAction SilentlyContinue | ForEach-Object { if ($_.PSObject.Properties['Value']) { $_.Value } })
        @{ Applies = ($v -ne 1); Why = "Value is '$v'." }
    }
    Snapshot = { param($Ctx) @(@{ Type = 'Registry'; Path = 'HKCU:\Software\RepairKitTest\Heavy'; Value = 'Value' }) }
    Steps = @(
        @{ Name = 'Set test value'; Run = { param($Ctx)
            New-Item -Path 'HKCU:\Software\RepairKitTest\Heavy' -Force | Out-Null
            Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Heavy' -Name 'Value' -Value 1 -Type DWord
        } }
    )
    Verify = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Heavy' -ErrorAction SilentlyContinue | ForEach-Object { if ($_.PSObject.Properties['Value']) { $_.Value } })
        @{ Passed = ($v -eq 1); Detail = "Value is '$v'." }
    }
}
