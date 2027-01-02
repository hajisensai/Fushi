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
    - 从主 checkout(没有就从 git 公共目录下的备份)把本地真值文件(每个入库模板
      `*_secret.example.dart` 对应的 `*_secret.dart`)放进当前 worktree 的同一路径。
      清单按模板动态读取(零硬编码)。目标路径必须是被忽略、未被跟踪的——否则拒绝
      (老分支上它还是跟踪文件，放进去就是一次待提交的泄露)。不设 skip-worktree；
      发现旧方案留下的 skip-worktree 密钥标记就先备份真值、再清掉(见 -AllWorktrees)。
    - 调 tool/bootstrap.ps1 完成 pub get + 打补丁(可用 -SkipBootstrap 跳过)。

  失败提示：pub get / 打补丁失败时按真实原因报（tool/flutter_failure_hint.ps1）——
  共用 SDK 的版本缓存 bin/cache/flutter.version.json 缺失或被写坏(BUG-5749)、SDK 启动锁
  被别的 worktree 的 flutter 命令占着、输出里真有网络错误，各给各的修法。

  网络：默认直连。确实要代理的机器，bootstrap 在本脚本同一个 PowerShell 进程里跑，代理
  只能靠环境变量继承(agent 每次工具调用都是新 shell)：和启动命令写在同一条命令里，或在
  主 checkout 建 tool/bootstrap.local.env(gitignore，本机私有)一次配好。详见
  tool/bootstrap.ps1 头部注释。

.PARAMETER AllWorktrees
  迁移用：对本仓库全部 worktree(含主 checkout)清掉旧方案留下的 skip-worktree 密钥标记
  (真值先备份到 git 公共目录下的 fushi-baked-secrets/，再还原入库版本)。不带本开关时只
  处理当前 worktree。处理完后各 worktree 拉新代码不会再撞 "local changes would be
  overwritten"；之后在任一 worktree 跑本脚本，真值从备份放回被忽略的路径。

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
param([switch]$SkipBootstrap, [switch]$SkipNativeCompute, [switch]$SkipTestSeed, [switch]$AllWorktrees)

$ErrorActionPreference = "Stop"

# 本文件的中文提示重定向到管道时默认按 GBK 编码，agent 读到的是乱码。
# (文件本身必须存成 UTF-8 with BOM，否则 PowerShell 5.1 按 ANSI 解码源码。)
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

# --- 定位当前 worktree 根 与 主 checkout 根 -------------------------------
$here = (& git rev-parse --show-toplevel 2>$null | Out-String).Trim()
if (-not $here) {
    throw "不在 git 仓库内，无法定位 worktree。先 cd 到目标 worktree 再运行。"
}
# 就绪的是当前目录所在的检出。用别的检出里的那份脚本启动时，意图多半是脚本所在的检出：
# 不猜，直接报错——以前照当前目录初始化完还打印「就绪」，要用的那个其实什么都没有(BUG-6897)。
# 两边都取 git 报的根目录，写法一致，可以直接比。
$own = (& git -C $PSScriptRoot rev-parse --show-toplevel 2>$null | Out-String).Trim()
if ($own -ine $here) {
    throw "当前目录在 $here，脚本却是 $own 的。先 cd 到要初始化的 worktree，再跑它自己的 tool/setup_worktree.ps1。"
}

$mainLine = (& git worktree list --porcelain | Select-String '^worktree ' | Select-Object -First 1)
if (-not $mainLine) { throw "无法解析 git worktree list 输出。" }
$mainWt = ($mainLine.Line -replace '^worktree ', '').Trim()

# git 一律返回正斜杠；统一后大小写不敏感比较(Windows 路径不区分大小写)。
. (Join-Path $PSScriptRoot 'setup_steps.ps1')
$setupMine = Start-SetupRecord -Root $here -What 'tool/setup_worktree.ps1'
trap { if ($setupMine) { Stop-SetupRecord -Mine $true -ExitCode 1 }; break }
Write-SetupStep '密钥与 git 钩子'

$hereN = ($here -replace '\\', '/')
$mainN = ($mainWt -replace '\\', '/')

# --- 本地真值密钥（被忽略、从不入库的 *_secret.dart） ---------------------------
# 旧做法是「入库占位 + skip-worktree 藏真值」：那个标志只在本 worktree 的 index 里，
# 任何并发的 index 写入(本脚本在后台跑、前台同时 git merge)都会把它冲掉，冲掉后真值
# 就是普通的本地修改，`git add -u` 照提——2026-12-01 合并 #4668 就这样把日志上传 token
# 提交进了 develop(docs/bugs/BUG-5786-secret-files-tracked.md)。现在真值只放在被忽略的
# 路径：git 根本看不见它，没有任何 index 操作能把它带进提交。
#
# 真值备份目录：git 公共目录下(主 checkout 与所有 worktree 共用、永不入库)。清旧
# skip-worktree 标记前先把真值存到这里，迁移后再从这里放回被忽略的路径。
#   by-worktree/<worktree 路径>/<f>  每个 worktree 各存一份，谁也不覆盖谁；
#   <f>                              放回时用的那份：主 checkout 的值优先(总是写)，
#                                    其它 worktree 只在它缺失时补，内容不同就报出来、
#                                    不覆盖(那份值仍在 by-worktree 里)。
$commonDir = (& git rev-parse --path-format=absolute --git-common-dir | Out-String).Trim()
$secretBackup = Join-Path $commonDir 'fushi-baked-secrets'

function Test-SameFile {
    param([string]$A, [string]$B)
    (Test-Path -LiteralPath $A) -and (Test-Path -LiteralPath $B) -and
        ((Get-FileHash -LiteralPath $A).Hash -eq (Get-FileHash -LiteralPath $B).Hash)
}

function Copy-Verified {
    # 拷完逐字节比对；不一致就抛，调用方据此不去清标记。
    param([string]$Source, [string]$Destination)
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Destination) | Out-Null
    Copy-Item -Force -LiteralPath $Source -Destination $Destination
    if (-not (Test-SameFile $Source $Destination)) { throw "备份 $Destination 与原文件不一致" }
}

function Write-IndexBlob {
    # 名字不带 git：它不把调用点的实参原样转给 git(git 的参数在下面的 Arguments 字面量里)；
    # 名字带 git 的命令会被 fushi/test/tools/git_entry_env_test.dart 当成 git 按参数扫。
    # 把 index 里的 blob 原样(字节)写到 $Dest。不走 PowerShell 管道：管道按行转码，会改坏
    # 内容与换行。
    param([string]$Worktree, [string]$Spec, [string]$Dest)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    $psi.Arguments = "-C `"$Worktree`" cat-file blob `"$Spec`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $err = $p.StandardError.ReadToEndAsync()
    $ms = New-Object System.IO.MemoryStream
    $p.StandardOutput.BaseStream.CopyTo($ms)
    $p.WaitForExit()
    if ($p.ExitCode -ne 0) { throw "git cat-file blob $Spec 失败: $($err.Result)" }
    [System.IO.File]::WriteAllBytes($Dest, $ms.ToArray())
}

function Clear-LegacySkipWorktreeSecret {
    # 一个 worktree 里旧方案留下的 skip-worktree 密钥文件。顺序保证任何一步失败都不会留下
    # 「没有标记 + 真值」(BUG-5786 的原形态)：
    #   1. 工作区内容与 index 不同(真值)就先备份，逐字节核对；
    #   2. 标记还在时，把工作区文件写回 index 里的入库内容，核对 blob id；
    #   3. 最后才清标记。
    # 1、2 失败就抛、标记还在；3 失败时文件已是入库内容，无害。不清标记的话，拉到「该文件已不
    # 入库」的提交时 git 报 "local changes would be overwritten" 拒绝更新。之后在新代码上
    # 跑一次本脚本，真值从备份放回被忽略的同一路径。
    param([string]$Worktree, [bool]$IsMain)
    $flagged = & git -C $Worktree ls-files -v |
        Where-Object { $_ -match '^[Ss] ' } |
        ForEach-Object { ($_ -replace '^[Ss] ', '').Trim() } |
        Where-Object { $_ -like '*_secret.dart' }
    $wtId = ($Worktree -replace '[:\\/ ]+', '_').Trim('_')
    foreach ($f in $flagged) {
        $file = Join-Path $Worktree $f
        $indexBlob = (& git -C $Worktree rev-parse ":$f" | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $indexBlob) { throw "$Worktree : 读不到 index 里的 $f" }
        if (Test-Path -LiteralPath $file) {
            $workBlob = (& git -C $Worktree hash-object -- $f | Out-String).Trim()
            if ($LASTEXITCODE -ne 0 -or -not $workBlob) { throw "$Worktree : hash-object $f 失败" }
            if ($workBlob -ne $indexBlob) {
                Copy-Verified -Source $file -Destination (Join-Path (Join-Path (Join-Path $secretBackup 'by-worktree') $wtId) $f)
                $canon = Join-Path $secretBackup $f
                if ($IsMain -or -not (Test-Path -LiteralPath $canon)) {
                    Copy-Verified -Source $file -Destination $canon
                    Write-Host "  备份真值: $Worktree : $f -> $canon" -ForegroundColor Green
                }
                elseif (-not (Test-SameFile $file $canon)) {
                    Write-Host "  注意: $Worktree 的 $f 与已备份的值不同(主 checkout 优先)，未覆盖；它的值留在 $secretBackup/by-worktree/$wtId/$f" -ForegroundColor Yellow
                }
            }
        }
        Write-IndexBlob -Worktree $Worktree -Spec ":$f" -Dest $file
        $after = (& git -C $Worktree hash-object -- $f | Out-String).Trim()
        if ($after -ne $indexBlob) { throw "$Worktree : $f 写回入库内容后核对不符($after != $indexBlob)" }
        & git -C $Worktree update-index --no-skip-worktree -- $f
        if ($LASTEXITCODE -ne 0) { throw "$Worktree : update-index --no-skip-worktree $f 失败(文件已是入库内容，可重跑)" }
        Write-Host "  清掉旧 skip-worktree 标记并还原入库版本: $Worktree : $f" -ForegroundColor Yellow
    }
}

if ($AllWorktrees) {
    # 一次处理本仓库的全部 worktree(含主 checkout，且主 checkout 先处理：它的值优先进备份)。
    # 只动 skip-worktree 的 *_secret.dart。
    $all = & git worktree list --porcelain | Select-String '^worktree ' |
        ForEach-Object { ($_.Line -replace '^worktree ', '').Trim() }
    $ordered = @($all | Where-Object { ($_ -replace '\\', '/') -ieq $mainN }) +
        @($all | Where-Object { ($_ -replace '\\', '/') -ine $mainN })
    foreach ($wt in $ordered) {
        if (Test-Path -LiteralPath $wt) {
            Clear-LegacySkipWorktreeSecret -Worktree $wt -IsMain ((($wt -replace '\\', '/') -ieq $mainN))
        }
    }
}
else {
    Clear-LegacySkipWorktreeSecret -Worktree $here -IsMain ($hereN -ieq $mainN)
}

# 模板是入库文件，按本 worktree 检出的版本读清单。pathspec 里的 * 跨目录匹配。
$templates = & git -C $here ls-files -- 'fushi/lib/*_secret.example.dart'
foreach ($tpl in $templates) {
    $f = $tpl -replace '_secret\.example\.dart$', '_secret.dart'
    $dst = Join-Path $here $f
    # 来源：主 checkout 的同一路径(本机真值的所在)，但只认那里**未被跟踪**的文件——还在
    # 跟踪的是迁移前的入库占位(上面刚还原过)；没有就用备份。本身就是主 checkout 时只看
    # 备份，且只补缺失的文件。
    $candidates = @()
    if ($hereN -ine $mainN) {
        $mainTracked = & git -C $mainWt ls-files -- $f
        if (-not $mainTracked) { $candidates += (Join-Path $mainWt $f) }
    }
    $candidates += (Join-Path $secretBackup $f)
    $src = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $src) { continue }
    if ($hereN -ieq $mainN -and (Test-Path -LiteralPath $dst)) { continue }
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
    Write-Host "  OK 真值已放入(被忽略、不入库): $f  <- $src" -ForegroundColor Green
}

# --- git 合并驱动 + strings.g.dart 钩子 -------------------------------------------
# .gitattributes 里 merge=<名> 的合并驱动（docs/BUGS.md 按索引行；界面文案已按域拆进 fushi/i18n_src/，不再需要驱动）由
# tool/git_hooks/install.sh 统一注册进仓库级 git config(bootstrap.sh 也跑它)，这里不另写。
#
# --- strings.g.dart 不入库：git 钩子 + 生成 -----------------------------------------
# fushi/lib/i18n/strings.g.dart 由 fushi/tool/gen_i18n.dart 生成、不入库：切分支 / 合并会删掉
# 或让它过期。tool/git_hooks/install.sh 往仓库级 hooks 目录(git rev-parse --git-path hooks，
# 主 checkout 与所有 worktree 共用；设了 core.hooksPath 就是那里)的 post-checkout / post-merge
# 写一段带标记的块(只改标记之间，用户自己的钩子行保留)，切换后调 tool/git_hooks/gen_i18n.sh
# 重新生成(戳记没变秒退)。块本身先清掉 git 导出的 GIT_DIR 等变量再调脚本(checkout 到还带旧版
# gen_i18n.sh 的提交也不会经 Flutter 启动脚本写坏共用 SDK，BUG-5749)；每次跑本脚本都会把已装的
# 旧块原地换新。硬门在 fushi/tool/heavy.dart：本机每次 analyze / test / build 前都生成。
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

# --- CI 红了自动转回 Claude Code 会话 -----------------------------------------------
# 用户级钩子，只给对仓库有写权限的人装，每个版本只装一次；装不上不影响初始化。
# 说明见 docs/agent/rules-detail.md「CI 红了自动转交」。
if (Get-Command node -ErrorAction SilentlyContinue) {
    & node (Join-Path $here 'tool/claude_hooks/ci_red_watch.mjs') --install --if-maintainer
    if ($LASTEXITCODE -ne 0) { Write-Warning 'tool/claude_hooks/ci_red_watch.mjs 没装上，CI 红了不会自动转回会话。' }
}

# --- bootstrap(pub get + 打补丁) ------------------------------------------
if ($SkipBootstrap) {
    # bootstrap 会在 pub get 之后生成；跳过它时也要生成(依赖已解析过的 worktree 约 1~15 秒、
    # 不联网)。还没 pub get 过的 worktree 由 gen_i18n.sh 说明原因后跳过，失败则让本脚本失败。
    Write-SetupStep '生成 i18n' '本检出的生成锁；没命中内容仓时是本机 CPU'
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
    Stop-SetupRecord -Mine $setupMine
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
    # 用 pub get 写进 package_config 的那份 SDK（即 bootstrap 选中的 3.50.3），不用 PATH 上的 dart。
    $cfg = Join-Path $Root '.dart_tool/package_config.json'
    if (-not (Test-Path -LiteralPath $cfg)) { throw "找不到 $cfg（bootstrap 的 pub get 没成功）。" }
    $m = [regex]::Match([IO.File]::ReadAllText($cfg), '"flutterRoot"\s*:\s*"([^"]*)"')
    if (-not $m.Success) { throw "$cfg 里没有 flutterRoot。" }
    $sdk = ([Uri]$m.Groups[1].Value).LocalPath
    return Get-FushiSdkDart -SdkRoot $sdk
}
. (Join-Path $PSScriptRoot 'flutter_sdk_env.ps1')
$setupDart = Resolve-SetupDart -Root $here

Write-SetupStep '复用 build hook 下载产物' '网络（本机没有的才下载）'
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
    Write-SetupStep 'flutter test 编译 seed' '全机没有这份时要编一次，经调度器排队'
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

Stop-SetupRecord -Mine $setupMine
Write-Host "`nworktree 就绪。" -ForegroundColor Green
