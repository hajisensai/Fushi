<#
.SYNOPSIS
  备好 app 与 flutter test 硬依赖的原生库（Rust crate 与 C++ 的 fushidicts；清单由登记表 native/crates.json 派生，见 .DESCRIPTION）。

.DESCRIPTION
  tool/bootstrap.ps1 在 pub get 之后调用本脚本；已有 worktree 缺库（测试成片报
  FushiComputeUnavailableError / FUSHI_FSRS_LIB / FushiWebCoreLibraryMissing）时也可单独跑：
    powershell -ExecutionPolicy Bypass -File tool/native_libs.ps1

  每个 crate 按顺序：
    1) 本地 prebuilt/<平台>/ 旁的戳记（<产物>.source：native/<crate> 的源码内容键 + 产物大小 + mtime）
       与 HEAD 一致 → 跳过；
    2) 兄弟 worktree（含主 checkout）里有戳记一致的产物 → 拷过来（秒级，免编译）；
    3) 否则跑 native/<crate>/ 下登记表 build.<平台> 写的脚本编译，编完写戳记（此时才需要工具链：Rust crate 要
       cargo，C++ 库要 cmake + 本平台的 C++ 编译器）。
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
  顺序同上，多一级本机缓存（worktree 每天被清理，兄弟里常常没有）：
    1) 本地戳记一致 → 跳过；
    2) 本机缓存 <LOCALAPPDATA>/fushi-native-cache（FUSHI_NATIVE_CACHE 可改）里有这棵源码树编出的产物 → 拷过来；
    3) 兄弟 worktree 里有戳记一致的产物 → 拷过来；
    4) 否则跑 native/<crate>/build_android_so.ps1 编（要 cargo-ndk 与 NDK），编完写戳记并存进本机缓存。
  所以同一份 native/<crate> 源码在一台机器上只编一次。

.PARAMETER GitBash
  Linux / macOS 跑 build_*.sh 用的 bash（Windows 走 .ps1，用不到）。

.PARAMETER Android
  备 Android 的 .so 而不是主机平台的库。

.PARAMETER Check
  只核对、不备库：主机平台要备的每个库是否就是当前源码编出的（tool/native_crates.py `host-stale`，戳记判定的唯一实现）。
  每个对不上的库打印一行 `<状态>	<crate>	<库>`；退出码 0 = 全部一致，3 = 只有有未提交改动的 crate（戳记担保不了，
  备库时按工作区源码编），4 = 有缺失或过期的库，要备。本机加载这些库跑测试的入口先跑它
  （fushi/tool/test_flow/host_native_libs.dart），对不上再不带参数跑本脚本，备不了就不跑测试。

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
    [string[]]$Abis = @('arm64-v8a', 'armeabi-v7a', 'x86_64')
)

$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$root = Split-Path -Parent $PSScriptRoot

. (Join-Path $PSScriptRoot 'python3.ps1')
# 登记表读取与源码键的唯一实现（tool/native_crates.py）；缺 Python 时 Resolve-Python3 直接抛错，不静默降级。
$NativePython = Resolve-Python3
$NativeCratesPy = Join-Path $PSScriptRoot 'native_crates.py'

# 跑一次 tool/native_crates.py，返回退出码与 stdout 各行。stderr 原样转给用户（PS 5.1 在
# ErrorActionPreference=Stop 下会把原生命令的 stderr 变成终止性错误，所以本函数内放宽到 Continue）。
function Invoke-NativeCrates {
    [OutputType([hashtable])]
    param([string[]]$Arguments)

    $ErrorActionPreference = 'Continue'
    $global:LASTEXITCODE = 0
    $lines = @()
    $prefix = @($NativePython | Select-Object -Skip 1)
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
# 算键本身失败（git 不可用等）也返回 $null，只意味着「不复用、照常编」。
function Get-NativeSourceTree {
    [OutputType([string])]
    param([string]$Crate, [switch]$WithFeatures)

    $arguments = @('key', $Crate, '--require-clean')
    if ($WithFeatures) { $arguments += '--features' }
    $r = Invoke-NativeCrates -Arguments $arguments
    if ($r.Code -ne 0 -or $r.Lines.Count -ne 1) { return $null }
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

    $r = Invoke-NativeCrates -Arguments @('stamp-json', $Lib)
    if ($r.Code -ne 0 -or $r.Lines.Count -lt 1) { throw "tool/native_crates.py stamp-json $Lib 失败（exit $($r.Code)）。" }
    return $r.Lines[0]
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
        # [IO.File]::Delete 对不存在的文件不报错：并发的另一个调用先删掉了也一样。
        [IO.File]::Delete($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($stamp))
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
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
}

# 临时文件名：每次调用一个唯一的名字。固定名字（以前的 <产物>.seeding）时，同一个 worktree 里两个本脚本并发备
# 同一个库（两条 heavy / 两个 dist prepare）会往同一个临时文件里写，后到的 Copy-Item 报 IOException。落在
# $Directory（要与目标同卷，改名才是一步完成的）。顺手清掉同一个目标一小时前留下的临时文件：那是被杀掉的调用
# 留下的，正在跑的调用不会留这么久。按创建时间判——Copy-Item 会把来源的修改时间带过来，刚拷的也可能「很旧」。
function New-NativeTempPath {
    [OutputType([string])]
    param([string]$Directory, [string]$Name)

    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    $stale = [DateTime]::UtcNow.AddHours(-1)
    $left = @(Get-ChildItem -LiteralPath $Directory -File -Filter "$Name.*.tmp" |
            Where-Object { $_.CreationTimeUtc -lt $stale })
    foreach ($f in $left) {
        try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop } catch { }
    }
    return (Join-Path $Directory ("$Name." + [Guid]::NewGuid().ToString('N') + '.tmp'))
}

# 把写好的临时文件换到目标名上：一次系统调用的同卷改名，目标在不在都一样，读的一方要么看到旧文件，要么看到
# 完整的新文件。用 POSIX 语义的改名（SetFileInformationByHandle + FileRenameInfoEx，NTFS / Windows 10 1709 起）：
# 两个进程同时换同一个目标、或目标正被别人打开着，都照样成功，后到的覆盖先到的。下面三个都不行（2026-11-28
# 用 8 个进程并发换同一个目标实测）：
#   Move-Item -Force            目标已在时是先删后移，中间有一段目标不存在；
#   [IO.File]::Replace          ReplaceFile 是多步操作，并发时互相撞（「要被替换的文件已被改名」），还在目标目录
#                               留下 <名字>~RF*.TMP——Android 的 jniLibs 目录里不能有别的文件；
#   MoveFileEx(REPLACE_EXISTING) 另一个进程正在换同一个目标时报拒绝访问（错误 5）。
# 卷不支持 POSIX 改名（非 NTFS：错误 1 / 50 / 87）时才用 MoveFileEx——仍是一次改名，只是并发换同一目标可能被拒，
# 那时原样报错。成功失败都不留临时文件。
function Move-NativeFileIntoPlace {
    [OutputType([void])]
    param([string]$Temp, [string]$Destination)

    if (-not ('Fushi.NativeLibs.AtomicFile' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Fushi.NativeLibs
{
    public static class AtomicFile
    {
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern SafeFileHandle CreateFileW(
            string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFileInformationByHandle(SafeFileHandle file, int infoClass, IntPtr info, uint size);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool MoveFileExW(string from, string to, uint flags);

        // Returns 0, or the Win32 error of the step that failed.
        public static int PosixRename(string from, string to)
        {
            // DELETE | SYNCHRONIZE, share read / write / delete, OPEN_EXISTING.
            using (SafeFileHandle file = CreateFileW(from, 0x00110000, 7, IntPtr.Zero, 3, 0, IntPtr.Zero))
            {
                if (file.IsInvalid) return Marshal.GetLastWin32Error();
                // FILE_RENAME_INFO: DWORD Flags; HANDLE RootDirectory; DWORD FileNameLength; WCHAR FileName[].
                byte[] name = System.Text.Encoding.Unicode.GetBytes(to);
                int rootAt = IntPtr.Size, lengthAt = 2 * IntPtr.Size, nameAt = lengthAt + 4;
                int size = nameAt + name.Length + 2;
                IntPtr info = Marshal.AllocHGlobal(size);
                try
                {
                    for (int i = 0; i < size; i++) Marshal.WriteByte(info, i, 0);
                    // FILE_RENAME_FLAG_REPLACE_IF_EXISTS | FILE_RENAME_FLAG_POSIX_SEMANTICS
                    Marshal.WriteInt32(info, 0, 0x1 | 0x2);
                    Marshal.WriteIntPtr(info, rootAt, IntPtr.Zero);
                    Marshal.WriteInt32(info, lengthAt, name.Length);
                    Marshal.Copy(name, 0, IntPtr.Add(info, nameAt), name.Length);
                    // 22 = FileRenameInfoEx
                    return SetFileInformationByHandle(file, 22, info, (uint)size) ? 0 : Marshal.GetLastWin32Error();
                }
                finally
                {
                    Marshal.FreeHGlobal(info);
                }
            }
        }

        // MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH; no COPY_ALLOWED (another volume must fail, not copy).
        public static int Rename(string from, string to)
        {
            return MoveFileExW(from, to, 0x9) ? 0 : Marshal.GetLastWin32Error();
        }
    }
}
'@
    }
    # Win32 的当前目录不跟 PowerShell 的 location 走，相对路径先解析成绝对路径。
    $from = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Temp)
    $to = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
    try {
        $code = [Fushi.NativeLibs.AtomicFile]::PosixRename($from, $to)
        if (@(1, 50, 87) -contains $code) { $code = [Fushi.NativeLibs.AtomicFile]::Rename($from, $to) }
        if ($code -ne 0) {
            $why = (New-Object System.ComponentModel.Win32Exception -ArgumentList $code).Message
            throw "改名 $from -> $to 失败（Win32 错误 ${code}：$why）"
        }
    }
    finally {
        if ([IO.File]::Exists($from)) { [IO.File]::Delete($from) }
    }
}

# 把 $Source 拷成 $Lib：先拷到唯一的临时名，再一步换上去。给了 $SourceTree 时，拷完、换上去之前再核一次来源的
# 戳记仍是这棵树（Test-NativeStamp）：对不上就丢掉这份拷贝并返回 $false。临时文件放戳记所在的目录——Android 的
# prebuilt/android/ 整个是 gradle 的 jniLibs 源目录，里面不能出现别的文件（见 Get-NativeStampPath）。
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
        Copy-Item -LiteralPath $Source -Destination $tmp -Force
        if ($SourceTree -and -not (Test-NativeStamp -Lib $Source -Tree $SourceTree)) { return $false }
        Move-NativeFileIntoPlace -Temp $tmp -Destination $Lib
        return $true
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
}

# 从兄弟 worktree（含主 checkout）找戳记与 $Tree 一致的产物，拷到 $Lib；拷成功返回来源目录。
function Copy-NativeFromSibling {
    [OutputType([string])]
    param([string]$RepoRoot, [string]$Crate, [string]$RelLib, [string]$Lib, [string]$Tree)

    $selfN = ($RepoRoot -replace '\\', '/').TrimEnd('/')
    $lines = & git -C $RepoRoot worktree list --porcelain | Select-String '^worktree '
    $candidates = [ordered]@{}
    foreach ($line in $lines) {
        $wt = ($line.Line -replace '^worktree ', '').Trim()
        if ((($wt -replace '\\', '/').TrimEnd('/')) -ieq $selfN) { continue }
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
    # OUT_DIR 编进产物，下游跟着失配），冷编约省四成；见 docs/agent/build.md「Rust 本地开发循环」。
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
            $null = & cmd /c "`"$($sccache.Source)`" --start-server >nul 2>&1"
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
        if ($ScriptName.EndsWith('.ps1')) {
            if ($IdAudit) { & $script -IdAudit } else { & $script }
            return
        }
        & $GitBash $script
        if ($LASTEXITCODE -ne 0) { throw "native/$Crate/$ScriptName failed (exit $LASTEXITCODE)." }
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

function Install-NativeTestCrate {
    [OutputType([void])]
    param([string]$RepoRoot, [string]$GitBash, [string]$Crate)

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
        return
    }
    if ($tree) {
        $from = $null
        $stillMissing = @()
        foreach ($rel in $missing) {
            $lib = Join-Path $RepoRoot $rel
            $src = Copy-NativeFromSibling -RepoRoot $RepoRoot -Crate $Crate -RelLib $rel -Lib $lib -Tree $tree
            if ($src) {
                Write-NativeStamp -Lib $lib -Tree $tree
                $from = $src
            }
            else {
                $stillMissing += $rel
            }
        }
        if ($stillMissing.Count -eq 0) {
            Write-Host "OK native/$Crate 复用 $from 的同源码产物（树 $($tree.Substring(0, 10))），未编译。" -ForegroundColor Green
            return
        }
    }
    else {
        Write-Host "native/$Crate 有未提交改动，按当前工作区源码编译。" -ForegroundColor Yellow
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Invoke-NativeCrateBuild -RepoRoot $RepoRoot -GitBash $GitBash -Crate $Crate -ScriptName $scriptName -IdAudit $idAudit
    foreach ($rel in $relLibs) {
        $lib = Join-Path $RepoRoot $rel
        if (-not (Test-Path -LiteralPath $lib)) { throw "native/$Crate 构建后缺少产物 $lib" }
        Write-NativeStamp -Lib $lib -Tree $tree
    }
    Write-Host ("OK native/$Crate 编译完成（{0:N0} 秒）。" -f $sw.Elapsed.TotalSeconds) -ForegroundColor Green
}

# --- Android 出包硬依赖的 .so（-Android） ------------------------------------------------------

# 本机缓存里每个产物保留最近用过的几棵源码树。
$NativeCacheKeepTrees = 4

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
        Copy-Item -LiteralPath $Lib -Destination $tmp -Force
        Move-NativeFileIntoPlace -Temp $tmp -Destination $dst
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
    $old = @(Get-ChildItem -LiteralPath (Split-Path -Parent $treeDir) -Directory |
            Sort-Object LastWriteTimeUtc -Descending | Select-Object -Skip $NativeCacheKeepTrees)
    foreach ($d in $old) {
        try { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop } catch { }
    }
}

function Install-NativeAndroidCrate {
    [OutputType([void])]
    param([string]$RepoRoot, [string]$Crate, [string[]]$Abis)

    $relLibs = @($Abis | ForEach-Object { "native/$Crate/prebuilt/android/$_/lib$Crate.so" })
    $tree = Get-NativeSourceTree -Crate $Crate
    $missing = @($relLibs | Where-Object { -not (Test-NativeStamp -Lib (Join-Path $RepoRoot $_) -Tree $tree) })
    if ($missing.Count -eq 0) {
        Write-Host "OK native/$Crate (android) 已是 HEAD 源码编出的产物，跳过。" -ForegroundColor DarkGray
        return
    }
    if ($tree) {
        $from = @()
        $stillMissing = @()
        foreach ($rel in $missing) {
            $lib = Join-Path $RepoRoot $rel
            if (Copy-NativeFromCache -RelLib $rel -Lib $lib -Tree $tree) {
                Write-NativeStamp -Lib $lib -Tree $tree
                $from += '本机缓存'
                continue
            }
            $src = Copy-NativeFromSibling -RepoRoot $RepoRoot -Crate $Crate -RelLib $rel -Lib $lib -Tree $tree
            if ($src) {
                Write-NativeStamp -Lib $lib -Tree $tree
                Save-NativeToCache -RelLib $rel -Lib $lib -Tree $tree
                $from += $src
            }
            else {
                $stillMissing += $rel
            }
        }
        if ($stillMissing.Count -eq 0) {
            $where = (@($from | Select-Object -Unique)) -join '、'
            Write-Host "OK native/$Crate (android) 复用 $where 的同源码产物（树 $($tree.Substring(0, 10))），未编译。" -ForegroundColor Green
            return
        }
    }
    else {
        Write-Host "native/$Crate 有未提交改动，按当前工作区源码编译（不进缓存）。" -ForegroundColor Yellow
    }
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw "native/$Crate 的 Android .so 没有现成产物；非 Windows 主机请直接跑 bash native/$Crate/build_android_so.sh <ndk-root> $($Abis -join ' ')。"
    }
    $cargo = Get-Command cargo -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cargo) {
        throw "找不到 cargo：native/$Crate 的 Android .so 在本机缓存与兄弟 worktree 里都没有同源码的现成产物，必须编（Rust + cargo-ndk + NDK，见 docs/agent/build.md）。"
    }
    Write-Host "Building native/$Crate for Android ($($Abis -join ', '))..." -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    # 一次调用编齐全部 ABI：依赖只解析一遍，产物齐不齐由下面逐个核对。
    & (Join-Path (Join-Path $RepoRoot "native/$Crate") 'build_android_so.ps1') -Abis $Abis
    foreach ($rel in $relLibs) {
        $lib = Join-Path $RepoRoot $rel
        if (-not (Test-Path -LiteralPath $lib)) { throw "native/$Crate 构建后缺少产物 $lib" }
        Write-NativeStamp -Lib $lib -Tree $tree
        if ($tree) { Save-NativeToCache -RelLib $rel -Lib $lib -Tree $tree }
    }
    Write-Host ("OK native/$Crate (android) 编译完成（{0:N0} 秒）。" -f $sw.Elapsed.TotalSeconds) -ForegroundColor Green
}

if ($Android) {
    # `powershell -File ... -Abis a,b` 把整串当成一个元素传进来，这里统一拆开。
    $Abis = @($Abis | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    # fushi/android/app/build.gradle 的 checkFushiNativeLibs 查的那一组（与 fushi/tool/dist_test/worker_build.sh 远端备的
    # 同一组）：登记表里 Android 上 required: always 的 Rust crate（list --android-local）。
    foreach ($crate in (Get-NativeCrateList -Filter @('--android-local'))) {
        Install-NativeAndroidCrate -RepoRoot $root -Crate $crate -Abis $Abis
    }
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

foreach ($crate in (Get-NativeCrateList -Filter $NativeHostLocal)) {
    Install-NativeTestCrate -RepoRoot $root -GitBash $GitBash -Crate $crate
}
