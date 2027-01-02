# Workspace bootstrap for Windows (workaround for melos CJK encoding bug).
# On Linux/macOS use tool/bootstrap.sh. A fresh clone cannot start with `dart run melos bootstrap`:
# melos resolves the workspace before its pre hook, and the patched-package links do not exist yet
# (run bash ci/apply-patches.sh first; docs/agent/build.md).
#
# 网络：`flutter pub get` 走的是本进程的环境变量（HTTPS_PROXY / HTTP_PROXY /
# NO_PROXY），子进程只能继承，不会自己去找代理。而 agent 每次工具调用都是新
# shell —— 上一条命令里 export/$env: 设的代理，到下一条起 setup_worktree.ps1 的
# 新 shell 就没了。这里把代理来源收敛成三条（没有就直连），开跑前探一次连通性
# （只示警不拦路，实测单次探测会误报）。
#
# 失败提示按真实原因给（tool/flutter_failure_hint.ps1）：SDK 版本缓存缺失 / 被写坏
# （BUG-5749）、启动锁被别的 flutter 命令占着、输出里真有网络错误，各给各的修法；
# 以前 pub get 一失败就归到「没配代理」，而本机早就直连，碰到的其实是前两种。
#   1) 调用方已设的 HTTPS_PROXY / HTTP_PROXY / ALL_PROXY（最高优先级）
#   2) FUSHI_BOOTSTRAP_PROXY（只影响 bootstrap，不污染其它工具）
#   3) <主 checkout>/tool/bootstrap.local.env（gitignore，本机私有，一次配置长期生效）
# 三条都没有也照常跑（CI / 直连可用的机器不受影响）。
#
# Rust 原生库：登记表 native/crates.json 派生的清单（`tool/native_crates.py list --host-local <平台>`：flutter test
# 加载的主机测试库，加上本平台 required: always 且随 app 打包的 Rust 库；本文件不列库名）里的每个 crate 都是
# app 与 flutter test 的**硬依赖**——缺库时 CMake / Gradle 构建失败、测试成片报 *Unavailable*，
# 没有 Dart 回退。所以这里在 pub get 之后按主机平台把每个都备好（Windows: build_windows_dll.ps1，
# Linux: build_linux_so.sh，macOS: build_macos_dylib.sh）。新 worktree 不必每个都从零 cargo build：
# 产物旁写一份戳记（native/<crate> 的 git 树哈希 + 产物大小 + mtime），本地戳记对得上就跳过，
# 否则从兄弟 worktree 拷戳记对得上的产物，都没有才编（这时才需要 cargo）。
# 逻辑在 tool/native_libs.ps1（可单独跑）。显式跳过：-SkipNativeCompute（或设 FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE=1），
# 之后再手动跑 tool/native_libs.ps1。
[CmdletBinding()]
param([switch]$SkipNativeCompute)

$ErrorActionPreference = "Stop"

# 本文件含中文提示，必须存成 UTF-8 with BOM（Windows PowerShell 5.1 对无 BOM 的
# .ps1 按 ANSI/GBK 解码，中文注释会被解成乱码进而打爆语法分析）。输出侧同理：
# 不改 OutputEncoding，中文提示重定向到管道时是 GBK 字节，agent 读到的是乱码。
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$root = Split-Path -Parent $PSScriptRoot

# --- flutter 可执行文件 ----------------------------------------------------
# 版本的唯一真相源是 fushi/.fvmrc（守卫 fushi/test/build/toolchain_pins_guard_test.dart
# 钉死它与 CI 同版）。按版本号找 SDK，绝不静默回退到 PATH 上版本不符的旧 flutter ——
# 旧版本编不过本仓，pub get 还会把 lockfile 切走。
# 顺序：FUSHI_FLUTTER（显式覆盖，不校验版本）> fvm 缓存 > 常见安装目录 > PATH 上版本相符的 flutter。
# 这里没有任何本机私有路径：所有候选都是「按版本号拼出来的目录」。

function Get-PinnedFlutterVersion {
    [OutputType([string])]
    param([string]$RepoRoot)

    $fvmrc = Join-Path $RepoRoot 'fushi/.fvmrc'
    if (-not (Test-Path -LiteralPath $fvmrc)) {
        throw "找不到 $fvmrc，无法确定本仓钉定的 Flutter 版本。"
    }
    $text = [IO.File]::ReadAllText($fvmrc)
    $m = [regex]::Match($text, '"flutter"\s*:\s*"([^"]+)"')
    if (-not $m.Success) {
        throw "$fvmrc 里没有 `"flutter`": `"<版本>`" 字段。"
    }
    return $m.Groups[1].Value.Trim()
}

# 读 SDK 自报的版本；读不到返回 $null（不执行 flutter，免得首跑触发下载 Dart SDK）。
function Get-FlutterSdkVersion {
    [OutputType([string])]
    param([string]$SdkRoot)

    $json = Join-Path $SdkRoot 'bin/cache/flutter.version.json'
    if (Test-Path -LiteralPath $json) {
        $m = [regex]::Match([IO.File]::ReadAllText($json), '"frameworkVersion"\s*:\s*"([^"]+)"')
        if ($m.Success) { return $m.Groups[1].Value.Trim() }
    }
    $legacy = Join-Path $SdkRoot 'version'
    if (Test-Path -LiteralPath $legacy) {
        $v = ([IO.File]::ReadAllText($legacy)).Trim()
        if ($v) { return $v }
    }
    return $null
}

function Get-FlutterExeInSdk {
    [OutputType([string])]
    param([string]$SdkRoot)

    # SDK 的 bin/ 在所有平台上都同时带 flutter.bat 与 flutter（shell 脚本）：
    # 必须按平台挑，macOS / Linux 上返回 flutter.bat 会让后面的 `& $flutter` 直接失败。
    $names = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { @('flutter.bat') } else { @('flutter') }
    foreach ($name in $names) {
        $exe = Join-Path $SdkRoot (Join-Path 'bin' $name)
        if (Test-Path -LiteralPath $exe) { return $exe }
    }
    return $null
}

function Get-FlutterSdkCandidates {
    [OutputType([string[]])]
    param([string]$Version)

    $candidates = New-Object System.Collections.Generic.List[string]

    # fvm 缓存：FVM_CACHE_PATH / FVM_HOME（新旧两代变量）> 各平台默认缓存位置。
    foreach ($base in @($env:FVM_CACHE_PATH, $env:FVM_HOME)) {
        if ($base) { $candidates.Add((Join-Path $base "versions/$Version")) }
    }
    if ($env:LOCALAPPDATA) { $candidates.Add((Join-Path $env:LOCALAPPDATA "fvm/versions/$Version")) }
    if ($HOME) {
        $candidates.Add((Join-Path $HOME "fvm/versions/$Version"))
        $candidates.Add((Join-Path $HOME ".fvm/versions/$Version"))
    }

    # 常见手动安装目录：<盘符或家目录>/flutter_sdk/flutter_<版本>、<…>/flutter_<版本>。
    $bases = New-Object System.Collections.Generic.List[string]
    if ($HOME) { $bases.Add($HOME) }
    try {
        foreach ($drive in [IO.DriveInfo]::GetDrives()) {
            if ($drive.DriveType -eq [IO.DriveType]::Fixed) { $bases.Add($drive.RootDirectory.FullName) }
        }
    }
    catch { }
    foreach ($base in $bases) {
        $candidates.Add((Join-Path $base "flutter_sdk/flutter_$Version"))
        $candidates.Add((Join-Path $base "flutter_$Version"))
    }

    return $candidates.ToArray()
}

function Resolve-FlutterExe {
    [OutputType([string])]
    param([string]$RepoRoot)

    if ($env:FUSHI_FLUTTER) {
        if (-not (Test-Path $env:FUSHI_FLUTTER)) {
            throw "FUSHI_FLUTTER 指向的文件不存在: $($env:FUSHI_FLUTTER)"
        }
        return $env:FUSHI_FLUTTER
    }

    $version = Get-PinnedFlutterVersion -RepoRoot $RepoRoot
    $checked = New-Object System.Collections.Generic.List[string]
    $cacheProblems = New-Object System.Collections.Generic.List[string]

    foreach ($sdk in (Get-FlutterSdkCandidates -Version $version)) {
        $checked.Add($sdk)
        if (-not (Test-Path -LiteralPath $sdk)) { continue }
        $exe = Get-FlutterExeInSdk -SdkRoot $sdk
        if (-not $exe) { continue }
        # 目录名按版本号拼出来只是候选；SDK 自报了别的版本就不认。按版本号拼出的目录
        # 自报别的版本，多半是版本缓存被写坏（BUG-5749），记下来报给人。
        $reported = Get-FlutterSdkVersion -SdkRoot $sdk
        if ($reported -and $reported -ne $version) {
            $problem = Get-FlutterSdkCacheProblem -SdkRoot $sdk -PinnedVersion $version
            if ($problem) { $cacheProblems.Add("$sdk：$problem") }
            continue
        }
        # fvm 缓存常是指向真实 SDK 的链接：按链接目标返回，同一份 SDK 只有一个路径
        # （package_config 的 flutterRoot、setup_worktree 的编译缓存预热都按路径认 SDK）。
        $item = Get-Item -LiteralPath $sdk
        if ($item.LinkType -and $item.Target) {
            $target = @($item.Target)[0]
            $targetExe = Get-FlutterExeInSdk -SdkRoot $target
            if ($targetExe) { return $targetExe }
        }
        return $exe
    }

    $mismatched = New-Object System.Collections.Generic.List[string]
    $onPath = @(Get-Command flutter -CommandType Application -ErrorAction SilentlyContinue)
    $seenSdks = @{}
    foreach ($cmd in $onPath) {
        # PATH 上同一 bin 目录会同时命中 flutter.bat 与无扩展名的 shell 脚本，按 SDK 去重。
        # PATH 上的 flutter 常是指向 SDK 的符号链接（Homebrew、/usr/local/bin、snap）：
        # 按链接目标推 SDK 根，否则会推成 /usr 之类、版本读不到被误判为不符。
        $source = $cmd.Source
        $cmdItem = Get-Item -LiteralPath $source -ErrorAction SilentlyContinue
        if ($cmdItem -and $cmdItem.LinkType -and $cmdItem.Target) {
            $linkTarget = @($cmdItem.Target)[0]
            if (-not [IO.Path]::IsPathRooted($linkTarget)) {
                $linkTarget = Join-Path (Split-Path -Parent $source) $linkTarget
            }
            $source = [IO.Path]::GetFullPath($linkTarget)
        }
        $sdk = Split-Path -Parent (Split-Path -Parent $source)
        if ($seenSdks.ContainsKey($sdk)) { continue }
        $seenSdks[$sdk] = $true
        $reported = Get-FlutterSdkVersion -SdkRoot $sdk
        if ($reported -eq $version) {
            $exe = Get-FlutterExeInSdk -SdkRoot $sdk
            if ($exe) { return $exe }
        }
        if (-not $reported) { $reported = '未知' }
        $mismatched.Add("$sdk（$reported）")
    }

    $pathNote = if ($mismatched.Count -gt 0) { "PATH 上的 flutter 版本不符：`n    " + ($mismatched -join "`n    ") } else { 'PATH 上没有 flutter。' }
    if ($cacheProblems.Count -gt 0) {
        # 装了 $version、只是版本缓存坏了：给修法，别让人去重装 SDK。
        throw ("找到了按版本号命名的 Flutter $version 目录，但它的版本缓存不对：`n" + ($cacheProblems -join "`n"))
    }
    throw @"
找不到 Flutter $version（版本取自 fushi/.fvmrc）。不会回退到其它版本：旧版本编不过本仓，pub get 还会改写 lockfile。
$pathNote
已查找的目录：
    $($checked -join "`n    ")
任选其一后重跑：
  - fvm install $version
  - 把 Flutter $version 解压到上面任一目录
  - 设 FUSHI_FLUTTER=<Flutter $version 的 flutter.bat 完整路径>
"@
}

# Git for Windows 的 bash（不用 PATH 上的裸 bash：那常是 WSL）。实现在 tool/git_bash.ps1。
. (Join-Path $PSScriptRoot 'git_bash.ps1')
# flutter / pub get 失败时按真实原因给提示（版本缓存 / 启动锁 / 网络）。
. (Join-Path $PSScriptRoot 'flutter_failure_hint.ps1')
. (Join-Path $PSScriptRoot 'setup_steps.ps1')

# --- 代理解析 --------------------------------------------------------------
function Get-ProxyFromEnv {
    [OutputType([string])]
    param()

    # Windows 环境变量名大小写不敏感，只查大写即可覆盖 https_proxy 等写法。
    foreach ($name in @('HTTPS_PROXY', 'HTTP_PROXY', 'ALL_PROXY')) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($value) { return $value.Trim() }
    }
    return $null
}

function Get-MainCheckoutRoot {
    [OutputType([string])]
    param([string]$Fallback)

    # worktree list 第一条永远是主 checkout；本机私有配置只存在那里，
    # 这样每个新 worktree 都不用再配一次。
    $line = & git worktree list --porcelain 2>$null |
        Select-String '^worktree ' |
        Select-Object -First 1
    if (-not $line) { return $Fallback }
    return ($line.Line -replace '^worktree ', '').Trim()
}

# 读 KEY=VALUE 形式的本机私有配置，只填当前进程尚未设置的变量（调用方显式设的永远赢）。
# 返回实际读到的文件路径；没有该文件返回 $null。
function Import-LocalBootstrapEnv {
    [OutputType([string])]
    param([string]$ConfigPath)

    if (-not (Test-Path $ConfigPath)) { return $null }

    # -Encoding UTF8 不能省：PowerShell 5.1 默认按 ANSI/GBK 解码，配置文件里带中文
    # 注释时，注释末尾落单的高位字节会把后面的换行当成 GBK 双字节的第二个字节吞掉，
    # 于是紧跟其后的那行（比如 HTTPS_PROXY=...）被并进注释里整行丢失。
    foreach ($rawLine in (Get-Content -LiteralPath $ConfigPath -Encoding UTF8)) {
        $line = $rawLine.Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }
        if ($line -notmatch '^(?<k>[A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?<v>.*)$') { continue }

        $key = $Matches['k']
        $value = $Matches['v'].Trim().Trim('"').Trim("'")
        if ([Environment]::GetEnvironmentVariable($key)) { continue }
        [Environment]::SetEnvironmentVariable($key, $value)
    }
    return $ConfigPath
}

# 探一次 pub.dev。必须显式指定代理：Windows PowerShell 的 .NET 默认走系统 IE 代理，
# 不认 HTTPS_PROXY 环境变量，不指定就测不到 pub 真正会走的那条路。
function Test-PubDevReachable {
    [OutputType([bool])]
    param(
        [string]$ProxyUrl,
        [int]$TimeoutSec = 10
    )

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $request = [Net.HttpWebRequest]::Create('https://pub.dev/api/packages/meta')
        $request.Method = 'HEAD'
        $request.Timeout = $TimeoutSec * 1000
        $request.ReadWriteTimeout = $TimeoutSec * 1000
        $request.UserAgent = 'fushi-bootstrap'
        if ($ProxyUrl) {
            $request.Proxy = New-Object Net.WebProxy($ProxyUrl, $true)
        }
        else {
            $request.Proxy = $null
        }
        $response = $request.GetResponse()
        $response.Close()
        return $true
    }
    catch {
        return $false
    }
}

function Resolve-BootstrapProxy {
    [OutputType([hashtable])]
    param([string]$RepoRoot)

    $fromEnv = Get-ProxyFromEnv
    if ($fromEnv) { return @{ Proxy = $fromEnv; Source = '调用方环境变量' } }

    if ($env:FUSHI_BOOTSTRAP_PROXY) {
        $explicit = $env:FUSHI_BOOTSTRAP_PROXY.Trim()
        return @{ Proxy = $explicit; Source = 'FUSHI_BOOTSTRAP_PROXY' }
    }

    $configPath = Join-Path (Get-MainCheckoutRoot -Fallback $RepoRoot) 'tool/bootstrap.local.env'
    $loaded = Import-LocalBootstrapEnv -ConfigPath $configPath
    $fromFile = Get-ProxyFromEnv
    if ($fromFile) { return @{ Proxy = $fromFile; Source = $loaded } }

    return @{ Proxy = $null; Source = $null }
}

# 配代理的三种办法。只在 pub get 输出里真有网络错误、且当前直连时给出（Get-FlutterFailureHint）。
function Get-ProxyHelpText {
    [OutputType([string])]
    param()

    return @"
按以下任一方式提供代理后重跑（优先级从高到低）：
  1) 和启动命令写在同一条命令里 —— agent 每次工具调用都是新 shell，
     上一条命令里设的环境变量不会留到下一条：
       PowerShell: `$env:HTTPS_PROXY='http://<host>:<port>'; powershell -ExecutionPolicy Bypass -File tool/setup_worktree.ps1
       Bash:       HTTPS_PROXY=http://<host>:<port> powershell -ExecutionPolicy Bypass -File tool/setup_worktree.ps1
  2) 只给 bootstrap 用，不污染其它工具：
       `$env:FUSHI_BOOTSTRAP_PROXY='http://<host>:<port>'
  3) 一次配置、所有 worktree 长期生效 —— 在主 checkout 建 tool/bootstrap.local.env
     （已 gitignore，仅本机，绝不入库）：
       HTTPS_PROXY=http://<host>:<port>
       NO_PROXY=localhost,127.0.0.1,::1
本机代理地址记在不入库的 CLAUDE.local.md 里，不要写进任何入库脚本。
"@
}

# 每一步何时开始、在等什么都记下来（tool/setup_steps.ps1）；从 setup_worktree.ps1 进来的并进它那份。
$setupMine = Start-SetupRecord -Root $root -What 'tool/bootstrap.ps1'
trap { if ($setupMine) { Stop-SetupRecord -Mine $true -ExitCode 1 }; break }
Write-SetupStep '找 Flutter SDK 与代理'
$flutter = Resolve-FlutterExe -RepoRoot $root
Write-Host "flutter: $flutter" -ForegroundColor DarkGray

$resolved = Resolve-BootstrapProxy -RepoRoot $root
$proxy = [string]$resolved.Proxy
if ($proxy) {
    # 两个都填上：pub 按 scheme 分别取，缺一个就有请求绕过代理。
    # 写进 $env: 才会被 flutter / dart / bash ci/apply-patches.sh 这些子进程继承。
    if (-not $env:HTTPS_PROXY) { $env:HTTPS_PROXY = $proxy }
    if (-not $env:HTTP_PROXY) { $env:HTTP_PROXY = $proxy }
    Write-Host "代理: $proxy (来源: $($resolved.Source))" -ForegroundColor DarkGray
}

# 预检只是提前示警，不当闸门 —— 实测单次 HEAD 探测会误报（探测 10s 超时失败，
# 同一时刻 pub get 自带重试仍然 45s 跑通）。拿它拦下能跑的环境是纯粹的倒退，
# 所以这里只把话说在前面，真判死刑交给 pub get 自己。
if (-not $env:FUSHI_BOOTSTRAP_SKIP_NETCHECK) {
    Write-SetupStep '预检 pub.dev' '网络（最多 10 秒）'
    if (-not (Test-PubDevReachable -ProxyUrl $proxy)) {
        if ($proxy) {
            Write-Warning "预检没连通 pub.dev（经代理 $proxy，来源: $($resolved.Source)，10s 超时）。可能只是抖动，继续往下跑；接下来若 pub get 报网络错误，先确认该代理进程还活着、端口没变。"
        }
        else {
            Write-Warning "预检没连通 pub.dev（直连，10s 超时）。可能只是抖动，继续往下跑；pub get 真失败时会按输出给出原因。"

        }
        Write-Host "（本机就该直连、这条预检恒误报的话，设 FUSHI_BOOTSTRAP_SKIP_NETCHECK=1 可整个跳过预检。）" -ForegroundColor DarkGray
    }
}

# 预编译第三方二进制（libmpv / ANGLE / libplacebo / FFmpegKit / LunaHook / jogamp …）不在 git 里：
# tool/vendored_binaries.json 钉 path / sha256 / URL，tool/vendored_binaries.py 按原路径取回并逐个校验，
# 已对上的只算一遍 sha256；下载件缓存在 %LOCALAPPDATA%\fushi\vendored-binaries，所有 worktree 共用。
# 放在代理解析之后：python 的 urllib 认 HTTPS_PROXY / HTTP_PROXY。
Write-SetupStep '取预编译二进制' '网络；同一份正由别的 worktree 下载时等它的锁'
& (Join-Path $PSScriptRoot 'vendored_binaries.ps1')

# 打过补丁的第三方包（单一真值 ci/apply-patches.sh → fushi/tool/patched_pub.dart）必须在
# pub get **之前**备好：根 pubspec 用 path override 把它们指到 .dart_tool/fushi_patched/<包>，
# 这一步把这些链接指向全机共用、按内容寻址的不可变副本（全局 pub cache 永远不改），顺带
# 建好本 checkout 的 Flutter SDK 条目（fushi/tool/flutter_sdk_store.dart）、修复旧分支留在
# pub cache 里的补丁残留。用 Git Bash 跑（见 Resolve-GitBash；绝不用 WSL bash）。
$gitBash = Resolve-GitBash
Write-SetupStep '补丁包与 Flutter SDK 条目' '条目仓的锁（别的 worktree 在建同一份）；第一次建要联网'
Write-Host "Patched packages + Flutter SDK patches... (bash: $gitBash)" -ForegroundColor Cyan
# apply-patches.sh 选 dart、找建 SDK 条目的来源 SDK 时优先认 FLUTTER_ROOT、否则取 PATH 上的
# flutter —— 钉成上面选中的那份，否则条目从 PATH 上的旧版本建（版本不符会直接报错）。
# 用正斜杠：交给 Git Bash 的路径别带反斜杠。
$flutterSdkRoot = (Split-Path -Parent (Split-Path -Parent $flutter)) -replace '\\', '/'
$previousFlutterRoot = $env:FLUTTER_ROOT
$env:FLUTTER_ROOT = $flutterSdkRoot
Push-Location $root
try {
    & $gitBash ci/apply-patches.sh
    $patchExit = $LASTEXITCODE
}
finally {
    Pop-Location
}
if ($patchExit -ne 0) {
    $env:FLUTTER_ROOT = $previousFlutterRoot
    # 最常见的原因是 SDK 版本缓存缺失 / 被写坏：apply-patches 按它认 SDK 版本挑补丁。
    $cacheProblem = Get-FlutterSdkCacheProblem -SdkRoot $flutterSdkRoot -PinnedVersion (Get-PinnedFlutterVersion -RepoRoot $root)
    if ($cacheProblem) { throw "ci/apply-patches.sh failed (exit $patchExit)。`n$cacheProblem" }
    throw "ci/apply-patches.sh failed (bash: $gitBash, exit $patchExit)，原因见上方输出。"
}

# 之后的 pub get / 生成 / 构建一律用本 checkout 的 Flutter SDK 条目（apply-patches 刚建好、记在
# .dart_tool/fushi_flutter_root）：全机 store 里按「SDK revision + flutter-sdk 补丁集 + 引擎 artifacts」
# 内容寻址的打好补丁的 SDK。上面选中的安装版 SDK 只当条目的来源，永远不被改写
# （fushi/tool/flutter_sdk_store.dart；IDE 的 Flutter SDK 路径也指这里，见 docs/agent/build.md）。
. (Join-Path $PSScriptRoot 'flutter_sdk_env.ps1')
$flutter = Use-FushiFlutterSdk -RepoRoot $root
$flutterSdkRoot = (Split-Path -Parent (Split-Path -Parent $flutter)) -replace '\\', '/'
Write-Host "Flutter SDK entry: $flutterSdkRoot" -ForegroundColor DarkGray

# Pub workspace：解析只在根发生一次，产出唯一的 pubspec.lock 和唯一的
# .dart_tool/package_config.json，所有成员共用。
#
# 这里以前是逐个 cd 进 6 个包各跑一次 pub get —— 那是 Melos 6 的做法，也正是
# 「主 app 与包各解析各的」的本地来源：fushi 被入库的 lock 钉在 sqlite3 3.3.3，
# packages/fushi_core 自己解析却拿到 3.5.2，包测试验证的依赖版本和生产跑的不是
# 同一个。改用 workspace 后各包的 pubspec.lock 由 pub 自动删除，再逐个 pub get
# 既是浪费也会重新制造 stray files。
Write-SetupStep 'pub get（根 workspace）' 'pub.dev'
Write-Host "pub get: workspace root" -ForegroundColor Cyan
$flutterTool = @(Get-FushiFlutterTool -SdkRoot $env:FLUTTER_ROOT)
$flutterProgram = $flutterTool[0]
$flutterArgs = @($flutterTool | Select-Object -Skip 1) + @('pub', 'get')
Push-Location $root
# 输出照常打到控制台，同时收下来：失败时按输出与 SDK 状态判原因。PS 5.1 里原生命令的
# stderr 经 2>&1 会包成 ErrorRecord，$ErrorActionPreference=Stop 下会直接中断，这里临时放开。
$pubLines = New-Object System.Collections.Generic.List[string]
$previousEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    & $flutterProgram @flutterArgs 2>&1 | ForEach-Object { $text = "$_"; $pubLines.Add($text); Write-Host $text }
    $pubExit = $LASTEXITCODE
}
finally {
    $ErrorActionPreference = $previousEap
}
if ($pubExit -ne 0) {
    Pop-Location
    $env:FLUTTER_ROOT = $previousFlutterRoot
    $hint = Get-FlutterFailureHint -Output ($pubLines -join "`n") -SdkRoot $flutterSdkRoot `
        -PinnedVersion (Get-PinnedFlutterVersion -RepoRoot $root) `
        -Proxy $proxy -ProxySource ([string]$resolved.Source) -ProxyHelp (Get-ProxyHelpText)
    throw "flutter pub get failed in workspace root (exit $pubExit)。`n$hint"
}
Pop-Location

Write-Host "`nWorkspace resolved (single lockfile at repo root)." -ForegroundColor Green

# 不参加 workspace 统一求解的包（analyzer 插件 packages/fushi_lints：它的门与包测试要
# 自己的 package_config）各自解析，清单与原因在 tool/pub_get_standalone.sh。
Write-SetupStep 'pub get（各自求解的包）' 'pub.dev'
Write-Host "Resolving standalone packages... (bash: $gitBash)" -ForegroundColor Cyan
Push-Location $root
try {
    & $gitBash tool/pub_get_standalone.sh
    $standaloneExit = $LASTEXITCODE
}
finally {
    Pop-Location
    $env:FLUTTER_ROOT = $previousFlutterRoot
}
if ($standaloneExit -ne 0) {
    throw "tool/pub_get_standalone.sh failed (bash: $gitBash, exit $standaloneExit)."
}

# fushi/lib/i18n/strings.g.dart 不入库：由 i18n json 生成（slang + dart format，带戳记，
# 输入没变秒退）。用 pub get 那份 SDK 的 dart。
$dartExe = Get-FushiSdkDart -SdkRoot $flutterSdkRoot
Write-SetupStep '生成 i18n' '本检出的生成锁；没命中内容仓时是本机 CPU'
Write-Host "Generating i18n (fushi/tool/gen_i18n.dart)..." -ForegroundColor Cyan
Push-Location $root
try {
    & $dartExe fushi/tool/gen_i18n.dart
    $genExit = $LASTEXITCODE
}
finally {
    Pop-Location
}
if ($genExit -ne 0) {
    throw "fushi/tool/gen_i18n.dart failed (exit $genExit)."
}

# --- Rust 原生硬依赖（清单读登记表 native/crates.json，见 tool/native_libs.ps1）------------------
# 备库逻辑（戳记复用 / 兄弟 worktree 拷贝 / 编译）在 tool/native_libs.ps1，已有 worktree 缺库时也可单独跑它。
if ($SkipNativeCompute -or $env:FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE) {
    Write-Warning "已跳过 Rust 原生库（硬依赖）：flutter build / test 之前必须跑 tool/native_libs.ps1（或 native/<crate>/ 下对应平台的 build_* 脚本）。"
}
else {
    Write-SetupStep 'Rust 原生库' '同一份源码正由别的 worktree 编时等它；否则本机 CPU（cargo）'
    & (Join-Path $PSScriptRoot 'native_libs.ps1') -GitBash $gitBash
}
Stop-SetupRecord -Mine $setupMine

Write-Host "`nBootstrap complete. Build with, e.g.:" -ForegroundColor Green
Write-Host "  cd fushi; & '$flutter' build windows --release"
