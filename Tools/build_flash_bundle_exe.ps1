<#
.SYNOPSIS
  Builds a standalone Windows executable (Release\flash_bundle.exe) from Tools\flash_bundle.py
  using PyInstaller in an isolated build venv (zero impact on PlatformIO's Python).
#>
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$buildDir = Join-Path $repoRoot 'build\pyinstaller_flash_bundle'
$venvDir  = Join-Path $buildDir 'venv'
$distDir  = Join-Path $buildDir 'dist'
$workDir  = Join-Path $buildDir 'work'
$specDir  = Join-Path $buildDir 'spec'
$outExe   = Join-Path $repoRoot 'Release\flash_bundle.exe'

$basePy = Join-Path $env:USERPROFILE '.platformio\penv\Scripts\python.exe'
if (-not (Test-Path $basePy)) {
    $cmd = Get-Command python -ErrorAction SilentlyContinue
    if (-not $cmd) { throw "Python not found on this machine." }
    $basePy = $cmd.Source
}

New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

$venvPy = Join-Path $venvDir 'Scripts\python.exe'
if (-not (Test-Path $venvPy)) {
    Write-Host "[1/3] Creating isolated build venv at $venvDir..." -ForegroundColor Cyan
    & $basePy -m venv $venvDir
    if ($LASTEXITCODE -ne 0) { throw "Failed to create venv" }
}

Write-Host "[2/3] Installing PyInstaller, esptool, and pyserial in build venv..." -ForegroundColor Cyan
& $venvPy -m pip install --upgrade --quiet pyinstaller esptool pyserial
if ($LASTEXITCODE -ne 0) { throw "pip install failed" }

Write-Host "[3/3] Packaging Tools\flash_bundle.py -> $outExe..." -ForegroundColor Cyan
& $venvPy -m PyInstaller `
    --noconfirm `
    --clean `
    --onefile `
    --console `
    --name flash_bundle `
    --distpath $distDir `
    --workpath $workDir `
    --specpath $specDir `
    --paths (Join-Path $repoRoot 'Tools') `
    --collect-data esptool `
    --hidden-import q2e_transfer `
    --hidden-import fpga_sram_load `
    --hidden-import esptool `
    --hidden-import serial `
    --hidden-import serial.tools.list_ports `
    (Join-Path $repoRoot 'Tools\flash_bundle.py')

if ($LASTEXITCODE -ne 0) { throw "PyInstaller build failed" }

$builtExe = Join-Path $distDir 'flash_bundle.exe'
if (-not (Test-Path $builtExe)) { throw "Expected $builtExe not found" }

Copy-Item -Force $builtExe $outExe
$sizeMb = [Math]::Round((Get-Item $outExe).Length / 1MB, 2)
Write-Host "`n[OK] Built $outExe ($sizeMb MB)" -ForegroundColor Green

$genManifest = Join-Path $PSScriptRoot 'gen_release_manifest.py'
if (Test-Path $genManifest) {
    Write-Host "Updating Release\manifest.json..." -ForegroundColor Cyan
    & $basePy $genManifest
    if ($LASTEXITCODE -ne 0) { throw "Failed to update Release\manifest.json" }
}
