<#
  Resolve-GitBash：Windows 上返回 Git for Windows 的 bash.exe，其它平台返回 'bash'。
  tool/bootstrap.ps1、packages/fushi_server/tool/build_windows_bundle.ps1 都 dot-source 本文件：
    . (Join-Path <仓库根> 'tool/git_bash.ps1')
  只这一份实现（以前在 bootstrap.ps1 里；服务端 Windows 出包要同一套判据）。
#>

# --- Git for Windows 的 bash -----------------------------------------------
# 不能用 PATH 上的裸 `bash`：Windows 上它常解析到 C:\Windows\System32\bash.exe
# （WSL），ci/apply-patches.sh 在 WSL 里看到的是 Linux 侧的 pub cache 与工具链，
# 必然失败。按 git 自己的安装位置推导 Git Bash；非 Windows 直接用 PATH 上的 bash。
function Resolve-GitBash {
    [OutputType([string])]
    param()

    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return 'bash' }

    $roots = New-Object System.Collections.Generic.List[string]
    # git --exec-path = <Git>/mingw64/libexec/git-core（或 mingw32 / clangarm64）。
    $execPath = (& git --exec-path 2>$null | Out-String).Trim()
    if ($execPath) {
        $roots.Add((Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $execPath))))
    }
    # git.exe 在 <Git>/cmd 或 <Git>/bin 下。
    $gitCmd = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($gitCmd) { $roots.Add((Split-Path -Parent (Split-Path -Parent $gitCmd.Source))) }
    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432)) {
        if ($base) { $roots.Add((Join-Path $base 'Git')) }
    }
    if ($env:LOCALAPPDATA) { $roots.Add((Join-Path $env:LOCALAPPDATA 'Programs/Git')) }

    foreach ($root in $roots) {
        foreach ($rel in @('bin/bash.exe', 'usr/bin/bash.exe')) {
            $candidate = Join-Path $root $rel
            if (Test-Path -LiteralPath $candidate) { return $candidate }
        }
    }

    throw "找不到 Git for Windows 的 bash.exe（已按 git --exec-path 与常见安装目录查找：$($roots -join '; ')）。不会用 PATH 上的 bash：那通常是 WSL。安装 Git for Windows 后重跑。"
}
