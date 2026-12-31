#requires -Version 5.1
# 本机 Claude 云池。-Add 新增，-Update 2 轮换第 2 个账号，均不改变机器总数。
# 可选 -FireUrl 和 -TokenFile 引用已有私人文件。不要把令牌放进命令行。
[CmdletBinding(DefaultParameterSetName = 'List', PositionalBinding = $false)]
param(
    [Parameter(ParameterSetName = 'List')][switch]$List,
    [Parameter(ParameterSetName = 'Add', Mandatory)][switch]$Add,
    [Parameter(ParameterSetName = 'Update', Mandatory)][int]$Update,
    [Parameter(ParameterSetName = 'Add')][Parameter(ParameterSetName = 'Update')][string]$FireUrl,
    [Parameter(ParameterSetName = 'Add')][Parameter(ParameterSetName = 'Update')][string]$TokenFile,
    [string]$Config,
    [switch]$Pause
)

$ErrorActionPreference = 'Stop'
$WarningPreference = 'Stop'
if ([Console]::IsOutputRedirected) { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) }
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$firePattern = '\Ahttps://api\.anthropic\.com/v1/claude_code/routines/[a-zA-Z0-9_-]+/fire\z'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent().User
$reason = '请先配置云池，或用 -Config 指定已有的本机配置。'

function Read-CloudSettings([string]$Text) {
    # PowerShell 7 会接受注释和末尾逗号。写回前先拒绝会被丢弃的内容。
    $shape = $Text -creplace '"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"', '""'
    if ($shape -cnotmatch '\A\s*\{(?:[\s,:{}\[\]]|""|null|true|false|(?>-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?))*\}\s*\z' -or
        $shape -match ',\s*[\]}]') { throw 'json' }
    $options = @{}
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $options.DateKind = 'String' }
    $value = ConvertFrom-Json -InputObject $Text @options
    if (($value.machines -isnot [int] -and $value.machines -isnot [long]) -or
        $value.machines -lt 1 -or $value.machines -gt 16 -or
        $value.box -isnot [string] -or !$value.box.Trim() -or
        ($value.PSObject.Properties['accounts'] -and $value.accounts -isnot [array])) { throw 'settings' }
    return $value
}

function Get-TokenPath([string]$Path) {
    # 只接受本地绝对路径。仓库、worktree、联接和符号链接都不能存新令牌。
    if ($Path -notmatch '\A[A-Za-z]:[\\/][^:\r\n]+\z') { throw 'path' }
    $file = [IO.FileInfo]::new([IO.Path]::GetFullPath($Path))
    for ($dir = $file.Directory; $null -ne $dir; $dir = $dir.Parent) {
        if ($dir.Name -eq '.git' -or ($dir.Exists -and
            (($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            (Test-Path -LiteralPath (Join-Path $dir.FullName '.git'))))) { throw 'checkout' }
    }
    if ($file.Exists -and (Get-Item -LiteralPath $file.FullName -Force).LinkType) { throw 'link' }
    return $file.FullName
}

function Test-ReadableToken([string]$Path) {
    try {
        $stream = [IO.File]::OpenRead((Get-TokenPath $Path))
        try { return $stream.Length -gt 0 } finally { $stream.Dispose() }
    } catch { return $false }
}

function New-PrivateFile([string]$Path) {
    # 先独占创建空文件，只给当前用户访问权限，再写内容。
    [IO.File]::Open($Path, [IO.FileMode]::CreateNew).Dispose()
    try {
        $acl = [Security.AccessControl.FileSecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetAccessRule([Security.AccessControl.FileSystemAccessRule]::new($identity, 'FullControl', 'Allow'))
        Set-Acl -LiteralPath $Path -AclObject $acl
    } catch {
        [IO.File]::Delete($Path)
        throw
    }
}

function Write-PrivateToken([string]$Path, [Security.SecureString]$Secret) {
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secret)
    try {
        $chars = [char[]]::new($Secret.Length)
        [Runtime.InteropServices.Marshal]::Copy($pointer, $chars, 0, $chars.Length)
        foreach ($c in $chars) { if ([char]::IsWhiteSpace($c) -or [char]::IsControl($c)) { throw 'token' } }
        $bytes = $utf8.GetBytes($chars)
        [IO.File]::WriteAllBytes($Path, $bytes)
    } finally {
        if ($null -ne $chars) { [Array]::Clear($chars, 0, $chars.Length) }
        if ($null -ne $bytes) { [Array]::Clear($bytes, 0, $bytes.Length) }
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}

function Set-CloudAccount {
    if (!$Config) {
        if (!$env:FUSHI_DIST_CONFIG) { throw 'config' }
        $Config = Join-Path (Split-Path -Parent $env:FUSHI_DIST_CONFIG) 'cloud.local.json'
    }
    $path = (Get-Item -LiteralPath $Config -Force).FullName
    $script:reason = '云池配置不完整或格式有误。请检查 JSON 和已有账号。'
    $original = [IO.File]::ReadAllText($path, $utf8)
    $settings = Read-CloudSettings $original
    $accounts = @()
    if ($settings.PSObject.Properties['fireUrl'] -or $settings.PSObject.Properties['tokenFile']) {
        $accounts += $settings
    }
    if ($settings.accounts -and !$accounts.Count) { throw 'primary' }
    foreach ($entry in $settings.accounts) { $accounts += $entry }

    if ($mode -eq 'List') {
        for ($i = 0; $i -lt [Math]::Max(2, $accounts.Count); $i++) {
            $account = $accounts[$i]
            $configured = if ($account.fireUrl -cmatch $firePattern -and $account.tokenFile) { '是' } else { '否' }
            $readable = if (Test-ReadableToken $account.tokenFile) { '是' } else { '否' }
            Write-Output "Claude 账号 $($i + 1)  已配置 $configured  令牌文件可读 $readable"
        }
        return
    }

    if ($mode -eq 'Add' -and !$Add) { throw 'mode' }
    $index = if ($Add) { $accounts.Count } else { $Update - 1 }
    $script:reason = '请选择已有的账号编号进行更新，新增请用 -Add。'
    if (!$Add -and ($index -lt 0 -or $index -ge $accounts.Count)) { throw 'index' }
    $number = $index + 1
    $script:reason = '请同时指定 -FireUrl 和 -TokenFile，或不传这两项以交互输入。'
    $interactive = !$FireUrl -and !$TokenFile
    if (!$interactive -and (!$FireUrl -or !$TokenFile)) { throw 'pair' }
    if ($interactive) {
        $prompt = if ($Add) { '请输入触发地址' } else { '请输入新触发地址，回车沿用原地址' }
        $FireUrl = (Read-Host "Claude 账号 $number  $prompt").Trim()
        if (!$FireUrl -and !$Add) { $FireUrl = $accounts[$index].fireUrl }
    }
    $script:reason = '触发地址无效，请使用 Anthropic 的 Claude Code routine fire 地址。'
    if ($FireUrl -cnotmatch $firePattern) { throw 'url' }
    $script:reason = '请使用仓库外本地私人目录中的专用令牌文件，不能使用链接或共用文件。'
    if ($interactive) {
        $folder = Join-Path $env:LOCALAPPDATA 'Fushi\claude-accounts'
        $TokenFile = Join-Path $folder "$([Guid]::NewGuid().ToString('N')).token"
    }
    $TokenFile = Get-TokenPath $TokenFile
    if ($TokenFile -eq $path) { throw 'config' }
    $script:reason = '账号配置无效或重复。触发地址和令牌文件须各不相同，轮换请用 -Update 指定编号。'
    $seenUrls = @{}
    $seenPaths = @{}
    for ($i = 0; $i -lt $accounts.Count; $i++) {
        if ($i -eq $index) { continue }
        $account = $accounts[$i]
        if ($account.fireUrl -isnot [string] -or $account.tokenFile -isnot [string] -or $account.fireUrl -cnotmatch $firePattern -or $account.tokenFile -notmatch '^[a-zA-Z]:[\\/]') { throw 'account' }
        $seenUrls.Add($account.fireUrl, $true)
        $seenPaths.Add([IO.Path]::GetFullPath($account.tokenFile), $true)
    }
    $seenUrls.Add($FireUrl, $true)
    $seenPaths.Add($TokenFile, $true)

    $script:reason = '令牌文件须可读、非空且仅本人、系统或本机管理员有权访问。'
    if ($interactive) {
        $secret = Read-Host "Claude 账号 $number  请粘贴专用触发令牌（输入隐藏）" -AsSecureString
        try {
            if (!$secret.Length) { throw 'empty' }
            [void][IO.Directory]::CreateDirectory($folder)
            New-PrivateFile $TokenFile
            $script:created = $TokenFile
            Write-PrivateToken $TokenFile $secret
        } finally { if ($secret) { $secret.Dispose() } }
    } else {
        # 不更改用户提供文件的权限，也不因旧账号权限不同修改或禁用它。
        $acl = Get-Acl -LiteralPath $TokenFile
        $allowed = @($identity.Value, 'S-1-5-18', 'S-1-5-32-544')
        if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $allowed) { throw 'owner' }
        foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $allowed) { throw 'acl' }
        }
        if ([IO.File]::ReadAllText($TokenFile, $utf8).Trim() -notmatch '\A[^\s\x00-\x1f]+\z') { throw 'token' }
    }
    if (!(Test-ReadableToken $TokenFile)) { throw 'unreadable' }

    $script:reason = '配置有变化或无法安全写入，请检查后重试。'
    if ($index -gt 0 -and $Add) {
        $extras = @($accounts | Select-Object -Skip 1)
        $extras += [pscustomobject]@{ fireUrl = $FireUrl; tokenFile = $TokenFile }
        $settings | Add-Member -NotePropertyName accounts -NotePropertyValue $extras -Force
    } else {
        $target = if ($index -eq 0) { $settings } else { $accounts[$index] }
        $target | Add-Member -NotePropertyName fireUrl -NotePropertyValue $FireUrl -Force
        $target | Add-Member -NotePropertyName tokenFile -NotePropertyValue $TokenFile -Force
    }
    $json = ConvertTo-Json -InputObject $settings -Depth 100
    # 显式枚举，避免字符串匹配到 useAsync 布尔重载而留下锁文件。
    $lock = [IO.FileStream]::new("$path.lock", [IO.FileMode]::CreateNew,
        [IO.FileAccess]::Write, [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose)
    try {
        $temp = "$path.$([Guid]::NewGuid().ToString('N')).tmp"
        New-PrivateFile $temp
        try {
            [IO.File]::WriteAllText($temp, $json, $utf8)
            [void](Read-CloudSettings ([IO.File]::ReadAllText($temp, $utf8)))
            if (![string]::Equals($original, [IO.File]::ReadAllText($path, $utf8))) { throw 'changed' }
            [IO.File]::Replace($temp, $path, [NullString]::Value)
            $script:created = $null
        } finally { [IO.File]::Delete($temp) }
    } finally { $lock.Dispose() }
    $action = if ($Add) { '新增' } else { '更新' }
    Write-Output "已$action Claude 账号 $number。机器总数保持不变。"
}

$created = $null
$failed = $false
$mode = $PSCmdlet.ParameterSetName
try { Set-CloudAccount }
catch {
    if ($created) { [IO.File]::Delete($created) }
    [Console]::Error.WriteLine("未保存。$reason")
    $failed = $true
} finally {
    if ($Pause) { [void](Read-Host '按回车关闭') }
}
if ($failed) { exit 1 }
