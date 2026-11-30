# Q2e bitstream: synthesis + place & route (tools/build_$Top.tcl), then a timing
# gate.  gw_sh's exit code is not trusted on its own: the build fails on any
# ERROR line, any negative setup slack or any hold violation.
#   powershell -File Code/RTL/tools/build.ps1                 -> Code/RTL/impl/pnr/q2e_core.fs (core profile)
#   powershell -File Code/RTL/tools/build.ps1 -Profile gaming -> Gaming profile
#   powershell -File Code/RTL/tools/build.ps1 -Top q2e_developer -> Developer image with the hardware debugger
#   powershell -File Code/RTL/tools/build.ps1 -Top selftest   -> Self-test bitstream (HDMI, DDR3, CPU, SPI)
#   Also -Top selftest_sig_gen and -Top cpu_min: Documents/Guides/PROGRAMMING.md section 1.1
#   -RomSet <set> overrides the profile's ROM set (Code/RTL/tools/roms.csv); default from profile or enhanced.
#   Sets: enhanced, enhanced-uk, enhanced-de, original, original-uk, original-de.
param([string]$Top = 'q2e', [string]$RomSet = '', [string]$Profile = 'core')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent (Split-Path -Parent $root)
Push-Location $root
try {
    $py = Get-Command python -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
    if (-not $py -or $py -match 'WindowsApps') { $py = Join-Path $env:USERPROFILE '.platformio\penv\Scripts\python.exe' }
    if (-not (Test-Path $py)) { throw 'no Python found to run tools/gen_roms.py' }

    # Check Gowin EDA toolchain up front via slot_profile.detect_toolchains() SSOT
    $gwSh = (& $py -c "import sys; sys.path.insert(0, r'$repoRoot\Tools'); import slot_profile as sp; print(sp.detect_toolchains().get('gowin') or '')").Trim()
    if (-not $gwSh -or -not (Test-Path $gwSh)) {
        throw "Gowin EDA (gw_sh.exe) not found. Cannot rebuild FPGA .fs bitstream without the Gowin toolchain."
    }

    $effectiveRomSet = if ($RomSet) { $RomSet } else { 'enhanced' }
    $cardsArg = $null

    if ($Top -eq 'q2e') {
        $applyArgs = @((Join-Path $repoRoot 'Tools/apply_profile.py'), '--profile', $Profile)
        if ($RomSet) { $applyArgs += @('--rom-set', $RomSet) }
        & $py @applyArgs
        if ($LASTEXITCODE -ne 0) { throw "Profile application failed (profile $Profile)" }

        # Query resolved rom_set and active cards from SSOT so gen_roms only checks required ROMs
        $metaJson = & $py -c "import sys, json; sys.path.insert(0, r'$repoRoot\Tools'); import slot_profile as sp; d = sp.load_profile('$Profile'); print(json.dumps({'rom_set': d.get('rom_set', 'enhanced'), 'cards': sorted(sp.profile_active_cards(d))}))"
        if ($LASTEXITCODE -ne 0) { throw "Failed reading profile metadata for '$Profile'" }
        $meta = $metaJson | ConvertFrom-Json
        if (-not $RomSet) { $effectiveRomSet = $meta.rom_set }
        $cardsArg = ($meta.cards -join ',')
    }

    # ROMs are Apple copyright and not in git - users drop their binary dumps into
    # Machine/ROMs/ and tools/roms.csv (the SSOT) composes each ROM set.  Generate +
    # validate (line count, hex format, known-good CRC32) every ROM this profile needs,
    # so a wrong or blank ROM fails the build here instead of costing a
    # place-and-route.  Non-zero exit fails the build.
    $genArgs = @((Join-Path $PSScriptRoot 'gen_roms.py'), '--top', $Top, '--set', $effectiveRomSet)
    if ($null -ne $cardsArg) { $genArgs += "--cards=$cardsArg" }
    & $py @genArgs
    if ($LASTEXITCODE -ne 0) { throw "ROM generation/validation failed (set $effectiveRomSet); see Machine/ROMs/README.md (SSOT: Code/RTL/tools/roms.csv)" }

    $outBase = if ($Top -eq 'q2e') { "${Top}_${Profile}" } else { $Top }
    $outFs = "impl/pnr/${outBase}.fs"
    $trHtml = "impl/pnr/${outBase}_tr_content.html"

    Remove-Item -Force -ErrorAction SilentlyContinue "impl/pnr/$Top.fs"   # a failed run must not pass on a stale bitstream
    Remove-Item -Force -ErrorAction SilentlyContinue $outFs
    Remove-Item -Force -ErrorAction SilentlyContinue $trHtml
    Remove-Item -Force -ErrorAction SilentlyContinue "impl/pnr/${Top}_tr_content.html"
    $log = Join-Path $root 'build.log'
    $ErrorActionPreference = 'Continue'
    & $gwSh tools/build_$Top.tcl *> $log
    $gwExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'

    # gw_sh writes $outFs before the timing gate can judge it, so a run
    # that misses timing leaves a bitstream that looks flashable.  That is exactly
    # the "failed run passing on a stale bitstream" this script exists to stop, so
    # any failure past this point removes the file before it is thrown.
    try {
        if ($gwExit -ne 0 -or (Select-String -Path $log -Pattern '^ERROR' -Quiet) -or -not (Test-Path $outFs)) {
            throw "gw_sh failed (exit $gwExit); see $log"
        }

        if (-not (Test-Path $trHtml)) {
            throw "missing timing report: $trHtml"
        }
        $text = ((Get-Content -Raw $trHtml) -replace '<[^>]*>', ' ') -replace '\s+', ' '
        if ($text -match 'Max Frequency Summary:(.{0,400}?)No timing') { Write-Host "Fmax: $($Matches[1])" }
        if ($text -notmatch 'Total Negative Slack Summary(.*?)Timing Details') { throw 'no TNS summary in the timing report' }
        if ($Matches[1] -match '-(?:0\.\d*[1-9]|[1-9]\d*(?:\.\d+)?)') { throw "FAILED: negative setup slack; see impl/pnr/${outBase}.tr" }
        if ($text -match 'Numbers of Setup Violated Endpoints\s+([1-9]\d*)') { throw "FAILED: $($Matches[1]) setup violations; see impl/pnr/${outBase}.tr" }
        if ($text -match 'Numbers of Hold Violated Endpoints\s+([1-9]\d*)') { throw "FAILED: $($Matches[1]) hold violations" }

        # Keep a standard q2e.fs copy for generic single-file flashers
        if ($Top -eq 'q2e') {
            Copy-Item -Force $outFs "impl/pnr/q2e.fs"
        }
    } catch {
        Remove-Item -Force -ErrorAction SilentlyContinue $outFs
        Remove-Item -Force -ErrorAction SilentlyContinue "impl/pnr/$Top.fs"
        throw "$_`n(info: $outFs removed so a failed build cannot be flashed)"
    }
    $rptTxt = if (Test-Path "impl/pnr/${outBase}.rpt.txt") { "impl/pnr/${outBase}.rpt.txt" } else { "impl/pnr/${Top}.rpt.txt" }
    Get-Content $rptTxt | Select-String -Pattern '^\s+(Logic|Register|BSRAM)\s' | ForEach-Object { Write-Host $_.Line }
    Write-Host "bitstream: Code/RTL/$outFs (and Code/RTL/impl/pnr/$Top.fs)"
} finally { Pop-Location }
