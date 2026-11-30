# 构建 Windows x64 版 fushi_compute.dll（纯 Rust，除系统 / VC 运行时外无额外依赖 DLL）。
#
# 前提：rustup target add x86_64-pc-windows-msvc（MSVC 工具链）。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File native/fushi_compute/build_windows_dll.ps1
# 产物：native/fushi_compute/prebuilt/windows-x64/fushi_compute.dll（git 忽略，不入库）

[CmdletBinding()]
param(
    [string]$Target = "x86_64-pc-windows-msvc"
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot '..\..\tool\native_atomic.ps1')
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$outDir = Join-Path $scriptDir "prebuilt\windows-x64"

Push-Location $scriptDir
try {
    Write-Host "==> cargo build --release --target $Target"
    & cargo build --release --target $Target
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed" }
} finally {
    Pop-Location
}

$dll = Join-Path $scriptDir "target\$Target\release\fushi_compute.dll"
if (-not (Test-Path $dll)) { throw "缺少构建产物 $dll" }
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
Install-NativeArtifact -Source $dll -Destination (Join-Path $outDir "fushi_compute.dll")
Write-Host ("==> Done: {0} ({1:N0} bytes)" -f (Join-Path $outDir "fushi_compute.dll"), (Get-Item $dll).Length)
