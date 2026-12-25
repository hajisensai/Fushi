# 录屏并放进 3D 短片的项目目录：录制 → 转母版（保留分辨率与 60fps）→ 拷到 <项目>/clips。
#
#   pwsh -File tool/update_video/film3d/record.ps1 -Project D:\path\to\项目 -Only uv-library,uv-video `
#        -Site D:\path\to\fushi.moe -Uv D:\path\to\素材夹具
#
# 窗口全程隐形，可以照常用电脑，只是别锁屏、别关显示器（闲置熄屏由录制脚本挡住）。已有的同名片段会被换掉，其余不动。
param(
  [Parameter(Mandatory = $true)][string]$Project,
  [Parameter(Mandatory = $true)][string]$Only,
  [Parameter(Mandatory = $true)][string]$Site,
  [Parameter(Mandatory = $true)][string]$Uv,
  [string]$Proxy = "http://127.0.0.1:7890",
  [string]$Ffmpeg = $env:FUSHI_CAPTURE_FFMPEG
)

$ErrorActionPreference = "Stop"
$Project = (Resolve-Path $Project).Path
$Site = (Resolve-Path $Site).Path
$Uv = (Resolve-Path $Uv).Path
$AppRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
Set-Location $AppRoot
. (Join-Path (Split-Path -Parent $AppRoot) 'tool/flutter_sdk_env.ps1')
$env:FUSHI_FLUTTER = Use-FushiFlutterSdk -RepoRoot (Split-Path -Parent $AppRoot)

$rawRoot = Join-Path $AppRoot "build\site_previews\raw"
$before = @(Get-ChildItem $rawRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName)
& pwsh -NoProfile -File tool/site_previews/record_site_previews.ps1 -Site $Site -Only $Only -Uv $Uv -Proxy $Proxy -Ffmpeg $Ffmpeg -NoPublish
if ($LASTEXITCODE -ne 0) { throw "录制失败（exit $LASTEXITCODE）" }
$raw = Get-ChildItem $rawRoot -Directory | Where-Object { $before -notcontains $_.FullName } | Sort-Object LastWriteTime | Select-Object -Last 1
if (-not $raw) { throw "没找到本次录制的原始产物目录" }

$stage = Join-Path $AppRoot "build\update_video\$($raw.Name)"
New-Item -ItemType Directory -Force (Join-Path $stage "public\preview"), (Join-Path $stage "public\overview"), (Join-Path $Project "clips") | Out-Null
& (Join-Path $env:FLUTTER_ROOT 'bin\dart.bat') tool/site_previews/postprocess.dart --raw $raw.FullName --site $stage --master
if ($LASTEXITCODE -ne 0) { throw "转母版失败（exit $LASTEXITCODE）" }
$made = @(Get-ChildItem (Join-Path $stage "public\preview") -Filter *.mp4)
if ($made.Count -eq 0) { throw "没有录出片段，见 $($raw.FullName)" }
$made | Copy-Item -Destination (Join-Path $Project "clips") -Force
Write-Host "已放进 $Project\clips：$($made.Name -join '、')"
