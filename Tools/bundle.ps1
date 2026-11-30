# Tools/bundle.ps1 - Thin wrapper around Tools/slot_profile.py build
param(
    [string]$Profile = 'core',
    [string]$RomSet = '',
    [switch]$SkipRtl,
    [switch]$SkipBuild
)
$ErrorActionPreference = 'Stop'
$repoRoot = $PSScriptRoot | Split-Path -Parent
$py = Join-Path $env:USERPROFILE '.platformio\penv\Scripts\python.exe'
if (-not (Test-Path $py)) { $py = (Get-Command python -ErrorAction SilentlyContinue).Source }
if (-not $py -or -not (Test-Path $py)) { throw 'Python not found.' }

if ($SkipBuild) {
    $pkgArgs = @((Join-Path $repoRoot 'Tools/bundle.py'), 'package', '--profile', $Profile)
    if ($RomSet) { $pkgArgs += @('--rom-set', $RomSet) }
    & $py @pkgArgs
    exit $LASTEXITCODE
}

$argsList = @((Join-Path $repoRoot 'Tools/slot_profile.py'), 'build', $Profile)
if ($RomSet)  { $argsList += @('--rom-set', $RomSet) }
if ($SkipRtl) { $argsList += '--skip-rtl' }
& $py @argsList
exit $LASTEXITCODE
