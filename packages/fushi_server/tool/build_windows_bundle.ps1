# Windows counterpart of build_linux_bundle.sh for the steps whose contract lives in the
# source tree. .github/workflows/release-server.yml (job `windows`) checks out an arbitrary
# app commit (`source_sha`) and calls this script from THAT checkout, so a change to how the
# workspace is prepared (2026-11-30: patched packages became path overrides on links that
# must exist before pub get) ships together with the source it applies to, and the workflow
# never runs a new recipe against old sources (or the other way round). Bump
# SERVER_BUILD_FLOOR in tool/server_release_plan.py when the workflow starts calling a
# subcommand older sources do not have.
#
# Usage: pwsh packages/fushi_server/tool/build_windows_bundle.ps1 <subcommand>
#   prepare   ci/apply-patches.sh (patched packages + Flutter SDK patches, BEFORE pub get)
#             + flutter pub get (workspace)
#   verify    every required file of build/fushi_server_win/bundle is there (the list is
#             the source tree's: e.g. lib/pdfium.dll since the server advertises PDF import)
#
# Needs Git for Windows (tool/git_bash.ps1 picks its bash.exe, never the WSL one) and the
# pinned Flutter on PATH (or FUSHI_FLUTTER). `prepare` needs no Python and no native registry:
# preparing the workspace does not depend on which native libraries the bundle carries.
# `verify` reads the registry (python tool/native_crates.py artifacts windows --server), the
# same list build_linux_bundle.sh's cmd_verify uses, instead of naming the libraries here.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('prepare', 'verify')]
    [string]$Command
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
. (Join-Path $root 'tool/git_bash.ps1')

function Invoke-Checked {
    param([string]$What, [scriptblock]$Block)
    & $Block
    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit $LASTEXITCODE)" }
}

function Invoke-Prepare {
    $bash = Resolve-GitBash
    Write-Host "==> patched packages + pub get (workspace) (bash: $bash)"
    Push-Location $root
    try {
        # Before pub get: the root pubspec overrides the patched packages with links this
        # creates. fushi_asr_onnx_ffi pins archive ^4 while the workspace pins ^3.6.1;
        # without the ci/patches/ readBytes->content patch `dart build cli` does not compile.
        Invoke-Checked 'bash ci/apply-patches.sh' { & $bash ci/apply-patches.sh }
    }
    finally {
        Pop-Location
    }
    # pub get (and every later step in this process) on the checkout's Flutter SDK entry
    # (fushi/tool/flutter_sdk_store.dart; FUSHI_FLUTTER only picks the installed SDK it is
    # built from), never the installed SDK itself.
    . (Join-Path $root 'tool/flutter_sdk_env.ps1')
    $flutter = Use-FushiFlutterSdk -RepoRoot $root
    Push-Location (Join-Path $root 'fushi')
    try {
        Invoke-Checked 'flutter pub get' { & $flutter pub get }
    }
    finally {
        Pop-Location
    }
}

# Same contract as build_linux_bundle.sh's cmd_verify, Windows file names. lib/pdfium.dll is
# the pdfium_dart native asset `dart build cli` puts there: the server always advertises PDF
# import (headless_host's pdfBookImporter), so a bundle without it would only fail at runtime
# with unsupportedOnThisHost.
function Invoke-Verify {
    $bundle = Join-Path $root 'build/fushi_server_win/bundle'
    # Every `server: true` library of the registry (name<TAB>artifact<TAB>language per line).
    $python = if (Get-Command python3 -ErrorAction Ignore) { 'python3' } else { 'python' }
    Push-Location $root
    try {
        $rows = @(& $python tool/native_crates.py artifacts windows --server)
        if ($LASTEXITCODE -ne 0) { throw "native_crates.py artifacts windows --server failed (exit $LASTEXITCODE)" }
    }
    finally {
        Pop-Location
    }
    $libs = @($rows | Where-Object { $_ } | ForEach-Object { 'lib/' + ($_ -split "`t")[1] })
    if ($libs.Count -eq 0) { throw 'native_crates.py listed no server libraries for windows' }
    $required = @('bin/fushi_server.exe', 'bin/fushi-anki-sync.exe') + $libs + @(
        'lib/onnxruntime.dll',
        'lib/pdfium.dll',
        'share/fushi/transforms/manifest.json'
    )
    $missing = $false
    foreach ($f in $required) {
        if (Test-Path (Join-Path $bundle $f)) {
            Write-Host "ok   $f"
        }
        else {
            Write-Host "MISS $f"
            $missing = $true
        }
    }
    if ($missing) { throw 'bundle is missing required pieces' }
}

switch ($Command) {
    'prepare' { Invoke-Prepare }
    'verify' { Invoke-Verify }
}
