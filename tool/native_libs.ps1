<#
.SYNOPSIS
  备好 app 与 flutter test 硬依赖的原生库（Rust crate 与 C++ 的 fushidicts；清单由登记表 native/crates.json 派生，见 .DESCRIPTION）。

.DESCRIPTION
  tool/bootstrap.ps1 在 pub get 之后调用本脚本；已有 worktree 缺库（测试成片报
  NativeLibraryUnavailableError）时也可单独跑：
    powershell -ExecutionPolicy Bypass -File tool/native_libs.ps1

  每个 crate 按顺序：
    1) 本地 prebuilt/<平台>/ 旁的戳记（<产物>.source：native/<crate> 的源码内容键 + 产物大小 + mtime）
       与 HEAD 一致 → 跳过；
    2) 本机仓 <LOCALAPPDATA>/fushi-native-cache（FUSHI_NATIVE_CACHE 可改）里有这个源码键编出的产物 → 拷过来；
    3) 兄弟 worktree（含主 checkout）里有戳记一致的产物 → 拷过来，顺手存进本机仓；
    4) 否则跑 native/<crate>/ 下登记表 build.<平台> 写的脚本编译，编完写戳记并存进本机仓（此时才需要工具链：
       Rust crate 要 cargo，C++ 库要 cmake + 本平台的 C++ 编译器）。
  所以一个源码键在一台机器上只编一次，编它的 worktree 删掉以后也还在。几个 worktree 同时缺同一个键时也只编一次：
  先到的编，后到的等它编好再拷（键不同的互不相干）。要编的 crate 不止一个时同时编，一个一个子进程。
  native/<crate> 有未提交改动时不复用也不写戳记，按工作区源码编。
  产物落在 native/<crate>/prebuilt/<平台>/，测试宿主下的加载器会向上找到它，不必设 FUSHI_*_LIB。

  fushi_fsrs 另备一份带 ID 审计的库（cargo feature id_audit）到 prebuilt/<平台>/id_audit/：只有调试构建与测试
  宿主加载它（packages/fushi_srs 的 kFushiFsrsIdAuditDir），不随包。它与普通库同一次构建脚本调用编出、各有
  各的戳记，复用规则相同。

  备哪些 crate、带什么 feature、要不要 id_audit 那份，全部取自登记表 native/crates.json
  （经 tool/native_crates.py 读；新增 crate 只改登记表，本脚本不列名字）：主机平台备
  `list --host-local <平台>`（flutter test 加载的 `host_test_lib`，加上本平台 `required: always` 且随 app 打包的
  Rust crate：缺了 flutter build 连 Debug 也失败），-Android 备 Android 上 `required: always` 的 Rust crate。它们必须自带
  登记表 build.<平台> 写的构建脚本，产物名取登记表 platforms.<平台>.artifact、落 prebuilt/<平台>/。戳记的源码键也由
  tool/native_crates.py 算（`key`：native/<crate> 加登记表 external_sources 等输入的已提交内容，
  与 dist worker、CI 原生产物库同一个函数；tool/native_crates_test.py 钉住）。

  -Android：改为备 Android 出包硬依赖的 .so（`fushi/android/app/build.gradle` 的 checkFushiNativeLibs 查的那几个），落在
  native/<crate>/prebuilt/android/<abi>/。新 worktree 不带它们，bootstrap 也不编（多数 worktree 从不出
  Android 包，五个 crate × 三个 ABI 的 release 交叉编译要几十分钟）；需要时由 gradle 的
  ensureFushiAndroidNative 任务自动调用本模式，也可手动跑：
    powershell -ExecutionPolicy Bypass -File tool/native_libs.ps1 -Android [-Abis arm64-v8a,armeabi-v7a,x86_64]
  顺序与上面相同，编译跑的是 native/<crate>/build_android_so.ps1（要 cargo-ndk 与 NDK）。

  编译自己进本机调度器（tool/heavy_enter.ps1）：直接跑本脚本、bootstrap、gradle 调它都一样；不用编就不进。

.PARAMETER GitBash
  Linux / macOS 跑 build_*.sh 用的 bash（Windows 走 .ps1，用不到）。

.PARAMETER Android
  备 Android 的 .so 而不是主机平台的库。

.PARAMETER Check
  只核对、不备库：主机平台要备的每个库是否就是当前源码编出的（tool/native_crates.py `host-stale`，戳记判定的唯一实现）。
  第一行 `status\t<词>`（fresh / prepare / dirty / external，调用方只认这个词），之后每个对不上的库一行
  `<状态>\t<crate>\t<库>`（调用方设的 `<CRATE>_LIB` 不核对，一律列成 `override`）；打出了状态就退出 0。本机加载这些库跑测试的入口先跑它
  （fushi/tool/test_flow/host_native_libs.dart），对不上再不带参数跑本脚本，备不了就不跑测试。

.PARAMETER Crates
  只备这几个 crate（逗号分隔）。本脚本同时编几个 crate 时用它起子进程。

.PARAMETER PrintKeys
  只打印主机平台要备的各 crate 的源码键（不带 feature 后缀）后退出，不备库。

.PARAMETER Abis
  -Android 时要备的 ABI，默认三个（与 split-per-abi 发布包一致）。
#>
[CmdletBinding()]
param(
    [string]$GitBash = 'bash',
    [switch]$Android,
    [switch]$PrintKeys,
    [switch]$Check,
    [string[]]$Crates = @(),
    [string[]]$Abis = @('arm64-v8a', 'armeabi-v7a', 'x86_64')
)

$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$root = Split-Path -Parent $PSScriptRoot

. (Join-Path $PSScriptRoot 'python3.ps1')
. (Join-Path $PSScriptRoot 'heavy_enter.ps1')
# 登记表读取与源码键的唯一实现（tool/native_crates.py）；缺 Python 时 Resolve-Python3 直接抛错，不静默降级。
$NativePython = Resolve-Python3
$NativeCratesPy = Join-Path $PSScriptRoot 'native_crates.py'
# 只记路径映射，不缓存文件状态。每次复制前后仍由 Python 按当前文件核对树、大小和时间。
$NativeStampPaths = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)

# 跑一次 tool/native_crates.py，返回退出码与 stdout 各行。stderr 原样转给用户（PS 5.1 在
# ErrorActionPreference=Stop 下会把原生命令的 stderr 变成终止性错误，所以本函数内放宽到 Continue）。
function Invoke-NativeCrates {
    [OutputType([hashtable])]
    param([string[]]$Arguments)

    $ErrorActionPreference = 'Continue'
    $global:LASTEXITCODE = 0
    $lines = @()
    $prefix = @($NativePython | Select-Object -Skip 1)
    # stamp-* commands are stdlib-only; avoid importing the user's site packages
    # for every source check and every stamp written by a concurrent installer.
    if ($Arguments[0] -in @('stamp-json', 'stamp-check')) { $prefix += '-S' }
    & $NativePython[0] @prefix $NativeCratesPy @Arguments 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            Write-Host $_.Exception.Message -ForegroundColor Yellow
        }
        else {
            $lines += [string]$_
        }
    }
    return @{ Code = [int]$LASTEXITCODE; Lines = $lines }
}

function Get-NativeCrateList {
    [OutputType([string[]])]
    param([string[]]$Filter)

    $r = Invoke-NativeCrates -Arguments (@('list') + $Filter)
    if ($r.Code -ne 0 -or $r.Lines.Count -eq 0) {
        throw "tool/native_crates.py list $($Filter -join ' ') 失败（exit $($r.Code)）：native/crates.json 读不了或筛出零个 crate。"
    }
    return , $r.Lines
}

function Get-NativeCrateField {
    [OutputType([string])]
    param([string]$Crate, [string]$Field)

    $r = Invoke-NativeCrates -Arguments @('get', $Crate, $Field)
    if ($r.Code -ne 0) { throw "tool/native_crates.py get $Crate $Field 失败（exit $($r.Code)）。" }
    return (($r.Lines -join "`n").Trim())
}

# 缺 cargo 时（需要编的那一刻）直接失败而不是跳过：跳过的结果是之后 flutter build / test
# 在 CMake / Gradle / 加载器里才报错，离原因更远。
# 带 `id_audit: true` 的 crate 另备一份带 ID 审计的库（prebuilt/<平台>/id_audit/<产物>）：构建脚本认 -IdAudit（.ps1）/
# <CRATE>_ID_AUDIT_VARIANT=1（.sh），一次调用把两份都编出来（路径由 tool/native_crates.py host-local-libs 给出）。

# 测试用的库要带的 cargo feature 是登记表的 test_features（经 <CRATE>_FEATURES 交给 build_* 脚本，变量名由
# `tool/native_crates.py build-env` 按 crate 名派生，`check` 核对构建脚本确实读它）：例如 SRS 内核的
# `raw_sql` 是测试专用的原始 SQL 通道（它的 Cargo.toml），fushi_engine / fushi 的测试靠它直接改库造场景。
# feature 记进戳记（源码键后接 `+<features>`，`key --features`）：不带它编出的旧产物不会被当成这棵树的、也不会被兄弟
# worktree 拷走。注意：这里备的库同时是本机 `flutter run` / 本机 `flutter build` 随包的那一份，所以本机自己编的 app 带
# 原始通道；CI 出的发布包不带（verify_abi.sh / build_windows_dll.ps1 核对）。

function Get-NativeHostLayout {
    [OutputType([hashtable])]
    param()

    # 只有「本机是哪个平台、产物放 prebuilt/ 下哪个目录」；构建脚本名与产物名逐 crate 取登记表
    # （build.<平台> / platforms.<平台>.artifact），不按命名约定拼：C++ 的 fushidicts 产物叫 fushidicts_ffi。
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        return @{ Platform = 'windows'; Dir = 'windows-x64' }
    }
    $isMac = [Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::OSX)
    if ($isMac) {
        return @{ Platform = 'macos'; Dir = 'macos' }
    }
    return @{ Platform = 'linux'; Dir = 'linux-x64' }
}

# 登记表里必须有值的字段（build.<平台>、platforms.<平台>.artifact、language）：空值说明登记表与
# `list --host-local` 对不上，直接失败。
function Get-NativeCrateRequiredField {
    [OutputType([string])]
    param([string]$Crate, [string]$Field)

    $value = Get-NativeCrateField -Crate $Crate -Field $Field
    if (-not $value) { throw "native/crates.json：$Crate 没有 $Field（主机平台要备的库必须登记它）。" }
    return $value
}

# native/<crate> 的源码内容键：tool/native_crates.py `key`（dist worker 与 CI 原生产物库调的同一个函数）。
# -WithFeatures 时后接 `+<test_features>`。该 crate 的任一输入有未提交改动（含未跟踪文件，不含
# target/ prebuilt/ 这些 ignored）时返回 $null —— 产物对应的源码说不清，不写戳记、不复用；
# 只有「有未提交改动」（`key --require-clean` 的专用退出码 3）返回 $null；算键本身失败（git 不可用、登记表坏了）直接
# 抛错——当成「有改动、照常编」会编出一份说不清源码的库，还让跑测试前的核对误以为只是 dirty。
function Get-NativeSourceTree {
    [OutputType([string])]
    param([string]$Crate, [switch]$WithFeatures)

    $arguments = @('key', $Crate, '--require-clean')
    if ($WithFeatures) { $arguments += '--features' }
    $r = Invoke-NativeCrates -Arguments $arguments
    if ($r.Code -eq 3) { return $null }
    if ($r.Code -ne 0 -or $r.Lines.Count -ne 1) {
        throw "tool/native_crates.py key $Crate 失败（exit $($r.Code)）。"
    }
    return $r.Lines[0].Trim()
}

# 戳记文件的位置：主机平台的库是 <产物>.source；Android 的 .so 所在目录（prebuilt/android/）整个是 gradle 的
# jniLibs 源目录，放在里面的任何文件都会被 merge<Variant>JniLibFolders 收进去（2026-11-20 实测 .source 出现在
# merged_jni_libs 里），所以戳记放到旁边的 prebuilt/android-stamps/<abi>/。
#
# 戳记的位置、格式与判定（tree / length / mtimeUtcTicks 都要对上：有人手动重编或别的 worktree 正在覆盖后旧戳记
# 自动失效）只在 tool/native_crates.py 实现一份（stamp-check / stamp-json / host-stale）：本脚本、tool/native_libs.sh
# 与跑测试前的核对（fushi/tool/test_flow/host_native_libs.dart 经 -Check）都调它。本脚本只负责把戳记原子地换上去。
function Get-NativeStampPath {
    [OutputType([string])]
    param([string]$Lib)

    if ($NativeStampPaths.ContainsKey($Lib)) { return $NativeStampPaths[$Lib] }
    $r = Invoke-NativeCrates -Arguments @('stamp-json', $Lib)
    if ($r.Code -ne 0 -or $r.Lines.Count -lt 1) { throw "tool/native_crates.py stamp-json $Lib 失败（exit $($r.Code)）。" }
    $NativeStampPaths[$Lib] = $r.Lines[0]
    return $NativeStampPaths[$Lib]
}

# $Libs 里戳记对 $Tree 成立的那些（原样返回传入的路径）。一次 Python 调用核对一批。
function Select-NativeStamped {
    [OutputType([string[]])]
    param([string[]]$Libs, [string]$Tree)

    # 不用 `return , $数组`：调用方都写 @(Select-NativeStamped ...)，那样会包成「只有一个元素（整个数组）」的数组。
    if (-not $Tree -or $Libs.Count -eq 0) { return }
    $r = Invoke-NativeCrates -Arguments (@('stamp-check', $Tree) + $Libs)
    if (@(0, 1) -notcontains $r.Code) { throw "tool/native_crates.py stamp-check 失败（exit $($r.Code)）。" }
    foreach ($line in $r.Lines) { Write-Output $line }
}

function Test-NativeStamp {
    [OutputType([bool])]
    param([string]$Lib, [string]$Tree)

    return (@(Select-NativeStamped -Libs @($Lib) -Tree $Tree)).Count -eq 1
}

function Write-NativeStamp {
    [OutputType([void])]
    param([string]$Lib, [string]$Tree)

    $jsonArgs = @('stamp-json', $Lib)
    if ($Tree) { $jsonArgs += $Tree }
    $r = Invoke-NativeCrates -Arguments $jsonArgs
    if ($r.Code -ne 0 -or $r.Lines.Count -lt 1) { throw "tool/native_crates.py stamp-json $Lib 失败（exit $($r.Code)）。" }
    $stamp = $r.Lines[0]
    $dir = Split-Path -Parent $stamp
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if (-not $Tree) {
        # POSIX 语义删除（不存在直接返回），并发的另一个调用先删掉或正在共享删除读时都不报错。
        Remove-NativeFile -Path $stamp
        return
    }
    $json = $r.Lines[1]
    # 与产物同一套写法（唯一临时名 + 一步改名）：两个并发的备库调用会几乎同时写同一个戳记，直接往固定名字里写时
    # 后到的拿到共享冲突的 IOException，读的一方也可能读到写了一半的 JSON。
    $tmp = New-NativeTempPath -Directory $dir -Name (Split-Path -Leaf $stamp)
    try {
        [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding($false)))
        Move-NativeFileIntoPlace -Temp $tmp -Destination $stamp
    }
    finally {
        if (Test-Path -LiteralPath $tmp) {
            try { Remove-Item -LiteralPath $tmp -Force -ErrorAction Stop } catch { }
        }
    }
}

# 临时名、共享删除拷贝与原子改名（New-NativeTempPath / Copy-NativeFile / Move-NativeFileIntoPlace / Remove-NativeFile / Test-SameNativePath）
# 在 tool/native_atomic.ps1：各 crate 的构建脚本落产物也用它。
. (Join-Path $PSScriptRoot 'native_atomic.ps1')

# 把 $Source 拷成 $Lib：先以共享删除打开 $Source 拷到唯一的临时名，再一步换上去。给了 $SourceTree 时，拷完、换上去
# 之前再核一次来源的戳记仍是这棵树（Test-NativeStamp）：对不上就丢掉这份拷贝并返回 $false。临时文件放戳记所在的
# 目录——Android 的 prebuilt/android/ 整个是 gradle 的 jniLibs 源目录，里面不能出现别的文件（见 Get-NativeStampPath）。
# 判据是数据（来源路径 + 树）而不是调用方传进来的脚本块：脚本块要靠 GetNewClosure 才带得走调用方的局部变量，
# 而 GetNewClosure 把它绑到一个新的动态模块上，命令查找只走「模块 → 全局」，本脚本被 `& native_libs.ps1` 调用
# （tool/bootstrap.ps1）时函数都在脚本作用域，闭包里一个也找不到。本脚本不跨函数传脚本块。
function Copy-NativeFileIntoPlace {
    [OutputType([bool])]
    param([string]$Source, [string]$Lib, [string]$SourceTree)

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Lib) | Out-Null
    $tmp = New-NativeTempPath -Directory (Split-Path -Parent (Get-NativeStampPath -Lib $Lib)) `
        -Name (Split-Path -Leaf $Lib)
    try {
        Copy-NativeFile -Source $Source -Destination $tmp
        if ($SourceTree -and -not (Test-NativeStamp -Lib $Source -Tree $SourceTree)) { return $false }
        Move-NativeFileIntoPlace -Temp $tmp -Destination $Lib
        return $true
    }
    finally {
        if (Test-Path -LiteralPath $tmp) {
            try { Remove-Item -LiteralPath $tmp -Force -ErrorAction Stop } catch { }
        }
    }
}

# 从兄弟 worktree（含主 checkout）找戳记与 $Tree 一致的产物，拷到 $Lib；拷成功返回来源目录。
function Copy-NativeFromSibling {
    [OutputType([string])]
    param([string]$RepoRoot, [string]$Crate, [string]$RelLib, [string]$Lib, [string]$Tree)

    $lines = & git -C $RepoRoot worktree list --porcelain | Select-String '^worktree '
    $candidates = [ordered]@{}
    foreach ($line in $lines) {
        $wt = ($line.Line -replace '^worktree ', '').Trim()
        # 按文件系统真实标识（卷号 + 文件索引）排除自身：8.3 短路径（如托管 Windows 上的 RUNNER~1 vs
        # runneradmin）、NTFS junction / 符号链接或 subst 盘符下直接比字符串会漏掉自身，把自己当成兄弟
        # worktree 反复读自己的戳记并自拷。
        if (Test-SameNativePath -PathA $wt -PathB $RepoRoot) { continue }
        $src = Join-Path $wt $RelLib
        if (Test-Path -LiteralPath $src) { $candidates[$src] = $wt }
    }
    if ($candidates.Count -eq 0) { return $null }
    # 所有兄弟的戳记一次核对完（一次 Python 调用），再按 worktree 顺序拷第一个能用的。
    foreach ($src in @(Select-NativeStamped -Libs @($candidates.Keys) -Tree $Tree)) {
        # 先写临时名再改名：并发跑的测试不会读到拷了一半的库。拷完再核一次来源：拷的过程中对方若开始
        # 重编，大小 / mtime 会变，这份拷贝不能用。
        if (Copy-NativeFileIntoPlace -Source $src -Lib $Lib -SourceTree $Tree) { return $candidates[$src] }
    }
    return $null
}

# sccache 的服务整台机器共用一个，谁第一个用就由谁带起来——从调度器的作业里带起来的，作业一结束就跟着没了，别的
# worktree 正在用它的编译当场失败（几个 crate 同时编、几个 worktree 同时编时更容易撞上）。所以没有在听的就经 WMI
# 起：那样的进程不在任何作业里。
function Start-NativeSccache {
    [OutputType([void])]
    param()

    $sccache = Get-Command sccache -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $sccache -or [Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return }
    $port = if ($env:SCCACHE_SERVER_PORT) { [int]$env:SCCACHE_SERVER_PORT } else { 4226 }
    $listens = {
        $tcp = New-Object Net.Sockets.TcpClient
        try { $tcp.Connect('127.0.0.1', $port); return $true } catch { return $false } finally { $tcp.Dispose() }
    }
    if (& $listens) { return }
    try {
        $hidden = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }
        $null = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -ErrorAction Stop -Arguments @{
            CommandLine = "`"$($sccache.Source)`" --start-server"; ProcessStartupInformation = $hidden
        }
        foreach ($i in 1..50) { if (& $listens) { return }; Start-Sleep -Milliseconds 100 }
    }
    catch {
        # 起不来就由第一个客户端自己带，和以前一样。
        Write-Host "  sccache 的服务没能单独起来：$($_.Exception.Message)" -ForegroundColor DarkYellow
    }
}

function Invoke-NativeCrateBuild {
    [OutputType([void])]
    param([string]$RepoRoot, [string]$GitBash, [string]$Crate, [string]$ScriptName, [bool]$IdAudit)

    # 工具链按登记表的 language 分：Rust crate 要 cargo（下面还会挂 sccache）；其余（C++ 的 fushidicts）由它
    # 自己的构建脚本找 cmake / 编译器，缺了脚本自己报错。
    $isRust = (Get-NativeCrateRequiredField -Crate $Crate -Field 'language') -eq 'rust'
    $cargo = $null
    if ($isRust) {
        $cargo = Get-Command cargo -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $cargo) {
            throw @"
找不到 cargo：native/$Crate（Rust）是 app 与 flutter test 的硬依赖，本机 / 兄弟 worktree 都没有同源码的现成产物，必须编出来。
  - 安装 Rust：https://rustup.rs （Windows 需 MSVC 工具链：rustup target add x86_64-pc-windows-msvc）
  - 装好后重跑本脚本；或先用 -SkipNativeCompute（FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE=1）跳过，
    之后手动跑 native/$Crate/ 下对应平台的 build_* 脚本。
"@
        }
    }
    $script = Join-Path (Join-Path $RepoRoot "native/$Crate") $ScriptName
    # 跨 worktree 共用编译缓存：每个 worktree 的 target/ 各自独立，不能共用一个 target 目录
    # （cdylib 产物不带哈希，别的 worktree 编的库会被当成新鲜产物链进来；并发构建还会互相等锁）。
    # sccache 按内容哈希缓存 rustc 输出，crates.io 依赖在所有 worktree 里路径相同（~/.cargo/registry），
    # 能跨 worktree、跨 crate 命中；cdylib 的最终链接不缓存，正好每次用本 worktree 的源码。
    # 命中率有限（2026-11-11 实测 fushi_fsrs 换 target 目录后约两成：带 build script 的依赖把 target 下的
    # OUT_DIR 编进产物，下游跟着失配），冷编约省四成；见 docs/agent/native-libs.md「Rust 本地开发循环」。
    # 装了就用（调用方已设 RUSTC_WRAPPER 时尊重调用方），没装照常编。
    $previousWrapper = $env:RUSTC_WRAPPER
    if ($isRust -and -not $previousWrapper) {
        $sccache = Get-Command sccache -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        # 缓存是可选的加速，不能变成硬依赖。2026-11-20 本机实测：cargo 拉起的 sccache 客户端间歇性报
        # 「Server startup failed: A Windows port exclusion is blocking use of the configured port …
        # os error 10013」并退 2，cargo 连 `rustc -vV` 都跑不了，整个备库失败；同一条命令隔一会儿又
        # 正常（6 次里 6 次过）。当时服务其实在监听（netstat 可见）：客户端没连上就自己再起一个，绑
        # 已被独占的端口得到 10013，那句「port exclusion」是 sccache 对这个错误码的猜测，端口并不在
        # 系统排除范围里。客户端为什么会连不上没查清（多个会话同时编译时出现）。所以这里：先把服务
        # 起好并确认它应答，起不来就不挂；挂了之后构建失败，再不挂缓存编一次（见下面的 try）。
        $sccacheUp = $false
        if ($sccache) {
            Start-NativeSccache
            $null = & cmd /c "`"$($sccache.Source)`" --show-stats >nul 2>&1"
            $sccacheUp = ($LASTEXITCODE -eq 0)
        }
        if ($sccacheUp) {
            $env:RUSTC_WRAPPER = $sccache.Source
            Write-Host "  rustc 编译缓存：sccache ($($sccache.Source))" -ForegroundColor DarkGray
        }
        elseif ($sccache) {
            Write-Host "  sccache 的服务起不来（sccache --show-stats 失败），这次不用缓存、照常编。" -ForegroundColor DarkYellow
        }
        else {
            Write-Host "  未装 sccache：依赖每个 worktree 都要从零编。装上（winget install Mozilla.sccache）后自动跨 worktree 共用缓存。" -ForegroundColor DarkYellow
        }
    }
    # 构建脚本读的环境变量（测试 feature、ID 审计那份库）取自登记表：`build-env` 按 crate 名派生变量名
    # （<CRATE>_FEATURES / <CRATE>_ID_AUDIT_VARIANT），本脚本不写任何 crate 的变量名。两份库（普通 / id_audit）都带
    # test_features：构建脚本把 <CRATE>_FEATURES 并进审计那份。.ps1 构建脚本的审计开关是 -IdAudit 参数。
    $envArgs = @('build-env', $Crate)
    if ($IdAudit) { $envArgs += '--with-id-audit-variant' }
    $r = Invoke-NativeCrates -Arguments $envArgs
    if ($r.Code -ne 0) { throw "tool/native_crates.py build-env $Crate 失败（exit $($r.Code)）。" }
    $buildEnv = [ordered]@{}
    foreach ($line in $r.Lines) {
        $name, $value = $line -split '=', 2
        if ($name) { $buildEnv[$name] = $value }
    }
    $previousEnv = @{}
    foreach ($name in $buildEnv.Keys) {
        $previousEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, $buildEnv[$name], 'Process')
    }
    $envNote = @($buildEnv.Keys | ForEach-Object { "$_=$($buildEnv[$_])" }) -join ' '
    $toolNote = if ($cargo) { "cargo: $($cargo.Source)" } else { $ScriptName }
    Write-Host "Building native/$Crate ($toolNote)$(if ($envNote) { " $envNote" })..." -ForegroundColor Cyan
    $runBuild = {
        Invoke-NativeBuildScript -Crate $Crate -IsRust $isRust -Script $script -GitBash $GitBash -Tail $(if ($IdAudit) { '-IdAudit' } else { '' })
    }
    try {
        # 本函数自己挂上的 sccache 才有「不挂再编一次」：调用方设的 RUSTC_WRAPPER 是调用方的选择，
        # 没挂缓存时失败就是失败。真正的编译错误第二次照样失败，只多花一次增量构建的时间。
        $ownWrapper = (-not $previousWrapper) -and $env:RUSTC_WRAPPER
        try {
            & $runBuild
        }
        catch {
            if (-not $ownWrapper) { throw }
            Write-Host "  挂着 sccache 的构建失败（$($_.Exception.Message)）；不挂缓存再编一次，以分清是缓存还是代码的问题。" -ForegroundColor DarkYellow
            $env:RUSTC_WRAPPER = $null
            & $runBuild
        }
    }
    finally {
        $env:RUSTC_WRAPPER = $previousWrapper
        foreach ($name in $previousEnv.Keys) {
            [Environment]::SetEnvironmentVariable($name, $previousEnv[$name], 'Process')
        }
    }
}

# 跑一个构建脚本。编译线程整台机器一份，由放行这次运行的调度器发（tool/compile_slot.py，
# docs/agent/heavy-lease.md「编译线程」）；拿着源码键锁最后才要：拿到线程的只管编、不再等任何人。
# 没有调度器（CI、dist worker）就直接跑。
function Invoke-NativeBuildScript {
    [OutputType([void])]
    param([string]$Crate, [bool]$IsRust, [string]$Script, [string]$GitBash, [string]$Tail)

    # -Command 而不是 -File：-File 收不了数组参数（-Abis）。
    $line = if ($Script.EndsWith('.ps1')) {
        @([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName, '-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-Command', "& '$($Script -replace "'", "''")' $Tail".Trim())
    }
    else { @($GitBash, $Script) }
    $exe = $line[0]
    $rest = @($line | Select-Object -Skip 1)
    if ($env:FUSHI_COMPILE_SCHED) {
        $slot = @($NativePython | Select-Object -Skip 1) + @((Join-Path $PSScriptRoot 'compile_slot.py'),
            '--label', "native/$Crate", '--how', $(if ($IsRust) { 'jobserver' } else { 'fixed' }),
            # -IdAudit：脚本另起一个 cargo 同时编审计那份。
            '--cargos', $(if ($Tail -eq '-IdAudit') { '2' } else { '1' }), '--')
        $rest = $slot + $line
        $exe = $NativePython[0]
    }
    & $exe @rest
    if ($LASTEXITCODE -ne 0) { throw "$Script failed (exit $LASTEXITCODE)." }
}

# 别的进程正在写的文件现在多长。目录项里的大小（Get-ChildItem 的 Length）要到写的那个句柄关掉才更新，
# 看不出日志在长；自己打开一次问到的才是真的。还没有这个文件就是 0。
function Get-OpenFileLength {
    [OutputType([long])]
    param([string]$Path)

    try { $file = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete') }
    catch [IO.IOException] { return [long]0 }
    try { return $file.Length } finally { $file.Dispose() }
}

# 备一个 crate：先走不用编的几条路，都不行且给了 -Compile 才编。返回 $true = 备好了，$false = 要编（没给 -Compile）。
function Install-NativeTestCrate {
    [OutputType([bool])]
    param([string]$RepoRoot, [string]$GitBash, [string]$Crate, [switch]$Compile)

    $layout = Get-NativeHostLayout
    $scriptName = Get-NativeCrateRequiredField -Crate $Crate -Field "build.$($layout.Platform)"
    $idAudit = (Get-NativeCrateField -Crate $Crate -Field 'id_audit') -eq 'true'
    # 这个 crate 要备的全部产物（相对仓库根）：普通库，加上带 ID 审计的那份（如有）。清单取 tool/native_crates.py
    # `host-local-libs`：与 -Check（`host-stale`）核对的是同一份。
    $r = Invoke-NativeCrates -Arguments @('host-local-libs', $layout.Platform, $Crate)
    $relLibs = @($r.Lines | ForEach-Object { ($_ -split "`t", 2)[1] } | Where-Object { $_ })
    if ($r.Code -ne 0 -or $relLibs.Count -eq 0) {
        throw "tool/native_crates.py host-local-libs $($layout.Platform) $Crate 失败（exit $($r.Code)）。"
    }
    $tree = Get-NativeSourceTree -Crate $Crate -WithFeatures

    $absLibs = @($relLibs | ForEach-Object { Join-Path $RepoRoot $_ })
    $stamped = @(Select-NativeStamped -Libs $absLibs -Tree $tree)
    $missing = @($relLibs | Where-Object { $stamped -notcontains (Join-Path $RepoRoot $_) })
    if ($missing.Count -eq 0) {
        Write-Host "OK native/$Crate 已是 HEAD 源码编出的产物，跳过。" -ForegroundColor DarkGray
        # 存进本机仓以前编出的（或别的入口编的）：这个 worktree 删掉以后别人还用得上。
        Save-NativeAllToCache -RepoRoot $RepoRoot -RelLibs $relLibs -Tree $tree
        return $true
    }
    if (Restore-NativeLibs -RepoRoot $RepoRoot -Crate $Crate -RelLibs $missing -Tree $tree) { return $true }
    if (-not $Compile) { return $false }
    if (-not $tree) { Write-Host "native/$Crate 有未提交改动，按当前工作区源码编译（不进本机仓）。" -ForegroundColor Yellow }
    $lock = Enter-NativeKey -RelLib $relLibs[0] -Tree $tree
    try {
        # 等的那一会儿里别人编好了。
        if ($lock.Waited -and (Restore-NativeLibs -RepoRoot $RepoRoot -Crate $Crate -RelLibs $missing -Tree $tree)) { return $true }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        # 只要它的副作用：构建脚本往输出流里写的东西不能混进返回值。
        Invoke-NativeCrateBuild -RepoRoot $RepoRoot -GitBash $GitBash -Crate $Crate -ScriptName $scriptName -IdAudit $idAudit |
            ForEach-Object { Write-Host $_ }
        foreach ($rel in $relLibs) {
            $lib = Join-Path $RepoRoot $rel
            if (-not (Test-Path -LiteralPath $lib)) { throw "native/$Crate 构建后缺少产物 $lib" }
            Write-NativeStamp -Lib $lib -Tree $tree
        }
        Save-NativeAllToCache -RepoRoot $RepoRoot -RelLibs $relLibs -Tree $tree
    }
    finally {
        Exit-NativeKey -Lock $lock
    }
    Write-Host ("OK native/$Crate 编译完成（{0:N0} 秒）。" -f $sw.Elapsed.TotalSeconds) -ForegroundColor Green
    return $true
}

# 不编译就把 $RelLibs 备齐：本机仓，其次兄弟 worktree（拷到的顺手存进本机仓）。
function Restore-NativeLibs {
    [OutputType([bool])]
    param([string]$RepoRoot, [string]$Crate, [string[]]$RelLibs, [string]$Tree)

    if (-not $Tree) { return $false }
    $from = @()
    foreach ($rel in $RelLibs) {
        $lib = Join-Path $RepoRoot $rel
        if (Copy-NativeFromCache -RelLib $rel -Lib $lib -Tree $Tree) {
            $from += '本机仓'
        }
        else {
            $src = Copy-NativeFromSibling -RepoRoot $RepoRoot -Crate $Crate -RelLib $rel -Lib $lib -Tree $Tree
            if (-not $src) { return $false }
            Save-NativeToCache -RelLib $rel -Lib $lib -Tree $Tree
            $from += $src
        }
        Write-NativeStamp -Lib $lib -Tree $Tree
    }
    $where = (@($from | Select-Object -Unique)) -join '、'
    Write-Host "OK native/$Crate 复用 $where 的同源码产物（$($Tree.Substring(0, 10))），未编译。" -ForegroundColor Green
    return $true
}

function Save-NativeAllToCache {
    [OutputType([void])]
    param([string]$RepoRoot, [string[]]$RelLibs, [string]$Tree)

    if (-not $Tree) { return }
    foreach ($rel in $RelLibs) {
        if (Test-Path -LiteralPath (Get-NativeCachePath -RelLib $rel -Tree $Tree)) { continue }
        Save-NativeToCache -RelLib $rel -Lib (Join-Path $RepoRoot $rel) -Tree $Tree
    }
}

# 一个源码键同一时刻只有一个进程在编：后到的等先到的编完，再去本机仓里拿。只挡重复的活，键不同的互不相等。
# 锁是一个独占打开的文件：编它的进程没了，系统就放开了。没有键（有未提交改动）的不等也不挡。
function Enter-NativeKey {
    [OutputType([hashtable])]
    param([string]$RelLib, [string]$Tree)

    if (-not $Tree) { return @{ Stream = $null; Waited = $false } }
    $dir = Join-Path (Get-NativeCacheRoot) 'building'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $file = Join-Path $dir "$((Split-Path -Parent $RelLib) -replace '[\\/]', '-')-$Tree.lock"
    $waited = $false
    while ($true) {
        try {
            $stream = New-Object IO.FileStream($file, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose)
            return @{ Stream = $stream; Waited = $waited }
        }
        catch {
            # 只有「别人占着」才等：共享冲突 / 区域锁（ERROR_SHARING_VIOLATION / ERROR_LOCK_VIOLATION），或对方正在
            # 关闭、删除它（拒绝访问）。
            $e = $_.Exception.GetBaseException()
            if ($e -isnot [UnauthorizedAccessException] -and @(-2147024864, -2147024863) -notcontains $e.HResult) { throw }
            if (-not $waited) { Write-Host "同一份源码正由另一个 worktree 在编，等它编好直接用（$file）。" -ForegroundColor DarkYellow }
            $waited = $true
            Start-Sleep -Seconds 1
        }
    }
}

function Exit-NativeKey {
    [OutputType([void])]
    param([hashtable]$Lock)

    if ($Lock.Stream) { $Lock.Stream.Dispose() }
}

# 同时编 $Crates（不止一个时）：每个 crate 一个子进程跑本脚本，各写各的日志，结束一个打一个。它们之间没有依赖，
# 每个 crate 的 target 目录也各是各的。
function Invoke-NativeCratesTogether {
    [OutputType([void])]
    param([string[]]$Crates, [string[]]$Arguments)

    $ps = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $logs = New-NativeTempPath -Directory ([IO.Path]::GetTempPath()) -Name 'fushi-native-build'
    New-Item -ItemType Directory -Force -Path $logs | Out-Null
    $running = @()
    $failed = @()
    try {
        # rustup 会在首次使用时装缺的锁定工具链，几个构建同时装会互相弄坏，所以先逐个 crate 解析一遍。
        if (Get-Command rustc -ErrorAction SilentlyContinue) {
            foreach ($crate in $Crates) {
                Push-Location (Join-Path $root "native/$crate")
                try { & rustc --version | Out-Null } finally { Pop-Location }
            }
        }
        foreach ($crate in $Crates) {
            $out = Join-Path $logs "$crate.out"
            $err = Join-Path $logs "$crate.err"
            $line = (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"") +
                $Arguments + @('-Crates', $crate)) -join ' '
            $p = Start-Process -FilePath $ps -ArgumentList $line -WorkingDirectory $root -NoNewWindow -PassThru `
                -RedirectStandardOutput $out -RedirectStandardError $err
            $null = $p.Handle
            $running += @{ Crate = $crate; Process = $p; Logs = @($out, $err) }
        }
        Write-Host "同时编 $($Crates.Count) 个：$($Crates -join '、')（日志 $logs）" -ForegroundColor Cyan
        # 输出到结束才打；这之前每分钟说一声各自还在出东西（等编译线程的也会说）：调用方把长时间没输出当成卡死。
        $said = 0
        $sayAt = [DateTime]::UtcNow.AddMinutes(1)
        while ($running.Count -gt 0) {
            if ([DateTime]::UtcNow -ge $sayAt) {
                $sayAt = [DateTime]::UtcNow.AddMinutes(1)
                $now = [long]0
                foreach ($one in $running) { foreach ($log in $one.Logs) { $now += Get-OpenFileLength -Path $log } }
                if ($now -ne $said) { Write-Host "还在编：$(@($running | ForEach-Object { $_.Crate }) -join '、')" }
                $said = $now
            }
            $done = @($running | Where-Object { $_.Process.HasExited })
            foreach ($one in $done) {
                $one.Process.WaitForExit()
                Write-Host "---- native/$($one.Crate)：退出码 $($one.Process.ExitCode)"
                foreach ($log in $one.Logs) { Get-Content -LiteralPath $log -Encoding UTF8 | ForEach-Object { Write-Host $_ } }
                if ($one.Process.ExitCode -ne 0) { $failed += $one.Crate }
            }
            $running = @($running | Where-Object { $done -notcontains $_ })
            if ($running.Count -gt 0) { Start-Sleep -Milliseconds 300 }
        }
    }
    finally {
        foreach ($one in $running) { & taskkill /T /F /PID $one.Process.Id 2>$null | Out-Null }
        Remove-Item -LiteralPath $logs -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($failed.Count -gt 0) { throw "编译失败：$(@($failed | ForEach-Object { "native/$_" }) -join '、')（原因见上面各自的输出）。" }
}

# --- Android 出包硬依赖的 .so（-Android） ------------------------------------------------------

# 本机缓存里每个产物保留最近用过的几棵源码树（4 棵时整个缓存约 450 MB，16 棵约 1.8 GB；
# 少一次命中要重编几分钟）。
$NativeCacheKeepTrees = 16

function Get-NativeCacheRoot {
    [OutputType([string])]
    param()

    if ($env:FUSHI_NATIVE_CACHE) { return $env:FUSHI_NATIVE_CACHE }
    if ($env:LOCALAPPDATA) { return (Join-Path $env:LOCALAPPDATA 'fushi-native-cache') }
    return (Join-Path $HOME '.cache/fushi-native-cache')
}

# 缓存位置：<根>/<产物相对路径的目录>/<源码树哈希>/<文件名>。路径里的树哈希就是戳记：只有干净的
# 源码树编出的产物才存进来（Save-NativeToCache 的调用方保证），所以不另写 .source。
function Get-NativeCachePath {
    [OutputType([string])]
    param([string]$RelLib, [string]$Tree)

    $dir = Split-Path -Parent $RelLib
    $name = Split-Path -Leaf $RelLib
    return (Join-Path (Join-Path (Join-Path (Get-NativeCacheRoot) $dir) $Tree) $name)
}

function Copy-NativeFromCache {
    [OutputType([bool])]
    param([string]$RelLib, [string]$Lib, [string]$Tree)

    $src = Get-NativeCachePath -RelLib $RelLib -Tree $Tree
    if (-not (Test-Path -LiteralPath $src) -or (Get-Item -LiteralPath $src).Length -le 0) { return $false }
    Copy-NativeFileIntoPlace -Source $src -Lib $Lib | Out-Null
    # 记一次「用过」：清理按目录的最后写入时间留最近的几棵树。
    (Get-Item -LiteralPath (Split-Path -Parent $src)).LastWriteTimeUtc = [DateTime]::UtcNow
    return $true
}

function Save-NativeToCache {
    [OutputType([void])]
    param([string]$RelLib, [string]$Lib, [string]$Tree)

    $dst = Get-NativeCachePath -RelLib $RelLib -Tree $Tree
    $treeDir = Split-Path -Parent $dst
    New-Item -ItemType Directory -Force -Path $treeDir | Out-Null
    # 先写临时名再改名：别的 worktree 不会拷到写了一半的库。
    $tmp = New-NativeTempPath -Directory $treeDir -Name (Split-Path -Leaf $dst)
    try {
        Copy-NativeFile -Source $Lib -Destination $tmp
        Move-NativeFileIntoPlace -Temp $tmp -Destination $dst
    }
    finally {
        if (Test-Path -LiteralPath $tmp) {
            try { Remove-Item -LiteralPath $tmp -Force -ErrorAction Stop } catch { }
        }
    }
    $old = @(Get-ChildItem -LiteralPath (Split-Path -Parent $treeDir) -Directory |
            Sort-Object LastWriteTimeUtc -Descending | Select-Object -Skip $NativeCacheKeepTrees)
    foreach ($d in $old) {
        try { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop } catch { }
    }
}

function Install-NativeAndroidCrate {
    [OutputType([bool])]
    param([string]$RepoRoot, [string]$Crate, [string[]]$Abis, [switch]$Compile)

    $relLibs = @($Abis | ForEach-Object { "native/$Crate/prebuilt/android/$_/lib$Crate.so" })
    $tree = Get-NativeSourceTree -Crate $Crate
    $missing = @($relLibs | Where-Object { -not (Test-NativeStamp -Lib (Join-Path $RepoRoot $_) -Tree $tree) })
    if ($missing.Count -eq 0) {
        Write-Host "OK native/$Crate (android) 已是 HEAD 源码编出的产物，跳过。" -ForegroundColor DarkGray
        return $true
    }
    if (Restore-NativeLibs -RepoRoot $RepoRoot -Crate $Crate -RelLibs $missing -Tree $tree) { return $true }
    if (-not $Compile) { return $false }
    if (-not $tree) { Write-Host "native/$Crate 有未提交改动，按当前工作区源码编译（不进本机仓）。" -ForegroundColor Yellow }
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw "native/$Crate 的 Android .so 没有现成产物；非 Windows 主机请直接跑 bash native/$Crate/build_android_so.sh <ndk-root> $($Abis -join ' ')。"
    }
    $cargo = Get-Command cargo -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cargo) {
        throw "找不到 cargo：native/$Crate 的 Android .so 在本机缓存与兄弟 worktree 里都没有同源码的现成产物，必须编（Rust + cargo-ndk + NDK，见 docs/agent/build.md）。"
    }
    $lock = Enter-NativeKey -RelLib "native/$Crate/prebuilt/android/lib" -Tree $tree
    try {
        if ($lock.Waited -and (Restore-NativeLibs -RepoRoot $RepoRoot -Crate $Crate -RelLibs $missing -Tree $tree)) { return $true }
        Write-Host "Building native/$Crate for Android ($($Abis -join ', '))..." -ForegroundColor Cyan
        $sw = [Diagnostics.Stopwatch]::StartNew()
        # 一次调用编齐全部 ABI：依赖只解析一遍，产物齐不齐由下面逐个核对。
        $androidScript = Join-Path (Join-Path $RepoRoot "native/$Crate") 'build_android_so.ps1'
        Invoke-NativeBuildScript -Crate $Crate -IsRust $true -Script $androidScript -Tail "-Abis $($Abis -join ',')" |
            ForEach-Object { Write-Host $_ }
        foreach ($rel in $relLibs) {
            $lib = Join-Path $RepoRoot $rel
            if (-not (Test-Path -LiteralPath $lib)) { throw "native/$Crate 构建后缺少产物 $lib" }
            Write-NativeStamp -Lib $lib -Tree $tree
        }
        Save-NativeAllToCache -RepoRoot $RepoRoot -RelLibs $relLibs -Tree $tree
    }
    finally {
        Exit-NativeKey -Lock $lock
    }
    Write-Host ("OK native/$Crate (android) 编译完成（{0:N0} 秒）。" -f $sw.Elapsed.TotalSeconds) -ForegroundColor Green
    return $true
}

# 备齐 $Crates：先把不用编的备好；剩下的进调度器（tool/heavy_enter.ps1）编，不止一个就同时编。
function Install-NativeCrates {
    [OutputType([void])]
    param([string[]]$Crates, [switch]$Android)

    $install = {
        param([string]$Crate, [bool]$Compile)
        if ($Android) { return (Install-NativeAndroidCrate -RepoRoot $root -Crate $Crate -Abis $Abis -Compile:$Compile) }
        return (Install-NativeTestCrate -RepoRoot $root -GitBash $GitBash -Crate $Crate -Compile:$Compile)
    }
    $todo = @($Crates | Where-Object { -not (& $install $_ $false) })
    if ($todo.Count -eq 0) { return }
    $arguments = if ($Android) { @('-Android', '-Abis', ($Abis -join ',')) } else { @('-GitBash', "`"$GitBash`"") }
    # 在调度器的作业外面起：作业结束时里面的进程一个不留，而它是整台机器共用的。
    Start-NativeSccache
    $code = Invoke-ThroughHeavy -Script $PSCommandPath -Arguments ($arguments + @('-Crates', ($todo -join ',')))
    if ($null -ne $code) {
        if ($code -ne 0) { throw "备原生库失败：$(@($todo | ForEach-Object { "native/$_" }) -join '、')（退出码 $code，原因见上面的输出）。" }
        return
    }
    if ($todo.Count -eq 1) {
        $null = & $install $todo[0] $true
        return
    }
    Invoke-NativeCratesTogether -Crates $todo -Arguments $arguments
}

# `powershell -File ... -Abis a,b` 把整串当成一个元素传进来，这里统一拆开。
$Crates = @($Crates | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

# 登记表列出的 crate 里 -Crates 点名的那些（没点名就是全部）。
function Select-NativeCrates {
    [OutputType([string[]])]
    param([string[]]$Filter)

    foreach ($crate in (Get-NativeCrateList -Filter $Filter)) {
        if ($Crates.Count -eq 0 -or $Crates -contains $crate) { Write-Output $crate }
    }
}

if ($Android) {
    # `powershell -File ... -Abis a,b` 把整串当成一个元素传进来，这里统一拆开。
    $Abis = @($Abis | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    # fushi/android/app/build.gradle 的 checkFushiNativeLibs 查的那一组（与 fushi/tool/dist_test/worker_build.sh 远端备的
    # 同一组）：登记表里 Android 上 required: always 的 Rust crate（list --android-local）。
    Install-NativeCrates -Android -Crates (Select-NativeCrates -Filter @('--android-local'))
    return
}

# 主机平台要备的 crate：flutter test 加载的，加上本平台 flutter build 缺了就失败的（登记表派生）。
$NativeHostLocal = @('--host-local', (Get-NativeHostLayout).Platform)

if ($Check) {
    $r = Invoke-NativeCrates -Arguments @('host-stale', (Get-NativeHostLayout).Platform)
    foreach ($line in $r.Lines) { Write-Output $line }
    exit $r.Code
}

if ($PrintKeys) {
    # 只打印戳记用的源码键（`<crate> <键>`，有未提交改动的打印 `-`），不备库：核对本机、dist worker、
    # CI 产物库对同一棵源码算出同一个键时用（tool/native_crates_test.py 的说明）。
    foreach ($crate in (Get-NativeCrateList -Filter $NativeHostLocal)) {
        $key = Get-NativeSourceTree -Crate $crate
        Write-Output "$crate $(if ($key) { $key } else { '-' })"
    }
    return
}

Install-NativeCrates -Crates (Select-NativeCrates -Filter $NativeHostLocal)
