# 构建 Windows x64 版 fushi_fsrs.dll（Rust + fsrs-rs，无额外运行时依赖 DLL）。
#
# 前提：rustup target add x86_64-pc-windows-msvc（MSVC 工具链）。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File native/fushi_fsrs/build_windows_dll.ps1
# 产物：native/fushi_fsrs/prebuilt/windows-x64/fushi_fsrs.dll（git 忽略，不入库）
#
# 环境变量 FUSHI_FSRS_FEATURES（可选，逗号分隔）：额外的 cargo feature，只给测试用的库（tool/native_libs.ps1 带
# `raw_sql`，见 build_linux_so.sh）。随包发布的构建不设它。每份产物编完都按是否带 `raw_sql` 核对（Windows 没有
# verify_abi.sh，核对口径同 verify_raw_sql.sh）。
#
# -IdAudit：另编一份带 ID 审计的库（cargo feature `id_audit`，src/store/ids.rs `audit`；外加 FUSHI_FSRS_FEATURES）到
#   prebuilt/windows-x64/id_audit/fushi_fsrs.dll。只给本机的调试构建与测试宿主用（Dart 侧
#   packages/fushi_srs 的 kFushiFsrsIdAuditDir：断言开着才去找它），不随包——fushi/windows/CMakeLists.txt 只拷
#   上一级目录里的普通库。tool/native_libs.ps1 带这个开关调；发布流水线不带，产物与以前相同。
# 不带 -IdAudit 重编时，普通库落位后只删 id_audit/fushi_fsrs.dll 这一个过期文件（存在才删，不删目录）：那份库对应的是上一次的
# 源码，留着会被调试构建优先加载。两份产物都经 Install-NativeArtifact（同目录唯一临时名 + 一次原子改名）落位，不原地覆盖。

[CmdletBinding()]
param(
    [string]$Target = "x86_64-pc-windows-msvc",
    [switch]$IdAudit
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot '..\..\tool\native_atomic.ps1')
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$outDir = Join-Path $scriptDir "prebuilt\windows-x64"
$auditDir = Join-Path $outDir "id_audit"
# 两份（普通 / 审计）各用各的 target 目录：feature 集不同，共用一个目录时 cdylib 同名产物轮流覆盖，cargo 每次都要把
# 本 crate 重编、重做 fat LTO 链接（2026-11-30 实测：什么都没改，普通 -> 审计 -> 普通，第三次仍要 201 秒）；分开后
# 没改动的那份是 Fresh，有改动时各自增量。审计那份在 target\id_audit\ 下。
$targetDirs = @{ $false = (Join-Path $scriptDir "target"); $true = (Join-Path $scriptDir "target\id_audit") }

# 库里有没有某段 ASCII 标记文本（Latin-1 逐字节一一对应：按字节找）。两个判据：
# - ID 审计：审计分支的报错前缀 "id audit: "（store/ids.rs `audit::take`，只在 `id_audit` 构建里编进去），
#   与 verify_id_audit.sh 同一个判据；
# - 原始 SQL 通道：'raw exec must not leave a transaction open'（只在 src/store/mod.rs `exec_raw` 里出现），
#   与 verify_raw_sql.sh 同一个判据。
# 两份各有 target 目录，拷错一份（例如目录弄混）在这里就失败。
function Test-DllMarker {
    [OutputType([bool])]
    param([string]$Path, [string]$Marker)

    $text = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($Path))
    return $text.Contains($Marker)
}

# FUSHI_FSRS_FEATURES 对两份都加（cargo 认多个 --features，取并集）；每份编完核对审计与原始通道都与预期一致。
$features = "$env:FUSHI_FSRS_FEATURES".Trim()
$wantRaw = ($features -split ',' | ForEach-Object { $_.Trim() }) -contains 'raw_sql'

function Get-FsrsCargoArgs {
    [OutputType([string[]])]
    param([string[]]$CargoArgs, [bool]$Audited)

    $allArgs = @('build', '--release', '--target', $Target, '--target-dir', $targetDirs[$Audited]) + @($CargoArgs)
    if ($features) { $allArgs += @('--features', $features) }
    return $allArgs
}

# 审计那份的 cargo 在普通那份编的同时先在后台编：两份各用各的 target，互不相等；时间几乎全在单线程的 fat LTO 上，
# 一前一后编等于多等一遍（实测 258 秒 + 263 秒）。输出进日志文件，等它结束时一起打出来。
function Start-FsrsAuditBuild {
    [OutputType([hashtable])]
    param([string[]]$CargoArgs)

    New-Item -ItemType Directory -Force -Path $targetDirs[$true] | Out-Null
    $out = Join-Path $targetDirs[$true] "build.$PID.out.log"
    $err = Join-Path $targetDirs[$true] "build.$PID.err.log"
    # Start-Process 把参数用空格拼成一行：带空格的要自己加引号。
    $line = @(Get-FsrsCargoArgs -CargoArgs $CargoArgs -Audited $true |
            ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    Write-Host "==> (同时) cargo $line"
    $p = Start-Process -FilePath 'cargo' -ArgumentList $line -WorkingDirectory $scriptDir -NoNewWindow -PassThru `
        -RedirectStandardOutput $out -RedirectStandardError $err
    # 先取一次句柄：不取的话进程一结束 ExitCode 就读不到了（PS 5.1）。
    $null = $p.Handle
    return @{ Process = $p; Logs = @($out, $err) }
}

function Invoke-FsrsBuild {
    [OutputType([void])]
    param([string[]]$CargoArgs, [string]$Destination, [bool]$Audited)

    $allArgs = Get-FsrsCargoArgs -CargoArgs $CargoArgs -Audited $Audited
    $targetDir = $targetDirs[$Audited]
    $dll = Join-Path $targetDir "$Target\release\fushi_fsrs.dll"
    Write-Host "==> cargo $allArgs"
    & cargo @allArgs
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed" }
    if (-not (Test-Path $dll)) { throw "缺少构建产物 $dll" }
    if ((Test-DllMarker -Path $dll -Marker 'id audit: ') -ne $Audited) {
        throw "$dll：ID 审计与预期不符（预期 audited=$Audited）"
    }
    $hasRaw = Test-DllMarker -Path $dll -Marker 'raw exec must not leave a transaction open'
    if ($hasRaw -ne $wantRaw) {
        throw "fushi_fsrs.dll 原始 SQL 通道核对失败：FUSHI_FSRS_FEATURES='$features'，产物里$(if ($hasRaw) { '有' } else { '没有' })原始通道"
    }
    Install-NativeArtifact -Source $dll -Destination $Destination
    Write-Host ("==> Done: {0} ({1:N0} bytes)" -f $Destination, (Get-Item $dll).Length)
}

Push-Location $scriptDir
$audit = $null
try {
    if ($IdAudit) { $audit = Start-FsrsAuditBuild -CargoArgs @('--features', 'id_audit') }
    Invoke-FsrsBuild -CargoArgs @() -Destination (Join-Path $outDir "fushi_fsrs.dll") -Audited $false
    $auditDll = Join-Path $auditDir "fushi_fsrs.dll"
    if ($IdAudit) {
        $audit.Process.WaitForExit()
        foreach ($log in $audit.Logs) { Get-Content -LiteralPath $log -Encoding UTF8 | ForEach-Object { Write-Host $_ } }
        # 已经编好：这一次只核对、落位。后台那次失败的话，错误在这里原样再出现一次。
        Invoke-FsrsBuild -CargoArgs @('--features', 'id_audit') -Destination $auditDll -Audited $true
    } elseif (Test-Path -LiteralPath $auditDll) {
        # 只删这一个过期文件，不动目录：目录里别的东西（别人正在加载的库）不归本脚本管。
        Remove-Item -LiteralPath $auditDll -Force
    }
} finally {
    if ($audit) {
        if (-not $audit.Process.HasExited) { & taskkill /T /F /PID $audit.Process.Id | Out-Null }
        foreach ($log in $audit.Logs) { try { [IO.File]::Delete($log) } catch { } }
    }
    Pop-Location
}
