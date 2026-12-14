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


# 把 $Source 拷成 $Destination：拷到同目录的唯一临时名，再一步换上去；失败不留临时文件。
function Install-NativeArtifact {
    [OutputType([void])]
    param([string]$Source, [string]$Destination)

    $dir = Split-Path -Parent $Destination
    $tmp = New-NativeTempPath -Directory $dir -Name (Split-Path -Leaf $Destination)
    try {
        Copy-Item -LiteralPath $Source -Destination $tmp -Force
        Move-NativeFileIntoPlace -Temp $tmp -Destination $Destination
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
}
