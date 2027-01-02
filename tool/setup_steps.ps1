# Dot-sourced, not run. 初始化一步一步记下来：每步什么时候开始、在等什么，别的进程随时能看到卡在哪一步
# （本机合并门、`dart tool/heavy.dart --status`）。记录在 <检出>/.dart_tool/fushi_setup_steps.jsonl，
# 只留最近一次；读它的是 fushi/tool/test_flow/setup_steps.dart，格式也写在那里。bash 版：tool/setup_steps.sh。
#
# 起因（BUG-7125）：一次初始化停了 80 分钟，日志里看不出停在哪一步、在等什么。

function Add-SetupRecord {
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Record)
    if (-not $env:FUSHI_SETUP_STEPS) { return }
    $Record['at'] = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    [IO.File]::AppendAllText($env:FUSHI_SETUP_STEPS, (($Record | ConvertTo-Json -Compress) + "`n"))
}

# 开一次记录，返回这次是不是由调用方开的：已经在一次里（setup_worktree.ps1 里跑 bootstrap.ps1）就并进去。
function Start-SetupRecord {
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)][string]$What)
    if ($env:FUSHI_SETUP_STEPS) { return $false }
    $file = Join-Path $Root '.dart_tool/fushi_setup_steps.jsonl'
    [IO.Directory]::CreateDirectory((Split-Path -Parent $file)) | Out-Null
    [IO.File]::WriteAllText($file, '')
    $env:FUSHI_SETUP_STEPS = $file
    Add-SetupRecord @{ ev = 'setup'; pid = $PID; what = $What }
    return $true
}

# 下一步开始（上一步到此为止）。$On：这一步慢的时候在等什么（网络、锁、子进程）。
function Write-SetupStep {
    param([Parameter(Mandatory = $true)][string]$Name, [string]$On = '')
    Add-SetupRecord @{ ev = 'step'; step = $Name; on = $On }
}

function Stop-SetupRecord {
    param([Parameter(Mandatory = $true)][bool]$Mine, [int]$ExitCode = 0)
    if (-not $Mine) { return }
    Add-SetupRecord @{ ev = 'done'; exit = $ExitCode }
    Remove-Item Env:FUSHI_SETUP_STEPS -ErrorAction SilentlyContinue
}
