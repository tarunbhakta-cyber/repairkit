@{
    Id = 'Test.Confirm'
    Title = 'Test confirm fix'
    Summary = 'Set harmless test values, one step needing confirmation.'
    Area = 'Test'
    Risk = 'Low'
    Detect = { param($Ctx)
        $p = Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Confirm' -ErrorAction SilentlyContinue
        $v = $null
        if ($p -and $p.PSObject.Properties['Gentle']) { $v = $p.Gentle }
        @{ Applies = ($v -ne 1); Why = "Gentle is '$v'." }
    }
    Steps = @(
        @{ Name = 'Confirmed step'; Confirm = $true; Run = { param($Ctx)
            New-Item -Path 'HKCU:\Software\RepairKitTest\Confirm' -Force | Out-Null
            Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Confirm' -Name 'Strong' -Value 1 -Type DWord
        } },
        @{ Name = 'Plain step'; Run = { param($Ctx)
            New-Item -Path 'HKCU:\Software\RepairKitTest\Confirm' -Force | Out-Null
            Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Confirm' -Name 'Gentle' -Value 1 -Type DWord
        } }
    )
    Verify = { param($Ctx)
        $p = Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Confirm' -ErrorAction SilentlyContinue
        $v = $null
        if ($p -and $p.PSObject.Properties['Gentle']) { $v = $p.Gentle }
        @{ Passed = ($v -eq 1); Detail = "Gentle is '$v'." }
    }
}
