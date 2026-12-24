# 一键出一期版本更新视频（B 站横屏 1920×1080）。在 fushi/ 下：
#   pwsh -File tool/update_video/build_update_video.ps1 -Spec tool/update_video/3.4.0.json `
#        -Uv D:\path\to\uvfix -Bgm D:\path\to\bgm.m4a -Out D:\path\to\Fushi-3.4.0.mp4
#
# 流程：
#   1. tool/site_previews/record_site_previews.ps1 -Only <spec.scenes> -NoPublish
#      真 app 录 uv-* 场景（场景代码在 integration_test/site_preview_update_video_scenes.dart）
#   2. tool/site_previews/postprocess.dart --master  混原声 / 剪掉查词等待，保留录制分辨率与 60fps
#   3. tool/update_video/compose.py         标题卡 + 字幕条 + 文字快闪 + BGM（原声处自动压低）+ 响度归一
#   4. 分镜有 publish 段时：再合一版竖版，并由 tool/update_video/publish_kit.py 出 B 站 / 小红书 / 抖音发布包
#      （标题简介、章节、封面、图文，附平台违规检查；只出文件，不发布）→ <Out 同目录>\<成片名>-kit
#
# 新一期：复制 template.json 改分镜。只改文案 / 顺序时不用重录：-Clips <上次的 preview 目录>；
# 先看节奏加 -Draft。
#
# -Uv：素材夹具目录（uv.json + manga/ + video/ + dict/，见场景文件头）；不给就用官网 demo 素材。
# -ExtraClips：额外片段目录（不靠 app 录的片段，如浏览器扩展段 uv-en-youtube.mp4），合成前拷进片段目录。
# -Site：官网仓（只用来抽 demo 夹具）。录制约 5 分钟，窗口隐形、不占桌面，别锁屏 / 熄屏即可。
# -Ffmpeg / -Encoder：见 record_site_previews.ps1（录屏要 ffmpeg 8.1 以上）。
param(
  [Parameter(Mandatory = $true)][string]$Spec,
  [Parameter(Mandatory = $true)][string]$Out,
  [string]$Uv = "",
  [string]$Bgm = "",
  [string]$Site = "D:\codehibiki-site\fushi.moe",
  [string]$Proxy = "",
  [string]$Only = "",
  [string]$ExtraClips = "",
  [string]$Clips = "",
  [string]$Ffmpeg = $env:FUSHI_CAPTURE_FFMPEG,
  [string]$Encoder = "nvenc",
  [switch]$Draft
)

$ErrorActionPreference = "Stop"
$AppRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$Spec = (Resolve-Path $Spec).Path
$Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
if ($Bgm) { $Bgm = (Resolve-Path $Bgm).Path }
if ($Uv) { $Uv = (Resolve-Path $Uv).Path }
if ($ExtraClips) { $ExtraClips = (Resolve-Path $ExtraClips).Path }
if ($Clips) { $Clips = (Resolve-Path $Clips).Path }
Set-Location $AppRoot
$specJson = Get-Content -Raw -Encoding UTF8 $Spec | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace($Only)) { $Only = $specJson.scenes }
$repoRoot = Split-Path -Parent $AppRoot.Path
. (Join-Path $repoRoot 'tool/flutter_sdk_env.ps1')
$env:FUSHI_FLUTTER = Use-FushiFlutterSdk -RepoRoot $repoRoot
$dart = Join-Path $env:FLUTTER_ROOT 'bin\dart.bat'

if (-not $Clips) {
$rawRoot = Join-Path $AppRoot "build\site_previews\raw"
$before = @(Get-ChildItem $rawRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName)
& pwsh -NoProfile -File tool/site_previews/record_site_previews.ps1 -Site $Site -Only $Only -Uv $Uv -Proxy $Proxy -Ffmpeg $Ffmpeg -Encoder $Encoder -NoPublish
if ($LASTEXITCODE -ne 0) { throw "录制失败（exit $LASTEXITCODE）" }
$raw = Get-ChildItem $rawRoot -Directory | Where-Object { $before -notcontains $_.FullName } |
  Sort-Object LastWriteTime | Select-Object -Last 1
if (-not $raw) { throw "没找到本次录制的原始产物目录" }

$stage = Join-Path $AppRoot "build\update_video\$($raw.Name)"
New-Item -ItemType Directory -Force (Join-Path $stage "public\preview"), (Join-Path $stage "public\overview") | Out-Null
& $dart tool/site_previews/postprocess.dart --raw $raw.FullName --site $stage --master
if ($LASTEXITCODE -ne 0) { throw "后期失败（exit $LASTEXITCODE）" }

$Clips = Join-Path $stage "public\preview"
Write-Host "片段：$Clips（只改文案时传 -Clips 复用，不必重录）"
}

if (-not [string]::IsNullOrWhiteSpace($ExtraClips)) {
  Copy-Item (Join-Path $ExtraClips "*.mp4") $Clips -Force
}
$composeArgs = @("tool/update_video/compose.py", "--spec", $Spec, "--clips", $Clips)
if (-not [string]::IsNullOrWhiteSpace($Bgm)) { $composeArgs += @("--bgm", $Bgm) }
if ($Draft) { $composeArgs += "--draft" }
& python @composeArgs --out $Out
if ($LASTEXITCODE -ne 0) { throw "合成失败（exit $LASTEXITCODE）" }
if ($specJson.publish) {
  $base = Join-Path (Split-Path -Parent $Out) ([IO.Path]::GetFileNameWithoutExtension($Out))
  & python @composeArgs --layout vertical --out "$base-vertical.mp4"
  if ($LASTEXITCODE -ne 0) { throw "竖版合成失败（exit $LASTEXITCODE）" }
  & python tool/update_video/publish_kit.py --spec $Spec --clips $Clips --video $Out --vertical "$base-vertical.mp4" --out "$base-kit"
  if ($LASTEXITCODE -ne 0) { throw "发布包有不能直接发的内容，见 $base-kit\report.md" }
}
Write-Host "完成：$Out"
