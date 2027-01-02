<#
.SYNOPSIS
  原生库产物落位的唯一写法：唯一临时名 + 一次原子改名（POSIX 语义）。tool/native_libs.ps1 与各 crate 的
  build_windows_dll.ps1 都 dot-source 本文件：
    . (Join-Path <仓库根> 'tool/native_atomic.ps1')
    Install-NativeArtifact -Source <编出的产物> -Destination <prebuilt 下的目标>

.DESCRIPTION
  正在被测试 / 调试中的 app 加载的库不能被原地覆盖（Copy-Item 直接写目标：拷到一半时读的一方读到半个文件，
  目标被映射着时直接共享冲突）。先写到同目录的唯一临时名，再一步改名换上去：读的一方要么看到旧文件，要么看到
  完整的新文件。fushi/test/build/native_artifact_atomic_install_guard_test.dart 核对各构建脚本不再直接写产物。
#>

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

# 惰性加载 Win32 原子文件辅助类（仅在 Windows 上首次需要时编译，保证在非 Windows 的 pwsh 上 dot-source 不报错）。
# 保持 C# 5.0 语法（兼容 Windows PowerShell 5.1 / .NET Framework 4.x 与 PowerShell 7）。
function Initialize-NativeAtomicType {
    [OutputType([void])]
    param()

    if ('Fushi.NativeLibs.AtomicFile' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace Fushi.NativeLibs
{
    public sealed class RenameOutcome
    {
        public int ErrorCode;
        public string Step;
    }

    public sealed class FileDiagnostic
    {
        public string Summary;
        public long[] Pids;
    }

    public static class AtomicFile
    {
        private const uint DELETE_ACCESS = 0x00010000;
        private const uint SYNCHRONIZE_ACCESS = 0x00100000;
        private const uint FILE_READ_ATTRIBUTES = 0x00000080;
        private const uint SHARE_ALL = 0x7;
        private const uint OPEN_EXISTING = 3;
        private const uint FILE_ATTRIBUTE_READONLY = 0x1;
        private const uint FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000;
        private const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
        private const int FileDispositionInfoEx = 21;
        private const int FileRenameInfoEx = 22;
        private const int FileStandardInformation = 5;
        private const int FileProcessIdsUsingFileInformation = 47;
        private const int ERROR_INVALID_FUNCTION = 1;
        private const int ERROR_FILE_NOT_FOUND = 2;
        private const int ERROR_PATH_NOT_FOUND = 3;
        private const int ERROR_ACCESS_DENIED = 5;
        private const int ERROR_NOT_SUPPORTED = 50;
        private const int ERROR_INVALID_PARAMETER = 87;

        [StructLayout(LayoutKind.Sequential)]
        private struct BY_HANDLE_FILE_INFORMATION
        {
            public uint FileAttributes;
            public uint CreationTimeLow;
            public uint CreationTimeHigh;
            public uint LastAccessTimeLow;
            public uint LastAccessTimeHigh;
            public uint LastWriteTimeLow;
            public uint LastWriteTimeHigh;
            public uint VolumeSerialNumber;
            public uint FileSizeHigh;
            public uint FileSizeLow;
            public uint NumberOfLinks;
            public uint FileIndexHigh;
            public uint FileIndexLow;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct IO_STATUS_BLOCK
        {
            public IntPtr Status;
            public UIntPtr Information;
        }

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern SafeFileHandle CreateFileW(
            string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFileInformationByHandle(SafeFileHandle file, int infoClass, IntPtr info, uint size);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle file, out BY_HANDLE_FILE_INFORMATION info);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool CreateHardLinkW(string newFileName, string existingFileName, IntPtr security);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool MoveFileExW(string from, string to, uint flags);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool DeleteFileW(string path);

        [DllImport("ntdll.dll")]
        private static extern int NtQueryInformationFile(
            SafeFileHandle file,
            out IO_STATUS_BLOCK ioStatus,
            IntPtr fileInformation,
            uint length,
            int fileInformationClass);

        private static int SetPosixRename(SafeFileHandle file, string to)
        {
            // FILE_RENAME_INFO: DWORD Flags; HANDLE RootDirectory; DWORD FileNameLength; WCHAR FileName[].
            byte[] name = Encoding.Unicode.GetBytes(to);
            int rootAt = IntPtr.Size;
            int lengthAt = 2 * IntPtr.Size;
            int nameAt = lengthAt + 4;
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
                return SetFileInformationByHandle(file, FileRenameInfoEx, info, (uint)size) ? 0 : Marshal.GetLastWin32Error();
            }
            finally
            {
                Marshal.FreeHGlobal(info);
            }
        }

        private static int SetPosixDelete(SafeFileHandle file)
        {
            IntPtr info = Marshal.AllocHGlobal(4);
            try
            {
                // FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_POSIX_SEMANTICS
                Marshal.WriteInt32(info, 0, 0x1 | 0x2);
                return SetFileInformationByHandle(file, FileDispositionInfoEx, info, 4) ? 0 : Marshal.GetLastWin32Error();
            }
            finally
            {
                Marshal.FreeHGlobal(info);
            }
        }

        // BUG-6407: when an AV kernel driver holds the target via FILE_OPEN_BY_FILE_ID, NTFS
        // refuses to replace its last hard link with ERROR_ACCESS_DENIED (5) even under POSIX
        // semantics. Adding a temporary hard link gives the old file a second name so the same
        // atomic rename succeeds without waiting, then the temporary link is POSIX-unlinked.
        private static int ReplaceTargetOpenedById(SafeFileHandle sourceFile, string from, string to)
        {
            using (SafeFileHandle old = CreateFileW(
                to, DELETE_ACCESS | FILE_READ_ATTRIBUTES, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero))
            {
                if (old.IsInvalid) return ERROR_ACCESS_DENIED;
                BY_HANDLE_FILE_INFORMATION oldInfo;
                if (!GetFileInformationByHandle(old, out oldInfo)) return ERROR_ACCESS_DENIED;
                if ((oldInfo.FileAttributes & FILE_ATTRIBUTE_READONLY) != 0) return ERROR_ACCESS_DENIED;
                string aside = from + ".old.tmp";
                if (!CreateHardLinkW(aside, to, IntPtr.Zero)) return ERROR_ACCESS_DENIED;
                SafeFileHandle asideHandle = CreateFileW(
                    aside, DELETE_ACCESS | SYNCHRONIZE_ACCESS, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
                try
                {
                    int replaced = SetPosixRename(sourceFile, to);
                    if (!asideHandle.IsInvalid)
                    {
                        int del = SetPosixDelete(asideHandle);
                        if (del == ERROR_INVALID_FUNCTION || del == ERROR_NOT_SUPPORTED || del == ERROR_INVALID_PARAMETER)
                        {
                            asideHandle.Dispose();
                            DeleteFileW(aside);
                        }
                    }
                    else
                    {
                        DeleteFileW(aside);
                    }
                    return replaced;
                }
                finally
                {
                    if (!asideHandle.IsInvalid && !asideHandle.IsClosed) asideHandle.Dispose();
                }
            }
        }

        public static RenameOutcome PosixRenameDetailed(string from, string to)
        {
            RenameOutcome outcome = new RenameOutcome();
            using (SafeFileHandle file = CreateFileW(
                from, DELETE_ACCESS | SYNCHRONIZE_ACCESS, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero))
            {
                if (file.IsInvalid)
                {
                    outcome.ErrorCode = Marshal.GetLastWin32Error();
                    outcome.Step = "CreateFileW(source)";
                    return outcome;
                }
                int code = SetPosixRename(file, to);
                if (code == ERROR_ACCESS_DENIED)
                {
                    code = ReplaceTargetOpenedById(file, from, to);
                }
                outcome.ErrorCode = code;
                outcome.Step = "SetFileInformationByHandle(FileRenameInfoEx)";
                return outcome;
            }
        }

        // Returns 0, or the Win32 error of the step that failed.
        public static int PosixRename(string from, string to)
        {
            return PosixRenameDetailed(from, to).ErrorCode;
        }

        // MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH; no COPY_ALLOWED (another volume must fail, not copy).
        public static int Rename(string from, string to)
        {
            return MoveFileExW(from, to, 0x9) ? 0 : Marshal.GetLastWin32Error();
        }

        // POSIX-semantics unlink so a file held by a FILE_SHARE_DELETE reader disappears from the
        // directory immediately instead of lingering as delete-pending.
        public static int PosixDeleteIfExists(string path)
        {
            using (SafeFileHandle file = CreateFileW(
                path, DELETE_ACCESS | SYNCHRONIZE_ACCESS, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero))
            {
                if (file.IsInvalid)
                {
                    int err = Marshal.GetLastWin32Error();
                    if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) return 0;
                    return err;
                }
                int code = SetPosixDelete(file);
                if (code == ERROR_INVALID_FUNCTION || code == ERROR_NOT_SUPPORTED || code == ERROR_INVALID_PARAMETER)
                {
                    file.Dispose();
                    if (DeleteFileW(path)) return 0;
                    int err = Marshal.GetLastWin32Error();
                    return (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) ? 0 : err;
                }
                return code;
            }
        }

        // Open source with FileShare.ReadWrite | FileShare.Delete so copying a live sibling library
        // or cache entry never blocks a concurrent POSIX rename of the source with error 32.
        public static void CopyFileSharingDelete(string source, string destination)
        {
            const int bufferSize = 131072;
            using (FileStream src = new FileStream(
                source, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, bufferSize, FileOptions.SequentialScan))
            using (FileStream dst = new FileStream(
                destination, FileMode.Create, FileAccess.Write, FileShare.None, bufferSize))
            {
                src.CopyTo(dst, bufferSize);
            }
        }

        // True when paths a and b refer to the same directory or file on disk, across 8.3 short
        // names (e.g. RUNNER~1 vs runneradmin), NTFS junctions, symlinks, subst drives, and case.
        public static bool IsSamePath(string a, string b)
        {
            using (SafeFileHandle ha = CreateFileW(
                a, 0, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, IntPtr.Zero))
            using (SafeFileHandle hb = CreateFileW(
                b, 0, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, IntPtr.Zero))
            {
                if (!ha.IsInvalid && !hb.IsInvalid)
                {
                    BY_HANDLE_FILE_INFORMATION ia;
                    BY_HANDLE_FILE_INFORMATION ib;
                    if (GetFileInformationByHandle(ha, out ia) && GetFileInformationByHandle(hb, out ib))
                    {
                        if (ia.VolumeSerialNumber != 0 || ia.FileIndexHigh != 0 || ia.FileIndexLow != 0)
                        {
                            return ia.VolumeSerialNumber == ib.VolumeSerialNumber
                                && ia.FileIndexHigh == ib.FileIndexHigh
                                && ia.FileIndexLow == ib.FileIndexLow;
                        }
                    }
                }
            }
            string na = Path.GetFullPath(a).Replace('\\', '/').TrimEnd('/');
            string nb = Path.GetFullPath(b).Replace('\\', '/').TrimEnd('/');
            return string.Equals(na, nb, StringComparison.OrdinalIgnoreCase);
        }

        // Read-only failure diagnostic (BUG-6898): reports read-only, delete-pending, and PIDs
        // holding handles to path via NtQueryInformationFile(FileProcessIdsUsingFileInformation).
        public static FileDiagnostic DescribeFile(string path)
        {
            FileDiagnostic diag = new FileDiagnostic();
            using (SafeFileHandle file = CreateFileW(
                path, FILE_READ_ATTRIBUTES, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero))
            {
                if (file.IsInvalid)
                {
                    diag.Summary = "cannot be opened (Win32 " + Marshal.GetLastWin32Error().ToString() + ")";
                    return diag;
                }
                StringBuilder facts = new StringBuilder();
                BY_HANDLE_FILE_INFORMATION basic;
                if (GetFileInformationByHandle(file, out basic) && (basic.FileAttributes & FILE_ATTRIBUTE_READONLY) != 0)
                {
                    facts.Append("read-only");
                }
                const int bufSize = 4096;
                IntPtr buf = Marshal.AllocHGlobal(bufSize);
                try
                {
                    IO_STATUS_BLOCK ioStatus;
                    int stdStatus = NtQueryInformationFile(file, out ioStatus, buf, 24, FileStandardInformation);
                    if (stdStatus >= 0 && Marshal.ReadByte(buf, 20) != 0)
                    {
                        if (facts.Length > 0) facts.Append(", ");
                        facts.Append("delete pending");
                    }
                    int idsStatus = NtQueryInformationFile(file, out ioStatus, buf, bufSize, FileProcessIdsUsingFileInformation);
                    if (idsStatus < 0)
                    {
                        if (facts.Length > 0) facts.Append(", ");
                        facts.Append("open by unknown processes (0x" + ((uint)idsStatus).ToString("x8") + ")");
                    }
                    else
                    {
                        int count = Marshal.ReadInt32(buf, 0);
                        int maxCount = (bufSize - IntPtr.Size) / IntPtr.Size;
                        if (count < 0) count = 0;
                        if (count > maxCount) count = maxCount;
                        long[] pids = new long[count];
                        for (int i = 0; i < count; i++)
                        {
                            pids[i] = Marshal.ReadIntPtr(buf, IntPtr.Size + i * IntPtr.Size).ToInt64();
                        }
                        diag.Pids = pids;
                    }
                }
                finally
                {
                    Marshal.FreeHGlobal(buf);
                }
                diag.Summary = facts.ToString();
                return diag;
            }
        }
    }
}
'@
}

function Format-NativeFileDiagnostic {
    [OutputType([string])]
    param([string]$Path)

    $d = [Fushi.NativeLibs.AtomicFile]::DescribeFile($Path)
    $parts = @()
    if ($d.Summary) { $parts += $d.Summary }
    if ($null -ne $d.Pids) {
        $holders = @()
        foreach ($id in $d.Pids) {
            $proc = $null
            if ($id -ge 0 -and $id -le [int]::MaxValue) {
                try { $proc = Get-Process -Id ([int]$id) -ErrorAction SilentlyContinue } catch { $proc = $null }
            }
            if ($proc) { $holders += "$id($($proc.ProcessName))" } else { $holders += "$id" }
        }
        $parts += "open by pids [$($holders -join ', ')]"
    }
    return ($parts -join ', ')
}

# 判断两个路径是否指向磁盘上的同一个文件或目录（穿过 8.3 短路径、NTFS junction、符号链接、subst 盘符与大小写）。
function Test-SameNativePath {
    [OutputType([bool])]
    param([string]$PathA, [string]$PathB)

    $a = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PathA)
    $b = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PathB)
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        Initialize-NativeAtomicType
        return [Fushi.NativeLibs.AtomicFile]::IsSamePath($a, $b)
    }
    return (($a -replace '\\', '/').TrimEnd('/')) -ceq (($b -replace '\\', '/').TrimEnd('/'))
}

# 以共享读/写/删除（FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE）打开源文件并拷贝到目标：
# 兄弟 worktree 或本机仓正在并发 POSIX 改名替换源文件时不会以错误 32 挡住对方。
function Copy-NativeFile {
    [OutputType([void])]
    param([string]$Source, [string]$Destination)

    $src = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Source)
    $dst = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        Initialize-NativeAtomicType
        [Fushi.NativeLibs.AtomicFile]::CopyFileSharingDelete($src, $dst)
        return
    }
    [IO.File]::Copy($src, $dst, $true)
}

# 删除已存在的文件（不存在直接成功）：Windows 上优先走 POSIX 语义删除，避免共享删除的读者还开着句柄时留下 delete pending。
function Remove-NativeFile {
    [OutputType([void])]
    param([string]$Path)

    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        Initialize-NativeAtomicType
        $code = [Fushi.NativeLibs.AtomicFile]::PosixDeleteIfExists($full)
        if ($code -ne 0) {
            $why = (New-Object System.ComponentModel.Win32Exception -ArgumentList $code).Message
            $diag = Format-NativeFileDiagnostic -Path $full
            throw "删除 $full 失败（Win32 错误 ${code}：$why；target: $diag）"
        }
        return
    }
    if ([IO.File]::Exists($full)) { [IO.File]::Delete($full) }
}

# 把写好的临时文件换到目标名上：一次系统调用的同卷改名，目标在不在都一样，读的一方要么看到旧文件，要么看到
# 完整的新文件。用 POSIX 语义的改名（SetFileInformationByHandle + FileRenameInfoEx，NTFS / Windows 10 1709 起）：
# 两个进程同时换同一个目标、或目标正被共享删除的读者打开着，都照样成功，后到的覆盖先到的。下面三个都不行（2026-11-28
# 用 8 个进程并发换同一个目标实测）：
#   Move-Item -Force            目标已在时是先删后移，中间有一段目标不存在；
#   [IO.File]::Replace          ReplaceFile 是多步操作，并发时互相撞（「要被替换的文件已被改名」），还在目标目录
#                               留下 <名字>~RF*.TMP——Android 的 jniLibs 目录里不能有别的文件；
#   MoveFileEx(REPLACE_EXISTING) 另一个进程正在换同一个目标时报拒绝访问（错误 5）。
# 卷不支持 POSIX 改名（非 NTFS：错误 1 / 50 / 87）时才用 MoveFileEx——仍是一次改名，只是并发换同一目标可能被拒，
# 那时原样报错并附带源与目标的占用进程诊断（FileProcessIdsUsingFileInformation）。成功失败都不留临时文件。
function Move-NativeFileIntoPlace {
    [OutputType([void])]
    param([string]$Temp, [string]$Destination)

    Initialize-NativeAtomicType
    # Win32 的当前目录不跟 PowerShell 的 location 走，相对路径先解析成绝对路径。
    $from = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Temp)
    $to = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
    try {
        $res = [Fushi.NativeLibs.AtomicFile]::PosixRenameDetailed($from, $to)
        $code = $res.ErrorCode
        $step = $res.Step
        if (@(1, 50, 87) -contains $code) {
            $code = [Fushi.NativeLibs.AtomicFile]::Rename($from, $to)
            $step = 'MoveFileExW'
        }
        if ($code -ne 0) {
            $why = (New-Object System.ComponentModel.Win32Exception -ArgumentList $code).Message
            $srcDiag = Format-NativeFileDiagnostic -Path $from
            $dstDiag = Format-NativeFileDiagnostic -Path $to
            throw "改名 $from -> $to 失败（$step，Win32 错误 ${code}：$why；source: $srcDiag；target: $dstDiag）"
        }
    }
    finally {
        if ([IO.File]::Exists($from)) {
            try { [IO.File]::Delete($from) } catch { }
        }
    }
}


# 把 $Source 拷成 $Destination：拷到同目录的唯一临时名，再一步换上去；失败不留临时文件。
function Install-NativeArtifact {
    [OutputType([void])]
    param([string]$Source, [string]$Destination)

    $dir = Split-Path -Parent $Destination
    $tmp = New-NativeTempPath -Directory $dir -Name (Split-Path -Leaf $Destination)
    try {
        Copy-NativeFile -Source $Source -Destination $tmp
        Move-NativeFileIntoPlace -Temp $tmp -Destination $Destination
    }
    finally {
        if (Test-Path -LiteralPath $tmp) {
            try { Remove-Item -LiteralPath $tmp -Force -ErrorAction Stop } catch { }
        }
    }
}
