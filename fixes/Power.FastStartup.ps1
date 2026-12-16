@{
    Id = 'Power.FastStartup'
    Title = 'Turn off Fast Startup'
    Summary = 'Changed shutdown to a full, clean shutdown to stop incomplete shutdowns.'
    Area = 'Slow PC / startup / disk'
    Risk = 'Low'
    MaxMinutes = 1
    Triggers = @('^kp41-shutdown-hang$')
    Detect = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
        if ($v -eq 1) { @{ Applies = $true; Why = 'Fast Startup is turned on.' } }
        else { @{ Applies = $false; Why = 'Fast Startup is already off.' } }
    }
    Snapshot = { param($Ctx)
        @(@{ Type = 'Registry'; Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'; Value = 'HiberbootEnabled' })
    }
    Steps = @(
        @{ Name = 'Disable Fast Startup'; Run = { param($Ctx)
            Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -Value 0 -Type DWord -ErrorAction Stop
        } }
    )
    Verify = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
        @{ Passed = ($v -eq 0); Detail = "HiberbootEnabled is $v." }
    }
}
