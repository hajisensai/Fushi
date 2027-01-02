# Registers / updates the scheduled task FushiCiRedWatch: every 10 minutes ci_red_watch.mjs --sweep files the CI reds
# nobody fixed as feedback. One machine is enough for everybody's PRs, and its main checkout must be logged in to
# wrangler (services/leaderboard). Remove it with Unregister-ScheduledTask FushiCiRedWatch.
#
#   powershell -ExecutionPolicy Bypass -File tool/claude_hooks/install_ci_red_sweep.ps1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\hidden_task_action.ps1')
$node = (Get-Command node -CommandType Application | Select-Object -First 1).Source
$commonDir = (git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir).Trim()
$main = Split-Path -Parent $commonDir
# From the main checkout, like every hook of ours: a worktree can be deleted, a copy falls behind.
& $node (Join-Path $PSScriptRoot 'ci_red_watch.mjs') --install
if ($LASTEXITCODE -ne 0) { throw "ci_red_watch.mjs --install failed ($LASTEXITCODE)" }
$script = Join-Path $main 'tool\claude_hooks\ci_red_watch.mjs'
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 10)
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -StartWhenAvailable -Priority 7
Register-HiddenConsoleTask -TaskName 'FushiCiRedWatch' -Execute $node -Argument "`"$script`" --sweep --checkout `"$main`"" -Trigger $trigger -Settings $settings | Out-Null
Write-Output 'FushiCiRedWatch registered: every 10 minutes, log in %USERPROFILE%\.claude\state\ci_red_watch\sweep.log'
