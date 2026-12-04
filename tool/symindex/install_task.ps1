# 注册 / 更新计划任务 FushiSymindexRefresh：每天凌晨 4 点跑一次主 checkout 里的 tool/symindex/refresh.ps1
# （develop 没动时几秒就退出）。只需在本机跑一次；删掉用 Unregister-ScheduledTask FushiSymindexRefresh。
#
#   powershell -ExecutionPolicy Bypass -File tool/symindex/install_task.ps1
# 重跑即升级已装的任务（覆盖同名任务）；经 ../hidden_task_action.ps1 注册：跑时不弹控制台窗口，退出码即任务结果。
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\hidden_task_action.ps1')
$commonDir = (git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir).Trim()
$main = Split-Path -Parent $commonDir
$script = Join-Path $main 'tool\symindex\refresh.ps1'
if (-not (Test-Path $script)) { throw "主 checkout 里还没有 $script（PR 合并、主 checkout 更新后再注册）" }
$trigger = New-ScheduledTaskTrigger -Daily -At '04:00'
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 2) -StartWhenAvailable -Priority 7
Register-HiddenConsoleTask -TaskName 'FushiSymindexRefresh' -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`"" -Trigger $trigger -Settings $settings | Out-Null
Write-Output "已注册 FushiSymindexRefresh：每天 04:00 跑（错过时开机后补跑） $script，日志在 %LOCALAPPDATA%\fushi-symindex\refresh.log"
