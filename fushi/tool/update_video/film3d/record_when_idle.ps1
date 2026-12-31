# 让路式录屏：没人在等本机、录起来还能给别人留一个名额和一份内存才开录；还没录到画面时别的任务排队超过半分钟就停下让位，已经在录的那一批录完再让（几分钟的事，半路作废反而永远录不成）；软件冻住两分钟也停，之后自动重来。
# 录屏要占一个重活名额好几分钟，直接跑 record.ps1 会让别的会话干等；不急的时候用这个。
#
#   pwsh -File tool/update_video/film3d/record_when_idle.ps1 -Project <项目目录> -Only "uv-video,uv-srs-card;uv-lyrics" -Site <官网仓> -Uv <素材夹具>
#
# -Only 用分号分批（一批跑一次软件，批越小让位时丢的越少；有先后依赖的场景放同一批），其余参数和 record.ps1 一样。
param(
  [Parameter(Mandatory = $true)][string]$Project,
  [Parameter(Mandatory = $true)][string]$Only,
  [Parameter(Mandatory = $true)][string]$Site,
  [Parameter(Mandatory = $true)][string]$Uv,
  [string]$Proxy = "http://127.0.0.1:7890",
  [string]$Ffmpeg = $env:FUSHI_CAPTURE_FFMPEG,
  [int]$NeedMb = 6400,       # 向调度器订的那一份（和 record.ps1 起的任务一样大）
  [int]$LeaveMb = 8192,      # 开录后还要给别的任务留这么多，名额也留一个
  [int]$NeedFreeMb = 10240,  # 物理内存至少空这么多才开录：编译和软件一起吃到七八 GB
  [int]$StartMinutes = 5,    # 软件起来这么久还没开始录像，就是卡在启动或场景准备上，不白占名额
  [int]$BuildMinutes = 10,   # 轮到名额后这么久软件还没起来，就是编译卡住了
  [int]$FilmMinutes = 8,     # 一批录这么久还没完，就是场景里卡住了
  [int]$QueueMinutes = 40,   # 排队超过这么久只提醒一次，不停
  [switch]$Queue,            # 急着要：不等空闲，按正常顺序排队，录的时候也不让位
  [int]$MaxMinutes = 180
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$AppRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
Set-Location $AppRoot
$logs = Join-Path $AppRoot "build\update_video\idle_logs"
$rawRoot = Join-Path $AppRoot "build\site_previews\raw"
$itestRoot = Join-Path $AppRoot ".codex-test\windows-itest"
New-Item -ItemType Directory -Force $logs | Out-Null

# 公用调度器的状态（见 shared_queue.dart）。没开＝没人在用；真读不到时当作忙，不抢。
function Get-HeavyQueue {
  $text = (& dart (Join-Path $PSScriptRoot 'shared_queue.dart') 2>$null) -join "`n"
  if ($text -match '(?m)^none$') { return [pscustomobject]@{ Known = $true; Waiting = 0; Slots = 3; FreeMb = [int]::MaxValue } }
  $node = [regex]::Match($text, 'node local: \d+/(\d+) slots.*?booked (\d+)/(\d+) MB')
  [pscustomobject]@{
    Known   = $node.Success
    # 只数在等本机名额 / 本机内存的（措辞见 sched_daemon.dart 的 _whyWaiting）；等 Mac 腾地方、等自己上一轮跑完的不归录屏挡。
    Waiting = [regex]::Matches($text, '(?m)^queued .*?(-- |; )(all \d+ local slots busy|memory: |behind earlier jobs)').Count
    Slots   = if ($node.Success) { [int]$node.Groups[1].Value - [regex]::Matches($text, '(?m)^\s*(foreign: slot|running .* on local#)').Count } else { 0 }
    FreeMb  = if ($node.Success) { [int]$node.Groups[3].Value - [int]$node.Groups[2].Value } else { 0 }
  }
}

# 只结束自己起的那棵进程树；调度器是公用的，碰到就跳过。
function Stop-OwnTree([int]$Root) {
  $kids = @{}
  Get-CimInstance Win32_Process | ForEach-Object { $kids[[int]$_.ParentProcessId] += @($_) }
  $ids = [System.Collections.Generic.List[int]]::new()
  $todo = [System.Collections.Generic.Queue[int]]::new()
  $todo.Enqueue($Root)
  while ($todo.Count) {
    $id = $todo.Dequeue()
    $ids.Insert(0, $id)
    foreach ($kid in $kids[$id]) {
      if ($kid.CommandLine -notmatch 'fushi-heavy[\\/]sched') { $todo.Enqueue([int]$kid.ProcessId) }
    }
  }
  foreach ($id in $ids) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
}

$deadline = (Get-Date).AddMinutes($MaxMinutes)
$missed = @()
$run = 0
foreach ($batch in $Only.Split(';')) {
  $done = $false
  $stuck = 0
  while (-not $done -and $stuck -lt 2 -and (Get-Date) -lt $deadline) {
    $state = Get-HeavyQueue
    $freeMb = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB
    if (-not $Queue -and (-not $state.Known -or $state.Waiting -gt 0 -or $state.Slots -lt 2 -or $state.FreeMb -lt $NeedMb + $LeaveMb -or $freeMb -lt $NeedFreeMb)) {
      Start-Sleep -Seconds 25
      continue
    }
    $run++
    $log = Join-Path $logs "$(Get-Date -Format yyyyMMdd-HHmmss)-$run.log"
    Write-Host "$(Get-Date -Format HH:mm:ss) $(if ($Queue) { '排队' } else { '开录' }) $batch（日志 $log）"
    $proc = Start-Process pwsh -WindowStyle Hidden -PassThru -WorkingDirectory $AppRoot -RedirectStandardOutput $log -RedirectStandardError "$log.err" -ArgumentList @(
      '-NoProfile', '-File', "`"$(Join-Path $PSScriptRoot 'record.ps1')`"", '-Project', "`"$Project`"", '-Only', $batch,
      '-Site', "`"$Site`"", '-Uv', "`"$Uv`"", '-Proxy', "`"$Proxy`"", '-Ffmpeg', "`"$Ffmpeg`"")
    $null = $proc.Handle   # 不先取句柄，退出后读不到退出码
    $cpu = -1.0; $frozen = 0; $crowded = 0; $tight = 0; $why = ''; $filming = $false; $began = Get-Date; $appSince = $null; $slotSince = $null; $filmSince = $null; $warned = $false
    while (-not $proc.HasExited -and -not $why) {
      Start-Sleep -Seconds 10
      # 录制目录在轮到名额之后才建，拿它当「开始占名额」的时刻
      if (-not $slotSince -and (Get-ChildItem $itestRoot -Directory -Filter 'site-preview-*' -ErrorAction SilentlyContinue | Where-Object { $_.CreationTime -gt $began } | Select-Object -First 1)) {
        $slotSince = Get-Date
        Write-Host "$(Get-Date -Format HH:mm:ss) 轮到了，开始编译 $batch"
      }
      if (-not $slotSince -and -not $warned -and ((Get-Date) - $began).TotalMinutes -ge $QueueMinutes) {
        $warned = $true
        Write-Host "$(Get-Date -Format HH:mm:ss) 注意：排队超过 $QueueMinutes 分钟还没轮到 $batch"
      }
      $app = Get-Process fushi -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$AppRoot\*" } | Select-Object -First 1
      if ($app -and [math]::Round($app.CPU, 1) -eq $cpu) { $frozen += 10 } else { $frozen = 0 }
      if ($app -and -not $appSince) { $appSince = Get-Date }
      if ($app) { $cpu = [math]::Round($app.CPU, 1) }
      if ($app -and -not $filming) { $filming = [bool](Get-ChildItem $rawRoot -Recurse -Filter *.mp4 -ErrorAction SilentlyContinue | Where-Object { $_.CreationTime -gt $began } | Select-Object -First 1) }
      if ($filming -and -not $filmSince) { $filmSince = Get-Date; Write-Host "$(Get-Date -Format HH:mm:ss) 录到画面了 $batch" }
      if (-not $Queue -and -not $filming -and (Get-HeavyQueue).Waiting -gt 0) { $crowded += 10 } else { $crowded = 0 }
      if ($slotSince -and (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB -lt 2048) { $tight += 10 } else { $tight = 0 }
      if ($frozen -ge 120) { $why = '软件两分钟没动静，当作冻住了'; $stuck++ } elseif ($appSince -and -not $filming -and ((Get-Date) - $appSince).TotalMinutes -ge $StartMinutes) { $why = "软件起来 $StartMinutes 分钟还没开始录，当作卡住了"; $stuck++ } elseif ($slotSince -and -not $appSince -and ((Get-Date) - $slotSince).TotalMinutes -ge $BuildMinutes) { $why = "编译 $BuildMinutes 分钟还没完，当作卡住了"; $stuck++ } elseif ($filmSince -and ((Get-Date) - $filmSince).TotalMinutes -ge $FilmMinutes) { $why = "录了 $FilmMinutes 分钟还没完，当作卡住了"; $stuck++ } elseif ($crowded -ge 30) { $why = '别的任务在排队，让位' } elseif ($tight -ge 20) { $why = '内存快用完了，让位'; if ($Queue) { $stuck++ } }
    }
    if ($why) {
      Stop-OwnTree $proc.Id
      Write-Host "$(Get-Date -Format HH:mm:ss) 停下：$why，$(if ($stuck -ge 2) { '已经两次，这批不再试' } else { '稍后重来' })"
      Start-Sleep -Seconds 20
    } elseif ($proc.ExitCode -eq 0) {
      $done = $true
      Write-Host "$(Get-Date -Format HH:mm:ss) 录好 $batch"
    } else {
      Write-Host "$(Get-Date -Format HH:mm:ss) 录制报错（exit $($proc.ExitCode)），不再重试，见 $log"
      break
    }
  }
  if (-not $done) { $missed += $batch }
}
if ($missed.Count) { Write-Host "没录成：$($missed -join '；')"; exit 1 }
