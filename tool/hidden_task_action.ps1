# 计划任务动作的唯一写法：控制台程序（cmd / powershell / node / dart / python ...）从创建起就没有窗口。
#
# 交互登录的计划任务直接 -Execute 控制台程序时，任务计划程序给它一个新控制台；默认终端是 Windows Terminal
# 时那就是一个抢焦点、跑完还可能留着的 WT 窗口。`powershell -WindowStyle Hidden` 是进程起来之后才藏，
# WT 接管的窗口不受它管。`conhost.exe --headless <命令行>` 起一个没有窗口的控制台再在里面跑命令：实测
# （2026-12-04，WT 1.25 为默认终端）同一任务换成它后不再出现任何新的可见顶层窗口，对照组（直接 cmd.exe）
# 出现一个 WT 窗口。S4U 登录类型（不上交互桌面）需要管理员才能注册，不用。
#
# conhost --headless 把命令行拆成参数再自己拼回去，带嵌套引号的参数（`cmd /c ""C:\Program Files\..." >> "..."`）
# 拼回去就变了样（实测：重定向目标在空格处被截断）。所以真正的命令放进 powershell -EncodedCommand：
# conhost 拿到的每个参数都不含空格和引号，原样到达；里面 Start-Process -NoNewWindow 把 -Argument 原样
# 当作命令行交给 CreateProcess，跑在同一个无窗口控制台里，退出码原样带回。
#
# 用法：. (Join-Path $PSScriptRoot 'hidden_task_action.ps1')，再
#   $action = New-HiddenConsoleTaskAction -Execute 'cmd.exe' -Argument '/c ...'
# 重跑安装脚本（Register-ScheduledTask -Force）即把已装的同名任务升级成这种动作。
# 守卫：fushi/test/tools/no_console_window_test.dart（计划任务的动作只许经这个函数构造）。

function New-HiddenConsoleTaskAction {
    param(
        [Parameter(Mandatory = $true)][string]$Execute,
        [string]$Argument = ''
    )
    $exe = $Execute.Replace("'", "''")
    $start = "Start-Process -FilePath '$exe' -NoNewWindow -Wait -PassThru"
    if ($Argument) { $start += " -ArgumentList '$($Argument.Replace("'", "''"))'" }
    $payload = "`$p = $start; exit `$p.ExitCode"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($payload))
    return New-ScheduledTaskAction -Execute 'conhost.exe' -Argument (
        '--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass ' +
        "-EncodedCommand $encoded")
}
