# Runs a Fushi Windows integration test in an isolated background runner.
#
# The script never touches user-owned Fushi instances (e.g.
# D:\APP\Fushi\fushi.exe) or IDE dart/flutter processes: those are only recorded
# as evidence. An existing process at the exact Debug output path blocks a new
# run; a build-directory path never proves that a process belongs to a test.
# No pre-existing process is terminated. The runner starts with a unique run id,
# and captures only new Debug processes descended from its own launcher, with
# off-screen window mode,
# isolated app data/log/temp roots, and an isolated WebView2 profile.
#
# Usage (from fushi/):
#   .\tool\run_windows_itest.ps1
#   .\tool\run_windows_itest.ps1 integration_test\app_smoke_test.dart
#   .\tool\run_windows_itest.ps1 -DryRun integration_test\app_smoke_test.dart
#   .\tool\run_windows_itest.ps1 -Visible integration_test\app_smoke_test.dart
#   .\tool\run_windows_itest.ps1 -Mode profile integration_test\music_scroll_perf_itest.dart
#   .\tool\run_windows_itest.ps1 -Proxy http://<host>:<port> integration_test\app_smoke_test.dart
#
# FFI / native-assets: `flutter test -d windows` runs native build hooks
# (sqlite3 / fushidicts). The runner isolates the app-under-test's runtime data
# by redirecting APPDATA/LOCALAPPDATA/TEMP/USERPROFILE, but it pins PUB_CACHE to
# the real cache so the build toolchain keeps resolving packages, and routes
# downloads through -Proxy (default none; when given it is applied only if the
# parent has no proxy and a quick TCP probe succeeds).
#
# Both modes are non-blocking: the window is always non-activating
# (WS_EX_NOACTIVATE) and never steals the user's foreground/keyboard focus.
#   default   -> window stays OFF-SCREEN; captured via PrintWindow (grabs the
#                window's own composited content even off-screen/occluded). Fully
#                invisible. Try this first.
#   -Visible  -> same non-activating window placed ON-SCREEN (FUSHI_TEST_ONSCREEN)
#                so DWM composes it for a faithful capture if the off-screen
#                PrintWindow grab comes back blank for the WGC WebView region. It
#                shows in a corner but does NOT take focus — keep using other apps.
# Screenshots land in <evidenceDir>\screenshots\shot-NN.png (-Visible also writes
# shot-NN-screen.png via CopyFromScreen).
param(
  [string]$Target = "integration_test\desktop_settings_smoke_test.dart",
  [string]$EvidenceRoot = "",
  [string]$RunId = "",
  [string]$Proxy = "",
  [switch]$DryRun,
  [switch]$Visible,
  # DRM live tests (Netflix / PlayReady in WebView2): the Media Foundation CDM
  # needs the REAL per-user LOCALAPPDATA / USERPROFILE / TEMP (measured: redirecting
  # any one of them alone breaks hardware PlayReady with Netflix D7702/D7703
  # 0x80070003 path-not-found). -KeepUserDirs keeps those three real while still
  # isolating APPDATA (the app DB) and the WebView2 profile.
  [switch]$KeepUserDirs,
  # Extra --dart-define=KEY=VALUE pairs forwarded to `flutter test` (e.g.
  # -DartDefine FUSHI_PROBE_EPUB=D:/books/x.epub for the real-book probes).
  [string[]]$DartDefine = @(),
  # tool/dist_test.dart --itest: launch this prebuilt Debug binary with
  # `flutter drive --use-application-binary` instead of building -Target
  # (`flutter test -d windows` rebuilds every file from a fresh temporary
  # entry point: 80-130 s a file). The test root then reaches the app through
  # the environment only (a dart-define cannot change a built binary).
  [string]$ApplicationBinary = "",
  # With -ApplicationBinary: the test file of the generated entry this launch
  # runs (FUSHI_DIST_ITEST, see tool/dist_test/itest_entry.sh).
  [string]$DistItest = "",
  # Build mode of the app under test. `debug` (default) runs `flutter test -d
  # windows`; `profile` runs `flutter drive --profile` with the same isolation,
  # for frame-time probes whose build-phase numbers are only meaningful AOT.
  [ValidateSet("debug", "profile")]
  [string]$Mode = "debug"
)

$ErrorActionPreference = "Stop"

# An integration test is heavy work: the whole script runs in the machine's
# scheduler (its isolated user directories, set further down, would hide it).
# `powershell -File` takes no array, so the defines travel in the environment.
if (-not $DryRun) {
  . (Join-Path $PSScriptRoot "..\..\tool\heavy_enter.ps1")
  if (-not (Get-HeavySkipReason)) {
    $bound = @{} + $PSBoundParameters
    $bound.Remove("DartDefine")
    $env:FUSHI_ITEST_DART_DEFINES = $DartDefine -join "`n"
    try {
      $code = Invoke-ThroughHeavy -Script $PSCommandPath -Arguments (ConvertTo-HeavyArguments $bound)
    } finally {
      Remove-Item Env:FUSHI_ITEST_DART_DEFINES -ErrorAction SilentlyContinue
    }
    if ($null -ne $code) { exit $code }
  } elseif ($env:FUSHI_ITEST_DART_DEFINES) {
    $DartDefine = $env:FUSHI_ITEST_DART_DEFINES -split "`n"
    Remove-Item Env:FUSHI_ITEST_DART_DEFINES
  }
}

# Resolve the real pub cache location BEFORE we redirect LOCALAPPDATA below.
# `flutter test -d windows` runs native-assets build hooks (sqlite3 / fushidicts
# FFI) that must resolve packages from the populated pub cache. Dart resolves the
# cache via PUB_CACHE, falling back to %LOCALAPPDATA%\Pub\Cache on Windows. Since
# the runner redirects LOCALAPPDATA to an empty isolated dir (to isolate the
# app-under-test's runtime data), the build toolchain would otherwise lose its
# cache and try to re-download — which fails offline / behind a flaky GitHub.
# Pinning PUB_CACHE to the resolved real location keeps the build toolchain's
# cache intact while the app under test still gets its isolated LOCALAPPDATA.
function Resolve-PubCachePath {
  if (-not [string]::IsNullOrWhiteSpace($env:PUB_CACHE)) {
    return $env:PUB_CACHE
  }
  if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
    return (Join-Path $env:LOCALAPPDATA "Pub\Cache")
  }
  return ""
}
$RealPubCache = Resolve-PubCachePath

# Decide whether to inject HTTPS_PROXY / HTTP_PROXY for the child build. Native
# assets download prebuilt binaries from GitHub / pub. We never override a
# proxy the parent already set (caller wins), and we never force a dead proxy:
# an explicit -Proxy is only applied when a quick TCP probe confirms it is
# actually listening. Default is no proxy (this machine connects directly).
function Test-ProxyReachable {
  param([Parameter(Mandatory = $true)][string]$ProxyUrl)
  try {
    $uri = [System.Uri]$ProxyUrl
  } catch {
    return $false
  }
  $proxyHost = $uri.Host
  $proxyPort = if ($uri.Port -gt 0) { $uri.Port } else { 80 }
  $client = New-Object System.Net.Sockets.TcpClient
  try {
    $async = $client.BeginConnect($proxyHost, $proxyPort, $null, $null)
    if (-not $async.AsyncWaitHandle.WaitOne(500)) {
      return $false
    }
    $client.EndConnect($async)
    return $client.Connected
  } catch {
    return $false
  } finally {
    $client.Close()
  }
}

# Effective proxy = parent's existing proxy if set, else the (probed) -Proxy.
$ParentProxy = if (-not [string]::IsNullOrWhiteSpace($env:HTTPS_PROXY)) {
  $env:HTTPS_PROXY
} elseif (-not [string]::IsNullOrWhiteSpace($env:HTTP_PROXY)) {
  $env:HTTP_PROXY
} else {
  ""
}
$EffectiveProxy = ""
if (-not [string]::IsNullOrWhiteSpace($ParentProxy)) {
  $EffectiveProxy = $ParentProxy
} elseif (-not [string]::IsNullOrWhiteSpace($Proxy)) {
  if (Test-ProxyReachable -ProxyUrl $Proxy) {
    $EffectiveProxy = $Proxy
  }
}

function ConvertTo-CommandArgument {
  param([Parameter(Mandatory = $true)][string]$Value)
  if ($Value -notmatch '[\s"]') {
    return $Value
  }
  return '"' + ($Value -replace '"', '\"') + '"'
}

function Write-JsonFile {
  param(
    [Parameter(Mandatory = $true)]$Value,
    [Parameter(Mandatory = $true)][string]$Path,
    [switch]$AsArray
  )
  if ($AsArray) {
    $arrayValue = @($Value)
    if ($arrayValue.Count -eq 0) {
      "[]" | Out-File -LiteralPath $Path -Encoding UTF8
      return
    }
    $jsonValue = $arrayValue
  } else {
    $jsonValue = $Value
  }
  ConvertTo-Json -InputObject $jsonValue -Depth 8 |
    Out-File -LiteralPath $Path -Encoding UTF8
}

function Test-RunnerProcessAncestry {
  param(
    [int]$ParentProcessId,
    [int]$LauncherProcessId
  )
  if ($LauncherProcessId -le 0) { return $false }
  $ancestorId = $ParentProcessId
  $seen = @{}
  for ($depth = 0; $depth -lt 32 -and $ancestorId -gt 0; $depth++) {
    if ($ancestorId -eq $LauncherProcessId) { return $true }
    if ($seen.ContainsKey($ancestorId)) { return $false }
    $seen[$ancestorId] = $true
    $ancestor = Get-CimInstance Win32_Process `
      -Filter "ProcessId = $ancestorId" -ErrorAction SilentlyContinue
    if ($null -eq $ancestor) { return $false }
    $ancestorId = [int]$ancestor.ParentProcessId
  }
  return $false
}

function Get-FushiProcessSnapshot {
  param(
    [Parameter(Mandatory = $true)][string]$CurrentRunId,
    [Parameter(Mandatory = $true)][string]$ExpectedRunnerPath,
    [int[]]$BeforeProcessIds = @(),
    [int]$LauncherProcessId = 0
  )
  $processes = @(Get-Process -Name "fushi" -ErrorAction SilentlyContinue)
  $byId = @{}
  foreach ($process in $processes) {
    $byId[[int]$process.Id] = $process
  }

  $cimProcesses = @(
    Get-CimInstance Win32_Process -Filter "Name = 'fushi.exe'" `
      -ErrorAction SilentlyContinue
  )
  $snapshot = foreach ($cim in $cimProcesses) {
    $id = [int]$cim.ProcessId
    $process = $byId[$id]
    $path = [string]$cim.ExecutablePath
    $matchesRunnerPath = [string]::Equals($path, $ExpectedRunnerPath,
      [System.StringComparison]::OrdinalIgnoreCase)
    $isRunner = $matchesRunnerPath -and ($BeforeProcessIds -notcontains $id) -and
      (Test-RunnerProcessAncestry -ParentProcessId ([int]$cim.ParentProcessId) `
        -LauncherProcessId $LauncherProcessId)
    [pscustomobject]@{
      runId = $CurrentRunId
      pid = $id
      path = $path
      commandLine = [string]$cim.CommandLine
      parentProcessId = [int]$cim.ParentProcessId
      creationDate = [string]$cim.CreationDate
      mainWindowTitle = if ($process) { [string]$process.MainWindowTitle } else { "" }
      mainWindowHandle = if ($process) { [string]$process.MainWindowHandle } else { "" }
      isExpectedRunnerPath = $matchesRunnerPath
      isTestRunner = $isRunner
    }
  }
  return @($snapshot)
}

function Add-RunnerSnapshot {
  param(
    [System.Collections.ArrayList]$RunnerRecords,
    [array]$Snapshot
  )
  if ($null -eq $Snapshot) {
    return
  }
  foreach ($process in $Snapshot) {
    if (-not $process.isTestRunner) {
      continue
    }
    $alreadyRecorded = $false
    foreach ($record in $RunnerRecords) {
      if ($record.pid -eq $process.pid) {
        $alreadyRecorded = $true
        break
      }
    }
    if (-not $alreadyRecorded) {
      [void]$RunnerRecords.Add($process)
    }
  }
}

# Native interop for window screenshots. PrintWindow with PW_RENDERFULLCONTENT
# (2) captures DirectComposition / WGC content even when the window is occluded
# or off-screen (best-effort, may still be blank for the WebView texture).
# CopyFromScreen grabs the real composited pixels when the window is on-screen
# (-Visible mode), which is the only path that reliably captures the WebView.
try {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class FushiWinShot {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
  [DllImport("user32.dll", SetLastError = true)]
  [return: MarshalAs(UnmanagedType.Bool)]
  public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")]
  [return: MarshalAs(UnmanagedType.Bool)]
  public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint nFlags);
}
'@ -ErrorAction Stop
} catch {
  # Type already loaded in this session, or compilation unavailable; capture is
  # best-effort and never fails the run.
}
try { Add-Type -AssemblyName System.Drawing -ErrorAction Stop } catch { }

# The test child's stdout / stderr go straight to files while it runs, never
# into PowerShell memory. Before this, both pipes were read to the end into
# strings and only written after exit: a child that kept printing (a failed test that never
# exits and logs every frame) grew the runner to its memory cap and killed it
# with OutOfMemoryException, leaving no output on disk to diagnose. Past
# $CapBytes the rest is still read (so the child never blocks on a full pipe)
# but discarded, with a marker line. Files are flushed per chunk, so a run that
# is killed still leaves what it printed.
function Start-PipeCapture {
  param(
    [Parameter(Mandatory = $true)][System.IO.Stream]$Source,
    [Parameter(Mandatory = $true)][string]$Path,
    [long]$CapBytes = 256MB
  )
  if ($null -eq ('FushiPipeCapture' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Threading.Tasks;
public static class FushiPipeCapture {
  public static Task Start(Stream source, string path, long capBytes) {
    return Task.Run(() => {
      byte[] buffer = new byte[81920];
      long written = 0;
      bool capped = false;
      using (FileStream file = new FileStream(
          path, FileMode.Create, FileAccess.Write, FileShare.ReadWrite)) {
        int n;
        while ((n = source.Read(buffer, 0, buffer.Length)) > 0) {
          if (capped) continue;
          int take = (int)Math.Min((long)n, capBytes - written);
          file.Write(buffer, 0, take);
          written += take;
          if (take < n) {
            capped = true;
            byte[] marker = Encoding.UTF8.GetBytes(
                "\n[itest] output capped at " + capBytes +
                " bytes; the rest was read and discarded\n");
            file.Write(marker, 0, marker.Length);
          }
          file.Flush();
        }
      }
    });
  }
}
'@
  }
  return [FushiPipeCapture]::Start($Source, $Path, $CapBytes)
}

# Appends a captured stream to command.log under "[<Header>]" by streaming the
# file (constant memory), then deletes the capture. Empty captures are skipped.
function Add-CapturedOutput {
  param(
    [Parameter(Mandatory = $true)][string]$LogPath,
    [Parameter(Mandatory = $true)][string]$Header,
    [Parameter(Mandatory = $true)][string]$CapturePath
  )
  if (-not (Test-Path -LiteralPath $CapturePath)) { return }
  if ((Get-Item -LiteralPath $CapturePath).Length -gt 0) {
    $log = [System.IO.File]::Open($LogPath, 'Append', 'Write', 'ReadWrite')
    try {
      $head = [System.Text.Encoding]::UTF8.GetBytes("`n[$Header]`n")
      $log.Write($head, 0, $head.Length)
      $in = [System.IO.File]::OpenRead($CapturePath)
      try { $in.CopyTo($log) } finally { $in.Dispose() }
    } finally {
      $log.Dispose()
    }
  }
  Remove-Item -LiteralPath $CapturePath -Force
}

function Get-RunnerWindowHandle {
  param([array]$Snapshot)
  if ($null -eq $Snapshot) { return [IntPtr]::Zero }
  foreach ($process in $Snapshot) {
    if (-not $process.isTestRunner) { continue }
    $raw = [string]$process.mainWindowHandle
    if ([string]::IsNullOrWhiteSpace($raw) -or $raw -eq "0") { continue }
    try {
      $handle = [IntPtr][int64]$raw
      if ($handle -ne [IntPtr]::Zero) { return $handle }
    } catch { }
  }
  return [IntPtr]::Zero
}

function Save-WindowShot {
  param(
    [Parameter(Mandatory = $true)][IntPtr]$Handle,
    [Parameter(Mandatory = $true)][string]$Path,
    [switch]$ScreenGrab
  )
  try {
    $rect = New-Object 'FushiWinShot+RECT'
    if (-not [FushiWinShot]::GetWindowRect($Handle, [ref]$rect)) { return $false }
    $width = $rect.Right - $rect.Left
    $height = $rect.Bottom - $rect.Top
    if ($width -le 0 -or $height -le 0) { return $false }
    $bitmap = New-Object System.Drawing.Bitmap($width, $height)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
      if ($ScreenGrab) {
        $graphics.CopyFromScreen($rect.Left, $rect.Top, 0, 0,
          (New-Object System.Drawing.Size($width, $height)))
      } else {
        $hdc = $graphics.GetHdc()
        try {
          # PW_RENDERFULLCONTENT = 2
          [void][FushiWinShot]::PrintWindow($Handle, $hdc, 2)
        } finally {
          $graphics.ReleaseHdc($hdc)
        }
      }
      $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
      $graphics.Dispose()
      $bitmap.Dispose()
    }
    return $true
  } catch {
    return $false
  }
}

$AppRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
$RepoRoot = (Resolve-Path -LiteralPath (Join-Path $AppRoot "..")).Path

if ([string]::IsNullOrWhiteSpace($RunId)) {
  $RunId = "win-itest-$((Get-Date).ToString('yyyyMMdd-HHmmss'))-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
}
if ([string]::IsNullOrWhiteSpace($EvidenceRoot)) {
  $EvidenceRoot = Join-Path $AppRoot ".codex-test\windows-itest"
}

$EvidenceDir = Join-Path $EvidenceRoot $RunId
$IsolatedRoot = Join-Path $EvidenceDir "isolated-root"
$Paths = [ordered]@{
  runId = $RunId
  target = $Target
  appRoot = $AppRoot
  repoRoot = $RepoRoot
  evidenceDir = $EvidenceDir
  isolatedRoot = $IsolatedRoot
  appData = Join-Path $IsolatedRoot "appdata"
  localAppData = Join-Path $IsolatedRoot "localappdata"
  temp = Join-Path $IsolatedRoot "temp"
  userProfile = Join-Path $IsolatedRoot "userprofile"
  documents = Join-Path $IsolatedRoot "app-documents"
  appSupport = Join-Path $IsolatedRoot "app-support"
  nativeLogs = Join-Path $IsolatedRoot "logs\native"
  webView2Profile = Join-Path $IsolatedRoot "webview2-profile"
  screenshotDir = Join-Path $EvidenceDir "screenshots"
  expectedRunnerPath = $(if ($Mode -eq "profile") {
      Join-Path $AppRoot "build\windows\x64\runner\Profile\fushi.exe"
    } else {
      Join-Path $AppRoot "build\windows\x64\runner\Debug\fushi.exe"
    })
}

foreach ($path in @(
    $EvidenceDir,
    $Paths.isolatedRoot,
    $Paths.appData,
    $Paths.localAppData,
    $Paths.temp,
    $Paths.userProfile,
    # SHGetKnownFolderPath requires an existing Documents folder for the
    # isolated profile (user exports). Keep it separate from app storage.
    (Join-Path $Paths.userProfile "Documents"),
    $Paths.documents,
    $Paths.appSupport,
    $Paths.nativeLogs,
    $Paths.webView2Profile,
    $Paths.screenshotDir
  )) {
  New-Item -ItemType Directory -Force -Path $path | Out-Null
}

$before = @(Get-FushiProcessSnapshot -CurrentRunId $RunId `
  -ExpectedRunnerPath $Paths.expectedRunnerPath)
$BeforeProcessIds = @($before | ForEach-Object { [int]$_.pid })
$BlockingRunnerProcesses = @($before | Where-Object { $_.isExpectedRunnerPath })
$LauncherProcessId = 0
Write-JsonFile $before (Join-Path $EvidenceDir "process-before.json") -AsArray
Write-JsonFile $Paths (Join-Path $EvidenceDir "paths.json")

function Resolve-FlutterExecutable {
  # The checkout's Flutter SDK entry (fushi/tool/flutter_sdk_store.dart: the
  # installed SDK + this checkout's framework patches and patched engine,
  # recorded in .dart_tool/fushi_flutter_root) when the checkout has the store;
  # the installed SDK is never patched, so any other flutter would test an
  # unpatched framework and the stock engine.
  if (Test-Path -LiteralPath (Join-Path $RepoRoot 'fushi/tool/flutter_sdk_store.dart')) {
    . (Join-Path $RepoRoot 'tool/flutter_sdk_env.ps1')
    return (Use-FushiFlutterSdk -RepoRoot $RepoRoot)
  }
  # An explicit usable SDK wins; otherwise use the caller's selected PATH SDK.
  # Never substitute a machine-local installation with a different Dart version.
  if (-not [string]::IsNullOrWhiteSpace($env:FLUTTER_ROOT)) {
    $fromRoot = Join-Path $env:FLUTTER_ROOT "bin\flutter.bat"
    if (Test-Path -LiteralPath $fromRoot -PathType Leaf) {
      return (Get-Item -LiteralPath $fromRoot).FullName
    }
  }
  $command = Get-Command flutter -CommandType Application -ErrorAction SilentlyContinue |
    Select-Object -First 1
  if ($null -ne $command -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
    return $command.Source
  }
  throw 'Flutter SDK not found. Set FLUTTER_ROOT to an SDK containing bin\flutter.bat, or add the required Flutter SDK bin directory to PATH.'
}
$FlutterExe = Resolve-FlutterExecutable

$flutterArgs = @(
  "test",
  $Target,
  "-d",
  "windows",
  "--no-pub",
  "--dart-define=FUSHI_TEST_ROOT=$($Paths.isolatedRoot)",
  "--dart-define=FUSHI_TEST_RUN_ID=$RunId"
)
if ($Mode -eq "profile") {
  $flutterArgs = @(
    "drive",
    "--profile",
    "--no-pub",
    "-d",
    "windows",
    "--driver=test_driver/integration_test.dart",
    "--target=$Target",
    "--dart-define=FUSHI_TEST_ROOT=$($Paths.isolatedRoot)",
    "--dart-define=FUSHI_TEST_RUN_ID=$RunId"
  )
}
foreach ($d in $DartDefine) { $flutterArgs += "--dart-define=$d" }
if (-not [string]::IsNullOrWhiteSpace($ApplicationBinary)) {
  $flutterArgs = @(
    "drive",
    "--no-pub",
    "-d",
    "windows",
    "--driver=test_driver/integration_test.dart",
    "-t",
    $Target,
    "--use-application-binary=$ApplicationBinary"
  )
}
# The run loads (and bundles) the prebuilt native libraries: Flutter starts
# through fushi/tool/ensure_native_libs.dart, which makes them match this
# source (preparing them when not; exit 69 when it cannot) and runs Flutter
# under the same hold of this checkout's worktree lock
# (test_flow/host_native_libs.dart runWithHostNativeLibs). The app's isolated
# user directories go to Flutter alone (--env): the check and a build keep
# this user's, where cargo / rustup find their toolchain.
$isolatedUserDirs = [ordered]@{ APPDATA = $Paths.appData }
if (-not $KeepUserDirs) {
  $isolatedUserDirs["LOCALAPPDATA"] = $Paths.localAppData
  $isolatedUserDirs["TEMP"] = $Paths.temp
  $isolatedUserDirs["TMP"] = $Paths.temp
  $isolatedUserDirs["USERPROFILE"] = $Paths.userProfile
}
# No cmd.exe of our own in front of the arguments (--dart-define values with %
# or ^): dart.exe is started directly (no cmd /c, not dart.bat), so they get
# only what Windows gives flutter.bat when Dart starts it, the same as when a
# user types `flutter test ...` themselves.
$DartExe = Join-Path (Split-Path -Parent $FlutterExe) "cache\dart-sdk\bin\dart.exe"
if (-not (Test-Path -LiteralPath $DartExe -PathType Leaf)) {
  throw "Dart SDK of $FlutterExe not found at $DartExe (run '$FlutterExe --version' once to fetch it)."
}
$launchArgs = @((Join-Path $AppRoot "tool\ensure_native_libs.dart")) +
  @($isolatedUserDirs.GetEnumerator() | ForEach-Object { "--env=$($_.Key)=$($_.Value)" }) +
  @("--", $FlutterExe) + @($flutterArgs)
$launchArgLine = (@($launchArgs) | ForEach-Object { ConvertTo-CommandArgument $_ }) -join ' '
$commandLine = "$(ConvertTo-CommandArgument $DartExe) $launchArgLine"
$commandLog = Join-Path $EvidenceDir "command.log"
$runnerInfoPath = Join-Path $EvidenceDir "runner-info.json"

@(
  "[itest] runId=$RunId",
  "[itest] target=$Target",
  "[itest] evidenceDir=$EvidenceDir",
  "[itest] user Fushi instances before=$($before.Count)",
  "[itest] command=$commandLine",
  "[itest] pubCache=$RealPubCache",
  "[itest] proxy=$(if ([string]::IsNullOrWhiteSpace($EffectiveProxy)) { '(none)' } else { $EffectiveProxy })",
  "[itest] mode=$Mode",
  "[itest] dryRun=$($DryRun.IsPresent)",
  "[itest] visible=$($Visible.IsPresent)",
  "[itest] keepUserDirs=$($KeepUserDirs.IsPresent)"
) | Out-File -LiteralPath $commandLog -Encoding UTF8

$runnerRecords = [System.Collections.ArrayList]::new()
Write-JsonFile ([pscustomobject]@{
  runId = $RunId
  dryRun = $DryRun.IsPresent
  expectedRunnerPath = $Paths.expectedRunnerPath
  records = @()
}) $runnerInfoPath

$exitCode = 0
if ($DryRun) {
  Add-Content -LiteralPath $commandLog -Value "[itest] dry run: runner not started"
} elseif ($BlockingRunnerProcesses.Count -gt 0) {
  # BUG-2486: even an exact Debug binary may be a user-owned manual session.
  # Refuse the conflicting build instead of guessing ownership and killing it.
  $exitCode = 1
  foreach ($existing in $BlockingRunnerProcesses) {
    $blockedMessage = "[itest] blocked: existing process pid=$($existing.pid) " +
      "uses Debug output $($existing.path); no process was terminated."
    Add-Content -LiteralPath $commandLog -Value $blockedMessage
    Write-Host $blockedMessage -ForegroundColor Red
  }
} else {
  $oldHidden = $env:FUSHI_TEST_HIDDEN
  $oldOnscreen = $env:FUSHI_TEST_ONSCREEN
  $oldRoot = $env:FUSHI_TEST_ROOT
  $oldRunId = $env:FUSHI_TEST_RUN_ID
  $oldWebView2 = $env:FUSHI_WEBVIEW2_USER_DATA_FOLDER
  $oldAppData = $env:APPDATA
  $oldLocalAppData = $env:LOCALAPPDATA
  $oldTemp = $env:TEMP
  $oldTmp = $env:TMP
  $oldUserProfile = $env:USERPROFILE
  $oldPubCache = $env:PUB_CACHE
  $oldHttpsProxy = $env:HTTPS_PROXY
  $oldHttpProxy = $env:HTTP_PROXY
  try {
    # Always keep FUSHI_TEST_HIDDEN set: it makes the window non-activating
    # (WS_EX_NOACTIVATE), so the app NEVER steals the user's foreground/keyboard
    # focus in either mode. -Visible additionally sets FUSHI_TEST_ONSCREEN to
    # place that same non-activating window on-screen (composed for a faithful
    # screenshot); the default leaves it off-screen (fully invisible). Both are
    # non-blocking — the user keeps using other apps the whole time.
    $env:FUSHI_TEST_HIDDEN = "1"
    if ($Visible) {
      $env:FUSHI_TEST_ONSCREEN = "1"
    } else {
      Remove-Item Env:\FUSHI_TEST_ONSCREEN -ErrorAction SilentlyContinue
    }
    $env:FUSHI_TEST_ROOT = $Paths.isolatedRoot
    $env:FUSHI_TEST_RUN_ID = $RunId
    $env:FUSHI_WEBVIEW2_USER_DATA_FOLDER = $Paths.webView2Profile
    $env:APPDATA = $Paths.appData
    if (-not $KeepUserDirs) {
      $env:LOCALAPPDATA = $Paths.localAppData
      $env:TEMP = $Paths.temp
      $env:TMP = $Paths.temp
      $env:USERPROFILE = $Paths.userProfile
    }
    # Keep the build toolchain's pub cache reachable despite LOCALAPPDATA redirect.
    if (-not [string]::IsNullOrWhiteSpace($RealPubCache)) {
      $env:PUB_CACHE = $RealPubCache
    }
    # Route native-assets downloads through the reachable proxy (if any).
    if (-not [string]::IsNullOrWhiteSpace($EffectiveProxy)) {
      $env:HTTPS_PROXY = $EffectiveProxy
      $env:HTTP_PROXY = $EffectiveProxy
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $DartExe
    $psi.Arguments = $launchArgLine
    $psi.WorkingDirectory = $AppRoot
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.EnvironmentVariables["FUSHI_TEST_HIDDEN"] = "1"
    if ($Visible) {
      $psi.EnvironmentVariables["FUSHI_TEST_ONSCREEN"] = "1"
    } elseif ($psi.EnvironmentVariables.ContainsKey("FUSHI_TEST_ONSCREEN")) {
      [void]$psi.EnvironmentVariables.Remove("FUSHI_TEST_ONSCREEN")
    }
    $psi.EnvironmentVariables["FUSHI_TEST_ROOT"] = $Paths.isolatedRoot
    $psi.EnvironmentVariables["FUSHI_TEST_RUN_ID"] = $RunId
    if (-not [string]::IsNullOrWhiteSpace($DistItest)) {
      $psi.EnvironmentVariables["FUSHI_DIST_ITEST"] = $DistItest
    }
    $psi.EnvironmentVariables["FUSHI_WEBVIEW2_USER_DATA_FOLDER"] =
      $Paths.webView2Profile
    # The isolated user directories reach Flutter through ensure_native_libs'
    # --env (see $launch); the launcher itself keeps this user's (this
    # process has them redirected above, and ProcessStartInfo copies it).
    $realUserDirs = @{
      APPDATA = $oldAppData; LOCALAPPDATA = $oldLocalAppData; TEMP = $oldTemp
      TMP = $oldTmp; USERPROFILE = $oldUserProfile
    }
    foreach ($name in $isolatedUserDirs.Keys) {
      if ($null -ne $realUserDirs[$name]) {
        $psi.EnvironmentVariables[$name] = $realUserDirs[$name]
      } elseif ($psi.EnvironmentVariables.ContainsKey($name)) {
        [void]$psi.EnvironmentVariables.Remove($name)
      }
    }
    # Pin pub cache so native-assets build hooks resolve packages from the real
    # (populated) cache instead of the empty isolated LOCALAPPDATA.
    if (-not [string]::IsNullOrWhiteSpace($RealPubCache)) {
      $psi.EnvironmentVariables["PUB_CACHE"] = $RealPubCache
    }
    # Pass proxy through to the build/test child for native-assets downloads.
    if (-not [string]::IsNullOrWhiteSpace($EffectiveProxy)) {
      $psi.EnvironmentVariables["HTTPS_PROXY"] = $EffectiveProxy
      $psi.EnvironmentVariables["HTTP_PROXY"] = $EffectiveProxy
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    [void]$process.Start()
    $LauncherProcessId = [int]$process.Id
    $stdoutPath = Join-Path $EvidenceDir "stdout.log"
    $stderrPath = Join-Path $EvidenceDir "stderr.log"
    $stdoutTask = Start-PipeCapture -Source $process.StandardOutput.BaseStream `
      -Path $stdoutPath
    $stderrTask = Start-PipeCapture -Source $process.StandardError.BaseStream `
      -Path $stderrPath

    $shotIteration = 0
    $shotCount = 0
    while (-not $process.HasExited) {
      $snapshot = @(Get-FushiProcessSnapshot -CurrentRunId $RunId `
        -ExpectedRunnerPath $Paths.expectedRunnerPath `
        -BeforeProcessIds $BeforeProcessIds -LauncherProcessId $LauncherProcessId)
      Add-RunnerSnapshot -RunnerRecords $runnerRecords -Snapshot $snapshot
      # Throttled OS screen-grab of the runner window: ~1 shot / 2s, capped at
      # 12. -Visible uses CopyFromScreen (real on-screen pixels incl. WebView);
      # off-screen default falls back to best-effort PrintWindow. Never fatal.
      # dist_test (-ApplicationBinary) reads the verdict, not pixels: no shots.
      if (($shotIteration % 8) -eq 0 -and $shotCount -lt 12 -and
          [string]::IsNullOrWhiteSpace($ApplicationBinary)) {
        $shotHandle = Get-RunnerWindowHandle -Snapshot $snapshot
        if ($shotHandle -ne [IntPtr]::Zero) {
          # PrintWindow is the primary capture: it grabs the window's own
          # composited content even when it is off-screen, behind other windows,
          # or never focused — so it works in both the default off-screen mode
          # and the non-activating on-screen (-Visible) mode without disturbing
          # the user. -Visible additionally saves a CopyFromScreen variant
          # (faithful when the window is on top of its screen region).
          $shotPath = Join-Path $Paths.screenshotDir `
            ("shot-{0:D2}.png" -f $shotCount)
          if (Save-WindowShot -Handle $shotHandle -Path $shotPath) {
            $shotCount++
            Add-Content -LiteralPath $commandLog `
              -Value "[itest] screenshot saved: $shotPath"
          }
          # A cloaked window (FUSHI_TEST_CLOAKED) is not on screen: a screen grab
          # would only photograph the user's desktop.
          if ($Visible -and [string]::IsNullOrEmpty($env:FUSHI_TEST_CLOAKED)) {
            $screenPath = Join-Path $Paths.screenshotDir `
              ("shot-{0:D2}-screen.png" -f $shotCount)
            [void](Save-WindowShot -Handle $shotHandle -Path $screenPath -ScreenGrab)
          }
        }
      }
      $shotIteration++
      Start-Sleep -Milliseconds 250
    }
    Add-Content -LiteralPath $commandLog `
      -Value "[itest] screenshots captured=$shotCount visible=$($Visible.IsPresent)"
    $process.WaitForExit()
    $exitCode = [int]$process.ExitCode

    $stdoutTask.GetAwaiter().GetResult()
    $stderrTask.GetAwaiter().GetResult()
    Add-CapturedOutput -LogPath $commandLog -Header 'stdout' `
      -CapturePath $stdoutPath
    Add-CapturedOutput -LogPath $commandLog -Header 'stderr' `
      -CapturePath $stderrPath
  } catch {
    $exitCode = 1
    Add-Content -LiteralPath $commandLog -Value "`n[script-error]`n$($_ | Out-String)"
  } finally {
    $env:FUSHI_TEST_HIDDEN = $oldHidden
    $env:FUSHI_TEST_ONSCREEN = $oldOnscreen
    $env:FUSHI_TEST_ROOT = $oldRoot
    $env:FUSHI_TEST_RUN_ID = $oldRunId
    $env:FUSHI_WEBVIEW2_USER_DATA_FOLDER = $oldWebView2
    $env:APPDATA = $oldAppData
    $env:LOCALAPPDATA = $oldLocalAppData
    $env:TEMP = $oldTemp
    $env:TMP = $oldTmp
    $env:USERPROFILE = $oldUserProfile
    $env:PUB_CACHE = $oldPubCache
    $env:HTTPS_PROXY = $oldHttpsProxy
    $env:HTTP_PROXY = $oldHttpProxy
  }
}

$after = @(Get-FushiProcessSnapshot -CurrentRunId $RunId `
  -ExpectedRunnerPath $Paths.expectedRunnerPath `
  -BeforeProcessIds $BeforeProcessIds -LauncherProcessId $LauncherProcessId)
Write-JsonFile $after (Join-Path $EvidenceDir "process-after.json") -AsArray
Write-JsonFile ([pscustomobject]@{
  runId = $RunId
  dryRun = $DryRun.IsPresent
  expectedRunnerPath = $Paths.expectedRunnerPath
  records = @($runnerRecords)
}) $runnerInfoPath
$exitCode | Out-File -LiteralPath (Join-Path $EvidenceDir "exit-code.txt") `
  -Encoding ASCII

Write-Host "[itest] evidence: $EvidenceDir" -ForegroundColor Cyan
Write-Host "[itest] exit code: $exitCode" -ForegroundColor Cyan
Write-Host "[itest] observe evidence: $($Paths.screenshotDir)\observe-*.png are authoritative (real pixels, off-screen capable)" -ForegroundColor Cyan
Write-Host "[itest] note: shot-NN.png (PrintWindow) is usually blank for Flutter/WebView; only proves the window exists" -ForegroundColor DarkGray
exit $exitCode
