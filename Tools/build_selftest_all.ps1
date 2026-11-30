# Tools/build_selftest_all.ps1 - Prebuild all Rev 1 self-test FPGA bitstreams, ESP32 firmware, and bundle
# Outputs to Release/SelfTest/:
#   - q2e_bundle_selftest.zip   (unified flash bundle for selftest — same method as Apple //e profiles)
#   - selftest.fs               (full unattended self-test including SRAM U11 & 65C02)
#   - selftest_esp32_merged.bin (merged ESP32-S3 self-test firmware with 0xF000 ota_data_initial.bin)
#   - selftest_esp32_app.bin    (application-only binary for HTTP OTA)
#   - selftest_cpu_sig_gen.fs   (SRAM-only CPU signal gen; safe with U11 SRAM fitted, U12 empty)
#   - selftest_sig_gen.fs       (SRAM-only full U12 + U11 signal gen; ONLY with U12 and U11 both empty)
#   - cpu_min.fs                (SRAM-only 65C02 liveness check)
#   - sram_test.fs              (SRAM-only standalone U11 SRAM tester)
param(
    [switch]$SkipFpga,
    [switch]$SkipFirmware
)
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$rtlBuild = Join-Path $repoRoot 'Code\RTL\tools\build.ps1'
$pnrDir   = Join-Path $repoRoot 'Code\RTL\impl\pnr'
$fwDir    = Join-Path $repoRoot 'Code\Firmware'
$outDir   = Join-Path $repoRoot 'Release\SelfTest'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$pioHome = Join-Path $env:USERPROFILE '.platformio'
$pioExe  = Join-Path $pioHome 'penv\Scripts\pio.exe'
if (-not (Test-Path $pioExe)) { $pioExe = 'pio' }
$pyExe   = Join-Path $pioHome 'penv\Scripts\python.exe'
if (-not (Test-Path $pyExe)) { $pyExe = 'python' }
$esptool = Join-Path $pioHome 'packages\tool-esptoolpy\esptool.py'

$fpgaTargets = @('selftest', 'selftest_cpu_sig_gen', 'selftest_sig_gen', 'cpu_min', 'sram_test')

if (-not $SkipFpga) {
    foreach ($t in $fpgaTargets) {
        Write-Host "`n==================== FPGA: $t ===================="
        & $psExe -ExecutionPolicy Bypass -File $rtlBuild -Top $t
        if ($LASTEXITCODE -ne 0) { throw "FPGA build failed for $t" }
        Copy-Item -Force (Join-Path $pnrDir "$t.fs") (Join-Path $outDir "$t.fs")
    }
}

if (-not $SkipFirmware) {
    Write-Host "`n==================== ESP32: esp32-s3-wroom-1-n16r8-selftest ===================="
    # Never bake local .env Wi-Fi credentials into public Release/SelfTest/ binaries
    $env:Q2E_PUBLIC_RELEASE = '1'
    & $pioExe run -d $fwDir -e esp32-s3-wroom-1-n16r8-selftest
    if ($LASTEXITCODE -ne 0) { throw "PlatformIO selftest firmware build failed" }

    $pioBuild = Join-Path $fwDir '.pio\build\esp32-s3-wroom-1-n16r8-selftest'
    $boot = Join-Path $pioBuild 'bootloader.bin'
    $part = Join-Path $pioBuild 'partitions.bin'
    $ota  = Join-Path $pioBuild 'ota_data_initial.bin'
    $app  = Join-Path $pioBuild 'firmware.bin'
    foreach ($f in @($boot, $part, $ota, $app)) {
        if (-not (Test-Path $f)) { throw "Missing firmware build artifact: $f" }
    }

    $merged = Join-Path $outDir 'selftest_esp32_merged.bin'
    Write-Host "Merging ESP32 self-test firmware (including 0xF000 ota_data_initial.bin) -> $merged"
    if (Test-Path $esptool) {
        & $pyExe $esptool --chip esp32s3 merge_bin -o $merged 0x0 $boot 0x8000 $part 0xF000 $ota 0x20000 $app
    } else {
        & $pyExe -m esptool --chip esp32s3 merge_bin -o $merged 0x0 $boot 0x8000 $part 0xF000 $ota 0x20000 $app
    }
    if ($LASTEXITCODE -ne 0) { throw "esptool merge_bin failed" }

    Copy-Item -Force $app (Join-Path $outDir 'selftest_esp32_app.bin')
}

Write-Host "`n==================== Packaging q2e_bundle_selftest.zip ===================="
& $pyExe (Join-Path $PSScriptRoot 'bundle.py') package --profile selftest
if ($LASTEXITCODE -ne 0) { throw "bundle.py package --profile selftest failed" }

Write-Host "`n==================== Release/SelfTest Summary ===================="
Get-ChildItem $outDir | Sort-Object Name | Format-Table Name, Length, LastWriteTime -AutoSize
