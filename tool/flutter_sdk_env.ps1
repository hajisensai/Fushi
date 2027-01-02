# Dot-sourced, not run:
#
#   . (Join-Path $repoRoot 'tool/flutter_sdk_env.ps1')
#   $flutter = Use-FushiFlutterSdk -RepoRoot $repoRoot
#
# Makes this PowerShell process (and everything it starts) use the checkout's
# Flutter SDK entry -- the content-addressed, patched SDK
# fushi/tool/flutter_sdk_store.dart built for this checkout's patch set and
# recorded in <repo>/.dart_tool/fushi_flutter_root: FLUTTER_ROOT is set to it,
# its bin\ goes first on PATH, and the path of its flutter launcher is returned.
# The installed SDK is never patched any more, so a flutter that is not the
# entry's builds without the framework patches and the patched engine.
#
# The record is written by `bash ci/apply-patches.sh` (tool/bootstrap.ps1 runs
# it) and by tool/heavy.dart; a missing or incomplete one throws, never a
# silent fallback to the PATH SDK. Bash twin: tool/flutter_sdk_env.sh.

function Get-FushiFlutterSdkEntry {
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$RepoRoot)

    $record = Join-Path $RepoRoot '.dart_tool/fushi_flutter_root'
    if (-not (Test-Path -LiteralPath $record -PathType Leaf)) {
        throw "$record is missing: this checkout has no Flutter SDK entry yet; run bash ci/apply-patches.sh (or tool/bootstrap.ps1)."
    }
    $entry = ([IO.File]::ReadAllLines($record) | Select-Object -First 1).Trim()
    if (-not $entry -or -not (Test-Path -LiteralPath (Join-Path $entry 'bin/cache/fushi-sdk-entry.json') -PathType Leaf)) {
        throw "$record names '$entry', which is not a complete Flutter SDK entry; run bash ci/apply-patches.sh (or tool/bootstrap.ps1)."
    }
    return [IO.Path]::GetFullPath($entry)
}

function Use-FushiFlutterSdk {
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$RepoRoot)

    $entry = Get-FushiFlutterSdkEntry -RepoRoot $RepoRoot
    $bin = Join-Path $entry 'bin'
    $env:FLUTTER_ROOT = $entry
    $sep = [IO.Path]::PathSeparator
    $rest = @($env:PATH -split [regex]::Escape($sep) | Where-Object { $_ -and ($_.TrimEnd('\', '/') -ne $bin) })
    $env:PATH = (@($bin) + $rest) -join $sep
    $launcher = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'flutter.bat' } else { 'flutter' }
    return (Join-Path $bin $launcher)
}

# The Dart binary of the SDK at $SdkRoot, never its launcher (bin/dart.bat): the
# launcher first takes the SDK's lock, which every checkout on the machine
# shares, and spins for it without a word and without end (shared.bat
# :acquire_lock, BUG-7125). An entry is recorded only once it is built, so there
# is nothing for the launcher to bring up to date.
function Get-FushiSdkDart {
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$SdkRoot)

    $windows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    $dart = Join-Path $SdkRoot ('bin/cache/dart-sdk/bin/' + $(if ($windows) { 'dart.exe' } else { 'dart' }))
    if (-not (Test-Path -LiteralPath $dart -PathType Leaf)) { throw "$dart is missing: the Flutter SDK at $SdkRoot is not complete." }
    return $dart
}

# How to start the flutter tool of $SdkRoot without the launcher, as the launcher
# itself would (bin/internal/shared.bat): the program and its first arguments. An
# SDK without a compiled tool gets the launcher, which makes it.
function Get-FushiFlutterTool {
    [OutputType([string[]])]
    param([Parameter(Mandatory = $true)][string]$SdkRoot)

    $snapshot = Join-Path $SdkRoot 'bin/cache/flutter_tools.snapshot'
    $packages = Join-Path $SdkRoot 'packages/flutter_tools/.dart_tool/package_config.json'
    if ((Test-Path -LiteralPath $snapshot -PathType Leaf) -and (Test-Path -LiteralPath $packages -PathType Leaf)) {
        return @((Get-FushiSdkDart -SdkRoot $SdkRoot), "--packages=$packages", $snapshot)
    }
    $launcher = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'flutter.bat' } else { 'flutter' }
    return @((Join-Path $SdkRoot "bin/$launcher"))
}
