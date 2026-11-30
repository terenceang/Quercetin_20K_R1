# Tools/update_all_profiles.ps1 - Thin wrapper around Tools/slot_profile.py build --all
param([switch]$FullRtl)
$ErrorActionPreference = 'Stop'
$repoRoot = $PSScriptRoot | Split-Path -Parent
$py = Join-Path $env:USERPROFILE '.platformio\penv\Scripts\python.exe'
if (-not (Test-Path $py)) { $py = (Get-Command python -ErrorAction SilentlyContinue).Source }
if (-not $py -or -not (Test-Path $py)) { throw 'Python not found.' }

# Never bake local .env Wi-Fi credentials into public Release/Bundles/*.zip
$env:Q2E_PUBLIC_RELEASE = '1'
$argsList = @((Join-Path $repoRoot 'Tools/slot_profile.py'), 'build', '--all')
if (-not $FullRtl) { $argsList += '--skip-rtl' }
& $py @argsList
exit $LASTEXITCODE
