# Headless serial console for the Q2e MCU (CH340C on Port 1 USB-C, 115200 8N1).
# Usage:
#   powershell -File Tools\serial_monitor.ps1                # attach to the first COM port
#   powershell -File Tools\serial_monitor.ps1 -Port COM7     # specific port
#   powershell -File Tools\serial_monitor.ps1 -Reset         # pulse RTS on attach (replays boot)
param(
    [string]$Port = "",
    [int]$Baud = 115200,
    [switch]$Reset,
    [int]$DurationSec = 0   # if > 0, exit after this many seconds
)

$names = @(if ($Port) { $Port } else { [System.IO.Ports.SerialPort]::GetPortNames() })
if ($names.Count -eq 0) { Write-Output "NO_SERIAL_PORTS"; exit 1 }
$name = [string]$names[0]
Write-Output "=== ports found: $($names -join ', ') ==="

$sp = New-Object System.IO.Ports.SerialPort($name, $Baud, 'None', 8, 'One')
$sp.ReadTimeout = 500
$sp.NewLine = "`n"
try { $sp.Open() } catch { Write-Output "OPEN_FAILED ${name}: $_"; exit 1 }

# Idle state: both handshake lines deasserted (pins high) - matches the
# CH340C auto-reset circuit's no-action state.
$sp.DtrEnable = $false
$sp.RtsEnable = $false
Start-Sleep -Milliseconds 100

if ($Reset) {
    # RTS asserted (low) with DTR deasserted holds EN low (chip in reset) and
    # leaves BOOT/IO0 high -> normal flash boot on release. Replays the log.
    $sp.RtsEnable = $true
    Start-Sleep -Milliseconds 120
    $sp.RtsEnable = $false
    Write-Output "=== reset pulsed, boot log follows ==="
}

Write-Output "=== attached to $name @ $Baud ==="
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($true) {
    if ($DurationSec -gt 0 -and $sw.Elapsed.TotalSeconds -ge $DurationSec) {
        Write-Output "=== duration reached, detaching ==="
        break
    }
    try {
        $line = $sp.ReadLine()
        if ($line.Trim()) {
            "{0,8:N1}s | {1}" -f $sw.Elapsed.TotalSeconds, $line.TrimEnd("`r")
        }
    } catch [TimeoutException] {} catch {}
}
