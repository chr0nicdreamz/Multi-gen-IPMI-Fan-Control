# Multi-Gen IPMI Fan Control Menu

An interactive, double-click Windows PowerShell utility for managing server chassis fan speeds, monitoring live inlet/CPU temperatures, and toggling Dell third-party PCIe cooling ramps over IPMI-over-LAN.

## Features
- **Double-Click Execution:** Includes `Start_Fan_Control.bat` to bypass Windows PowerShell execution policy restrictions and auto-elevate cleanly.
- **First-Time Setup Wizard:** Automatically detects a bundled `bin\ipmitool.exe` or prompts for your installation folder, BMC IP, and credentials. Saves passwords encrypted locally using Windows DPAPI (`ipmi_config.json`).
- **Auto Hardware Detection:** Identifies Dell PowerEdge (11G–14G iDRAC6/7/8/9), Supermicro (X9/X10/X11/X12), and HPE ProLiant platforms.
- **Live Telemetry Header:** Displays real-time Inlet/Ambient and CPU temperatures (°C/°F) alongside live fan tachometer RPMs.
- **Dell 3rd-Party PCIe Ramp Toggle:** Easily disable or re-enable the aggressive cooling curve triggered by aftermarket PCIe cards.

## Setup & Usage
1. Download or clone this repository.
2. Place `ipmitool.exe` (and any required `.dll` files) into a `bin\` subfolder next to `Fan_Control.ps1` (or keep it in `C:\ipmitool`).
3. Ensure **IPMI over LAN** is enabled in your server's BMC / iDRAC / IPMI network settings.
4. Double-click **`Start_Fan_Control.bat`** and follow the first-time setup prompts.

## Disclaimer
Manual fan overrides bypass factory thermal algorithms. Monitor your CPU, HBA, and drive temperatures closely when setting low static fan speeds. Provided as-is under the MIT License.