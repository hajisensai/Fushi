# Windows x64 fushidicts_ffi.dll (C++ dictionary engine, CMake + MSVC), built on its own:
# the host test library `flutter test` / `dart test` load (native/crates.json: host_test_lib,
# prepared by tool/native_libs.ps1, the dist workers and .github/actions/host-test-libs) and the
# library the headless fushi_server bundle ships (release-server.yml). The desktop app does not
# use this file: fushi/windows/CMakeLists.txt compiles the same target inside the app build.
#
# Needs CMake and the MSVC C++ toolchain (Visual Studio 2022 "Desktop development with C++").
# No generator is forced: on Windows CMake picks the newest installed Visual Studio.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File native/fushidicts/build_windows_dll.ps1 [-BuildDir <dir>]
# Output: native/fushidicts/prebuilt/windows-x64/fushidicts_ffi.dll (git-ignored)
#   -BuildDir defaults to $env:RUNNER_TEMP\fushidicts-windows-x64 (CI) or build-windows-x64 next
#   to this script. Keep it short: the vendored zstd / glaze object directories nest deeply.

[CmdletBinding()]
param(
    [string]$BuildDir = ''
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\tool\native_atomic.ps1')
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$artifact = 'fushidicts_ffi.dll'
if (-not $BuildDir) {
    if ($env:RUNNER_TEMP) { $BuildDir = Join-Path $env:RUNNER_TEMP 'fushidicts-windows-x64' }
    else { $BuildDir = Join-Path $scriptDir 'build-windows-x64' }
}

$cmake = Get-Command cmake -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $cmake) {
    throw "cmake not found: native/fushidicts (C++) is a required native dependency. Install CMake and Visual Studio 2022 (Desktop development with C++), then re-run."
}

Write-Host "==> cmake configure ($BuildDir, x64)"
& $cmake.Source -S $scriptDir -B $BuildDir -A x64
if ($LASTEXITCODE -ne 0) { throw "fushidicts cmake configure failed (exit $LASTEXITCODE)" }
Write-Host '==> cmake build (Release, target fushidicts_ffi)'
& $cmake.Source --build $BuildDir --config Release --target fushidicts_ffi
if ($LASTEXITCODE -ne 0) { throw "fushidicts cmake build failed (exit $LASTEXITCODE)" }

$dll = Join-Path $BuildDir "Release\$artifact"
if (-not (Test-Path -LiteralPath $dll)) { throw "missing build output $dll" }
$outDir = Join-Path $scriptDir 'prebuilt\windows-x64'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$out = Join-Path $outDir $artifact
Install-NativeArtifact -Source $dll -Destination $out

# Load it for real and create / destroy one engine: a missing dependent DLL (Win32 error 126) or
# a missing export shows up here, not as every Dart suite failing to open the library.
if (-not ('FushiDictsSmoke' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class FushiDictsSmoke
{
    [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr LoadLibraryW(string path);

    [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Ansi)]
    private static extern IntPtr GetProcAddress(IntPtr module, string name);

    [DllImport("kernel32")]
    private static extern bool FreeLibrary(IntPtr module);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate IntPtr CreateFn();

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void DestroyFn(IntPtr handle);

    public static void Run(string path)
    {
        IntPtr module = LoadLibraryW(path);
        if (module == IntPtr.Zero)
        {
            throw new Win32Exception(Marshal.GetLastWin32Error(), "LoadLibrary failed: " + path);
        }
        try
        {
            IntPtr create = GetProcAddress(module, "fushidicts_create");
            IntPtr destroy = GetProcAddress(module, "fushidicts_destroy");
            if (create == IntPtr.Zero || destroy == IntPtr.Zero)
            {
                throw new InvalidOperationException("fushidicts_create / fushidicts_destroy not exported by " + path);
            }
            IntPtr handle = ((CreateFn)Marshal.GetDelegateForFunctionPointer(create, typeof(CreateFn)))();
            if (handle == IntPtr.Zero)
            {
                throw new InvalidOperationException("fushidicts_create returned null");
            }
            ((DestroyFn)Marshal.GetDelegateForFunctionPointer(destroy, typeof(DestroyFn)))(handle);
        }
        finally
        {
            FreeLibrary(module);
        }
    }
}
'@
}
if ([IntPtr]::Size -eq 8) {
    [FushiDictsSmoke]::Run($out)
    Write-Host 'fushidicts .dll smoke ok'
}
else {
    Write-Warning 'skipped the load smoke: this PowerShell is 32-bit and cannot load an x64 DLL'
}
Write-Host ("==> Done: {0} ({1:N0} bytes)" -f $out, (Get-Item -LiteralPath $out).Length)
