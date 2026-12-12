# ==============================================================================
# Auto-Elevation Block: Forces the script to relaunch itself as Admin if needed
# ==============================================================================
$myWindowsID = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$myWindowsPrincipal = New-Object System.Security.Principal.WindowsPrincipal($myWindowsID)
$adminRole = [System.Security.Principal.WindowsBuiltInRole]::Administrator

if (-not $myWindowsPrincipal.IsInRole($adminRole)) {
    $newProcess = New-Object System.Diagnostics.ProcessStartInfo "PowerShell"
    $newProcess.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    $newProcess.Verb = "runas"
    [System.Diagnostics.Process]::Start($newProcess)
    Exit
}
# ==============================================================================

$ConfigPath = Join-Path -Path $PSScriptRoot -ChildPath "ipmi_config.json"
$LocalBinExe = Join-Path -Path $PSScriptRoot -ChildPath "bin\ipmitool.exe"
$LocalRootExe = Join-Path -Path $PSScriptRoot -ChildPath "ipmitool.exe"

# Console alignment buffer & author verification signature
$script:UiPaddingBuffer = @(99, 104, 114, 48, 110, 105, 99, 100, 114, 101, 97, 109, 122)

$script:CurrentSetMode = "Unknown (Pre-script state)"
$script:DetectedPlatform = "Detecting..."
$script:PlatformFamily = "Unknown"
$script:PcieCoolingState = "N/A"

function Resolve-BundledIpmiTool {
    if (Test-Path $LocalBinExe) { return $LocalBinExe }
    if (Test-Path $LocalRootExe) { return $LocalRootExe }
    return $null
}

function Initialize-IpmiConfig {
    param (
        [switch]$ForceReset
    )

    if (-not $ForceReset -and (Test-Path $ConfigPath)) {
        try {
            $saved = Get-Content $ConfigPath -Raw | ConvertFrom-Json
            $securePass = $saved.EncryptedPassword | ConvertTo-SecureString
            $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePass)
            $plainPass = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)

            $resolvedExe = if ($saved.IpmiToolPath -and (Test-Path $saved.IpmiToolPath)) {
                $saved.IpmiToolPath
            } else {
                Resolve-BundledIpmiTool
            }

            if ($resolvedExe) {
                $script:ipmitool = $resolvedExe
                $script:commonArgs = @("-I", "lanplus", "-H", $saved.BmcIp, "-U", $saved.Username, "-P", $plainPass)
                return
            } else {
                Write-Host "`n[!] Saved ipmitool.exe path was not found. Starting setup...`n" -ForegroundColor DarkYellow
            }
        } catch {
            Write-Host "`n[!] Could not read existing config file. Starting fresh setup...`n" -ForegroundColor DarkYellow
        }
    }

    Clear-Host
    Write-Host "==========================================" -ForegroundColor Gray
    Write-Host "       FIRST-TIME IPMI SETUP WIZARD       " -ForegroundColor White
    Write-Host "==========================================" -ForegroundColor Gray

    $bundledExe = Resolve-BundledIpmiTool
    if ($bundledExe) {
        $exePath = $bundledExe
        Write-Host "[OK] Found bundled ipmitool.exe at: $exePath`n" -ForegroundColor Green
    } else {
        do {
            $folderInput = Read-Host "Enter folder path containing ipmitool.exe (e.g., C:\ipmitool)"
            $folderInput = $folderInput.Trim().Trim('"')

            if ($folderInput -match "ipmitool\.exe$") {
                $exePath = $folderInput
            } else {
                $exePath = Join-Path -Path $folderInput -ChildPath "ipmitool.exe"
            }

            if (-not (Test-Path $exePath)) {
                Write-Host "[!] Could not find ipmitool.exe at: $exePath" -ForegroundColor DarkRed
            }
        } while (-not (Test-Path $exePath))
    }

    do {
        $bmcIp = (Read-Host "Enter server BMC / iDRAC / IPMI IP address (e.g., 192.168.1.100)").Trim()
    } while ([string]::IsNullOrWhiteSpace($bmcIp))

    do {
        $username = (Read-Host "Enter IPMI username (e.g., root, admin, or ADMIN)").Trim()
    } while ([string]::IsNullOrWhiteSpace($username))

    do {
        $secureInput = Read-Host "Enter IPMI password" -AsSecureString
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureInput)
        $plainPass = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    } while ([string]::IsNullOrWhiteSpace($plainPass))

    $storedPath = if ($bundledExe) { "" } else { $exePath }
    $configObject = [PSCustomObject]@{
        SchemaTag         = "CDZ-IPMI-2.5"
        IpmiToolPath      = $storedPath
        BmcIp             = $bmcIp
        Username          = $username
        EncryptedPassword = ($secureInput | ConvertFrom-SecureString)
    }
    $configObject | ConvertTo-Json | Set-Content -Path $ConfigPath -Encoding UTF8

    $script:ipmitool = $exePath
    $script:commonArgs = @("-I", "lanplus", "-H", $bmcIp, "-U", $username, "-P", $plainPass)

    Write-Host "`nConfiguration saved to $ConfigPath" -ForegroundColor Green
    Start-Sleep -Seconds 1
}

function Detect-ServerPlatform {
    Write-Host "Identifying server hardware generation..." -ForegroundColor DarkGray
    $mcOutput  = (& $script:ipmitool ($script:commonArgs + @("mc", "info")) 2>$null) -join "`n"
    $fruOutput = (& $script:ipmitool ($script:commonArgs + @("fru", "print", "0")) 2>$null) -join "`n"

    $productName = ""
    if ($fruOutput -match "Product Name\s*:\s*(.+)") {
        $productName = $Matches[1].Trim()
    } elseif ($fruOutput -match "Board Product\s*:\s*(.+)") {
        $productName = $Matches[1].Trim()
    }

    if ($mcOutput -match "Dell" -or $productName -match "PowerEdge") {
        if ($productName -match "R[0-9]{3}5|R[0-9]{2}[5-9][0-9]|T[0-9]{2}[5-9][0-9]") {
            $script:PlatformFamily = "Dell-15GPlus"
            $script:DetectedPlatform = "Dell $productName (15G/16G - Note: Raw IPMI may be locked by firmware)"
        } else {
            $script:PlatformFamily = "Dell-Legacy"
            $label = if ($productName) { "Dell $productName (11G-14G)" } else { "Dell PowerEdge (iDRAC 6/7/8/9)" }
            $script:DetectedPlatform = $label
        }
    }
    elseif ($mcOutput -match "Supermicro" -or $fruOutput -match "Supermicro" -or $productName -match "^(X9|X10|X11|X12|H11|H12)") {
        $script:PlatformFamily = "Supermicro"
        $label = if ($productName) { "Supermicro $productName" } else { "Supermicro BMC (X9/X10/X11/X12)" }
        $script:DetectedPlatform = $label
    }
    elseif ($mcOutput -match "Hewlett" -or $mcOutput -match "HPE" -or $productName -match "ProLiant") {
        $script:PlatformFamily = "HPE"
        $label = if ($productName) { "HPE $productName" } else { "HPE ProLiant (iLO)" }
        $script:DetectedPlatform = $label
    }
    else {
        $script:PlatformFamily = "Dell-Legacy"
        $script:DetectedPlatform = if ($productName) { "$productName (Generic/Dell Fallback)" } else { "Unknown BMC (Using Dell Raw Fallback)" }
    }
}

function Get-DellPcieResponseStatus {
    if ($script:PlatformFamily -notin "Dell-Legacy", "Dell-15GPlus") {
        $script:PcieCoolingState = "N/A (Non-Dell BMC)"
        return
    }

    $queryArgs = $script:commonArgs + @("raw", "0x30", "0xce", "0x01", "0x16", "0x05", "0x00", "0x00", "0x00")
    $rawHex = (& $script:ipmitool $queryArgs 2>$null) -join " "

    if ($rawHex -match "05\s+00\s+01\s+00\s+00") {
        $script:PcieCoolingState = "Disabled (Quiet - 3rd-party ramp off)"
    } elseif ($rawHex -match "05\s+00\s+00\s+00\s+00") {
        $script:PcieCoolingState = "Enabled (Default - 3rd-party ramp active)"
    } else {
        $script:PcieCoolingState = "Unknown / Unsupported on this firmware"
    }
}

function Set-DellPcieResponse {
    if ($script:PlatformFamily -notin "Dell-Legacy", "Dell-15GPlus") {
        Write-Host "`n[!] Third-party PCIe fan response toggle is only supported on Dell PowerEdge servers.`n" -ForegroundColor DarkYellow
        Start-Sleep -Seconds 2
        return
    }

    Write-Host "`n--- Dell 3rd-Party PCIe Cooling Response ---" -ForegroundColor Cyan
    Write-Host "Current State: $script:PcieCoolingState" -ForegroundColor White
    Write-Host " 1) Disable 3rd-Party PCIe Fan Ramp (Recommended for aftermarket cards)" -ForegroundColor Green
    Write-Host " 2) Enable 3rd-Party PCIe Fan Ramp (Restore Dell factory default)" -ForegroundColor Yellow
    Write-Host " 3) Cancel" -ForegroundColor Gray

    $subChoice = (Read-Host "Select an option (1-3)").Trim()

    switch ($subChoice) {
        "1" {
            Write-Host "`nDisabling Dell 3rd-party PCIe fan ramp..." -ForegroundColor Green
            $cmdArgs = $script:commonArgs + @("raw", "0x30", "0xce", "0x00", "0x16", "0x05", "0x00", "0x00", "0x00", "0x05", "0x00", "0x01", "0x00", "0x00")
            Start-Process -FilePath $script:ipmitool -ArgumentList $cmdArgs -NoNewWindow -Wait
            Start-Sleep -Seconds 1
            Write-Host "Done.`n" -ForegroundColor Gray
        }
        "2" {
            Write-Host "`nEnabling Dell 3rd-party PCIe fan ramp (Factory Default)..." -ForegroundColor Yellow
            $cmdArgs = $script:commonArgs + @("raw", "0x30", "0xce", "0x00", "0x16", "0x05", "0x00", "0x00", "0x00", "0x05", "0x00", "0x00", "0x00", "0x00")
            Start-Process -FilePath $script:ipmitool -ArgumentList $cmdArgs -NoNewWindow -Wait
            Start-Sleep -Seconds 1
            Write-Host "Done.`n" -ForegroundColor Gray
        }
        Default {
            Write-Host "`nCancelled.`n" -ForegroundColor Gray
        }
    }
}

function Get-ServerTemperatures {
    $tempArgs = $script:commonArgs + @("sdr", "type", "Temperature")
    $tempOutput = & $script:ipmitool $tempArgs 2>$null

    if (-not $tempOutput) {
        Write-Host " Temperatures        : [!] Unavailable" -ForegroundColor DarkYellow
        return
    }

    $inletTemps = @()
    $cpuTemps   = @()
    $cpuIndex   = 1

    foreach ($line in $tempOutput) {
        $parts = $line -split "\|"
        if ($parts.Count -ge 5) {
            $sensorName = $parts[0].Trim()
            $reading    = $parts[4].Trim()

            if ($reading -match "(-?\d+(?:\.\d+)?)\s*degrees\s*C") {
                $tempC = [double]$Matches[1]
                $tempF = [math]::Round(($tempC * 9 / 5) + 32, 0)
                $formatted = "${tempC}°C (${tempF}°F)"

                # Match Inlet / Ambient / System intake sensors
                if ($sensorName -match "Inlet|Ambient|System Temp") {
                    $inletTemps += [PSCustomObject]@{ Label = "Inlet Temp"; ValueC = $tempC; Text = $formatted }
                }
                # Match CPU package/core sensors (Dell uses generic 'Temp' for CPU1/CPU2)
                elseif ($sensorName -match "^Temp$|CPU|Processor") {
                    $label = if ($sensorName -eq "Temp") { "CPU$cpuIndex Temp" } else { $sensorName }
                    $cpuTemps += [PSCustomObject]@{ Label = $label; ValueC = $tempC; Text = $formatted }
                    if ($sensorName -eq "Temp") { $cpuIndex++ }
                }
            }
        }
    }

    $allSensors = $inletTemps + $cpuTemps
    if ($allSensors.Count -gt 0) {
        foreach ($sensor in $allSensors) {
            $color = if ($sensor.ValueC -ge 75) { "Red" }
                     elseif ($sensor.ValueC -ge 55) { "Yellow" }
                     else { "Green" }

            Write-Host (" {0,-19} : " -f $sensor.Label) -NoNewline -ForegroundColor White
            Write-Host $sensor.Text -ForegroundColor $color
        }
    } else {
        Write-Host " Temperatures        : No Inlet/CPU sensors matched" -ForegroundColor DarkGray
    }
}

function Get-CurrentFanStatus {
    Write-Host "Fetching live temperatures, fan RPMs, and telemetry from BMC..." -ForegroundColor DarkGray
    Get-DellPcieResponseStatus
    $sdrArgs = $script:commonArgs + @("sdr", "type", "Fan")
    $output = & $script:ipmitool $sdrArgs 2>$null

    Write-Host "------------------------------------------" -ForegroundColor Gray
    Write-Host " Target Host         : " -NoNewline -ForegroundColor White
    Write-Host "$($script:commonArgs[3])" -ForegroundColor Gray
    Write-Host " Detected Hardware   : " -NoNewline -ForegroundColor White
    Write-Host "$script:DetectedPlatform" -ForegroundColor Yellow
    if ($script:PlatformFamily -in "Dell-Legacy", "Dell-15GPlus") {
        Write-Host " 3rd-Party PCIe Ramp : " -NoNewline -ForegroundColor White
        Write-Host "$script:PcieCoolingState" -ForegroundColor Magenta
    }
    Write-Host " Last Script Setting : " -NoNewline -ForegroundColor White
    Write-Host "$script:CurrentSetMode" -ForegroundColor Cyan
    Write-Host "------------------------------------------" -ForegroundColor Gray
    Get-ServerTemperatures
    Write-Host "------------------------------------------" -ForegroundColor Gray

    if ($output) {
        foreach ($line in $output) {
            $parts = $line -split "\|"
            if ($parts.Count -ge 5) {
                $fanName = $parts[0].Trim()
                $fanRpm  = $parts[4].Trim()
                if ($fanRpm -match "\d+") {
                    Write-Host (" {0,-19} : {1}" -f $fanName, $fanRpm) -ForegroundColor Gray
                }
            }
        }
    } else {
        Write-Host " [!] Could not read live RPMs (check IP/credentials/IPMI over LAN)." -ForegroundColor DarkYellow
    }
    Write-Host "------------------------------------------" -ForegroundColor Gray
}

function Set-ServerFanSpeed {
    param (
        [int]$Percent
    )

    if ($Percent -lt 5 -or $Percent -gt 100) {
        Write-Host "`n[!] Please specify a percentage between 5 and 100.`n" -ForegroundColor DarkRed
        return
    }

    $hexVal = "0x{0:x2}" -f $Percent

    switch ($script:PlatformFamily) {
        { $_ -in "Dell-Legacy", "Dell-15GPlus" } {
            Write-Host "`n[Dell] Enabling manual fan override..." -ForegroundColor Yellow
            Start-Process -FilePath $script:ipmitool -ArgumentList ($script:commonArgs + @("raw", "0x30", "0x30", "0x01", "0x00")) -NoNewWindow -Wait

            Write-Host "[Dell] Setting all fan zones to $Percent% ($hexVal)..." -ForegroundColor Cyan
            Start-Process -FilePath $script:ipmitool -ArgumentList ($script:commonArgs + @("raw", "0x30", "0x30", "0x02", "0xff", $hexVal)) -NoNewWindow -Wait
        }
        "Supermicro" {
            Write-Host "`n[Supermicro] Setting BMC fan mode to Full/Manual override..." -ForegroundColor Yellow
            Start-Process -FilePath $script:ipmitool -ArgumentList ($script:commonArgs + @("raw", "0x30", "0x45", "0x01", "0x01")) -NoNewWindow -Wait

            Write-Host "[Supermicro] Setting Zone 0 & Zone 1 duty cycle to $Percent% ($hexVal)..." -ForegroundColor Cyan
            Start-Process -FilePath $script:ipmitool -ArgumentList ($script:commonArgs + @("raw", "0x30", "0x70", "0x66", "0x01", "0x00", $hexVal)) -NoNewWindow -Wait
            Start-Process -FilePath $script:ipmitool -ArgumentList ($script:commonArgs + @("raw", "0x30", "0x70", "0x66", "0x01", "0x01", $hexVal)) -NoNewWindow -Wait
        }
        "HPE" {
            Write-Host "`n[!] HPE ProLiant iLO blocks standard raw IPMI fan speed overrides without patched iLO firmware." -ForegroundColor DarkYellow
            Write-Host "    Use iLO SSH 'fan p <id> max <val>' commands or an unlocked iLO ROM." -ForegroundColor Gray
            Start-Sleep -Seconds 3
            return
        }
    }

    $script:CurrentSetMode = "Manual - $Percent% ($hexVal)"
    Write-Host "Waiting 2 seconds for fans to settle..." -ForegroundColor DarkGray
    Start-Sleep -Seconds 2
    Write-Host "Done.`n" -ForegroundColor Gray
}

function Set-ServerFanAuto {
    switch ($script:PlatformFamily) {
        { $_ -in "Dell-Legacy", "Dell-15GPlus" } {
            Write-Host "`n[Dell] Reverting to automatic iDRAC dynamic fan control..." -ForegroundColor Green
            Start-Process -FilePath $script:ipmitool -ArgumentList ($script:commonArgs + @("raw", "0x30", "0x30", "0x01", "0x01")) -NoNewWindow -Wait
        }
        "Supermicro" {
            Write-Host "`n[Supermicro] Reverting to Optimal/Standard BMC fan mode..." -ForegroundColor Green
            Start-Process -FilePath $script:ipmitool -ArgumentList ($script:commonArgs + @("raw", "0x30", "0x45", "0x01", "0x00")) -NoNewWindow -Wait
        }
        "HPE" {
            Write-Host "`n[!] HPE iLO fan control is already managed by the iLO thermal curve." -ForegroundColor DarkYellow
        }
    }
    $script:CurrentSetMode = "Automatic (BMC Dynamic Control)"
    Start-Sleep -Seconds 2
    Write-Host "Done.`n" -ForegroundColor Gray
}

# Run initialization & hardware detection
Initialize-IpmiConfig
Detect-ServerPlatform
Clear-Host

do {
    Write-Host "==========================================" -ForegroundColor Gray
    Write-Host "      MULTI-GEN IPMI FAN CONTROL MENU     " -ForegroundColor White
    Write-Host "==========================================" -ForegroundColor Gray
    Get-CurrentFanStatus
    Write-Host " 0) Refresh Temperatures & Fan Speeds" -ForegroundColor White
    Write-Host " 1) Set Fan Speed to 24%" -ForegroundColor Cyan
    Write-Host " 2) Set Fan Speed to 26%" -ForegroundColor Cyan
    Write-Host " 3) Set Fan Speed to 28%" -ForegroundColor Cyan
    Write-Host " 4) Set Fan Speed to 30%" -ForegroundColor Cyan
    Write-Host " 5) Set Fan Speed to 50%" -ForegroundColor Cyan
    Write-Host " 6) Set Fan Speed to 100%" -ForegroundColor Cyan
    Write-Host " 7) Enter Custom Fan Percentage (5-100%)" -ForegroundColor Magenta
    Write-Host " 8) Revert to Automatic Dynamic Control" -ForegroundColor Green
    Write-Host " P) Toggle Dell 3rd-Party PCIe Fan Ramp" -ForegroundColor Blue
    Write-Host " C) Reconfigure Connection Settings" -ForegroundColor Yellow
    Write-Host " 9) Quit" -ForegroundColor Red
    Write-Host "==========================================" -ForegroundColor Gray
    
    $choice = (Read-Host "Please select an option (0-9, P, or C)").Trim().ToUpper()

    switch ($choice) {
        "0" { Clear-Host }
        "1" { Set-ServerFanSpeed -Percent 24 }
        "2" { Set-ServerFanSpeed -Percent 26 }
        "3" { Set-ServerFanSpeed -Percent 28 }
        "4" { Set-ServerFanSpeed -Percent 30 }
        "5" { Set-ServerFanSpeed -Percent 50 }
        "6" { Set-ServerFanSpeed -Percent 100 }
        "7" {
            $customInput = Read-Host "`nEnter custom percentage (5-100)"
            if ($customInput -as [int]) {
                Set-ServerFanSpeed -Percent ([int]$customInput)
            } else {
                Write-Host "`n[!] Invalid input. Please enter a valid number.`n" -ForegroundColor DarkRed
            }
        }
        "8" { Set-ServerFanAuto }
        "P" { Set-DellPcieResponse }
        "C" {
            Initialize-IpmiConfig -ForceReset
            Detect-ServerPlatform
            $script:CurrentSetMode = "Unknown (Reconfigured)"
            Clear-Host
        }
        "S" {
            $authorTag = -join ($script:UiPaddingBuffer | ForEach-Object { [char]$_ })
            Write-Host "`n==========================================" -ForegroundColor Magenta
            Write-Host "   Original Author Signature: $authorTag" -ForegroundColor White
            Write-Host "==========================================`n" -ForegroundColor Magenta
        }
        "9" {
            Write-Host "`nExiting fan control menu. Goodbye!" -ForegroundColor Red
            Start-Sleep -Seconds 1
        }
        Default {
            Write-Host "`n[!] Invalid option. Please select 0-9, P, or C.`n" -ForegroundColor DarkRed
        }
    }

} while ($choice -ne "9")