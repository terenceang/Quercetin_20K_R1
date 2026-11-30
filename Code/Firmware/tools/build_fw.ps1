param([string]$Profile = 'core', [string]$RomSet = '')
$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $PSScriptRoot
$fwRoot = $scriptDir
$repoRoot = Split-Path -Parent (Split-Path -Parent $fwRoot)

$pioHome = Join-Path $env:USERPROFILE '.platformio'
$py = Join-Path $pioHome 'penv\Scripts\python.exe'
if (-not (Test-Path $py)) {
    $py = (Get-Command python -ErrorAction SilentlyContinue).Source
}
if (-not $py -or -not (Test-Path $py)) {
    throw "Python not found. Checked '$pioHome\penv\Scripts\python.exe' and 'python' on PATH."
}
$pio = if ($env:PIO_BIN -and (Test-Path $env:PIO_BIN)) { $env:PIO_BIN } else { Join-Path $pioHome 'penv\Scripts\pio.exe' }

if (-not (Test-Path $pio)) {
    throw "PlatformIO (pio.exe) not found at $pio. Cannot rebuild ESP32 firmware without PlatformIO."
}

Write-Host "Applying profile: $Profile"
$applyArgs = @((Join-Path $repoRoot 'Tools/apply_profile.py'), '--profile', $Profile)
if ($RomSet) { $applyArgs += @('--rom-set', $RomSet) }
& $py @applyArgs
if ($LASTEXITCODE -ne 0) { throw "Profile application failed" }

# A profile with "debugger": true pairs with q2e_developer, whose client is only in the
# -developer env (Q2E_DEBUGGER); the generated q2e_cards_cfg.h is not seen by a2_dbg.c.
$profileJson = Get-Content -Raw (Join-Path $repoRoot "Machine/Profiles/$Profile.json") | ConvertFrom-Json
$env_name = if ($profileJson.debugger) { 'esp32-s3-wroom-1-n16r8-developer' } else { 'esp32-s3-wroom-1-n16r8' }

Write-Host "Building firmware with PlatformIO ($env_name)..."
Push-Location $fwRoot
try {
    & $pio run -e $env_name
    if ($LASTEXITCODE -ne 0) { throw "PlatformIO build failed" }

    $pioBuild = Join-Path $fwRoot ".pio/build/$env_name"
    $outDir = Join-Path $fwRoot 'build'
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null

    $bootloader = Join-Path $pioBuild 'bootloader.bin'
    $partitions = Join-Path $pioBuild 'partitions.bin'
    $otaData    = Join-Path $pioBuild 'ota_data_initial.bin'
    $app        = Join-Path $pioBuild 'firmware.bin'

    if (-not (Test-Path $bootloader) -or -not (Test-Path $partitions) -or -not (Test-Path $app)) {
        throw "Build artifacts missing in $pioBuild"
    }

    $outApp = Join-Path $outDir "q2e_esp32_app_${Profile}.bin"
    Copy-Item -Force $app $outApp

    $esptoolPy = Join-Path $pioHome 'packages\tool-esptoolpy\esptool.py'
    if (-not (Test-Path $esptoolPy)) {
        $esptoolPy = (Get-ChildItem -Recurse $pioHome -Filter 'esptool.py' -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName)
    }

    $outMerged = Join-Path $outDir "q2e_esp32_merged_${Profile}.bin"
    Write-Host "Merging firmware binary to $outMerged..."
    $mergeArgs = @('0x0', $bootloader, '0x8000', $partitions)
    if (Test-Path $otaData) {
        # Reset otadata (0xF000) to factory/app0 so USB flashing always boots the newly
        # flashed app0 even if the board previously booted app1 via Wi-Fi HTTP OTA.
        $mergeArgs += @('0xF000', $otaData)
    }
    $mergeArgs += @('0x20000', $app)
    & $py $esptoolPy --chip esp32s3 merge_bin -o $outMerged @mergeArgs
    if ($LASTEXITCODE -ne 0) { throw "esptool merge_bin failed" }

    # Copy to default name
    Copy-Item -Force $outMerged (Join-Path $outDir 'q2e_esp32_merged.bin')

    Write-Host "Firmware build complete:"
    Write-Host "  App (OTA):    $outApp"
    Write-Host "  Merged (USB): $outMerged"
} finally {
    Pop-Location
}
