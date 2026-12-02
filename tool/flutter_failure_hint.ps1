<#
  flutter / pub get 失败时按真实原因给出可操作的提示。tool/bootstrap.ps1 dot-source 本文件：
    . (Join-Path <仓库根> 'tool/flutter_failure_hint.ps1')
  判据只在这里写一次，测试 fushi/test/build/flutter_failure_hint_test.dart。

  以前 bootstrap 的 pub get 一失败就把原因归到「没配代理」，而本机实际碰到的是：
    - SDK 版本缓存缺失 / 被写坏：bin/cache/flutter.version.json 不在，或自报的版本不是本仓钉定的
      （git 钩子 / 合并驱动带着 GIT_DIR 起了 Flutter 启动脚本，BUG-5749）；
    - 启动锁被占：别的 worktree 的 flutter 命令正持有 SDK 的 bin/cache/lockfile 或在重建工具
      （只认 Flutter 自己的 'Waiting for another flutter command to release the startup lock'）。
  网络错误只在输出里真有网络错误时才这么说。
#>

# SDK 版本缓存的问题；没问题返回 $null。只读文件，不执行 flutter。
function Get-FlutterSdkCacheProblem {
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$SdkRoot,
        [string]$PinnedVersion
    )

    $json = Join-Path $SdkRoot 'bin/cache/flutter.version.json'
    $flutterName = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'flutter.bat' } else { 'flutter' }
    $flutterExe = Join-Path $SdkRoot (Join-Path 'bin' $flutterName)
    $fix = @"
修法（在普通终端里跑，不要在 git 钩子 / 合并驱动 / rebase --exec 里跑——那里 git 导出的 GIT_DIR 会让
Flutter 启动脚本按本仓的 git 算版本，正是写坏它的原因，BUG-5749）：
  Remove-Item -LiteralPath '$json' -ErrorAction SilentlyContinue
  & '$flutterExe' --version
确认它报 $PinnedVersion 后重跑 tool/setup_worktree.ps1。
"@
    if (-not (Test-Path -LiteralPath $json)) {
        return "Flutter SDK 的版本缓存缺失：$json 不存在（启动脚本判定工具快照过期时会先删它、重建工具时再写回；重建被打断或在 git 钩子里进行就会缺）。`n$fix"
    }
    $m = [regex]::Match([IO.File]::ReadAllText($json), '"frameworkVersion"\s*:\s*"([^"]+)"')
    if (-not $m.Success) {
        return "Flutter SDK 的版本缓存读不出版本：$json 里没有 frameworkVersion。`n$fix"
    }
    $reported = $m.Groups[1].Value.Trim()
    if ($PinnedVersion -and $reported -ne $PinnedVersion) {
        return "Flutter SDK 的版本缓存被写坏：$json 自报 $reported，本仓钉定 $PinnedVersion（fushi/.fvmrc）。`n$fix"
    }
    return $null
}

# 按失败输出与 SDK 状态给出原因与修法。顺序：版本缓存 > 启动锁 > 网络 > 其它。
function Get-FlutterFailureHint {
    [OutputType([string])]
    param(
        [string]$Output,
        [Parameter(Mandatory)][string]$SdkRoot,
        [string]$PinnedVersion,
        [string]$Proxy,
        [string]$ProxySource,
        [string]$ProxyHelp
    )

    $cache = Get-FlutterSdkCacheProblem -SdkRoot $SdkRoot -PinnedVersion $PinnedVersion
    if ($cache) { return $cache }

    # 只认 Flutter 启动锁自己的输出（flutter_tools 拿不到 bin/cache/lockfile 时打印）。泛化的
    # Windows 文件占用措辞（'being used by another process'、单独的 'lockfile'）也可能是
    # pub cache 或任意文件被占，不归到启动锁，落到「原因见上方输出」。
    if ($Output -match 'Waiting for another flutter command to release the startup lock') {
        $lock = Join-Path $SdkRoot 'bin/cache/lockfile'
        return @"
Flutter SDK 的启动锁被占：另一个 flutter / dart 命令（别的 worktree 的 setup、heavy 租约里的 test / build）
正持有 $lock 或在重建工具。等它跑完再重跑 tool/setup_worktree.ps1；看占用：在 fushi/ 下
dart tool/heavy.dart --status。不要删 lockfile、不要强杀别人的进程。
"@
    }

    if ($Output -match 'SocketException|Failed host lookup|Connection (closed|reset|refused)|timed out|HandshakeException|Got socket error|CERTIFICATE_VERIFY_FAILED') {
        if ($Proxy) {
            return "输出里是网络错误（连不上 pub.dev / pub cache 源），当前经代理 $Proxy（来源: $ProxySource）：先确认该代理进程还活着、端口没变，再重跑。"
        }
        $text = '输出里是网络错误（连不上 pub.dev / pub cache 源），当前直连。多半是网络抖动，直接重跑；这台机器确实要代理才能连上时：'
        if ($ProxyHelp) { return "$text`n$ProxyHelp" }
        return $text
    }

    return '原因见上方 flutter 输出（SDK 版本缓存完好、输出里没有启动锁或网络错误）。'
}
