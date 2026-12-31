# 脚本自己进本机的重活调度器（fushi/tool/heavy.dart，docs/agent/heavy-lease.md「脚本自己进调度器」）。
# 要跑重活的 .ps1 在开跑前：
#   . (Join-Path $PSScriptRoot 'heavy_enter.ps1')
#   $code = Invoke-ThroughHeavy -Script $PSCommandPath -Arguments $同样的参数
#   if ($null -ne $code) { exit $code }     # 已经在调度器里整个跑过一遍
#   ……                                      # 就在这里跑
# 直接敲、别的脚本调、hook 改写过再调，都是同一条路。什么算重活只登记在 fushi/tool/test_flow/heavy_commands.dart，
# 新脚本要加到那里的 kHeavyScripts（fushi/test/tools/heavy_commands_test.dart 会查）。tool/heavy_enter.sh 是同一份规则。

# 为什么就在这里跑；空 = 该进调度器。前三条与 fushi/tool/test_flow/heavy_budget.dart heavyLeaseSkipReason 相同。
function Get-HeavySkipReason {
    [OutputType([string])]
    param()

    if ($env:CI -eq 'true') { return 'CI' }
    if ($env:FUSHI_HEAVY -eq 'off') { return 'FUSHI_HEAVY=off' }
    # 已经在调度器给的位置里：再排一次会等自己。
    if ($env:FUSHI_HEAVY_LEASE) { return "held by $env:FUSHI_HEAVY_LEASE" }
    # 别的机器的 worker：它就是调度器的另一头。
    if ($env:DIST_CHECKOUT) { return 'a dist worker' }
    return ''
}

# 经调度器跑 $Script $Arguments，返回它的退出码；$null = 就在这里跑（CI、嵌套，或这个 checkout 还没 pub get，
# 调度器的 Dart 代码跑不起来）。$Arguments 里带空格的由调用方自己加引号的，这里去掉：Dart 会按参数再加。
function Invoke-ThroughHeavy {
    param([string]$Script, [string[]]$Arguments = @())

    if (Get-HeavySkipReason) { return $null }
    $repo = Split-Path -Parent $PSScriptRoot
    $config = Join-Path $repo '.dart_tool/package_config.json'
    $heavy = Join-Path $repo 'fushi/tool/heavy.dart'
    if (-not (Test-Path -LiteralPath $config) -or -not (Test-Path -LiteralPath $heavy)) { return $null }
    if ([IO.File]::ReadAllText($config) -notmatch '"flutterRoot"\s*:\s*"([^"]+)"') { return $null }
    $dart = Join-Path ([Uri]$Matches[1]).LocalPath 'bin/cache/dart-sdk/bin/dart.exe'
    if (-not (Test-Path -LiteralPath $dart)) { return $null }
    # 有 node 就走编译好的客户端：从源码起的每一个等待者要占 300 MB。
    $client = Join-Path $repo 'tool/claude_hooks/heavy_client.mjs'
    $start = @($dart, $heavy)
    if ((Get-Command node -ErrorAction Ignore) -and (Test-Path -LiteralPath $client)) { $start = @('node', $client, 'heavy') }
    $exe = $start[0]
    $lead = @($start | Select-Object -Skip 1)
    $ps = (Get-Process -Id $PID).Path
    $plain = @($Arguments | ForEach-Object { $_.Trim('"') })
    # 输出给人看，不是这个函数的返回值。它往 stderr 写的不算错。
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $exe @lead '--' $ps '-NoProfile' '-ExecutionPolicy' 'Bypass' '-File' $Script @plain | Out-Host
        return $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previous }
}

# 脚本收到的命名参数（$PSBoundParameters）写成 -File 收得下的样子。开关只在打开时给；`powershell -File` 收不了数组，
# 数组参数由脚本自己另想办法带进去（tool/run_windows_itest.ps1 的 -DartDefine）。
function ConvertTo-HeavyArguments {
    [OutputType([string[]])]
    param([Collections.IDictionary]$Bound)

    foreach ($key in $Bound.Keys) {
        $value = $Bound[$key]
        if ($value -is [switch]) {
            if ($value) { Write-Output "-$key" }
        }
        elseif ($value -is [array]) {
            throw "-$key 是数组，要由脚本自己带进调度器"
        }
        elseif ("$value" -ne '') {
            Write-Output "-$key"
            Write-Output "$value"
        }
    }
}
