# Registers / updates the scheduled task FushiCloudHandoff on the owner's machine: every two minutes it does what
# cloud sessions left in the mailbox for it (fushi/tool/cloud_handoff.dart serve). Run once; remove it with
# Unregister-ScheduledTask FushiCloudHandoff.
#
#   powershell -ExecutionPolicy Bypass -File tool/cloud_session/install_handoff_task.ps1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\hidden_task_action.ps1')
$commonDir = (git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir).Trim()
$main = Split-Path -Parent $commonDir
$script = Join-Path $main 'tool\cloud_session\serve_handoff.ps1'
if (-not (Test-Path $script)) { throw "$script is not in the main checkout yet: update it to a develop that has it first" }
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 2)
# A gate may take hours in the queue; meanwhile the same run looks at the mailbox itself.
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 6) -StartWhenAvailable -Priority 7
Register-HiddenConsoleTask -TaskName 'FushiCloudHandoff' -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`"" -Trigger $trigger -Settings $settings | Out-Null
Write-Output "FushiCloudHandoff registered: every 2 minutes, log in %LOCALAPPDATA%\fushi-heavy\handoff\serve.log"
