# One round of fushi/tool/cloud_handoff.dart serve with this checkout's own Dart (the task of
# install_handoff_task.ps1). Exits with its code.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$sdk = [IO.File]::ReadAllText((Join-Path $root '.dart_tool\fushi_flutter_root')).Trim()
$dart = Join-Path $sdk 'bin\cache\dart-sdk\bin\dart.exe'
$log = Join-Path $env:LOCALAPPDATA 'fushi-heavy\handoff\serve.log'
New-Item -ItemType Directory -Force (Split-Path -Parent $log) | Out-Null
if ((Test-Path $log) -and (Get-Item $log).Length -gt 1MB) { Move-Item -Force $log "$log.old" }
Set-Location (Join-Path $root 'fushi')
cmd.exe /d /c "`"$dart`" tool\cloud_handoff.dart serve >> `"$log`" 2>&1"
exit $LASTEXITCODE
