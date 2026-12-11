<#
.SYNOPSIS
  ONE-TIME, ELEVATED setup of the isolated RWKV training environment (idempotent; safe to re-run).

.DESCRIPTION
  Builds the boundary described in tool/rwkv_train/README.md:

  1. Base Python copy (<Root>\python) and venv (<Root>\venv) with CUDA PyTorch + pyrage, readable by the
     training account, NOT writable by non-elevated processes (so nobody can trojan torch / pyrage).
  2. Local account `fushitrain` with a random password that is never shown or stored anywhere except the
     scheduled task's credential. Batch-logon right granted; interactive / RDP / network logon denied;
     hidden from the sign-in screen.
  3. Reviewed code deployed to <Root>\code (write-protected the same way). Refuses to deploy from a
     working tree with uncommitted changes under tool/rwkv_train unless -AllowDirty.
  4. ACLs: secrets\ = fushitrain + SYSTEM only; data\ and jobs\pending\ writable by the operator account
     (the pull script and job authors), runs\ readable by the operator.
  5. Scheduled task "FushiRwkvTrain" running <Root>\code\run_task.ps1 as fushitrain (polls jobs\pending
     every 5 minutes; the operator may also start it on demand).
  6. A keygen job run as fushitrain: creates the age X25519 identity under fushitrain's DPAPI
     (CurrentUser) in secrets\, and writes only the public recipient to public\recipient.txt.

  Never resets fushitrain's password once an identity exists: an administrator password reset makes the
  account's DPAPI master keys (and therefore the identity) unrecoverable.

.PARAMETER NoKeygen
  Set up account, ACLs, code and task but do not generate an identity: use on a new machine that will
  restore the backed-up identity (README: Backing up and recovering the identity). restore_identity refuses
  once any identity exists, so a keygen here would block the recovery.
.PARAMETER DeployOnly
  Only redeploy reviewed code (+ refresh its ACL). Use after a reviewed change to tool/rwkv_train.
#>
[CmdletBinding()]
param(
    [string]$Root = 'D:\fushi-train',
    [string]$Account = 'fushitrain',
    [string]$Operator = $env:USERNAME,
    [string]$BasePython = '',
    [string]$RepoRoot = '',
    [string]$TaskName = 'FushiRwkvTrain',
    [switch]$DeployOnly,
    [switch]$AllowDirty,
    [switch]$NoKeygen
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Defaults are resolved here, not in param(): Windows PowerShell 5.1 leaves $PSScriptRoot empty while
# param() defaults are evaluated, and an elevated session may belong to a different admin account,
# so the operator's own profile (not $env:LOCALAPPDATA) locates the base Python.
$scriptPath = $MyInvocation.MyCommand.Path
if (-not $RepoRoot) {
    $RepoRoot = (Resolve-Path (Join-Path (Split-Path -Parent $scriptPath) '..\..')).Path
}
if (-not $BasePython) {
    $operatorProfile = (Get-CimInstance Win32_UserProfile |
        Where-Object { $_.LocalPath -and (Split-Path -Leaf $_.LocalPath) -eq $Operator } |
        Select-Object -First 1).LocalPath
    if (-not $operatorProfile) { throw "Cannot find the profile of operator '$Operator'; pass -BasePython." }
    $BasePython = Join-Path $operatorProfile 'AppData\Local\Programs\Python\Python312'
}

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this script from an elevated PowerShell (it creates an account, sets ACLs and a scheduled task).'
}

$src = Join-Path $RepoRoot 'tool\rwkv_train'
$paths = @{
    python   = Join-Path $Root 'python'
    venv     = Join-Path $Root 'venv'
    code     = Join-Path $Root 'code'
    secrets  = Join-Path $Root 'secrets'
    public   = Join-Path $Root 'public'
    data     = Join-Path $Root 'data'
    donations = Join-Path $Root 'data\donations'
    tables   = Join-Path $Root 'data\tables'
    jobs     = Join-Path $Root 'jobs'
    pending  = Join-Path $Root 'jobs\pending'
    runs     = Join-Path $Root 'runs'
}
$admins = '*S-1-5-32-544'
$system = '*S-1-5-18'

function Invoke-Icacls([string[]]$arguments) {
    & icacls.exe @arguments | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls $($arguments -join ' ') failed ($LASTEXITCODE)" }
}

# Replace the ACL of a directory (and, unless -TopOnly, of everything below it) with exactly $grants.
# - Ownership goes to Administrators via takeown /A (SeTakeOwnershipPrivilege). `icacls /setowner` is not
#   used: it was refused ("拒绝访问") on trees the operator created, leaving the operator as owner and so
#   able to rewrite the ACL (implicit WRITE_DAC).
# - The DACL is written whole (protected, SYSTEM only) before the grants are added, so nothing survives
#   from before: `/inheritance:r` + `/grant:r` keep unrelated explicit ACEs, e.g. the creator's logon-session
#   SID (S-1-5-5-x-y) that an elevated New-Item puts in the default DACL of a directory with nothing to inherit.
# - Children are reset to inherit only (no explicit ACEs left by whoever created them).
function Set-TreeAcl([string]$path, [string[]]$grants, [switch]$TopOnly) {
    if (-not (Test-Path -LiteralPath $path)) { New-Item -ItemType Directory -Path $path | Out-Null }
    $takeown = @('/F', $path, '/A')
    if (-not $TopOnly) { $takeown += '/R' }
    $null | & takeown.exe @takeown | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "takeown $path failed ($LASTEXITCODE)" }
    $acl = Get-Acl -LiteralPath $path
    $acl.SetSecurityDescriptorSddlForm('O:BAD:P(A;OICI;FA;;;SY)')
    Set-Acl -LiteralPath $path -AclObject $acl
    Invoke-Icacls (@($path, '/grant:r') + $grants)
    if (-not $TopOnly -and (Get-ChildItem -LiteralPath $path -Force | Select-Object -First 1)) {
        Invoke-Icacls @((Join-Path $path '*'), '/reset', '/T', '/C', '/Q')
    }
    $owner = (Get-Acl -LiteralPath $path).Owner
    if ($owner -ne 'BUILTIN\Administrators') { throw "owner of $path is $owner, expected BUILTIN\Administrators" }
}

# Grantee strings used by Deploy-Code; switched to "*<SID>" once the account exists.
$script:accountGrant = $Account
$script:operatorGrant = $Operator

function Get-RepoState {
    $head = (& git -C $RepoRoot rev-parse HEAD).Trim()
    $dirty = (& git -C $RepoRoot status --porcelain -- 'tool/rwkv_train')
    return @{ head = $head; dirty = [bool]$dirty }
}

function Deploy-Code {
    $state = Get-RepoState
    if ($state.dirty -and -not $AllowDirty) {
        throw 'tool/rwkv_train has uncommitted changes; commit + review first (or pass -AllowDirty).'
    }
    New-Item -ItemType Directory -Force -Path $paths.code | Out-Null
    & robocopy.exe $src $paths.code /MIR /XD __pycache__ /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE)" }
    $stamp = "commit=$($state.head)`r`ndirty=$($state.dirty)`r`ndeployed=$(Get-Date -Format o)`r`nby=$env:USERNAME`r`n"
    [IO.File]::WriteAllText((Join-Path $paths.code 'DEPLOYED.txt'), $stamp)
    Set-TreeAcl $paths.code @("${admins}:(OI)(CI)F", "${system}:(OI)(CI)F", "$($script:operatorGrant):(OI)(CI)RX", "$($script:accountGrant):(OI)(CI)RX")
    Write-Host "Deployed $($state.head) to $($paths.code)"
}

if ($DeployOnly) { Deploy-Code; return }

# ---- 1. base Python + venv -------------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $Root | Out-Null
if (-not (Test-Path -LiteralPath (Join-Path $paths.python 'python.exe'))) {
    $xd = @('Lib\site-packages', 'Scripts', 'Doc', 'share', 'tcl', 'include', 'libs') | ForEach-Object { Join-Path $BasePython $_ }
    & robocopy.exe $BasePython $paths.python /E /XD @xd __pycache__ /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy of base Python failed ($LASTEXITCODE)" }
    New-Item -ItemType Directory -Force -Path (Join-Path $paths.python 'Lib\site-packages') | Out-Null
    & (Join-Path $paths.python 'python.exe') -m compileall -q (Join-Path $paths.python 'Lib') | Out-Null
}
$venvPy = Join-Path $paths.venv 'Scripts\python.exe'
if (-not (Test-Path -LiteralPath $venvPy)) {
    & (Join-Path $paths.python 'python.exe') -m venv $paths.venv
    if ($LASTEXITCODE -ne 0) { throw 'venv creation failed' }
}
& $venvPy -m pip install --disable-pip-version-check -q -r (Join-Path $src 'requirements-torch.txt') --index-url https://download.pytorch.org/whl/cu130
if ($LASTEXITCODE -ne 0) { throw 'pip install torch failed' }
& $venvPy -m pip install --disable-pip-version-check -q -r (Join-Path $src 'requirements.txt')
if ($LASTEXITCODE -ne 0) { throw 'pip install requirements failed' }

# ---- 2. account ---------------------------------------------------------------------------------------
# Administrators cannot list secrets\ once it is set up, so "secrets\ exists" (or a published recipient)
# is the signal that an identity may exist and the account password must never be reset.
$recipientFile = Join-Path $paths.public 'recipient.txt'
$identityMayExist = (Test-Path -LiteralPath $paths.secrets) -or (Test-Path -LiteralPath $recipientFile)
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
$user = Get-LocalUser -Name $Account -ErrorAction SilentlyContinue
$password = $null
if (-not $user -or -not $task) {
    if ($identityMayExist) {
        throw "An identity may already exist ($($paths.secrets)) but the account or task is missing. Re-registering needs a password reset, which would destroy the DPAPI-protected identity. Recreate the task by hand with the original credential, or retire the identity (README: Rotating the identity)."
    }
    $bytes = New-Object byte[] 48
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $plain = [Convert]::ToBase64String($bytes) + 'aA1!'
    $password = ConvertTo-SecureString $plain -AsPlainText -Force
    if (-not $user) {
        New-LocalUser -Name $Account -Password $password -PasswordNeverExpires -UserMayNotChangePassword -AccountNeverExpires `
            -Description 'Fushi RWKV training (task only)' | Out-Null  # Description: New-LocalUser caps it at 48 chars
    } else {
        Set-LocalUser -Name $Account -Password $password  # safe: no identity exists yet
    }
}
$accountSid = (New-Object Security.Principal.NTAccount($Account)).Translate([Security.Principal.SecurityIdentifier]).Value
$operatorSid = (New-Object Security.Principal.NTAccount($Operator)).Translate([Security.Principal.SecurityIdentifier]).Value

# logon rights via LSA
if (-not ('FushiLsa' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Security.Principal;
public static class FushiLsa {
    [StructLayout(LayoutKind.Sequential)] struct LSA_UNICODE_STRING { public ushort Length; public ushort MaximumLength; public IntPtr Buffer; }
    [StructLayout(LayoutKind.Sequential)] struct LSA_OBJECT_ATTRIBUTES { public int Length; public IntPtr RootDirectory; public IntPtr ObjectName; public int Attributes; public IntPtr SecurityDescriptor; public IntPtr SecurityQualityOfService; }
    [DllImport("advapi32.dll")] static extern uint LsaOpenPolicy(IntPtr SystemName, ref LSA_OBJECT_ATTRIBUTES ObjectAttributes, int DesiredAccess, out IntPtr PolicyHandle);
    [DllImport("advapi32.dll")] static extern uint LsaAddAccountRights(IntPtr PolicyHandle, byte[] AccountSid, LSA_UNICODE_STRING[] UserRights, int CountOfRights);
    [DllImport("advapi32.dll")] static extern uint LsaClose(IntPtr ObjectHandle);
    [DllImport("advapi32.dll")] static extern int LsaNtStatusToWinError(uint status);
    public static void Add(string sid, string right) {
        var attrs = new LSA_OBJECT_ATTRIBUTES();
        IntPtr policy;
        uint st = LsaOpenPolicy(IntPtr.Zero, ref attrs, 0x00000800 | 0x00000010, out policy); // CREATE_ACCOUNT | LOOKUP_NAMES
        if (st != 0) throw new System.ComponentModel.Win32Exception(LsaNtStatusToWinError(st));
        try {
            var s = new SecurityIdentifier(sid);
            var b = new byte[s.BinaryLength]; s.GetBinaryForm(b, 0);
            var u = new LSA_UNICODE_STRING();
            u.Buffer = Marshal.StringToHGlobalUni(right);
            u.Length = (ushort)(right.Length * 2); u.MaximumLength = (ushort)(u.Length + 2);
            try {
                st = LsaAddAccountRights(policy, b, new[] { u }, 1);
                if (st != 0) throw new System.ComponentModel.Win32Exception(LsaNtStatusToWinError(st));
            } finally { Marshal.FreeHGlobal(u.Buffer); }
        } finally { LsaClose(policy); }
    }
}
'@
}
foreach ($right in 'SeBatchLogonRight', 'SeDenyInteractiveLogonRight', 'SeDenyRemoteInteractiveLogonRight', 'SeDenyNetworkLogonRight') {
    [FushiLsa]::Add($accountSid, $right)
}
$hide = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\SpecialAccounts\UserList'
New-Item -Path $hide -Force | Out-Null
New-ItemProperty -Path $hide -Name $Account -Value 0 -PropertyType DWord -Force | Out-Null

# ---- 3./4. code + ACLs --------------------------------------------------------------------------------
$ro = @("${admins}:(OI)(CI)F", "${system}:(OI)(CI)F", "*${operatorSid}:(OI)(CI)RX", "*${accountSid}:(OI)(CI)RX")
Set-TreeAcl $Root @("${admins}:F", "*${operatorSid}:RX", "*${accountSid}:RX") -TopOnly
Set-TreeAcl $paths.python $ro
Set-TreeAcl $paths.venv $ro
$script:accountGrant = "*$accountSid"
$script:operatorGrant = "*$operatorSid"
Deploy-Code
# secrets\: only fushitrain (+ SYSTEM). Enforced on every run, directory level only: its files inherit from
# it, and administrators lose access (takeown still lets an admin re-take the directory to fix it).
Set-TreeAcl $paths.secrets @("*${accountSid}:(OI)(CI)M") -TopOnly
Set-TreeAcl $paths.public @("${admins}:(OI)(CI)F", "${system}:(OI)(CI)F", "*${accountSid}:(OI)(CI)M", "*${operatorSid}:(OI)(CI)RX")
Set-TreeAcl $paths.data @("${admins}:(OI)(CI)F", "${system}:(OI)(CI)F", "*${operatorSid}:(OI)(CI)M", "*${accountSid}:(OI)(CI)RX")
foreach ($d in $paths.donations, $paths.tables) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
Set-TreeAcl $paths.jobs @("${admins}:(OI)(CI)F", "${system}:(OI)(CI)F", "*${accountSid}:(OI)(CI)M", "*${operatorSid}:(OI)(CI)RX")
Set-TreeAcl $paths.pending @("${admins}:(OI)(CI)F", "${system}:(OI)(CI)F", "*${accountSid}:(OI)(CI)M", "*${operatorSid}:(OI)(CI)M")
Set-TreeAcl $paths.runs @("${admins}:(OI)(CI)F", "${system}:(OI)(CI)F", "*${accountSid}:(OI)(CI)M", "*${operatorSid}:(OI)(CI)RX")

# ---- 5. scheduled task --------------------------------------------------------------------------------
$runner = Join-Path $paths.code 'run_task.ps1'
$arg = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$runner`" -Root `"$Root`""
if (-not $task) {
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg -WorkingDirectory $paths.code
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Days 7) `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
    try {
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -RunLevel Limited `
            -User "$env:COMPUTERNAME\$Account" -Password ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)) | Out-Null
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    Remove-Variable password, plain -ErrorAction SilentlyContinue
} else {
    $current = ($task.Actions | Select-Object -First 1)
    if ($current.Arguments -ne $arg) {
        Write-Warning "Task $TaskName exists with a different action; leaving it unchanged (changing it needs the account password). Expected: $arg"
    }
}
# let the operator start it on demand (read + execute on the task object)
try {
    $svc = New-Object -ComObject Schedule.Service
    $svc.Connect()
    $t = $svc.GetFolder('\').GetTask($TaskName)
    $t.SetSecurityDescriptor("D:(A;;FA;;;BA)(A;;FA;;;SY)(A;;GRGX;;;$operatorSid)", 0)
} catch {
    Write-Warning "Could not grant $Operator run access to the task ($($_.Exception.Message)); it still runs every 5 minutes."
}

# ---- 6. keygen as fushitrain ---------------------------------------------------------------------------
if ($NoKeygen) {
    Write-Host "Set up without an identity (-NoKeygen). Restore it next: drop {`"kind`": `"restore_prepare`"} into $($paths.pending) (README.md: Recover)."
    return
}
[IO.File]::WriteAllText((Join-Path $paths.pending 'keygen.json'), '{"kind": "keygen"}')
Start-ScheduledTask -TaskName $TaskName
$deadline = (Get-Date).AddMinutes(3)
while ((Get-Date) -lt $deadline) {
    $queued = (Test-Path -LiteralPath (Join-Path $paths.pending 'keygen.json')) -or
        @(Get-ChildItem -LiteralPath (Join-Path $paths.jobs 'running') -Filter '*keygen.json' -ErrorAction SilentlyContinue).Count
    if ((Test-Path -LiteralPath $recipientFile) -and -not $queued) { break }
    Start-Sleep -Seconds 2
}
if (-not (Test-Path -LiteralPath $recipientFile)) {
    throw "keygen did not produce $recipientFile; see $Root\runs\_task\task.log and $Root\runs\keygen-*\job.log"
}
Write-Host "age recipient (public key, goes into the app as the content-encryption constant):"
Write-Host ((Get-Content -LiteralPath $recipientFile -Raw).Trim())
Write-Host "Done. Start a job: drop a JSON file into $($paths.pending) (README.md)."
