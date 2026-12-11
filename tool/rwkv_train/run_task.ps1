<#
.SYNOPSIS
  Job runner of the "FushiRwkvTrain" scheduled task. Runs as the dedicated `fushitrain` account.

.DESCRIPTION
  Runs from the DEPLOYED copy (<Root>\code\run_task.ps1, write-protected from non-elevated accounts;
  see setup_train_account.ps1). Picks up job files from <Root>\jobs\pending (oldest first), moves each to
  jobs\running, runs it with the training venv in isolated mode, then moves it to jobs\done or jobs\failed.

  Python's own stdout/stderr are discarded: everything a job reports goes through the metrics-only guard
  into <Root>\runs\<run>\{job.log,metrics.jsonl}. This script's own log (<Root>\runs\_task\task.log) holds
  timestamps, job file names and exit codes only.

  One job at a time: the task is registered with MultipleInstances=IgnoreNew, and a lock file guards
  against a manual second start.
#>
param(
    [string]$Root = 'D:\fushi-train'
)

$ErrorActionPreference = 'Stop'
$python = Join-Path $Root 'venv\Scripts\python.exe'
$entry = Join-Path $PSScriptRoot 'run_job.py'
$jobs = Join-Path $Root 'jobs'
$pending = Join-Path $jobs 'pending'
$running = Join-Path $jobs 'running'
$done = Join-Path $jobs 'done'
$failed = Join-Path $jobs 'failed'
$taskDir = Join-Path $Root 'runs\_task'
$taskLog = Join-Path $taskDir 'task.log'
$nameRe = '^[A-Za-z0-9][A-Za-z0-9_.-]{0,80}\.json$'

foreach ($d in @($running, $done, $failed, $taskDir)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
}

function Write-TaskLog([string]$text) {
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'), $text
    Add-Content -LiteralPath $taskLog -Value $line -Encoding ascii
}

$lockPath = Join-Path $taskDir 'runner.lock'
try {
    $lock = [System.IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
} catch {
    exit 0  # another runner holds the lock
}

try {
    $env:PYTHONDONTWRITEBYTECODE = '1'
    $env:PYTHONIOENCODING = 'utf-8'
    $queue = @(Get-ChildItem -LiteralPath $pending -File -Filter '*.json' | Sort-Object LastWriteTimeUtc, Name)
    foreach ($job in $queue) {
        if ($job.Name -notmatch $nameRe) {
            Write-TaskLog ('rejected-name {0}' -f ($job.Name -replace '[^A-Za-z0-9_.-]', '_'))
            Move-Item -LiteralPath $job.FullName -Destination (Join-Path $failed ('badname-{0:yyyyMMddHHmmss}.json' -f (Get-Date))) -Force
            continue
        }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $claimed = Join-Path $running ('{0}-{1}' -f $stamp, $job.Name)
        try {
            Move-Item -LiteralPath $job.FullName -Destination $claimed
        } catch {
            continue  # vanished or locked by its writer; next poll picks it up
        }
        Write-TaskLog ('start {0}' -f (Split-Path $claimed -Leaf))
        & $python -I $entry run-job $claimed --root $Root *> $null
        $code = $LASTEXITCODE
        $dest = if ($code -eq 0) { $done } else { $failed }
        Move-Item -LiteralPath $claimed -Destination $dest -Force
        Write-TaskLog ('end {0} exit={1}' -f (Split-Path $claimed -Leaf), $code)
    }
} finally {
    $lock.Dispose()
}
