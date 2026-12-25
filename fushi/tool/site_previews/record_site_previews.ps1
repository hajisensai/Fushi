# 重拍官网 fushi.moe 首页的「App 全貌」截图与四段「实机录屏」。
#
# 每个版本 UI 变了就重跑一次（在 fushi/ 下）：
#   pwsh -File tool/site_previews/record_site_previews.ps1 -Site D:\path\to\fushi.moe
# 跑完 <官网仓>/public/overview/*.jpg 与 public/preview/*.mp4|*-poster.jpg 被覆盖，
# 去官网仓看 git diff、提交、开 PR 即可。
#
# 流程：
#   1. extract_demo_fixtures.dart  从官网仓已公开的交互 demo 抽夹具（视频片段 + 字幕、
#      漫画页 + OCR 框、有声书正文 + 音频 + cue、游戏截图 + 台词 + 语音、demo 词库 → Yomitan zip）
#   2. fetch_library_fixtures.dart 下载（并缓存）公有领域 / CC 作品，供「App 全貌」播种书架等
#   3. run_windows_itest.ps1 跑 integration_test/site_preview_capture_itest.dart：真 app、干净隔离库。
#      「App 全貌」截图直接取 Flutter 图层（WebView 另经 CDP 截图贴回原位），窗口离屏；
#      录屏场景的窗口在屏内隐形（FUSHI_TEST_CLOAKED：DWM 照常合成、桌面上看不见），
#      ffmpeg gfxcapture 按窗口句柄录 60fps 物理像素
#   4. postprocess.dart            缩放 / 混入媒体原声 / 出封面帧，写进官网仓
#
# 只拍全貌（-Only overview）时全程离屏、不占桌面，一次产出 M3E 与 Apple 两套截图
# （public/overview/<页>.jpg 与 public/overview/apple/<页>.jpg），页面集合跟随 app 主导航。
# 录屏场景（约 3 分钟）也不占桌面、不抢焦点，可以照常用电脑；只是别锁屏、别关显示器（系统会停止合成）；
# 闲置熄屏由脚本挡住，已经熄了的会先点亮。
#
# 参数：
#   -Site      官网仓 checkout（必填）
#   -Only      逗号分隔的场景，名字见同目录 scenes.json（默认 overview,video,manga,gal,audiobook）
#   -Cache     夹具与原始产物目录（默认 fushi/build/site_previews；路径须为 ASCII，dart-define 不收非 ASCII）
#   -Proxy     下载素材与 runner 用的代理（默认 http://127.0.0.1:7890；传空串 = 直连）
#   -NoPublish 只录不写官网仓（原始产物留在 <Cache>/raw/<runId>）
#   -Ffmpeg    录屏用的 ffmpeg（要带 gfxcapture，即 8.1 以上）；默认依次取 FUSHI_CAPTURE_FFMPEG、PATH
#   -Encoder   nvenc（默认，显卡编码）或 x264（没有 N 卡时用，4K 60 帧吃 CPU）
#   -Uv        更新视频的素材夹具目录（uv-* 场景用；布局见 integration_test/site_preview_update_video_scenes.dart；
#              带 library/library.json 时首页与书架用它播种，不下载公有领域素材）
param(
  [Parameter(Mandatory = $true)][string]$Site,
  [string]$Only = "",
  [string]$Cache = "",
  [string]$Proxy = "http://127.0.0.1:7890",
  [switch]$NoPublish,
  [string]$Uv = "",
  [string]$Ffmpeg = $env:FUSHI_CAPTURE_FFMPEG,
  [ValidateSet("nvenc", "x264")][string]$Encoder = "nvenc"
)

$ErrorActionPreference = "Stop"
$AppRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
Set-Location $AppRoot
$Site = (Resolve-Path $Site).Path
if (-not (Test-Path (Join-Path $Site "public\index.html"))) {
  throw "$Site 不像官网仓（没有 public/index.html）"
}
if ([string]::IsNullOrWhiteSpace($Cache)) { $Cache = Join-Path $AppRoot "build\site_previews" }
New-Item -ItemType Directory -Force $Cache | Out-Null
$Cache = (Resolve-Path $Cache).Path
if ($Cache -match '[^\x00-\x7F]') { throw "-Cache 路径含非 ASCII 字符：$Cache" }

$repoRoot = Split-Path -Parent $AppRoot.Path
. (Join-Path $repoRoot 'tool/flutter_sdk_env.ps1')
$env:FUSHI_FLUTTER = Use-FushiFlutterSdk -RepoRoot $repoRoot
$dart = Join-Path $env:FLUTTER_ROOT 'bin\dart.bat'
$proxyArgs = if ([string]::IsNullOrWhiteSpace($Proxy)) { @() } else { @("--proxy", $Proxy) }
if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { throw "PATH 上没有 ffmpeg" }

# 场景名以 scenes.json 为准：写错的名字以前会静默什么都不录，漏登记的录屏场景会被当成离屏跑。
$registry = (Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot "scenes.json") | ConvertFrom-Json).scenes
$onlyList = @($Only -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$unknown = @($onlyList | Where-Object { -not $registry.PSObject.Properties[$_] })
if ($unknown.Count -gt 0) { throw "未登记的场景：$($unknown -join ', ')（见 tool/site_previews/scenes.json）" }
$selected = if ($onlyList.Count -gt 0) { $onlyList } else { @('overview', 'video', 'manga', 'gal', 'audiobook') }
$wantRecording = @($selected | Where-Object { $registry.$_.record }).Count -gt 0
$wantLibrary = @($selected | Where-Object { $registry.$_.library }).Count -gt 0

if ($wantRecording) {
  if ([string]::IsNullOrWhiteSpace($Ffmpeg)) { $Ffmpeg = (Get-Command ffmpeg).Source }
  if (-not (Get-Command $Ffmpeg -ErrorAction SilentlyContinue)) { throw "找不到录屏用的 ffmpeg：$Ffmpeg" }
  $caps = (& $Ffmpeg -hide_banner -filters 2>$null) -join "`n"
  if ($caps -notmatch '\bgfxcapture\b') {
    throw "$Ffmpeg 没有 gfxcapture 滤镜（要 ffmpeg 8.1 以上）。下载 win64-gpl 构建后设 FUSHI_CAPTURE_FFMPEG 或传 -Ffmpeg"
  }
}

function Invoke-Checked([string]$what, [scriptblock]$block) {
  Write-Host "== $what"
  & $block
  if ($LASTEXITCODE -ne 0) { throw "$what 失败（exit $LASTEXITCODE）" }
}

$demoDir = Join-Path $Cache "demo"
$libraryDir = Join-Path $Cache "library"
Invoke-Checked "抽取官网 demo 夹具" { & $dart tool/site_previews/extract_demo_fixtures.dart --site $Site --out $demoDir }
# 更新视频自带书库（<Uv>/library/library.json）就用它：对外视频里的书尽量用二次元作品，
# 素材来自本机书库、不入仓库；官网截图不传 -Uv，仍用公有领域 / CC 素材。
$ownLibrary = if ($Uv) { Join-Path $Uv "library" } else { "" }
if ($ownLibrary -and (Test-Path (Join-Path $ownLibrary "library.json"))) {
  $libraryDir = (Resolve-Path $ownLibrary).Path -replace '\\', '/'
  Write-Host "== 书库素材：$libraryDir"
} elseif ($wantLibrary) {
  # -Proxy "" = 直连（代理没开时）：空值不能跟在 --proxy 后面（下载脚本按用法错误退出 64）。
  $proxyArgs = if ([string]::IsNullOrWhiteSpace($Proxy)) { @() } else { @('--proxy', $Proxy) }
  Invoke-Checked "下载公有领域库素材" { & $dart tool/site_previews/fetch_library_fixtures.dart --out $libraryDir @proxyArgs }
}

# 录屏窗口：在主显示器内隐形（见 windows/runner/startup_reveal_policy.h）；只拍全貌时停在屏外。
Remove-Item Env:FUSHI_TEST_TOPMOST -ErrorAction SilentlyContinue
if ($wantRecording) {
  Add-Type -Namespace SitePreview -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern uint GetDpiForSystem();
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
[UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate uint PowerCallback(IntPtr context, uint type, IntPtr setting);
[StructLayout(LayoutKind.Sequential)] struct PowerSubscription { public PowerCallback Callback; public IntPtr Context; }
[DllImport("powrprof.dll")] static extern uint PowerSettingRegisterNotification(ref Guid setting, uint flags, ref PowerSubscription recipient, out IntPtr handle);
[DllImport("powrprof.dll")] static extern uint PowerSettingUnregisterNotification(IntPtr handle);
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct DisplayDevice {
  public int Size;
  [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
  [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Text;
  public int Flags;
  [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Id;
  [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Key;
}
[DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevicesW(string device, uint index, ref DisplayDevice info, uint flags);
// 有没有真的接着显示器。关掉显示器电源后系统仍报「亮」、分辨率也还在，但输出上没有设备，DWM 几乎不合成。
public static bool MonitorAttached() {
  for (uint i = 0; ; i++) {
    var adapter = new DisplayDevice { Size = Marshal.SizeOf(typeof(DisplayDevice)) };
    if (!EnumDisplayDevicesW(null, i, ref adapter, 0)) return false;
    var monitor = new DisplayDevice { Size = Marshal.SizeOf(typeof(DisplayDevice)) };
    if ((adapter.Flags & 1) != 0 && EnumDisplayDevicesW(adapter.Name, 0, ref monitor, 0)) return true;
  }
}
// 显示器状态（GUID_CONSOLE_DISPLAY_STATE）：0 熄灭、1 亮、2 变暗；登记后系统立刻回报当前值。读不到返回 -1。
public static int DisplayState() {
  var got = new System.Threading.ManualResetEventSlim();
  int state = -1;
  var sub = new PowerSubscription { Callback = (c, t, p) => { state = Marshal.ReadInt32(p, 20); got.Set(); return 0; } };
  var id = new Guid("6fe69556-704a-47a0-8f24-c28d936fda47");
  IntPtr handle;
  if (PowerSettingRegisterNotification(ref id, 2, ref sub, out handle) != 0) return -1;
  got.Wait(2000);
  PowerSettingUnregisterNotification(handle);
  GC.KeepAlive(sub.Callback);
  return state;
}
'@
  [void][SitePreview.Native]::SetProcessDPIAware()
  $scale = [SitePreview.Native]::GetDpiForSystem() / 96.0
  $screenW = [SitePreview.Native]::GetSystemMetrics(0)
  $screenH = [SitePreview.Native]::GetSystemMetrics(1)
  # 窗口必须整个落在屏内：伸出去的部分会被 DWM 裁成黑块。最宽 1440、最高 1000 逻辑像素。
  $needW = [int][Math]::Ceiling(1440 * $scale) + 40
  $needH = [int][Math]::Ceiling(1000 * $scale) + 40
  if ($screenW -lt $needW -or $screenH -lt $needH) {
    throw "主显示器 ${screenW}x${screenH}（缩放 $scale）放不下 1440x810 / 760x1000 逻辑像素的录制窗口"
  }
  $env:FUSHI_TEST_CLOAKED = "1"
  # 显示器熄着时 DWM 不合成，gfxcapture 一帧都拿不到。先挡住闲置熄屏（ES_CONTINUOUS |
  # ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED，只管本进程活着的这段时间，不改电源设置）；
  # 已经熄了的，ES_* 点不亮，要发一次原地鼠标输入唤醒。手动锁屏仍然挡不住。
  [void][SitePreview.Native]::SetThreadExecutionState([uint32]2147483651)
  if ([SitePreview.Native]::DisplayState() -eq 0) {
    Write-Host "== 显示器已熄灭，点亮后再录"
    [SitePreview.Native]::mouse_event(1, 0, 1, 0, [UIntPtr]::Zero)
    [SitePreview.Native]::mouse_event(1, 0, -1, 0, [UIntPtr]::Zero)
    for ($i = 0; $i -lt 20 -and -not ([SitePreview.Native]::DisplayState() -ne 0 -and [SitePreview.Native]::MonitorAttached()); $i++) { Start-Sleep -Milliseconds 500 }
    if ([SitePreview.Native]::DisplayState() -eq 0) { throw "显示器点不亮（已锁屏？），录不到画面" }
  }
  if (-not [SitePreview.Native]::MonitorAttached()) { throw "没有开着的显示器（电源关了或线没接），系统不合成画面，录不到东西；打开显示器再录" }
  $visibleArg = "-Visible "
  $placement = "屏内隐形"
} else {
  Remove-Item Env:FUSHI_TEST_CLOAKED -ErrorAction SilentlyContinue
  $visibleArg = ""
  $placement = "离屏"
}

$runId = "site-preview-" + (Get-Date -Format "yyyyMMdd-HHmmss")
$rawDir = Join-Path $Cache "raw\$runId"
New-Item -ItemType Directory -Force $rawDir | Out-Null
$defines = @(
  "SITE_PREVIEW_OUT=$rawDir",
  "SITE_PREVIEW_DEMO=$demoDir",
  "SITE_PREVIEW_LIBRARY=$libraryDir",
  "SITE_PREVIEW_ONLY=$Only",
  "SITE_PREVIEW_UV=$Uv",
  "SITE_PREVIEW_ENCODER=$Encoder"
)
if ($wantRecording) { $defines += "SITE_PREVIEW_FFMPEG=$((Get-Command $Ffmpeg).Source -replace '\\', '/')" }
$defineLiteral = ($defines | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ","
# 经本机重活租约跑 runner；-DartDefine 必须以数组传，用 EncodedCommand 免去转义。
$inner = "& '$AppRoot\tool\run_windows_itest.ps1' integration_test/site_preview_capture_itest.dart $visibleArg-RunId '$runId' -Proxy '$Proxy' -DartDefine @($defineLiteral)"
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))
Write-Host "== 录制（runId=$runId，窗口 $placement）"
& $dart tool/heavy.dart -- powershell -NoProfile -NonInteractive -OutputFormat Text -ExecutionPolicy Bypass -EncodedCommand $encoded
$evidence = Join-Path $AppRoot ".codex-test\windows-itest\$runId"
$code = Get-Content (Join-Path $evidence "exit-code.txt") -ErrorAction SilentlyContinue
if ("$code".Trim() -ne "0") {
  Select-String -Path (Join-Path $evidence "command.log") -Pattern '\[site-preview\]|Expected|Actual|FAILED|Exception|error' |
    Select-Object -Last 40 | ForEach-Object { $_.Line }
  throw "录制失败（exit $code），日志：$evidence\command.log"
}

if ($NoPublish) {
  Write-Host "原始产物：$rawDir"
  exit 0
}
Invoke-Checked "后期并写入官网仓" { & $dart tool/site_previews/postprocess.dart --raw $rawDir --site $Site }
Write-Host "完成。去 $Site 看 git status / git diff，确认后提交。"
