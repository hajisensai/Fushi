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
