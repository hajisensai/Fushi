param(
  [string]$Platform = "all",
  [string]$Only = "all",
  [string]$ReportDir = "",
  [switch]$DryRun,
  [switch]$VerboseOutput,
  [switch]$SkipFixtures
)
$ErrorActionPreference = "Stop"

if (-not $DryRun) {
  . (Join-Path $PSScriptRoot '../tool/heavy_enter.ps1')
  $code = Invoke-ThroughHeavy -Script $PSCommandPath -Arguments (ConvertTo-HeavyArguments $PSBoundParameters)
  if ($null -ne $code) { exit $code }
}

$Root = Split-Path -Parent $PSScriptRoot
$AppDir = Join-Path $Root "fushi"
$Dart = "D:\flutter_sdk\flutter_extracted\flutter\bin\dart.bat"
if (-not (Test-Path $Dart)) {
  $Dart = "dart"
}

$argsList = @(
  "run",
  "tool/comprehensive_test_runner.dart",
  "--platform=$Platform",
  "--only=$Only"
)
if ($DryRun) {
  $argsList += "--dry-run"
}
if ($ReportDir) {
  $argsList += "--report-dir=$ReportDir"
}
if ($VerboseOutput) {
  $argsList += "--verbose-output"
}

# Capture only machine counters and fault identities. Event text and WER
# payloads can contain command lines, paths and other private data.
function Write-SmokeDiagnostics {
  param([datetime]$Started, [datetime]$Ended)
  try {
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
    $drive = Get-PSDrive -Name (Get-Item $AppDir).PSDrive.Name -ErrorAction Stop
    Write-Host ("appSmoke after failure: free RAM {0} MiB, free virtual memory {1} MiB, free disk {2} MiB" -f
      [int]($os.FreePhysicalMemory / 1024), [int]($os.FreeVirtualMemory / 1024), [int]($drive.Free / 1MB))
  } catch {
    Write-Host 'appSmoke: resource counters unavailable'
  }
  foreach ($query in @(
    @{LogName='System'; ProviderName='Microsoft-Windows-Resource-Exhaustion-Detector'; Id=2004},
    @{LogName='Application'; ProviderName='Application Error'; Id=1000},
    @{LogName='Application'; ProviderName='Windows Error Reporting'; Id=1001}
  )) {
    $query.StartTime = $Started
    $query.EndTime = $Ended
    try {
      foreach ($event in Get-WinEvent -FilterHashtable $query -ErrorAction Stop) {
        $stamp = $event.TimeCreated.ToUniversalTime().ToString('o')
        if ($event.Id -eq 2004) {
          Write-Host "appSmoke: $stamp system resource exhaustion (2004)"
          continue
        }
        $fields = @{}
        foreach ($item in ([xml]$event.ToXml()).Event.EventData.Data) {
          $fields[$item.Name] = $item.InnerText
        }
        $app, $code = if ($event.Id -eq 1000) {
          $fields.AppName, $fields.ExceptionCode
        } else {
          $fields.P1, $fields.P7
        }
        if ($app -notmatch '^(dart|dartvm|dartaotruntime|cmake|msbuild|cl|link|fushi|cmd)\.exe$') { continue }
        if ($code -notmatch '^(0x)?[a-f0-9]{8}$') { $code = 'unknown' }
        Write-Host "appSmoke: $stamp event=$($event.Id) executable=$app exception=$code"
      }
    } catch {
      if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') {
        Write-Host "appSmoke: event $($query.Id) unavailable"
      }
    }
  }
}

Push-Location $AppDir
try {
  if (-not $SkipFixtures) {
    & $Dart run tool/generate_test_fixtures.dart --output=../.codex-test/fixtures
    if ($LASTEXITCODE -ne 0) {
      exit $LASTEXITCODE
    }
  }
  $started = Get-Date
  $result = 0
  if (-not $DryRun -and $env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_OS -eq 'Windows' -and
      $Platform -eq 'windows' -and $Only -eq 'appSmoke') {
    # BUG-6027: drive exited 255 inside its nested Windows build. Build the
    # actual test entry point in the job shell, keeping compiler output live.
    # The earlier main.dart build is not an integration-test executable.
    Write-Host 'Building Windows appSmoke test entry point'
    & flutter build windows --debug --no-pub --target=integration_test/app_smoke_test.dart
    $result = $LASTEXITCODE
    if ($result -eq 0) {
      $binary = Join-Path $AppDir 'build/windows/x64/runner/Debug/fushi.exe'
      if (-not (Test-Path -LiteralPath $binary -PathType Leaf)) {
        throw "Missing Windows appSmoke executable: $binary"
      }
      $argsList += "--windows-smoke-binary=$binary"
    }
  }
  if ($result -eq 0) {
    & $Dart @argsList
    $result = $LASTEXITCODE
  }
  try {
    if ($result -ne 0 -and $env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_OS -eq 'Windows' -and
        $Platform -eq 'windows' -and $Only -eq 'appSmoke') {
      Write-SmokeDiagnostics -Started $started -Ended (Get-Date)
    }
  } finally {
    exit $result
  }
} finally {
  Pop-Location
}
