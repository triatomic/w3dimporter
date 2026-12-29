param([string]$MaxDir = $env:ADSK_3DSMAX_x64_2023)
$ErrorActionPreference = "Stop"
# Imports small generated .w3d files in a separate headless 3ds Max and checks
# the resulting scene. An open 3ds Max window is not touched.
$exe = if ($MaxDir) { Join-Path $MaxDir "3dsmaxbatch.exe" }
if (-not $exe -or -not (Test-Path $exe)) { Write-Error "3dsmaxbatch.exe not found; pass -MaxDir '<3ds Max folder>'"; exit 1 }
$log = Join-Path $env:TEMP "w3dimporter_test_max.log"
Remove-Item $log -ErrorAction SilentlyContinue
$started = Get-Date
& $exe (Join-Path $PSScriptRoot "test-import.ms") -listenerlog $log 2>&1 | Out-Null
# #temp differs per Max version, so look the result file up by name
$result = Get-ChildItem "$env:LOCALAPPDATA\Autodesk\3dsMax", $env:TEMP -Recurse -Filter "result.txt" -ErrorAction SilentlyContinue |
    Where-Object { $_.Directory.Name -eq "w3dimporter_test" -and $_.LastWriteTime -ge $started } | Select-Object -First 1
if (-not $result) { Write-Error "The test did not run. 3ds Max log: $log"; exit 1 }
$text = Get-Content $result.FullName
$text | Write-Host
if ($text[-1] -ne "DONE, 0 failed") { Write-Host "IMPORT TEST FAILED (3ds Max log: $log)"; exit 1 }
Write-Host "IMPORT TEST OK"
exit 0
