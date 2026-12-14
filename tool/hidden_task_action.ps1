# 计划任务的唯一注册入口：控制台程序（cmd / powershell / node / dart / python ...）从创建起就没有窗口，
# 退出码原样成为任务的 LastTaskResult。
#
# 交互登录的计划任务直接 -Execute 控制台程序时，任务计划程序给它一个新控制台；默认终端是 Windows Terminal
# 时那就是一个抢焦点、跑完还可能留着的 WT 窗口。`powershell -WindowStyle Hidden` 是进程起来之后才藏，
# WT 接管的窗口不受它管。S4U 登录类型（不上交互桌面）非管理员注册报 Access denied，不用。
#
# 三层（2026-12-04 实测，WT 1.25 为默认终端）：
#   1. wscript.exe //E:jscript //B launcher.js <base64>：GUI 程序，没有控制台；JScript 的
#      WScript.Shell.Run(cmd, 0, true) 以 SW_HIDE 起下一层并等它，WScript.Quit 把它的退出码交给任务。
#      （conhost --headless 也不出窗口，但它不把子进程的退出码传出来：LastTaskResult 恒为 0。）
#      Windows 弃用的是 VBScript，不是 JScript。
#   2. powershell.exe -EncodedCommand <base64>：从创建起隐藏的控制台（SW_HIDE 的控制台不交给 WT）。命令放进
#      无空格无引号的 base64，wscript 的参数解析与 Run 的命令行拼接都碰不到它的引号。
#   3. 真正的命令：ProcessStartInfo（UseShellExecute = false）把 -Argument 原样当作命令行，共用第 2 层的
#      隐藏控制台；等它结束，exit 它的退出码。（不用 Start-Process -PassThru：5.1 下 ExitCode 常为空。）
#   任务超时（ExecutionTimeLimit）或被结束时，任务计划程序只结束第 1 层（实测 Stop-ScheduledTask 后
#   powershell 与 cmd 都还在）。所以第 2 层先把自己放进一个 kill-on-close 的 Job（第 3 层及其子孙随之
#   在里面），再同时等第 3 层和第 1 层：第 1 层先没了就退出，Job 随它的句柄关闭把整棵树结束。
#
# 用法：. (Join-Path $PSScriptRoot 'hidden_task_action.ps1')，再
#   Register-HiddenConsoleTask -TaskName X -Execute 'cmd.exe' -Argument '/c ...' -Trigger $t -Settings $s
# 以另一个本地账户（存密码，登录类型 Password，不上交互桌面）跑的任务用 Register-AccountConsoleTask。
# 同名任务被覆盖（-Force），重跑安装脚本即升级已装的任务。
# 守卫：fushi/test/tools/no_console_window_test.dart（计划任务只许经这里注册）。

$script:HiddenTaskLauncherJs = @'
// Written by tool/hidden_task_action.ps1. Runs powershell -EncodedCommand <arg 0> with its window
// hidden from creation (SW_HIDE), waits, and exits with its exit code.
var shell = new ActiveXObject('WScript.Shell');
WScript.Quit(shell.Run(
    'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' +
    WScript.Arguments(0),
    0,
    true));
'@

# The launcher, outside every checkout (a worktree can be deleted): its file name carries a hash of
# its content (hidden_task_launcher-<sha8>.js), so tasks registered by different versions of this
# file each keep theirs. Written to a temporary file, then renamed into place: a running task never
# reads a half-written launcher, and concurrent registrations do not overwrite each other (the
# loser of the rename drops its copy). A file already there with the right content is left alone;
# with other content (damaged) it is replaced the same way. Returns its path.
function Get-HiddenTaskSha8([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return -join ($sha.ComputeHash($Bytes)[0..3] | ForEach-Object { $_.ToString('x2') })
    } finally {
        $sha.Dispose()
    }
}

function Install-HiddenTaskLauncher {
    $bytes = (New-Object Text.UTF8Encoding $false).GetBytes(($script:HiddenTaskLauncherJs -replace "`r?`n", "`r`n"))
    $hash = Get-HiddenTaskSha8 $bytes
    $dir = Join-Path $env:LOCALAPPDATA 'fushi'
    $path = Join-Path $dir "hidden_task_launcher-$hash.js"
    $intact = { (Test-Path -LiteralPath $path) -and
        (Get-HiddenTaskSha8 ([IO.File]::ReadAllBytes($path))) -eq $hash }
    if (& $intact) { return $path }
    New-Item -ItemType Directory -Force $dir | Out-Null
    $tmp = "$path.$PID.$([Guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllBytes($tmp, $bytes)
    try {
        if (Test-Path -LiteralPath $path) {
            [IO.File]::Replace($tmp, $path, [NullString]::Value)
        } else {
            [IO.File]::Move($tmp, $path)
        }
    } catch [System.IO.IOException] {
        # Another registration put the same content there first.
        if (-not (& $intact)) { throw }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
    return $path
}

# Layer 2's script, around the two lines that name the command (New-HiddenTaskPayload).
$script:HiddenTaskPayloadHead = @'
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class FushiTaskJob {
    [StructLayout(LayoutKind.Sequential)] struct Basic {
        public long UserTime; public long JobTime; public uint LimitFlags;
        public UIntPtr MinWs; public UIntPtr MaxWs; public uint ActiveProcesses;
        public UIntPtr Affinity; public uint PriorityClass; public uint SchedulingClass;
    }
    [StructLayout(LayoutKind.Sequential)] struct Io {
        public ulong A; public ulong B; public ulong C; public ulong D; public ulong E; public ulong F;
    }
    [StructLayout(LayoutKind.Sequential)] struct Extended {
        public Basic Basic; public Io Io;
        public UIntPtr ProcessMemory; public UIntPtr JobMemory; public UIntPtr PeakProcess; public UIntPtr PeakJob;
    }
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateJobObjectW(IntPtr a, IntPtr n);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr j, int c, ref Extended i, int l);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr j, IntPtr p);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [StructLayout(LayoutKind.Sequential)] struct BasicInfo {
        public IntPtr ExitStatus; public IntPtr Peb; public IntPtr Affinity; public IntPtr Priority;
        public IntPtr Pid; public IntPtr ParentPid;
    }
    [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr p, int c, ref BasicInfo i, int l, IntPtr r);
    // The pid of the process that started this one (no WMI: it may be unavailable).
    public static int ParentPid() {
        BasicInfo info = new BasicInfo();
        int status = NtQueryInformationProcess(GetCurrentProcess(), 0, ref info, Marshal.SizeOf(typeof(BasicInfo)), IntPtr.Zero);
        if (status != 0) throw new InvalidOperationException("NtQueryInformationProcess: 0x" + status.ToString("x8"));
        return info.ParentPid.ToInt32();
    }
    // This process and all it starts from now on end when its last handle to the job closes.
    public static void JoinKillOnClose() {
        IntPtr job = CreateJobObjectW(IntPtr.Zero, IntPtr.Zero);
        if (job == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        Extended info = new Extended();
        info.Basic.LimitFlags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if (!SetInformationJobObject(job, 9, ref info, Marshal.SizeOf(typeof(Extended))))
            throw new System.ComponentModel.Win32Exception();
        if (!AssignProcessToJobObject(job, GetCurrentProcess()))
            throw new System.ComponentModel.Win32Exception();
    }
}
"@
$ErrorActionPreference = 'Stop'
# The launcher waits for this process, so its pid is not reused while it runs. Gone already (the
# task was ended while Add-Type compiled), or the pid now someone else's -- not wscript, or started
# after this process: end without running the command.
try {
    $launcher = Get-Process -Id ([FushiTaskJob]::ParentPid())
    $self = Get-Process -Id $PID
    if ($launcher.ProcessName -ne 'wscript' -or -not ($launcher.StartTime -lt $self.StartTime)) {
        exit 1
    }
} catch {
    exit 1
}
[FushiTaskJob]::JoinKillOnClose()
$i = New-Object System.Diagnostics.ProcessStartInfo
'@

$script:HiddenTaskPayloadTail = @'
$i.UseShellExecute = $false
$p = [System.Diagnostics.Process]::Start($i)
function Get-ExitHandle([System.Diagnostics.Process]$proc) {
    $h = New-Object System.Threading.ManualResetEvent $false
    $h.SafeWaitHandle = New-Object Microsoft.Win32.SafeHandles.SafeWaitHandle($proc.Handle, $false)
    return $h
}
$done = [System.Threading.WaitHandle]::WaitAny(@((Get-ExitHandle $p), (Get-ExitHandle $launcher)))
if ($done -ne 0) { exit 1 }
$p.WaitForExit()
exit $p.ExitCode
'@

# [Text] as the content of a single-quoted PowerShell string. PowerShell takes U+2018..U+201B as
# single quotes too, so doubling only the ASCII one would end the string at a typographic quote
# (C:\Bob's with U+2019 -> 'C:\Bob'); the parser's own escaper doubles all of them.
function ConvertTo-HiddenTaskQuoted([string]$Text) {
    return [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Text)
}

# Layer 2's script for `[Execute] [Argument]`: the two values go in as single-quoted literals by
# concatenation, never by substituting into a template (a path holding a placeholder's text stays
# what it is).
function New-HiddenTaskPayload {
    param(
        [Parameter(Mandatory = $true)][string]$Execute,
        [string]$Argument = ''
    )
    return $script:HiddenTaskPayloadHead + "`n" +
        "`$i.FileName = '" + (ConvertTo-HiddenTaskQuoted $Execute) + "'`n" +
        "`$i.Arguments = '" + (ConvertTo-HiddenTaskQuoted $Argument) + "'`n" +
        $script:HiddenTaskPayloadTail
}

function New-HiddenConsoleTaskAction {
    param(
        [Parameter(Mandatory = $true)][string]$Execute,
        [string]$Argument = ''
    )
    $payload = New-HiddenTaskPayload -Execute $Execute -Argument $Argument
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($payload))
    $launcher = Install-HiddenTaskLauncher
    return New-ScheduledTaskAction -Execute 'wscript.exe' -Argument (
        "//E:jscript //B //Nologo `"$launcher`" $encoded")
}

# Registers (or replaces) the task [TaskName] running `[Execute] [Argument]` hidden, for the current
# user on the interactive desktop. [Trigger] / [Settings]: New-ScheduledTaskTrigger /
# New-ScheduledTaskSettingsSet, optional.
function Register-HiddenConsoleTask {
    param(
        [Parameter(Mandatory = $true)][string]$TaskName,
        [Parameter(Mandatory = $true)][string]$Execute,
        [string]$Argument = '',
        $Trigger = $null,
        $Settings = $null
    )
    $params = @{
        TaskName = $TaskName
        Action   = (New-HiddenConsoleTaskAction -Execute $Execute -Argument $Argument)
        Force    = $true
    }
    if ($null -ne $Trigger) { $params.Trigger = $Trigger }
    if ($null -ne $Settings) { $params.Settings = $Settings }
    return Register-ScheduledTask @params
}

# Registers (or replaces) the task [TaskName] running `[Execute] [Argument]` as another local account
# [User] with its stored password ([Password], a SecureString): logon type Password, the task runs in
# that account's own non-interactive session ("run whether the user is logged on or not"), off the
# interactive desktop, so no console window can show and the hidden launcher is not needed (it lives
# in the registering user's %LOCALAPPDATA%, which the other account cannot read anyway). Running
# processes as a dedicated account (the RWKV training account, tool/rwkv_train) goes through here.
# [RunLevel]: Limited (default) or Highest. The plain-text password exists only for the duration of
# the registration call.
function Register-AccountConsoleTask {
    param(
        [Parameter(Mandatory = $true)][string]$TaskName,
        [Parameter(Mandatory = $true)][string]$Execute,
        [Parameter(Mandatory = $true)][string]$User,
        [Parameter(Mandatory = $true)][Security.SecureString]$Password,
        [string]$Argument = '',
        [string]$WorkingDirectory = '',
        [ValidateSet('Limited', 'Highest')][string]$RunLevel = 'Limited',
        $Trigger = $null,
        $Settings = $null
    )
    $actionParams = @{ Execute = $Execute }
    if ($Argument) { $actionParams.Argument = $Argument }
    if ($WorkingDirectory) { $actionParams.WorkingDirectory = $WorkingDirectory }
    $params = @{
        TaskName = $TaskName
        Action   = (New-ScheduledTaskAction @actionParams)
        RunLevel = $RunLevel
        User     = $User
        Force    = $true
    }
    if ($null -ne $Trigger) { $params.Trigger = $Trigger }
    if ($null -ne $Settings) { $params.Settings = $Settings }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    try {
        $params.Password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        return Register-ScheduledTask @params
    } finally {
        $params.Remove('Password')
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}
