<#
.SYNOPSIS
  Unified Windows Machine Bundle Flasher & Hardware Self-Test Tool
  for Quercetin //e 20K (Rev 1).

.DESCRIPTION
  Zero-Python standalone Windows tool (uses Release\flash_bundle.exe + native PowerShell/.NET):
    - Auto-detects the board's USB-C COM port (PowerShell 5.1 safe)
    - Probes the connected board's live SOM FPGA bitstream & ESP32 firmware (without resetting)
    - Discovers all Apple //e factory, custom, and Self-Test bundles (q2e_bundle_*.zip)
    - Verifies bundle CRC32 checksums and Apple //e ROM dumps (--dry-run)
    - Flashes any bundle over USB-C (SOM Flash or volatile --sram)
    - Runs & captures the unattended Self-Test log with PASS/FAIL + SOM verification
    - Deliberate volatile SRAM-only troubleshooting (CPU/SRAM signal gens, sram_test, cpu_min)

  Double-click Release\Q2e-Flasher.bat or run:
    powershell -NoProfile -ExecutionPolicy Bypass -File Release\Q2e-Flasher.ps1
#>
param(
    [string]$Port = "",
    [string]$Profile = "",
    [int]$Baud = 921600,
    [string]$RepoRawBase = "https://raw.githubusercontent.com/terenceang/Quercetin_20K_R1/main/Release",
    [switch]$SelfCheck
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.Net.Http
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
} catch {}

$ReleaseDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot     = Split-Path -Parent $ReleaseDir
$ManifestPath = Join-Path $ReleaseDir 'manifest.json'
$FlashPy      = Join-Path $RepoRoot 'Tools\flash_bundle.py'
$SelfTestDir = Join-Path $ReleaseDir 'SelfTest'
$SelfTestZip = Join-Path $SelfTestDir 'q2e_bundle_selftest.zip'
$CpuSgFs     = Join-Path $SelfTestDir 'selftest_cpu_sig_gen.fs'
$FullSgFs    = Join-Path $SelfTestDir 'selftest_sig_gen.fs'
$SramFs      = Join-Path $SelfTestDir 'sram_test.fs'
$CpuMinFs    = Join-Path $SelfTestDir 'cpu_min.fs'
$SramBaud    = 1000000

$ScopeTableCpu = @"

  SW_RESET steps the signal generator mode: 0 -> 1 -> 2 -> 3 -> 4 (live on HDMI)
    Mode 0 (default) : OFF - all outputs tri-stated Hi-Z for boot safety
    Mode 1           : Square waves (frequencies below)
    Mode 2           : Walking 1 across all 32 CPU lines (50 ms/line, 1.6 s cycle)
    Mode 3           : All driven lines HIGH (3.3 V)
    Mode 4           : All driven lines LOW  (0 V)

  Mode 1 Square-Wave Frequencies (Hz):
    A0 - A7  : 375k, 188k,  94k,  47k,  23k,  12k, 5.9k, 2.9k
    A8 - A15 : 338k, 169k,  84k,  42k,  21k,  11k, 5.3k, 2.6k
    D0 - D7  : 300k, 150k,  75k, 37.5k, 18.8k, 9.4k, 4.7k, 2.3k
    Control  : PHI2 1 MHz, RWB 500k, BE 250k, RESB 125k,
               RDY 62.5k, IRQB 31.3k, NMIB 15.6k, SYNC 7.8k
"@

$ScopeTableSram = @"
    U11 SRAM : A16 1.32k, SRAM_A12 659, CE# 330, OE# 165, WE# 82
"@

# --- Native .NET CRC32 (IEEE 802.3, matches Python zlib.crc32) ---
if (-not ([System.Management.Automation.PSTypeName]'Q2eCrc32').Type) {
    Add-Type -TypeDefinition @"
using System;
public static class Q2eCrc32 {
    private static readonly uint[] Table = MakeTable();
    private static uint[] MakeTable() {
        var t = new uint[256];
        for (uint i = 0; i < 256; i++) {
            uint c = i;
            for (int k = 0; k < 8; k++) c = ((c & 1) != 0) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
            t[i] = c;
        }
        return t;
    }
    public static uint Compute(byte[] data) {
        uint crc = 0xFFFFFFFFu;
        for (int i = 0; i < data.Length; i++) crc = Table[(crc ^ data[i]) & 0xFF] ^ (crc >> 8);
        return crc ^ 0xFFFFFFFFu;
    }
}
"@
}

function Get-Crc32Hex([byte[]]$Data) {
    return ([Q2eCrc32]::Compute($Data)).ToString("X8")
}

function Test-ReleaseManifest {
    $res = [PSCustomObject]@{
        Status   = "MISSING"
        Ok       = $true
        Bundles  = 0
        Tools    = 0
        Errors   = @()
        Color    = "DarkGray"
    }
    if (-not (Test-Path $ManifestPath)) { return $res }

    try {
        $m = Get-Content -Path $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        $res.Status = "INVALID JSON"
        $res.Ok     = $false
        $res.Color  = "Red"
        $res.Errors = @("Could not parse manifest.json: $_")
        return $res
    }

    $errs = New-Object System.Collections.Generic.List[string]
    $bList = @($m.bundles)
    $tList = @($m.tools)
    $res.Bundles = $bList.Count
    $res.Tools   = $tList.Count

    foreach ($entry in ($bList + $tList)) {
        $rel  = [string]$entry.file
        $full = Join-Path $ReleaseDir ($rel -replace '/', '\')
        if (-not (Test-Path $full)) {
            $errs.Add("MISSING: $rel")
            continue
        }
        $bytes = [System.IO.File]::ReadAllBytes($full)
        $crc   = Get-Crc32Hex $bytes
        if ($bytes.Length -ne [int64]$entry.size -or $crc -ne ([string]$entry.crc32).ToUpper()) {
            $errs.Add("MISMATCH: $rel (got CRC32 $crc, $($bytes.Length) B; want $($entry.crc32), $($entry.size) B)")
        }
    }

    $res.Errors = $errs.ToArray()
    if ($errs.Count -eq 0) {
        $res.Status = "OK ($($res.Bundles) bundles, $($res.Tools) tool)"
        $res.Ok     = $true
        $res.Color  = "Green"
    } else {
        $res.Status = "FAILED ($($errs.Count) error(s))"
        $res.Ok     = $false
        $res.Color  = "Red"
    }
    return $res
}

function Download-FileWithProgress([System.Net.Http.HttpClient]$Client, [string]$Url, [string]$DestPath, [int64]$ExpectedSize) {
    $resp = $Client.GetAsync($Url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
    if (-not $resp.IsSuccessStatusCode) {
        $code = [int]$resp.StatusCode
        $resp.Dispose()
        throw "HTTP $code downloading $Url"
    }
    $total = if ($resp.Content.Headers.ContentLength) { [int64]$resp.Content.Headers.ContentLength } else { $ExpectedSize }
    $inStream = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $parent = Split-Path -Parent $DestPath
    if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $outStream = [System.IO.File]::Create($DestPath)
    try {
        $buf = New-Object byte[] 65536
        [int64]$readTotal = 0
        $lastPct = -1
        while (($n = $inStream.Read($buf, 0, $buf.Length)) -gt 0) {
            $outStream.Write($buf, 0, $n)
            $readTotal += $n
            if ($total -gt 0) {
                $pct = [int][Math]::Floor(($readTotal * 100.0) / $total)
                if ($pct -ne $lastPct -and ($pct % 10 -eq 0 -or $pct -eq 100)) {
                    Write-Host -NoNewline ("`r    Progress: {0,3}% ({1:N2} / {2:N2} MB)   " -f $pct, ($readTotal / 1MB), ($total / 1MB)) -ForegroundColor DarkGray
                    $lastPct = $pct
                }
            }
        }
        Write-Host ""
    } finally {
        $outStream.Dispose()
        $inStream.Dispose()
        $resp.Dispose()
    }
}

function Update-FromGitHub([string]$RawBase) {
    $base = $RawBase.TrimEnd('/')
    $manifestUrl = "$base/manifest.json"
    Write-Host "`nChecking GitHub for updates..." -ForegroundColor Cyan
    Write-Host "  Source: $manifestUrl" -ForegroundColor DarkGray

    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(180)
    $client.DefaultRequestHeaders.Add("User-Agent", "Q2e-Flasher/1.0")
    $client.DefaultRequestHeaders.Add("Cache-Control", "no-cache")

    try {
        $resp = $client.GetAsync($manifestUrl).GetAwaiter().GetResult()
        if (-not $resp.IsSuccessStatusCode) {
            $code = [int]$resp.StatusCode
            Write-Host "[!] Could not fetch remote manifest.json (HTTP $code)." -ForegroundColor Yellow
            if ($code -eq 404) {
                Write-Host "    Release/manifest.json has not been pushed to GitHub main yet." -ForegroundColor DarkGray
            }
            return $false
        }
        $remoteText = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $resp.Dispose()
        $remote = $remoteText | ConvertFrom-Json
    } catch {
        Write-Host "[ERROR] Network error checking GitHub: $_" -ForegroundColor Red
        $client.Dispose()
        return $false
    }

    try {
        $items = @($remote.bundles) + @($remote.tools)
        $toUpdate = New-Object System.Collections.Generic.List[object]
        [int64]$totalBytes = 0

        Write-Host ("`nRemote manifest: {0} ({1} bundles, {2} tools)" -f $remote.generated_utc, @($remote.bundles).Count, @($remote.tools).Count) -ForegroundColor Cyan
        foreach ($entry in $items) {
            $rel = [string]$entry.file
            $full = Join-Path $ReleaseDir ($rel -replace '/', '\')
            $wantCrc = ([string]$entry.crc32).ToUpper()
            $wantSize = [int64]$entry.size
            $label = if ($entry.profile) { [string]$entry.profile } else { [string]$entry.name }

            $status = "NEW"
            if (Test-Path $full) {
                $localBytes = [System.IO.File]::ReadAllBytes($full)
                $localCrc = Get-Crc32Hex $localBytes
                if ($localBytes.Length -eq $wantSize -and $localCrc -eq $wantCrc) {
                    $status = "OK"
                } else {
                    $status = "UPDATE"
                }
            }

            if ($status -eq "OK") {
                Write-Host ("  [OK    ] {0,-16} CRC32 {1}  ({2:N2} MB)" -f $label, $wantCrc, ($wantSize / 1MB)) -ForegroundColor Green
            } else {
                Write-Host ("  [{0,-6}] {1,-16} CRC32 {2}  ({3:N2} MB)  {4}" -f $status, $label, $wantCrc, ($wantSize / 1MB), $rel) -ForegroundColor Yellow
                $toUpdate.Add($entry)
                $totalBytes += $wantSize
            }
        }

        if ($toUpdate.Count -eq 0) {
            Write-Host "`nAll bundles and tools are already up to date!" -ForegroundColor Green
            return $false
        }

        Write-Host ("`n{0} file(s) to download ({1:N2} MB total)." -f $toUpdate.Count, ($totalBytes / 1MB)) -ForegroundColor Yellow
        $ans = (Read-Host "Download and verify updates now? [Y/n]").Trim()
        if ($ans -eq 'n' -or $ans -eq 'N') {
            Write-Host "Update cancelled." -ForegroundColor Yellow
            return $false
        }

        $failed = 0
        for ($i = 0; $i -lt $toUpdate.Count; $i++) {
            $entry = $toUpdate[$i]
            $rel = [string]$entry.file
            $full = Join-Path $ReleaseDir ($rel -replace '/', '\')
            $tmp = "$full.tmp"
            $url = "$base/$rel"
            $wantCrc = ([string]$entry.crc32).ToUpper()
            $wantSize = [int64]$entry.size

            Write-Host ("`n[{0}/{1}] Downloading {2}..." -f ($i + 1), $toUpdate.Count, $rel) -ForegroundColor Cyan
            try {
                Download-FileWithProgress $client $url $tmp $wantSize
                $dlBytes = [System.IO.File]::ReadAllBytes($tmp)
                $dlCrc = Get-Crc32Hex $dlBytes
                if ($dlBytes.Length -ne $wantSize -or $dlCrc -ne $wantCrc) {
                    Remove-Item -Force -ErrorAction SilentlyContinue $tmp
                    Write-Host ("  [FAIL] CRC mismatch for {0} (got {1}, want {2}) - kept existing file." -f $rel, $dlCrc, $wantCrc) -ForegroundColor Red
                    $failed++
                    continue
                }
                Move-Item -Force $tmp $full
                Write-Host ("  [OK] Verified CRC32 {0} -> updated {1}" -f $dlCrc, $rel) -ForegroundColor Green
            } catch {
                Remove-Item -Force -ErrorAction SilentlyContinue $tmp
                Write-Host ("  [FAIL] Could not download {0}: {1}" -f $rel, $_) -ForegroundColor Red
                $failed++
            }
        }

        if ($failed -eq 0) {
            [System.IO.File]::WriteAllText($ManifestPath, $remoteText, (New-Object System.Text.UTF8Encoding($false)))
            Write-Host "`n[OK] All updates installed and Release\manifest.json updated!" -ForegroundColor Green
            return $true
        } else {
            Write-Host ("`n[!] Update finished with {0} failure(s); local manifest.json left unchanged." -f $failed) -ForegroundColor Yellow
            return $true
        }
    } finally {
        $client.Dispose()
    }
}

function Find-FlashBundleExe {
    $candidates = @(
        (Join-Path $ReleaseDir 'flash_bundle.exe'),
        (Join-Path $RepoRoot 'Release\flash_bundle.exe')
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { return $c }
    }
    return ""
}

function Find-PythonExe {
    $pioPy = Join-Path $env:USERPROFILE '.platformio\penv\Scripts\python.exe'
    if (Test-Path $pioPy) { return $pioPy }
    $cmd = Get-Command python -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $cmd3 = Get-Command python3 -ErrorAction SilentlyContinue
    if ($cmd3) { return $cmd3.Source }
    return ""
}

function Parse-GowinFs([string[]]$Lines, [string]$Label) {
    $dev = "?"
    $csumHex = ""
    $sb = New-Object System.Text.StringBuilder
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if ($t.StartsWith("//Device:")) {
            $dev = $t.Substring(9).Trim()
        } elseif ($t.StartsWith("//CheckSum:")) {
            $csumHex = $t.Substring(11).Trim()
        } elseif ($t.Length -gt 0 -and -not $t.StartsWith("//")) {
            [void]$sb.Append($t)
        }
    }
    if ($dev -ne "GW2A-18") { throw "$Label is for $dev, not Rev 1 GW2A-18" }
    if (-not $csumHex) { throw "$Label is missing //CheckSum header" }
    $bits = $sb.ToString()
    if ($bits.Length -eq 0 -or ($bits.Length % 8) -ne 0) { throw "$Label has invalid bitstream length" }
    $byteLen = $bits.Length / 8
    $bytes = New-Object byte[] $byteLen
    for ($i = 0; $i -lt $byteLen; $i++) {
        $b = 0
        $off = $i * 8
        for ($k = 0; $k -lt 8; $k++) {
            $ch = $bits[$off + $k]
            if ($ch -eq '1') { $b = ($b -shl 1) -bor 1 }
            elseif ($ch -eq '0') { $b = ($b -shl 1) }
            else { throw "$Label contains non-binary character in bitstream" }
        }
        $bytes[$i] = [byte]$b
    }
    $csum = [Convert]::ToInt32($csumHex.Replace("0x", "").Replace("0X", ""), 16)
    return @{ Data = $bytes; Checksum = $csum; ChecksumHex = $csum.ToString("X4") }
}

function Get-SerialPorts {
    $byPort = @{}
    try {
        $wmi = Get-CimInstance Win32_PnPEntity -Filter "Name LIKE '%(COM%)'" -ErrorAction SilentlyContinue
        foreach ($item in $wmi) {
            if ($item.Name -match '\((COM\d+)\)') {
                $byPort[$Matches[1]] = $item.Name
            }
        }
    } catch {}
    try {
        foreach ($p in [System.IO.Ports.SerialPort]::GetPortNames()) {
            if ($p -and -not $byPort.ContainsKey($p)) {
                $byPort[$p] = $p
            }
        }
    } catch {}
    $ports = foreach ($k in ($byPort.Keys | Sort-Object { if ($_ -match '^COM(\d+)$') { [int]$Matches[1] } else { 999999 } }, { $_ })) {
        [PSCustomObject]@{ Port = $k; Description = $byPort[$k] }
    }
    return $ports
}

function Auto-PickPort {
    $ports = @(Get-SerialPorts)
    if ($ports.Count -eq 0) { return "" }
    $ch = $ports | Where-Object { $_.Description -match 'CH340|USB-SERIAL|CP210|FTDI|USB Serial' } | Select-Object -First 1
    if ($ch) { return $ch.Port }
    return $ports[0].Port
}

function Select-SerialPort([string]$Current) {
    $ports = @(Get-SerialPorts)
    Write-Host "`nConnected serial ports:" -ForegroundColor Cyan
    if ($ports.Count -eq 0) {
        Write-Host "  (none detected - plug in USB-C and try again)" -ForegroundColor Yellow
        return $Current
    }
    for ($i = 0; $i -lt $ports.Count; $i++) {
        $mark = if ($ports[$i].Port -eq $Current) { "  <-- current" } else { "" }
        Write-Host ("  [{0}] {1,-6} {2}{3}" -f ($i + 1), $ports[$i].Port, $ports[$i].Description, $mark)
    }
    Write-Host "  [0] Back (keep current)"
    $sel = (Read-Host "Select port number (0 or Enter to go back)").Trim()
    if (-not $sel -or $sel -eq "0") { return $Current }
    $idx = 0
    if ([int]::TryParse($sel, [ref]$idx) -and $idx -ge 1 -and $idx -le $ports.Count) {
        return $ports[$idx - 1].Port
    }
    if ($sel.ToUpper().StartsWith("COM")) { return $sel.ToUpper() }
    Write-Host "Invalid selection." -ForegroundColor Yellow
    return $Current
}

function Open-CleanSerial([string]$ComPort, [int]$Rate = 115200, [int]$TimeoutMs = 300) {
    $sp = New-Object System.IO.Ports.SerialPort
    $sp.PortName = $ComPort
    $sp.BaudRate = $Rate
    $sp.ReadTimeout = $TimeoutMs
    $sp.WriteTimeout = 30000
    $sp.DtrEnable = $false
    $sp.RtsEnable = $false
    $sp.Open()
    return $sp
}

function Test-SelftestSpiFrame([byte[]]$Bytes) {
    if (-not $Bytes -or $Bytes.Length -lt 32) { return $false }
    if ($Bytes[0] -ne 0x51) { return $false }           # 'Q' magic from selftest_link.v
    if (($Bytes[2] -band 0x80) -eq 0) { return $false } # status bit 7 always 1
    $x = 0xA5 -bxor $Bytes[1] -bxor $Bytes[2] -bxor $Bytes[3] -bxor $Bytes[4]
    for ($i = 6; $i -le 13; $i++) { $x = $x -bxor $Bytes[$i] }
    if ($Bytes[5] -ne $x) { return $false }
    for ($i = 14; $i -lt 32; $i++) {
        if ($Bytes[$i] -ne (($Bytes[1] + $i) -band 0xFF)) { return $false }
    }
    return $true
}

function Probe-BoardState([string]$ComPort) {
    $res = [PSCustomObject]@{
        SomText = "(no COM port)"
        FwText  = "-"
        Color   = "DarkGray"
        Hint    = ""
    }
    if (-not $ComPort) { return $res }

    $sp = $null
    try {
        $sp = Open-CleanSerial $ComPort 115200 250
        $sp.DiscardInBuffer()
        $sp.Write("`r`n")
        Start-Sleep -Milliseconds 120
        $sp.DiscardInBuffer()
        $sp.Write("status`r`n")
        Start-Sleep -Milliseconds 320
        $out = $sp.ReadExisting()

        if ($out -match 'FPGA image:\s*(q2e_developer|q2e)\s*\(firmware\s+([^\)]+)\)') {
            $res.SomText = "Apple //e ($($Matches[1])) [OK]"
            $res.FwText  = $Matches[2].Trim()
            $res.Color   = "Green"
            return $res
        }
        if ($out -match 'FPGA image:\s*selftest\s*\(firmware\s+([^,\)]+)') {
            $res.SomText = "selftest.fs [OK]"
            $res.FwText  = $Matches[1].Trim()
            $res.Color   = "Green"
            $res.Hint    = "Self-Test active (run [7] for log, or flash an Apple //e bundle over USB-C [4])."
            return $res
        }
        if ($out -match 'FPGA image:\s*not_selftest\s*\(firmware\s+([^,\)]+).*?FPGA_DONE=(\d)') {
            $res.FwText = $Matches[1].Trim()
            $done = [int]$Matches[2]
            $res.Color  = "Red"
            if ($done -eq 0) {
                $res.SomText = "NOT CONFIGURED (FPGA_DONE=0)"
                $res.Hint    = "SOM FPGA is blank or unseated. Check SOM/JP1 1-2 or flash a bundle via [4]."
            } else {
                $res.SomText = "NOT selftest.fs (wrong bitstream!)"
                $res.Hint    = "ESP32 has Self-Test FW, but SOM does NOT have selftest.fs! Flash via [4]."
            }
            return $res
        }
        if ($out -match 'FPGA image:\s*unknown.*?\(firmware\s+([^\)]+)\)') {
            $fw = $Matches[1].Trim()
            $res.FwText = $fw
            if ($fw -eq "selftest") {
                $res.SomText = "unverified (older selftest FW - run [7] to check)"
                $res.Color   = "Yellow"
                $res.Hint    = "Run [7] to verify SOM selftest.fs, or [6] to update Self-Test / [4] for Apple //e."
                return $res
            }
            $sp.DiscardInBuffer()
            $sp.Write("frame`r`n")
            Start-Sleep -Milliseconds 350
            $fout = $sp.ReadExisting()
            $hexBytes = New-Object System.Collections.Generic.List[byte]
            foreach ($line in ($fout -split "`r?`n")) {
                if ($line -match 'RX_FRAME:\s*(.+)$') {
                    foreach ($tok in ($Matches[1].Trim() -split '\s+')) {
                        if ($tok -match '^[0-9A-Fa-f]{2}$') {
                            $hexBytes.Add([Convert]::ToByte($tok, 16))
                        }
                    }
                }
            }
            if (Test-SelftestSpiFrame ($hexBytes.ToArray())) {
                $res.SomText = "selftest.fs (FW MISMATCH!)"
                $res.Color   = "Yellow"
                $res.Hint    = "SOM has selftest.fs while ESP32 has Apple //e FW ($fw). Flash a matching bundle via [4]."
            } else {
                $res.SomText = "unknown / unconfigured"
                $res.Color   = "Yellow"
            }
            return $res
        }

        $res.SomText = "no response (blank, busy, or non-Q2e port)"
        $res.FwText  = "unknown"
        $res.Color   = "DarkGray"
        return $res
    } catch {
        $res.SomText = "port busy / unavailable"
        $res.FwText  = "-"
        $res.Color   = "DarkGray"
        return $res
    } finally {
        if ($sp -and $sp.IsOpen) { $sp.Close() }
    }
}

function Get-AvailableBundles {
    $dirs = @(
        @{ Path = (Join-Path $ReleaseDir 'Bundles');   Tag = 'factory' },
        @{ Path = (Join-Path $ReleaseDir 'SelfTest');  Tag = 'selftest' },
        @{ Path = (Join-Path $RepoRoot 'build\Bundles'); Tag = 'custom' }
    )
    $list = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($d in $dirs) {
        if (-not (Test-Path $d.Path)) { continue }
        $files = @(Get-ChildItem -Path $d.Path -Filter 'q2e_bundle_*.zip' -File | Sort-Object Name)
        foreach ($f in $files) {
            if ($seen.ContainsKey($f.FullName)) { continue }
            $seen[$f.FullName] = $true
            $prof = $f.BaseName -replace '^q2e_bundle_', ''
            $desc = ""
            $romCount = 0
            $tag = $d.Tag
            try {
                $zip = [System.IO.Compression.ZipFile]::OpenRead($f.FullName)
                try {
                    $me = $zip.GetEntry("manifest.json")
                    if ($me) {
                        $sr = New-Object System.IO.StreamReader($me.Open())
                        $m = $sr.ReadToEnd() | ConvertFrom-Json
                        $sr.Close()
                        if ($m.profile) { $prof = [string]$m.profile }
                        if ($m.description) { $desc = [string]$m.description }
                        if ($m.roms) { $romCount = @($m.roms).Count }
                        if ($m.custom) { $tag = 'custom' }
                    }
                } finally {
                    $zip.Dispose()
                }
            } catch {}
            $list.Add([PSCustomObject]@{
                Profile     = $prof
                Tag         = $tag
                FileName    = $f.Name
                FullPath    = $f.FullName
                RomCount    = $romCount
                Description = $desc
            })
        }
    }
    return $list.ToArray()
}

function Select-Bundle($Bundles, $Current) {
    $Bundles = @($Bundles)
    Write-Host "`nAvailable Machine & Self-Test Bundles:" -ForegroundColor Cyan
    if ($Bundles.Count -eq 0) {
        Write-Host "  (no q2e_bundle_*.zip found in Release\Bundles or Release\SelfTest)" -ForegroundColor Yellow
        return $Current
    }
    for ($i = 0; $i -lt $Bundles.Count; $i++) {
        $b = $Bundles[$i]
        $mark = if ($Current -and $b.FullPath -eq $Current.FullPath) { " <-- selected" } else { "" }
        $roms = if ($b.RomCount -gt 0) { "$($b.RomCount) ROMs" } else { "0 ROMs" }
        Write-Host ("  [{0}] {1,-12} [{2,-8}] ({3,-7}) {4}{5}" -f ($i + 1), $b.Profile, $b.Tag, $roms, $b.FileName, $mark)
        if ($b.Description) {
            Write-Host ("      {0}" -f $b.Description) -ForegroundColor DarkGray
        }
    }
    Write-Host "  [0] Back (keep current)"
    $sel = (Read-Host "Select bundle number or profile name (0 or Enter to go back)").Trim()
    if (-not $sel -or $sel -eq "0") { return $Current }
    $idx = 0
    if ([int]::TryParse($sel, [ref]$idx) -and $idx -ge 1 -and $idx -le $Bundles.Count) {
        return $Bundles[$idx - 1]
    }
    $byName = $Bundles | Where-Object { $_.Profile -ieq $sel } | Select-Object -First 1
    if ($byName) { return $byName }
    Write-Host "Invalid selection." -ForegroundColor Yellow
    return $Current
}

function Invoke-FlashBundle([string]$StaticExe, [string]$PyExe, [string[]]$ExtraArgs) {
    $script:LastFlashOk = $false
    $prevUnbuf = $env:PYTHONUNBUFFERED
    $env:PYTHONUNBUFFERED = "1"
    try {
        if ($StaticExe -and (Test-Path $StaticExe)) {
            Write-Host ("`nStarting flash_bundle.exe {0}" -f ($ExtraArgs -join ' ')) -ForegroundColor Cyan
            Write-Host "  Please wait (unpacking static flasher)..." -ForegroundColor DarkGray
            & $StaticExe @ExtraArgs
            $script:LastFlashOk = ($LASTEXITCODE -eq 0)
            return
        }
        if (-not $PyExe) {
            Write-Host "`n[!] Neither flash_bundle.exe nor Python was detected on this PC." -ForegroundColor Yellow
            Write-Host "    Place flash_bundle.exe in Release\, install Python, or use the browser WebFlasher (USB-C) / Web UI (Wi-Fi)." -ForegroundColor Cyan
            return
        }
        if (-not (Test-Path $FlashPy)) {
            Write-Host "[ERROR] Missing $FlashPy" -ForegroundColor Red
            return
        }
        Write-Host ("`nStarting {0} Tools\flash_bundle.py {1}" -f (Split-Path -Leaf $PyExe), ($ExtraArgs -join ' ')) -ForegroundColor Cyan
        & $PyExe -u $FlashPy @ExtraArgs
        $script:LastFlashOk = ($LASTEXITCODE -eq 0)
    } finally {
        $env:PYTHONUNBUFFERED = $prevUnbuf
    }
}

function Pause-Menu {
    Write-Host ""
    [void](Read-Host "Press Enter to return to menu")
}

function Select-Baud([int]$Current) {
    Write-Host "`nESP32 USB-C upload baud rate (current: $Current):" -ForegroundColor Cyan
    Write-Host "  [1] 921600  (default - fastest)"
    Write-Host "  [2] 460800  (fallback if cable/hub drops out)"
    Write-Host "  [3] 115200  (slowest - maximum compatibility)"
    Write-Host "  [0] Back (keep $Current)"
    $sel = (Read-Host "Select option (0 or Enter to go back)").Trim()
    switch ($sel) {
        "1" { return 921600 }
        "2" { return 460800 }
        "3" { return 115200 }
        default { return $Current }
    }
}

function Capture-SelfTestLog([string]$ComPort) {
    if (-not $ComPort) { Write-Host "[!] No COM port selected. Use option [1]." -ForegroundColor Yellow; return }
    Write-Host "`nResetting ESP32 on $ComPort and capturing self-test log (up to 40 s)..." -ForegroundColor Cyan
    Write-Host "Tip: Ensure no other serial monitor is holding $ComPort.`n"
    $sp = New-Object System.IO.Ports.SerialPort
    $sp.PortName = $ComPort
    $sp.BaudRate = 115200
    $sp.ReadTimeout = 200
    $sp.DtrEnable = $false
    $sp.RtsEnable = $true
    try {
        $sp.Open()
        Start-Sleep -Milliseconds 150
        $sp.RtsEnable = $false
    } catch {
        Write-Host "[ERROR] Could not open ${ComPort}: $_" -ForegroundColor Red
        return
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $done = $false
    try {
        while ($sw.Elapsed.TotalSeconds -lt 40) {
            try {
                $line = $sp.ReadLine().TrimEnd("`r")
                Write-Host $line
                $lines.Add($line)
                if ($line -match 'SELF-TEST (COMPLETE|PASSED|FAILED):') {
                    Start-Sleep -Milliseconds 600
                    while ($sp.BytesToRead -gt 0) {
                        $tail = $sp.ReadExisting()
                        Write-Host -NoNewline $tail
                        foreach ($tl in ($tail -split "`n")) { $lines.Add($tl.TrimEnd("`r")) }
                    }
                    $done = $true
                    break
                }
            } catch [System.TimeoutException] {
                # keep waiting
            }
        }
    } finally {
        $sp.Close()
    }

    Write-Host ("`n" + ("-" * 78))
    Write-Host "PARSED SELF-TEST HIGHLIGHTS:" -ForegroundColor Cyan
    Write-Host ("-" * 78)
    $found = 0
    $spiPass = $false
    $spiFailNoFrames = $false
    $fpgaDoneLow = $false
    $sawApple2Boot = $false
    foreach ($ln in $lines) {
        if ($ln -match '^\s{1,4}([A-Za-z0-9_ ()/-]+?)\s+\[(PASS|FAIL|SKIP|INFO)\]\s+(.*)$') {
            $name = $Matches[1].Trim()
            $st   = $Matches[2]
            $det  = $Matches[3].Trim()
            $color = switch ($st) { 'PASS' { 'Green' } 'FAIL' { 'Red' } 'SKIP' { 'Yellow' } default { 'White' } }
            Write-Host ("  {0,-16} [{1,-4}]  {2}" -f $name, $st, $det) -ForegroundColor $color
            if ($name -eq 'SPI Link' -and $st -eq 'PASS') { $spiPass = $true }
            if ($name -eq 'SPI Link' -and $st -eq 'FAIL' -and $det -match 'no frames') {
                $spiFailNoFrames = $true
                if ($det -match 'FPGA_DONE 0') { $fpgaDoneLow = $true }
            }
            $found++
        } elseif ($ln -match 'SELF-TEST (COMPLETE|PASSED|FAILED):') {
            $c = if ($ln -match '0 FAIL') { 'Green' } else { 'Red' }
            Write-Host "`n  >>> $($ln.Trim()) <<<" -ForegroundColor $c
        } elseif ($ln -match 'Starting Apple //e Console Keyboard bridge|FPGA image: q2e') {
            $sawApple2Boot = $true
        }
    }
    if ($spiPass) {
        Write-Host "  [SOM CHECK] Tang Primer 20K SOM has selftest.fs loaded and responding." -ForegroundColor Green
    } elseif ($spiFailNoFrames -and $fpgaDoneLow) {
        Write-Host "  [SOM CHECK] SOM FPGA is NOT configured (FPGA_DONE=0). Check SOM seating or flash via [4]." -ForegroundColor Red
    } elseif ($spiFailNoFrames) {
        Write-Host "  [SOM CHECK] SOM does NOT have selftest.fs flashed (wrong FPGA bitstream on SOM!)." -ForegroundColor Red
        Write-Host "              Use option [6] to flash Self-Test Bundle over USB-C." -ForegroundColor Yellow
    } elseif ($found -eq 0) {
        Write-Host "  No self-test result rows were seen." -ForegroundColor Yellow
        if ($sawApple2Boot) {
            Write-Host "  [SOM CHECK] Board is running Apple //e firmware/bitstream, NOT Self-Test." -ForegroundColor Yellow
            Write-Host "              Use option [6] to flash Self-Test Bundle over USB-C." -ForegroundColor Yellow
        } elseif (-not $done) {
            Write-Host "  Board may be running Apple //e firmware instead of Self-Test."
            Write-Host "  Use option [6] to flash Self-Test Bundle over USB-C."
        }
    }
    Write-Host ("-" * 78)
}

function Stream-FpgaSram([string]$ComPort, [string]$FsPath, [int]$Rate = 1000000) {
    if (-not (Test-Path $FsPath)) { throw "Missing bitstream: $FsPath" }
    Write-Host "Parsing $(Split-Path -Leaf $FsPath)..."
    $parsed  = Parse-GowinFs (Get-Content -Path $FsPath) $FsPath
    $data    = $parsed.Data
    $crcHex  = Get-Crc32Hex $data
    $csumHex = $parsed.ChecksumHex

    $sp = Open-CleanSerial $ComPort 115200 500
    try {
        $ok = $false
        for ($attempt = 1; $attempt -le 5; $attempt++) {
            $sp.BaudRate = 115200
            $sp.DiscardInBuffer()
            $sp.Write("`r`n")
            Start-Sleep -Milliseconds 400
            $sp.DiscardInBuffer()
            $cmd = "FPGA_SRAM $($data.Length) $crcHex $csumHex $Rate`n"
            $sp.Write($cmd)

            $ready = $false
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while ($sw.Elapsed.TotalSeconds -lt 8) {
                try {
                    $l = $sp.ReadLine().Trim()
                    if ($l -match 'fpga_|FPGA_|load:') { Write-Host "  $l" }
                    if ($l.StartsWith("FPGA_SRAM READY")) { $ready = $true; break }
                    if ($l.StartsWith("FPGA_SRAM FAIL")) { break }
                } catch [System.TimeoutException] {}
            }
            if (-not $ready) {
                Write-Host "  attempt ${attempt}: waiting for FPGA_SRAM READY timed out, retrying..." -ForegroundColor Yellow
                Start-Sleep -Seconds 1
                continue
            }

            Start-Sleep -Milliseconds 100
            $sp.BaudRate = $Rate
            Write-Host ("  [2/3] Uploading {0:N0} bytes at {1} baud..." -f $data.Length, $Rate) -ForegroundColor Cyan
            $t0 = [System.Diagnostics.Stopwatch]::StartNew()
            $sp.Write($data, 0, $data.Length)
            $sp.BaseStream.Flush()
            Write-Host ("  sent {0:N0} bytes in {1:N1} s at {2} baud" -f $data.Length, $t0.Elapsed.TotalSeconds, $Rate)
            Write-Host "  [3/3] Programming FPGA SRAM over JTAG (please wait)..." -ForegroundColor Cyan
            Start-Sleep -Milliseconds 50
            $sp.BaudRate = 115200

            $res = ""
            $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
            while ($sw2.Elapsed.TotalSeconds -lt 60) {
                try {
                    $l = $sp.ReadLine().Trim()
                    if ($l -match 'fpga_|FPGA_|load:') { Write-Host "  $l" }
                    if ($l.StartsWith("FPGA_SRAM ")) { $res = $l; break }
                } catch [System.TimeoutException] {}
            }
            if ($res.StartsWith("FPGA_SRAM OK")) { $ok = $true; break }
            if (-not $res.StartsWith("FPGA_SRAM FAIL transfer")) { break }
            Write-Host "  transfer garbled, retrying..." -ForegroundColor Yellow
        }
        return $ok
    } finally {
        $sp.Close()
    }
}

function Load-DeliberateSigGen([string]$ComPort, [bool]$FullWithSram) {
    if (-not $ComPort) { Write-Host "[!] No COM port selected. Use option [1]." -ForegroundColor Yellow; return }
    $fs = if ($FullWithSram) { $FullSgFs } else { $CpuSgFs }
    $label = if ($FullWithSram) { "Full Socket + SRAM Signal Gen (selftest_sig_gen)" } else { "CPU-Only Signal Gen (selftest_cpu_sig_gen)" }
    $token = if ($FullWithSram) { "BOTH EMPTY" } else { "EMPTY" }

    Write-Host "`n--- [DELIBERATE SRAM] $label ---" -ForegroundColor Yellow
    Write-Host "Loads to FPGA SRAM ONLY (volatile - power cycle restores flash)."
    Write-Host "Boots in Mode 0 (OFF / Hi-Z); press SW_RESET once to enter Mode 1 (Square Waves)."
    Write-Host "`n*** HARDWARE SAFETY CHECK ***" -ForegroundColor Red
    if ($FullWithSram) {
        Write-Host "  BOTH U12 (65C02 CPU) AND U11 (SRAM) MUST BE EMPTY!" -ForegroundColor Red
    } else {
        Write-Host "  U12 (W65C02S CPU socket) MUST BE EMPTY! (U11 SRAM fitted is OK.)" -ForegroundColor Red
    }
    $confirm = Read-Host "`nType $token to confirm"
    if ($confirm.Trim() -ne $token) {
        Write-Host "Aborted - safety confirmation not entered." -ForegroundColor Yellow
        return
    }
    if (Stream-FpgaSram $ComPort $fs $SramBaud) {
        Write-Host "`n[OK] $label is ACTIVE in FPGA SRAM (Mode 0 = OFF / Hi-Z)." -ForegroundColor Green
        Write-Host $ScopeTableCpu
        if ($FullWithSram) { Write-Host $ScopeTableSram }
    } else {
        Write-Host "[ERROR] FPGA SRAM load failed. Check JP1 is on 1-2." -ForegroundColor Red
    }
}

function Load-DeliberateDiag([string]$ComPort, [string]$Mode) {
    if (-not $ComPort) { Write-Host "[!] No COM port selected. Use option [1]." -ForegroundColor Yellow; return }
    $fs = if ($Mode -eq "SRAM") { $SramFs } else { $CpuMinFs }
    $desc = if ($Mode -eq "SRAM") { "Standalone U11 SRAM Test (sram_test.fs)" } else { "Minimal 65C02 Liveness Check (cpu_min.fs)" }
    Write-Host "`n--- [DELIBERATE SRAM] $desc ---" -ForegroundColor Yellow
    Write-Host "Requires normal Apple //e firmware running on ESP32. Volatile SRAM load only."
    $confirm = Read-Host "Type $Mode to load $(Split-Path -Leaf $fs) to FPGA SRAM"
    if ($confirm.Trim() -ne $Mode) { Write-Host "Aborted." -ForegroundColor Yellow; return }

    if (Stream-FpgaSram $ComPort $fs $SramBaud) {
        Write-Host "[OK] $(Split-Path -Leaf $fs) loaded to FPGA SRAM." -ForegroundColor Green
        $sp = Open-CleanSerial $ComPort 115200 400
        try {
            Start-Sleep -Seconds 1
            $sp.DiscardInBuffer()
            $sp.Write("frame`r`n")
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            Write-Host "`nRaw diagnostic SPI frame (`frame` command):" -ForegroundColor Cyan
            while ($sw.Elapsed.TotalSeconds -lt 3) {
                try {
                    $l = $sp.ReadLine().Trim()
                    if ($l -match 'RX_FRAME:') { Write-Host "  $l" }
                } catch [System.TimeoutException] {}
            }
        } finally {
            $sp.Close()
        }
    } else {
        Write-Host "[ERROR] FPGA SRAM load failed." -ForegroundColor Red
    }
}

function Show-TroubleshootingMenu([string]$ComPort) {
    while ($true) {
        Write-Host ""
        Write-Host ("=" * 78) -ForegroundColor DarkYellow
        Write-Host "  DELIBERATE SRAM TROUBLESHOOTING & SIGNAL GENERATORS (VOLATILE ONLY)" -ForegroundColor DarkYellow
        Write-Host ("=" * 78) -ForegroundColor DarkYellow
        Write-Host ("  COM Port : {0}   |   JP1 : 1-2   |   Power cycle restores flash" -f ($(if ($ComPort) { $ComPort } else { "(none)" })))
        Write-Host ("-" * 78)
        Write-Host "  [1] SRAM-Load CPU-Only Signal Gen (selftest_cpu_sig_gen)  [U11 OK, U12 EMPTY]"
        Write-Host "  [2] SRAM-Load Full Socket+SRAM Gen (selftest_sig_gen)     [U12 & U11 EMPTY]"
        Write-Host "  [3] SRAM-Load Standalone U11 SRAM Test (sram_test.fs)     [Normal FW, U11]"
        Write-Host "  [4] SRAM-Load 65C02 Liveness Check (cpu_min.fs)           [Normal FW, U12]"
        Write-Host "  [5] Show Scope Frequency Table & Help"
        Write-Host "  [0] Back to Main Menu"
        Write-Host ("-" * 78)
        Write-Host "  WARNING: Power OFF before inserting/removing U12 (CPU) or SOM." -ForegroundColor Yellow
        Write-Host "  Guide: Documents\Guides\TROUBLESHOOTING.md" -ForegroundColor DarkGray

        $sub = (Read-Host "Choose an option (0 to go back)").Trim().ToUpper()
        switch ($sub) {
            "1" { Load-DeliberateSigGen $ComPort $false; Pause-Menu }
            "2" { Load-DeliberateSigGen $ComPort $true; Pause-Menu }
            "3" { Load-DeliberateDiag $ComPort "SRAM"; Pause-Menu }
            "4" { Load-DeliberateDiag $ComPort "CPU"; Pause-Menu }
            "5" { Write-Host ($ScopeTableCpu + $ScopeTableSram); Pause-Menu }
            "0" { return }
            ""  { return }
            "Q" { return }
            default { Write-Host "Unknown option." -ForegroundColor Yellow }
        }
    }
}

# --- Self-Check mode (non-interactive syntax, exe, manifest & bundle integrity test) ---
if ($SelfCheck) {
    $bundles = @(Get-AvailableBundles)
    if ($bundles.Count -eq 0) { throw "No bundles discovered in Release\Bundles or Release\SelfTest" }
    $mCheck = Test-ReleaseManifest
    if (-not $mCheck.Ok) {
        foreach ($e in $mCheck.Errors) { Write-Host "  [FAIL] $e" -ForegroundColor Red }
        throw "Release\manifest.json verification failed ($($mCheck.Errors.Count) error(s))"
    }
    $exe = Find-FlashBundleExe
    $engine = if ($exe) { "STATIC EXE ($(Split-Path -Leaf $exe))" } else { "PYTHON fallback" }
    $names = ($bundles | ForEach-Object { $_.Profile }) -join ', '
    Write-Host ("SELF-CHECK OK: engine={0}, manifest={1}, found {2} bundle(s): {3}" -f $engine, $mCheck.Status, $bundles.Count, $names) -ForegroundColor Green
    exit 0
}

# --- Interactive Main Menu ---
Write-Host "`nStarting Quercetin //e 20K Flasher..." -ForegroundColor Cyan
$StaticExe = Find-FlashBundleExe
$PyExe = if ($StaticExe) { "" } else { Find-PythonExe }
if (-not $Port) {
    Write-Host -NoNewline "  [1/4] Scanning COM ports... " -ForegroundColor DarkGray
    $Port = Auto-PickPort
    Write-Host ($(if ($Port) { $Port } else { "(none)" })) -ForegroundColor Gray
}
Write-Host -NoNewline "  [2/4] Scanning bundles... " -ForegroundColor DarkGray
$Bundles = @(Get-AvailableBundles)
Write-Host "$($Bundles.Count) found" -ForegroundColor Gray
Write-Host -NoNewline "  [3/4] Checking Release\manifest.json CRCs... " -ForegroundColor DarkGray
$ManifestState = Test-ReleaseManifest
Write-Host $ManifestState.Status -ForegroundColor $ManifestState.Color
if (-not $ManifestState.Ok) {
    foreach ($e in $ManifestState.Errors) {
        Write-Host "        [!] $e" -ForegroundColor Red
    }
}
$Selected = $null
if ($Profile) {
    $Selected = $Bundles | Where-Object { $_.Profile -ieq $Profile } | Select-Object -First 1
}
if (-not $Selected -and $Bundles.Count -gt 0) {
    $Selected = ($Bundles | Where-Object { $_.Profile -eq 'core' } | Select-Object -First 1)
    if (-not $Selected) { $Selected = $Bundles[0] }
}
if ($Port) {
    Write-Host -NoNewline "  [4/4] Probing board on $Port... " -ForegroundColor DarkGray
}
$BoardState = Probe-BoardState $Port
if ($Port) {
    Write-Host "$($BoardState.SomText) | FW: $($BoardState.FwText)" -ForegroundColor $BoardState.Color
}

while ($true) {
    Write-Host ""
    Write-Host ("=" * 78) -ForegroundColor Cyan
    Write-Host "  QUERCETIN //e 20K (REV 1) - UNIFIED FLASHER & SELF-TEST TOOL (WINDOWS)" -ForegroundColor Cyan
    Write-Host ("=" * 78) -ForegroundColor Cyan
    $selText = if ($Selected) { "$($Selected.Profile) ($($Selected.FileName))" } else { "(none)" }
    $cliStat = if ($StaticExe) { "STATIC EXE" } elseif ($PyExe -and (Test-Path $FlashPy)) { "PYTHON" } else { "NOT FOUND" }
    Write-Host ("  COM Port : {0,-6} |   Baud : {1}   |   JP1 : 1-2   |   Engine : [{2}]" -f ($(if ($Port) { $Port } else { "(none)" }), $Baud, $cliStat))
    Write-Host ("  Bundle   : {0}  [{1} available]" -f $selText, $Bundles.Count) -ForegroundColor White
    Write-Host ("  Manifest : {0}" -f $ManifestState.Status) -ForegroundColor $ManifestState.Color
    if (-not $ManifestState.Ok) {
        foreach ($e in $ManifestState.Errors) {
            Write-Host ("  [!] {0}" -f $e) -ForegroundColor Red
        }
    }
    Write-Host ("  SOM FPGA : {0}   |   ESP32 FW : {1}" -f $BoardState.SomText, $BoardState.FwText) -ForegroundColor $BoardState.Color
    if ($BoardState.Hint) {
        Write-Host ("  -> {0}" -f $BoardState.Hint) -ForegroundColor Yellow
    }
    Write-Host ("-" * 78)
    Write-Host "  [1] Detect / Select COM Port (and refresh live board status)"
    Write-Host "  [2] Select Bundle / Profile  (Apple //e profiles + Self-Test)"
    Write-Host "  [3] Verify Selected Bundle & ROM Dumps (--dry-run, no flashing)"
    Write-Host "  [4] Flash Selected Bundle over USB-C (SOM Flash + ESP32 + ROMs)"
    Write-Host "  [5] Load Selected Bundle FPGA to Volatile SRAM (--sram, USB-C)"
    Write-Host "  --- Hardware Self-Test ---" -ForegroundColor DarkYellow
    Write-Host "  [6] Flash Self-Test Bundle over USB-C (q2e_bundle_selftest.zip)"
    Write-Host "  [7] Run & Capture Self-Test Log (Reset Board -> PASS/FAIL Summary)"
    Write-Host ("-" * 78)
    Write-Host "  [8] Deliberate SRAM Troubleshooting & Signal Generators  -->" -ForegroundColor DarkYellow
    Write-Host "  [9] Change USB-C Upload Baud Rate (current: $Baud)"
    Write-Host "  [U] Check & Update Bundles from GitHub"
    Write-Host "  [0] Exit"
    Write-Host ("-" * 78)
    Write-Host "  WARNING: Power OFF before inserting/removing U12 (CPU) or SOM. JP1 must be 1-2." -ForegroundColor Yellow

    $choice = (Read-Host "Choose an option").Trim().ToUpper()
    switch ($choice) {
        "1" {
            $Port = Select-SerialPort $Port
            if ($Port) { Write-Host "Probing board on $Port..." -ForegroundColor DarkGray }
            $BoardState = Probe-BoardState $Port
        }
        "2" {
            Write-Host "Scanning bundles..." -ForegroundColor DarkGray
            $Bundles = @(Get-AvailableBundles)
            $Selected = Select-Bundle $Bundles $Selected
        }
        "3" {
            if (-not $Selected) { Write-Host "[!] No bundle selected. Use [2]." -ForegroundColor Yellow; Pause-Menu; break }
            Invoke-FlashBundle $StaticExe $PyExe @('--bundle', $Selected.FullPath, '--dry-run')
            Pause-Menu
        }
        "4" {
            if (-not $Selected) { Write-Host "[!] No bundle selected. Use [2]." -ForegroundColor Yellow; Pause-Menu; break }
            if (-not $Port) { Write-Host "[!] No COM port selected. Use [1]." -ForegroundColor Yellow; Pause-Menu; break }
            Invoke-FlashBundle $StaticExe $PyExe @('--bundle', $Selected.FullPath, '--port', $Port, '--baud', "$Baud")
            if ($script:LastFlashOk) {
                if ($Selected.Profile -eq 'selftest') {
                    $ans = Read-Host "Capture self-test log now? [Y/n]"
                    if ($ans -ne 'n' -and $ans -ne 'N') { Capture-SelfTestLog $Port }
                } else {
                    Write-Host "Waiting for board to finish booting..." -ForegroundColor DarkGray
                    Start-Sleep -Seconds 2
                }
            }
            Write-Host "Checking live board status on $Port..." -ForegroundColor DarkGray
            $BoardState = Probe-BoardState $Port
            Pause-Menu
        }
        "5" {
            if (-not $Selected) { Write-Host "[!] No bundle selected. Use [2]." -ForegroundColor Yellow; Pause-Menu; break }
            if (-not $Port) { Write-Host "[!] No COM port selected. Use [1]." -ForegroundColor Yellow; Pause-Menu; break }
            Invoke-FlashBundle $StaticExe $PyExe @('--bundle', $Selected.FullPath, '--port', $Port, '--baud', "$Baud", '--sram')
            Write-Host "Checking live board status on $Port..." -ForegroundColor DarkGray
            $BoardState = Probe-BoardState $Port
            Pause-Menu
        }
        "6" {
            if (-not $Port) { Write-Host "[!] No COM port selected. Use [1]." -ForegroundColor Yellow; Pause-Menu; break }
            if (-not (Test-Path $SelfTestZip)) { Write-Host "[ERROR] Missing $SelfTestZip" -ForegroundColor Red; Pause-Menu; break }
            Invoke-FlashBundle $StaticExe $PyExe @('--bundle', $SelfTestZip, '--port', $Port, '--baud', "$Baud")
            if ($script:LastFlashOk) {
                $ans = Read-Host "Capture self-test log now? [Y/n]"
                if ($ans -ne 'n' -and $ans -ne 'N') { Capture-SelfTestLog $Port }
            }
            Write-Host "Checking live board status on $Port..." -ForegroundColor DarkGray
            $BoardState = Probe-BoardState $Port
            Pause-Menu
        }
        "7" {
            Capture-SelfTestLog $Port
            Write-Host "Checking live board status on $Port..." -ForegroundColor DarkGray
            $BoardState = Probe-BoardState $Port
            Pause-Menu
        }
        "8" { Show-TroubleshootingMenu $Port }
        "9" { $Baud = Select-Baud $Baud }
        "U" {
            if (Update-FromGitHub $RepoRawBase) {
                $StaticExe = Find-FlashBundleExe
                $PyExe = if ($StaticExe) { "" } else { Find-PythonExe }
                $Bundles = @(Get-AvailableBundles)
                $ManifestState = Test-ReleaseManifest
                if ($Selected) {
                    $refreshed = $Bundles | Where-Object { $_.Profile -eq $Selected.Profile } | Select-Object -First 1
                    if ($refreshed) { $Selected = $refreshed }
                }
            }
            Pause-Menu
        }
        "0" { Write-Host "Bye."; exit 0 }
        "Q" { Write-Host "Bye."; exit 0 }
        default { Write-Host "Unknown option." -ForegroundColor Yellow }
    }
}
