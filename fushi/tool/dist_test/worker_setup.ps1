<#
.SYNOPSIS
  One-time setup of a dist_test worker on Windows, run BY THE MACHINE'S OWNER
  in the dedicated standard (non-admin) account, e.g. `fushitest`.

.DESCRIPTION
  docs/specs/2026-10-24-distributed-unit-tests.md sections 6-7. Everything
  lands in this account's profile:

    - installs the files worker_files.txt lists: worker_shim.sh as
      ~\.fushi-worker\shim (read it first: it is the whole interface the key
      gets), worker_slot.sh as slot.sh, the job scripts (worker_prepare.sh,
      worker_run.sh, ...: every step runs these, never a snapshot's own),
      the list itself as files.txt; and
      writes ~\.fushi-worker\shim.cmd, which starts the shim with Git Bash;
    - writes ~\.fushi-worker\limits and ~\.fushi-worker\path if missing;
    - -AutoUpdate sets AUTO_UPDATE=1 in limits (-NoAutoUpdate: 0; neither
      leaves it as it is, off by default): the requester may then ask the
      shim to replace those installed files with the ones on the official
      repository's develop branch (github.com/hajisensai/Fushi), and only
      those, from only there (worker_shim.sh do_update). Turn it off again
      with -NoAutoUpdate or by setting AUTO_UPDATE=0 in limits;
    - bare-clones the public repo to ~\.fushi-worker\seed (unless -NoSeed),
      whose objects the checkouts borrow so pushes carry only new commits;
    - appends the key to ~\.ssh\authorized_keys pinned to the shim:
        restrict,command="<profile>\.fushi-worker\shim.cmd" <key>
      `restrict` turns off port / agent / X11 forwarding and the pty;
      `command=` means this key can run nothing but the shim. The file's ACL
      is reduced to this account and SYSTEM (Windows OpenSSH ignores the file
      otherwise).

  Prerequisites it checks but does not install: OpenSSH Server (sshd running),
  Git for Windows (its bash runs the shim), Flutter (fushi/.fvmrc's version),
  Rust (cargo) with the MSVC build tools. Python is needed by
  worker_prepare.sh; `shim status` says `prepare_missing=python` when it is
  not there, and the scheduler gives the machine no work until it is.

  Afterwards, from Git Bash:  bash ~/.fushi-worker/shim pause|resume|status|update

  Nothing here needs administrator rights.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File worker_setup.ps1 -PublicKey "ssh-ed25519 AAAA... fushi-dist" -AutoUpdate
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PublicKey,
    # Skip the bare clone of the public repo that checkouts borrow objects
    # from (without it the requester's first push carries the full history).
    [switch]$NoSeed,
    # Let the requester ask the shim to update its own scripts from the
    # official repository's develop branch (AUTO_UPDATE=1 in limits).
    [switch]$AutoUpdate,
    # Turn that off again (AUTO_UPDATE=0).
    [switch]$NoAutoUpdate
)

$ErrorActionPreference = 'Stop'

if ($AutoUpdate -and $NoAutoUpdate) { throw 'pass -AutoUpdate or -NoAutoUpdate, not both' }

if ($env:USERPROFILE -match '\s') {
    # sshd runs the forced command through cmd.exe; keep the shim path free of spaces.
    throw "use an account whose profile path has no spaces (this one: $env:USERPROFILE)"
}
if ($PublicKey -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-\S+) [A-Za-z0-9+/=]+( \S+)?$') {
    throw 'pass the bare public key line ("ssh-ed25519 AAAA... comment")'
}

function Find-GitBash {
    [OutputType([string])]
    param()
    $candidates = New-Object System.Collections.Generic.List[string]
    $git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($git) { $candidates.Add((Join-Path (Split-Path -Parent (Split-Path -Parent $git.Source)) 'bin\bash.exe')) }
    foreach ($base in @($env:ProgramFiles, $env:ProgramW6432, (Join-Path $env:LOCALAPPDATA 'Programs'))) {
        if ($base) { $candidates.Add((Join-Path $base 'Git\bin\bash.exe')) }
    }
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
    throw 'Git for Windows not found (its bin\bash.exe runs the shim); install it first'
}

$bash = Find-GitBash
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$w = Join-Path $env:USERPROFILE '.fushi-worker'
$sshDir = Join-Path $env:USERPROFILE '.ssh'
New-Item -ItemType Directory -Force -Path $w, $sshDir | Out-Null

# The installed worker files (worker_files.txt): the shim, its checkout lock
# (slot.sh: take / drop, stale-lock takeover), the job scripts, the list. Each is copied next
# to its place and renamed over it, so a batch running the old one now keeps it.
foreach ($entry in [IO.File]::ReadAllLines((Join-Path $here 'worker_files.txt'))) {
    $entry = $entry.Trim()
    if ($entry -eq '' -or $entry.StartsWith('#')) { continue }
    $parts = $entry -split '\s+'
    if ($parts.Count -ne 2 -or $parts[1] -notmatch '^(shim|[a-z][a-z_]*\.(sh|txt))$') {
        throw "worker_files.txt: bad line '$entry'"
    }
    $next = Join-Path $w ".$($parts[1]).new"
    Copy-Item -LiteralPath (Join-Path $here $parts[0]) -Destination $next -Force
    Move-Item -LiteralPath $next -Destination (Join-Path $w $parts[1]) -Force
}
$updateDir = Join-Path $w 'update'
New-Item -ItemType Directory -Force -Path $updateDir | Out-Null
$from = (& git -C $here rev-parse --verify -q HEAD 2>$null)
if ($LASTEXITCODE -ne 0 -or -not $from) { $from = '(not a git checkout)' }
[IO.File]::WriteAllText((Join-Path $updateDir 'from'), "setup $from`n", (New-Object Text.ASCIIEncoding))
Remove-Item -LiteralPath (Join-Path $updateDir 'error') -Force -ErrorAction SilentlyContinue
$cmd = "@echo off`r`n`"$bash`" `"%USERPROFILE%\.fushi-worker\shim`"`r`n"
[IO.File]::WriteAllText((Join-Path $w 'shim.cmd'), $cmd, (New-Object Text.ASCIIEncoding))
Write-Host "installed $w\shim (runs with $bash)"

$limits = Join-Path $w 'limits'
if (-not (Test-Path -LiteralPath $limits)) {
    $text = "# dist_test worker limits (KEY=number). Edit freely; the requester cannot.`n" +
        "MAX_SLOTS=1`n# MAX_CONCURRENCY=4`nMIN_FREE_MEM_MB=4096`nMIN_FREE_DISK_GB=20`n" +
        "# Compile checks (Android / desktop builds whose output never leaves this`n" +
        "# machine); 0 turns them off.`n# ALLOW_BUILD=0`n" +
        "# 1: only what no other platform can do (tests and compile checks pinned to`n" +
        "# this one); keeps the disk free on a machine you use yourself.`n" +
        "# OWN_PLATFORM_ONLY=0`n" +
        "# 1 lets the requester ask the shim to update its own scripts from the`n" +
        "# official repository (github.com/hajisensai/Fushi, develop); 0 never.`n" +
        "AUTO_UPDATE=0`n"
    [IO.File]::WriteAllText($limits, $text, (New-Object Text.ASCIIEncoding))
    Write-Host "wrote $limits"
}
if ($AutoUpdate -or $NoAutoUpdate) {
    # The owner's own choice, in the owner's file: replace the AUTO_UPDATE
    # line (or add one), the rest of limits as it is.
    $value = if ($AutoUpdate) { 1 } else { 0 }
    $kept = @([IO.File]::ReadAllLines($limits) | Where-Object { $_ -notmatch '^\s*AUTO_UPDATE\s*=' })
    $text = (($kept + "AUTO_UPDATE=$value") -join "`n") + "`n"
    $next = Join-Path $w '.limits.new'
    [IO.File]::WriteAllText($next, $text, (New-Object Text.ASCIIEncoding))
    Move-Item -LiteralPath $next -Destination $limits -Force
    Write-Host "AUTO_UPDATE=$value in $limits"
}

# Git Bash directories (/c/...) of flutter and cargo for the shim's PATH.
$pathFile = Join-Path $w 'path'
if (-not (Test-Path -LiteralPath $pathFile)) {
    $dirs = @()
    foreach ($tool in @('flutter', 'cargo')) {
        $found = Get-Command $tool -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) {
            $d = Split-Path -Parent $found.Source
            $dirs += '/' + $d.Substring(0, 1).ToLower() + ($d.Substring(2) -replace '\\', '/')
        }
        else {
            Write-Warning "$tool is not on PATH; add its bin directory (as /c/...) to $pathFile"
        }
    }
    [IO.File]::WriteAllText($pathFile, (($dirs | Select-Object -Unique) -join "`n") + "`n", (New-Object Text.ASCIIEncoding))
    Write-Host "wrote $pathFile"
}

$seed = Join-Path $w 'seed'
if (-not $NoSeed -and -not (Test-Path -LiteralPath $seed)) {
    Write-Host 'cloning the seed repository (bare, a few GB; -NoSeed skips)'
    & git clone --bare --quiet 'https://github.com/hajisensai/fushi' $seed
    if ($LASTEXITCODE -ne 0) { throw 'seed clone failed' }
}

$auth = Join-Path $sshDir 'authorized_keys'
if (-not (Test-Path -LiteralPath $auth)) { New-Item -ItemType File -Path $auth | Out-Null }
$existing = [IO.File]::ReadAllText($auth)
if ($existing.Contains($PublicKey)) {
    Write-Host 'key already in authorized_keys (left as it is; check it carries the restrict,command= prefix)'
}
else {
    $line = "restrict,command=`"$w\shim.cmd`" $PublicKey`n"
    [IO.File]::AppendAllText($auth, $line, (New-Object Text.ASCIIEncoding))
    Write-Host 'added the key, pinned to the shim'
}
& icacls $auth /inheritance:r /grant "${env:USERNAME}:F" /grant 'SYSTEM:F' | Out-Null

$sshd = Get-Service sshd -ErrorAction SilentlyContinue
if (-not $sshd -or $sshd.Status -ne 'Running') {
    Write-Warning 'OpenSSH Server (sshd) is not running; an administrator has to install / start it'
}

Write-Host ''
Write-Host "== self check (what the requester's 'hello' will see)"
$env:SSH_ORIGINAL_COMMAND = 'hello'
# This profile's worker home, whatever HOME Git Bash would derive.
$env:FUSHI_WORKER_HOME = ($w -replace '\\', '/')
& $bash (Join-Path $w 'shim')
Remove-Item Env:\SSH_ORIGINAL_COMMAND
Remove-Item Env:\FUSHI_WORKER_HOME
