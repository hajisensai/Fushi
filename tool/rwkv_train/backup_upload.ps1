<#
.SYNOPSIS
  Push an identity backup set (<Root>\public\backup\<setId>) to a PRIVATE GitHub repository.

.DESCRIPTION
  Runs as the operator account (not elevated). The set holds only age ciphertext (one share per holder) and
  manifest.json (public keys); see README "Backing up and recovering the identity". Steps:

  1. Checks the set: exactly manifest.json + the *.share.age files it lists, each an age file
     ("age-encryption.org/v1" header), so nothing else (and no plaintext) is ever pushed.
  2. Creates the repository as private if it does not exist (gh repo create --private); refuses if it exists
     and is not private (gh api repos/<repo> .private).
  3. Clones / updates a working copy under %LOCALAPPDATA%\fushi-train-backup\<owner>_<name>, copies the set to
     <setId>\ (refuses if that directory already exists there with different content), commits, re-checks
     visibility, pushes.

  The local copy in <Root>\public\backup stays where it is.

.PARAMETER Repo
  The PRIVATE GitHub repository (<owner>/<name>) holding the backup sets. Required: it is a separate repository
  from this one and is not named in this repository.

.PARAMETER SetId
  The backup set to upload (16 hex chars). Default: the only set under <Root>\public\backup (error if several).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Repo,
    [string]$SetId = '',
    [string]$Root = 'D:\fushi-train',
    [string]$WorkDir = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Invoke-Native([string]$exe, [string[]]$arguments) {
    & $exe @arguments
    if ($LASTEXITCODE -ne 0) { throw "$exe $($arguments -join ' ') failed ($LASTEXITCODE)" }
}

function Assert-PrivateRepo([string]$repo) {
    $private = (& gh api "repos/$repo" --jq '.private')
    if ($LASTEXITCODE -ne 0) { throw "gh api repos/$repo failed ($LASTEXITCODE)" }
    if (($private | Out-String).Trim() -ne 'true') { throw "Repository $repo is not private; refusing to upload key shares." }
}

if ($Repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw "-Repo must be owner/name" }
$backupRoot = Join-Path $Root 'public\backup'
if (-not $SetId) {
    $sets = @(Get-ChildItem -LiteralPath $backupRoot -Directory | Where-Object { $_.Name -match '^[0-9a-f]{16}$' })
    if ($sets.Count -ne 1) { throw "Found $($sets.Count) backup sets under $backupRoot; pass -SetId." }
    $SetId = $sets[0].Name
}
if ($SetId -notmatch '^[0-9a-f]{16}$') { throw '-SetId must be 16 lowercase hex characters' }
$setDir = Join-Path $backupRoot $SetId

# ---- 1. validate the set ----------------------------------------------------------------------------------
$manifestPath = Join-Path $setDir 'manifest.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($manifest.format -ne 'fushi-identity-backup-v1' -or $manifest.setId -ne $SetId) { throw "$manifestPath is not the manifest of set $SetId" }
$expected = @('manifest.json') + @($manifest.holders | ForEach-Object { $_.file })
foreach ($f in $expected) { if ($f -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { throw "unexpected file name in manifest: $f" } }
$actual = @(Get-ChildItem -LiteralPath $setDir -Force | ForEach-Object { $_.Name })
$extra = @($actual | Where-Object { $expected -notcontains $_ })
$missing = @($expected | Where-Object { $actual -notcontains $_ })
if ($extra.Count -or $missing.Count) { throw "Set $SetId does not match its manifest (extra: $($extra -join ','); missing: $($missing -join ','))" }
$header = [Text.Encoding]::ASCII.GetBytes("age-encryption.org/v1`n")
foreach ($f in $expected | Where-Object { $_ -ne 'manifest.json' }) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $setDir $f))
    if ($bytes.Length -lt $header.Length -or (Compare-Object $header ($bytes[0..($header.Length - 1)]) -SyncWindow 0)) {
        throw "$f is not an age file; refusing to upload"
    }
}

# ---- 2. private repository ---------------------------------------------------------------------------------
& gh repo view $Repo --json name | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Creating private repository $Repo"
    Invoke-Native 'gh' @('repo', 'create', $Repo, '--private', '--description', 'Fushi training identity: Shamir shares (age-encrypted per holder)')
}
Assert-PrivateRepo $Repo

# ---- 3. working copy, commit, push ---------------------------------------------------------------------
if (-not $WorkDir) { $WorkDir = Join-Path $env:LOCALAPPDATA ('fushi-train-backup\' + ($Repo -replace '/', '_')) }
if (-not (Test-Path -LiteralPath (Join-Path $WorkDir '.git'))) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $WorkDir) | Out-Null
    Invoke-Native 'gh' @('repo', 'clone', $Repo, $WorkDir)
}
$hasCommits = $true
& git -C $WorkDir rev-parse --verify -q HEAD | Out-Null
if ($LASTEXITCODE -ne 0) {
    $hasCommits = $false
    Invoke-Native 'git' @('-C', $WorkDir, 'symbolic-ref', 'HEAD', 'refs/heads/main')
} else {
    Invoke-Native 'git' @('-C', $WorkDir, 'pull', '--ff-only')
}
$dest = Join-Path $WorkDir $SetId
if (Test-Path -LiteralPath $dest) {
    foreach ($f in $expected) {
        $a = Join-Path $setDir $f; $b = Join-Path $dest $f
        if (-not (Test-Path -LiteralPath $b) -or (Get-FileHash -LiteralPath $a).Hash -ne (Get-FileHash -LiteralPath $b).Hash) {
            throw "$dest exists in the repository with different content; refusing to overwrite a published set"
        }
    }
    Write-Host "Set $SetId is already in $Repo with identical content."
    return
}
New-Item -ItemType Directory -Path $dest | Out-Null
foreach ($f in $expected) { Copy-Item -LiteralPath (Join-Path $setDir $f) -Destination (Join-Path $dest $f) }
Invoke-Native 'git' @('-C', $WorkDir, 'add', '--', $SetId)
Invoke-Native 'git' @('-C', $WorkDir, 'commit', '-m', "backup set $SetId (threshold $($manifest.threshold) of $(@($manifest.holders).Count))")
Assert-PrivateRepo $Repo  # visibility could have changed since step 2
if ($hasCommits) {
    Invoke-Native 'git' @('-C', $WorkDir, 'push', 'origin', 'HEAD')
} else {
    Invoke-Native 'git' @('-C', $WorkDir, 'push', '-u', 'origin', 'main')
}
Write-Host "Uploaded set $SetId to $Repo (local copy stays in $setDir)."
