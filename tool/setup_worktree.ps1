<#
.SYNOPSIS
  新建 git worktree 后的一键就绪脚本。

.DESCRIPTION
  本仓库强制在独立 git worktree 里改代码。两类东西不会随 worktree 自动到位，
  历史上靠 agent 手动 cp / 手动配置，反复出错：

    1) 本地真值密钥 —— 烘进包里的密钥（google_oauth_secret.dart / opensubtitles_secret.dart
       等，fushi/lib 下所有 `*_secret.dart`）是被 .gitignore 忽略、从不入库的文件，
       入库的只有同目录的 `*_secret.example.dart`（全空默认值）。新 worktree 里没有
       它们：fushi/tool/gen_i18n.dart 会从模板生成空值版（够编译、够 flutter test），
       要在 worktree 里真机验证 Google Drive 登录 / 日志上传就得从主 checkout 拿真值。

    2) 依赖解析 —— .dart_tool 每个 worktree 独立，不跑 pub get / bootstrap，
       flutter test 直接跑不起来。

  本脚本：
    - 从主 checkout 把本地真值文件(每个入库模板 `*_secret.example.dart` 对应的
      `*_secret.dart`)拷进当前 worktree 的同一路径。清单按模板动态读取(零硬编码)。
      目标路径必须是被忽略、未被跟踪的——否则拒绝拷贝(老分支上它还是跟踪文件，
      拷进去就是一次待提交的泄露)。不碰 index，不设 skip-worktree。
    - 调 tool/bootstrap.ps1 完成 pub get + 打补丁(可用 -SkipBootstrap 跳过)。

  网络：bootstrap 是在本脚本同一个 PowerShell 进程里跑的，代理只能靠环境变量继承。
  agent 每次工具调用都是新 shell，上一条命令里设的 HTTPS_PROXY 不会留到下一条 ——
  要用代理就和启动命令写在同一条命令里，或者在主 checkout 建 tool/bootstrap.local.env
  (gitignore，本机私有)一次配好，后者对所有 worktree 长期生效。bootstrap 开跑前会先探
  一次 pub.dev，不通就把这几种配法打在前面，不再等几分钟后甩一句 socket error 了事。
  详见 tool/bootstrap.ps1 头部注释。

.PARAMETER SkipBootstrap
  只搬运密钥，不跑 pub get / bootstrap。WorktreeCreate 钩子用此开关，避免在
  worktree 创建时同步阻塞数分钟；需要 flutter test 前再手动 tool/bootstrap.ps1。

.PARAMETER SkipNativeCompute
  透传给 tool/bootstrap.ps1：不备 Rust 原生库（清单读登记表 native/crates.json，见 tool/native_libs.ps1；
  app 与 flutter test 的硬依赖；兄弟 worktree 有同源码产物时直接拷，否则需要 cargo 编）。跳过后
  flutter build / test 之前必须手动跑 tool/native_libs.ps1。

.PARAMETER SkipTestSeed
  不准备 flutter test 的第三方库编译 seed(见下方「flutter test 第三方库编译 seed」一节)。
  默认在 bootstrap 之后做：全机缓存里有就拷，没有就生成一次(要跑一次 flutter test)。

.EXAMPLE
  # 在新建好的 worktree 目录里(cwd 在该 worktree 内)：
  pwsh -File tool/setup_worktree.ps1                # 搬密钥 + bootstrap
  pwsh -File tool/setup_worktree.ps1 -SkipBootstrap # 只搬密钥(秒级)
#>
[CmdletBinding()]
param([switch]$SkipBootstrap, [switch]$SkipNativeCompute, [switch]$SkipTestSeed)

$ErrorActionPreference = "Stop"

# 本文件的中文提示重定向到管道时默认按 GBK 编码，agent 读到的是乱码。
# (文件本身必须存成 UTF-8 with BOM，否则 PowerShell 5.1 按 ANSI 解码源码。)
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

# --- 定位当前 worktree 根 与 主 checkout 根 -------------------------------
$here = (& git rev-parse --show-toplevel 2>$null | Out-String).Trim()
if (-not $here) {
    throw "不在 git 仓库内，无法定位 worktree。先 cd 到目标 worktree 再运行。"
}

$mainLine = (& git worktree list --porcelain | Select-String '^worktree ' | Select-Object -First 1)
if (-not $mainLine) { throw "无法解析 git worktree list 输出。" }
$mainWt = ($mainLine.Line -replace '^worktree ', '').Trim()

# git 一律返回正斜杠；统一后大小写不敏感比较(Windows 路径不区分大小写)。
$hereN = ($here -replace '\\', '/')
$mainN = ($mainWt -replace '\\', '/')

# --- 搬运本地真值密钥（被忽略、从不入库的 *_secret.dart） ---------------------
# 旧做法是「入库占位 + skip-worktree 藏真值」：那个标志只在本 worktree 的 index 里，
# 任何并发的 index 写入(本脚本在后台跑、前台同时 git merge)都会把它冲掉，冲掉后真值
# 就是普通的本地修改，`git add -u` 照提——2026-12-01 合并 #4668 就这样把日志上传 token
# 提交进了 develop(docs/bugs/BUG-5786-secret-files-tracked.md)。现在真值只放在被忽略的路径：git 根本
# 看不见它，没有任何 index 操作能把它带进提交。
if ($hereN -ieq $mainN) {
    Write-Host "当前就是主 checkout ($here)，无需搬运密钥。" -ForegroundColor Yellow
}
else {
    # 模板是入库文件，按本 worktree 检出的版本读清单。pathspec 里的 * 跨目录匹配。
    $templates = & git -C $here ls-files -- 'fushi/lib/*_secret.example.dart'
    foreach ($tpl in $templates) {
        $f = $tpl -replace '_secret\.example\.dart$', '_secret.dart'
        $src = Join-Path $mainWt $f
        $dst = Join-Path $here $f
        if (-not (Test-Path -LiteralPath $src)) {
            Write-Host "  跳过(主 checkout 无此文件，gen_i18n 会从模板生成空值): $f" -ForegroundColor DarkGray
            continue
        }
        # 只往「被忽略且未跟踪」的路径里放真值。`ls-files -- <path>` 未跟踪时输出空、
        # 退出码 0(不用 --error-unmatch：未命中写 stderr，PS 5.1 会当成中断)。
        $tracked = & git -C $here ls-files -- $f
        if ($tracked) {
            Write-Host "  拒绝(本 worktree 里 $f 是跟踪文件，拷入真值就会被提交；这是迁移前的旧分支)" -ForegroundColor Red
            continue
        }
        & git -C $here check-ignore -q --no-index -- $f
        if ($LASTEXITCODE -ne 0) {
            throw "$f 没有被 .gitignore 忽略，拒绝放入真值。检查 .gitignore 的 /fushi/lib/**/*_secret.dart 规则。"
        }
        $dstDir = Split-Path -Parent $dst
        if (-not (Test-Path $dstDir)) {
            New-Item -ItemType Directory -Force -Path $dstDir | Out-Null
        }
        Copy-Item -Force -LiteralPath $src -Destination $dst
        Write-Host "  OK 真值已拷入(被忽略、不入库): $f" -ForegroundColor Green
    }
}

# --- git 合并驱动 + strings.g.dart 钩子 -------------------------------------------
# .gitattributes 里 merge=<名> 的合并驱动（i18n json 按 key、docs/BUGS.md 按索引行）由
# tool/git_hooks/install.sh 统一注册进仓库级 git config(bootstrap.sh 也跑它)，这里不另写。
#
# --- strings.g.dart 不入库：git 钩子 + 生成 -----------------------------------------
# fushi/lib/i18n/strings.g.dart 由 fushi/tool/gen_i18n.dart 生成、不入库：切分支 / 合并会删掉
# 或让它过期。tool/git_hooks/install.sh 往仓库级 hooks 目录(git rev-parse --git-path hooks，
# 主 checkout 与所有 worktree 共用；设了 core.hooksPath 就是那里)的 post-checkout / post-merge
# 写一段带标记的块(只改标记之间，用户自己的钩子行保留)，切换后调 tool/git_hooks/gen_i18n.sh
# 重新生成(戳记没变秒退)。硬门在 fushi/tool/heavy.dart：本机每次 analyze / test / build 前都生成。
function Resolve-SetupBash {
    [OutputType([string])]
    param()
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return 'bash' }
    # git --exec-path = <Git>/mingw64/libexec/git-core；git 钩子本身就由这份 Git 的 sh 执行。
    $execPath = (& git --exec-path | Out-String).Trim()
    if ($execPath) {
        $gitRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $execPath))
        foreach ($rel in @('bin/bash.exe', 'usr/bin/bash.exe')) {
            $candidate = Join-Path $gitRoot $rel
            if (Test-Path -LiteralPath $candidate) { return $candidate }
        }
    }
    throw "找不到 Git for Windows 的 bash(git --exec-path=$execPath)，装不了 i18n git 钩子。"
}
$setupBash = Resolve-SetupBash
Push-Location $here
try {
    & $setupBash tool/git_hooks/install.sh
    $hookExit = $LASTEXITCODE
}
finally {
    Pop-Location
}
if ($hookExit -ne 0) { throw "tool/git_hooks/install.sh failed (exit $hookExit)." }

# --- bootstrap(pub get + 打补丁) ------------------------------------------
if ($SkipBootstrap) {
    # bootstrap 会在 pub get 之后生成；跳过它时也要生成(依赖已解析过的 worktree 约 1~15 秒、
    # 不联网)。还没 pub get 过的 worktree 由 gen_i18n.sh 说明原因后跳过，失败则让本脚本失败。
    Push-Location $here
    try {
        & $setupBash tool/git_hooks/gen_i18n.sh setup
        $genExit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($genExit -ne 0) { throw "tool/git_hooks/gen_i18n.sh setup failed (exit $genExit)." }
    # 不入库的预编译二进制（tool/vendored_binaries.json）也由 bootstrap 取回；跳过 bootstrap
    # 时它们缺席，读 libmpv / FFmpegKit / LunaHook 的构建和测试会报文件不存在。
    Write-Host "`n已跳过 bootstrap。跑 flutter test / build 前请先: pwsh -File tool/bootstrap.ps1（含取回不入库的预编译二进制；只要二进制: pwsh -File tool/vendored_binaries.ps1）" -ForegroundColor Cyan
    return
}

Write-Host "`n开始 bootstrap (pub get + 打补丁)..." -ForegroundColor Cyan
$bootstrap = Join-Path $here 'tool/bootstrap.ps1'
if (-not (Test-Path $bootstrap)) { throw "找不到 $bootstrap" }
Push-Location $here
try {
    & $bootstrap -SkipNativeCompute:$SkipNativeCompute
}
finally {
    Pop-Location
}

# --- 复用 build hook 的下载产物 -------------------------------------------------
# 新 worktree 第一次 flutter test 会让 pdfium_dart / sqlite3 的 build hook 各自从 GitHub
# 重下一遍（2026-11-20 实测 pdfium 约 17 秒）。下载产物在
# .dart_tool/hooks_runner/shared/<包>/build/ 下按内容寻址，与 worktree 路径无关，可以先拷进来；
# input.json、hook.dill、依赖哈希等写死了源 worktree 绝对路径的东西不拷。pdfium 的 hook 只看
# 文件在不在，所以工具只拷 sha256 与钉值相符的文件。细节见 fushi/tool/worktree_seed/hook_downloads.dart
# 与 docs/agent/build.md「新 worktree 第一次 flutter test」。
function Resolve-SetupDart {
    [OutputType([string])]
    param([string]$Root)
    # 用 pub get 写进 package_config 的那份 SDK（即 bootstrap 选中的 3.50.0），不用 PATH 上的 dart。
    $cfg = Join-Path $Root '.dart_tool/package_config.json'
    if (-not (Test-Path -LiteralPath $cfg)) { throw "找不到 $cfg（bootstrap 的 pub get 没成功）。" }
    $m = [regex]::Match([IO.File]::ReadAllText($cfg), '"flutterRoot"\s*:\s*"([^"]*)"')
    if (-not $m.Success) { throw "$cfg 里没有 flutterRoot。" }
    $sdk = ([Uri]$m.Groups[1].Value).LocalPath
    $exe = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'dart.bat' } else { 'dart' }
    $dart = Join-Path $sdk "bin/$exe"
    if (-not (Test-Path -LiteralPath $dart)) { throw "找不到 $dart。" }
    return $dart
}
$setupDart = Resolve-SetupDart -Root $here

Write-Host "`n复用 build hook 的下载产物..." -ForegroundColor Cyan
Push-Location $here
try {
    & $setupDart fushi/tool/worktree_seed.dart hooks --repo $here
    $hookSeedExit = $LASTEXITCODE
}
finally {
    Pop-Location
}
if ($hookSeedExit -ne 0) {
    # 只是少了加速：hook 会自己下载，worktree 照样可用；退出码原样报出来，不当成功。
    Write-Host "build hook 下载产物复用失败(exit $hookSeedExit)，首次 flutter test 会自己下载。" -ForegroundColor Yellow
}

# --- flutter test 第三方库编译 seed ---------------------------------------------
# 不能拷兄弟 worktree 的 build/test_cache：fushi 测试的 dill 都带源 worktree 路径下的
# fushi/lib，frontend_server 发现 package: 库路径对不上就整份丢弃(PackageChangedError)
# 再冷编。这里用全机共用、只含 Flutter SDK 与 pub 库的 seed(按 SDK revision、pubspec.lock、
# app 版本号分 key，存 %LOCALAPPDATA%/fushi-heavy/test-seed/)，拷贝(不硬链接，flutter test
# 会原地写回)进 fushi/build/test_cache/build/。没有就在本 worktree 用真实 flutter test 编一个
# 只 import 第三方库的入口生成(经 heavy 租约，约 20~50 秒，每个 key 全机一次)。
if ($SkipTestSeed) {
    Write-Host "`n已跳过 flutter test 编译 seed(-SkipTestSeed)。" -ForegroundColor DarkGray
}
else {
    Write-Host "`n准备 flutter test 第三方库编译 seed..." -ForegroundColor Cyan
    Push-Location $here
    try {
        & $setupDart fushi/tool/worktree_seed.dart kernel --repo $here
        $kernelSeedExit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($kernelSeedExit -ne 0) {
        Write-Host "flutter test 编译 seed 没备好(exit $kernelSeedExit，原因见上)，首次 flutter test 冷编。" -ForegroundColor Yellow
    }
}

Write-Host "`nworktree 就绪。" -ForegroundColor Green
