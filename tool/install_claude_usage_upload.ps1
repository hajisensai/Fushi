# 注册 Windows 计划任务：每小时把本机 Claude Code 额度消耗汇总上传到 rank.fushi.moe/usage。
# 前置：~/.fushi/usage-upload.json 写好 {"token": "<服务端 USAGE_UPLOAD_TOKEN>"}（或设环境变量 FUSHI_USAGE_TOKEN）。
#   powershell -ExecutionPolicy Bypass -File tool/install_claude_usage_upload.ps1 [-Remove]
# 重跑即升级已装的任务（覆盖同名任务）；经 hidden_task_action.ps1 注册：跑时不弹控制台窗口，退出码即任务结果。
param([switch]$Remove)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'hidden_task_action.ps1')
$name = 'FushiClaudeUsageUpload'
if ($Remove) { Unregister-ScheduledTask -TaskName $name -Confirm:$false; return }
$node = (Get-Command node).Source
# 脚本复制到 ~/.fushi，计划任务不依赖会被清理的 worktree 路径。
$dir = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.fushi'
New-Item -ItemType Directory -Force $dir | Out-Null
$script = Join-Path $dir 'claude_usage_upload.mjs'
Copy-Item (Join-Path $PSScriptRoot 'claude_usage_upload.mjs') $script -Force
# 它 import 的模块与它同目录，一起复制：明细汇总（处理台 /dev/usage）、代理入口。
foreach ($module in 'agent_usage_detail.mjs', 'env_proxy.mjs') {
  Copy-Item (Join-Path $PSScriptRoot $module) (Join-Path $dir $module) -Force
}
$log = Join-Path $dir 'claude_usage_upload.log'
$arg = "/c `"`"$node`" `"$script`" --days 3 >> `"$log`" 2>&1`""
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Hours 1)
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 20)
Register-HiddenConsoleTask -TaskName $name -Execute 'cmd.exe' -Argument $arg -Trigger $trigger -Settings $settings | Out-Null
Write-Output "已注册计划任务 $name（每小时），日志 $log"
