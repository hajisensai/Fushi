[CmdletBinding()]
param(
  [string]$RepoRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
  $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
}

function Read-RepoFile {
  param([Parameter(Mandatory = $true)][string]$RelativePath)

  $path = Join-Path $RepoRoot $RelativePath
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
    throw "Missing required file: $RelativePath"
  }
  return Get-Content -LiteralPath $path -Raw -Encoding UTF8
}

$failures = [System.Collections.Generic.List[string]]::new()
# (Pattern, Violation) pairs whose sample has already been verified. Forbid-Pattern runs
# once per workflow file, but the sample check is a property of the rule, not of the file:
# a broken rule is reported once, not once per workflow it is applied to.
$checkedViolationSamples = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

# Rule helpers validate their own arguments instead of relying on [Parameter(Mandatory)]:
# a mandatory parameter left unbound makes PowerShell PROMPT for it, and on a host that is
# not -NonInteractive (GitHub's `shell: pwsh` runs `pwsh -command`) that prompt reads
# stdin instead of failing. Any rule written with a missing or merged argument (e.g. two
# single-quoted args with no space between them, which PowerShell reads as ONE string with
# an escaped quote) therefore throws here, on every run, on a clean tree.
function Assert-RuleArgs {
  param([string]$Rule, [hashtable]$Named, [object[]]$Extra)

  foreach ($name in $Named.Keys) {
    if ([string]::IsNullOrEmpty($Named[$name])) {
      throw "check_release_policy.ps1: $Rule rule is missing -$name (check for merged or dropped arguments)"
    }
  }
  if ($Extra.Count -gt 0) {
    throw "check_release_policy.ps1: $Rule rule got unexpected extra argument(s): $($Extra -join ' | ')"
  }
}

function Require-Text {
  param(
    [string]$RelativePath,
    [string]$Content,
    [string]$Needle,
    [string]$Reason
  )

  Assert-RuleArgs 'Require-Text' @{ RelativePath = $RelativePath; Content = $Content; Needle = $Needle; Reason = $Reason } $args
  # A literal Contains with a non-empty needle: a mistyped needle is missing from the
  # clean tree and reports here, so this rule needs no separate violation sample.
  if (-not $Content.Contains($Needle)) {
    $failures.Add("${RelativePath}: missing '$Needle' ($Reason)")
  }
}

# Every forbidden pattern carries a -Violation sample, a minimal text the rule exists to
# reject. The sample is matched on every run (once per pattern/sample pair): a regex that
# cannot fire (typo, wrong escaping, two arguments merged into one pattern) fails the guard
# instead of passing silently forever.
function Forbid-Pattern {
  param(
    [string]$RelativePath,
    [string]$Content,
    [string]$Pattern,
    [string]$Reason,
    [string]$Violation
  )

  Assert-RuleArgs 'Forbid-Pattern' @{ RelativePath = $RelativePath; Content = $Content; Pattern = $Pattern; Reason = $Reason; Violation = $Violation } $args
  if ($checkedViolationSamples.Add("$Pattern`n$Violation") -and $Violation -notmatch $Pattern) {
    $failures.Add("check_release_policy.ps1: forbidden pattern '$Pattern' (first applied to $RelativePath) does not match its own violation sample '$Violation'; the rule can never fire")
  }
  if ($Content -match $Pattern) {
    $failures.Add("${RelativePath}: forbidden pattern '$Pattern' ($Reason)")
  }
}

$workflowPaths = @(
  '.github/workflows/release.yml',
  '.github/workflows/release-desktop.yml'
)

# The entry owns concurrency, the build owns the payload. Verify each
# caller -> reusable job link before checking the scripts it actually runs.
function Assert-BuildCall {
  param([string]$Entry, [string]$Job, [string]$Platform, [string]$Mode)

  $source = Read-RepoFile $Entry
  $body = [regex]::Match($source, "(?ms)^  ${Job}:\r?\n(?<body>.*?)(?=^  [\w-]+:|\z)").Groups['body'].Value
  if ($body -cnotmatch "(?m)^    uses: \./\.github/workflows/_build-$Platform\.yml\s*$" -or
      $body -cnotmatch "(?m)^    with:\r?\n(?:      [^\n]*\n)*?      mode: $Mode\s*$") {
    $failures.Add("${Entry}: $Job must call _build-$Platform.yml with mode $Mode")
  }
}

$androidEntry = '.github/workflows/release.yml'
$desktopEntry = '.github/workflows/release-desktop.yml'
$desktopWorkflow = Read-RepoFile $desktopEntry
$channelPath = '.github/actions/resolve-desktop-channel/action.yml'
$channel = Read-RepoFile $channelPath
$channelCall = 'uses: ./.github/actions/resolve-desktop-channel'
Require-Text $desktopEntry $desktopWorkflow $channelCall 'the publisher must use the same channel as its builders'
Assert-BuildCall $androidEntry 'build' 'android' 'release'
Assert-BuildCall '.github/workflows/main.yml' 'build' 'android' 'pr'
$androidBuild = '.github/workflows/_build-android.yml'
$androidWorkflow = Read-RepoFile $androidBuild
Require-Text $androidBuild $androidWorkflow 'fetch-depth: 0' 'Android release sequence uses full git history'
# PR verification also resolves a sequence. It cannot prove that release
# builds still use the shared source, so require it on the channel step.
$androidChannel = [regex]::Match($androidWorkflow, '(?ms)^        id: channel\r?\n.*?(?=^      - |\z)').Value
$channelSources = @{ $androidEntry = $androidChannel; $desktopEntry = $channel }
$builds = @{}
foreach ($platform in @('windows', 'macos', 'ios', 'linux')) {
  Assert-BuildCall $desktopEntry $platform $platform 'release'
  $path = ".github/workflows/_build-$platform.yml"
  $builds[$platform] = Read-RepoFile $path
  Require-Text $path $builds[$platform] 'fetch-depth: 0' 'release sequence uses full git history'
  Require-Text $path $builds[$platform] $channelCall 'builds must use the shared desktop release channel'
  if ($platform -eq 'linux') {
    Require-Text $path $builds[$platform] 'FUSHI_BUILD_NUMBER: ${{ steps.channel.outputs.release_sequence }}' 'Flatpak must use the shared release sequence'
  } else {
    Assert-BuildCall '.github/workflows/build-multiplatform.yml' $platform $platform 'pr'
    Require-Text $path $builds[$platform] '--build-number "${{ steps.channel.outputs.release_sequence }}"' 'desktop build number must use the shared release sequence'
  }
}

# Shared and per-workflow forbidden patterns apply across the call boundary.
$releaseSources = @{
  $androidEntry = (Read-RepoFile $androidEntry) + "`n" + $androidWorkflow
  $desktopEntry = $desktopWorkflow + "`n" + $channel + "`n" + ($builds.Values -join "`n")
}

foreach ($relativePath in $workflowPaths) {
  $content = Read-RepoFile $relativePath

  Require-Text $relativePath $content 'concurrency:' 'release publishers must serialize same-tag runs within each workflow'
  # 2026-09-08：组名带 workflow 名。GitHub 的 concurrency 组是仓库级的，两条 workflow 同名组会串行，
  # 且同组第二个 pending 会取消第一个 pending；正式版 release:published 同时点燃两条时桌面/Apple 要等
  # Android 整条跑完。带上 workflow 名后两条并行、同一条内仍按 tag/sha 串行。
  # Dart 侧同一不变式：fushi/test/build/release_workflow_concurrency_guard_test.dart。
  # 2026-09-30：push 事件改按分支（github.ref）分组——同分支的 debug 发布串行、排队中的旧 pending
  # 被后来者顶掉；release / workflow_dispatch 仍按 tag/sha。cancel-in-progress 仍必须是 false。
  Require-Text $relativePath $content 'group: fushi-release-${{ github.workflow }}-${{ github.event_name == ''push'' && github.ref || github.event.release.tag_name || github.event.inputs.tag_name || github.sha }}' 'push publishes serialize per branch (newest pending supersedes older pending); same tag/commit dispatches serialize within a workflow while Android and desktop publishers run in parallel'
  Require-Text $relativePath $content 'cancel-in-progress: false' 'Android and desktop publishers both need to complete'
  # 2026-09-25：桌面/Apple 的 testflight_only run 只传 TestFlight、不碰 Release，单独成组与同 sha 的
  # 完整构建并行，不再排队等它跑完。
  if ($relativePath -eq '.github/workflows/release-desktop.yml') {
    Require-Text $relativePath $content "`${{ github.event.inputs.testflight_only == 'true' && '-testflight' || '' }}" 'testflight_only runs must not queue behind the full desktop build on the same commit'
  }
  $content = $releaseSources[$relativePath]
  Require-Text $relativePath $channelSources[$relativePath] 'RELEASE_SEQUENCE=$(bash tool/release_sequence.sh)' 'release sequence must be shared by Android and desktop workflows'
  # 2026-08-12: 序号不再在 workflow 里算。重写历史会让 rev-list 计数倒退，所以算式加一次性地板，
  # 收进 tool/release_sequence.sh 单一真相源（六处 workflow 不再抄魔数）。
  Require-Text $relativePath $channelSources[$relativePath] 'release_sequence=$RELEASE_SEQUENCE' 'build steps must consume the shared release sequence'

  # 裸算式绕过地板：新增一处 rev-list 赋值就足以把序号打回倒退态，
  # 而症状要到用户装不上包、或永远收不到更新时才暴露。
  Forbid-Pattern $relativePath $content 'RELEASE_SEQUENCE=\$\(git rev-list' 'release sequence must go through tool/release_sequence.sh (the one-time floor); a bare rev-list count regresses after any history rewrite' -Violation 'RELEASE_SEQUENCE=$(git rev-list --count HEAD)'
  Forbid-Pattern $relativePath $content '\bGITHUB_RUN_NUMBER\b' 'workflow-local run_number splits same-version Android and desktop releases' -Violation 'BUILD=$GITHUB_RUN_NUMBER'
  Forbid-Pattern $relativePath $content 'github\.run_number' 'workflow-local run_number splits build numbers across release workflows' -Violation 'build: ${{ github.run_number }}'

  # TODO-705: forbid a HARDCODED make_latest:true literal so a push/debug/beta
  # workflow can never promote a Latest release. The legitimate usage is
  # make_latest: ${{ steps.channel.outputs.make_latest }} (template
  # interpolation), which this literal pattern does not match -- it only fires
  # when true is written directly after make_latest:.
  Forbid-Pattern $relativePath $content 'make_latest:\s*true\b' 'a hardcoded make_latest:true would force a Latest release on push/debug/beta; use the channel output (release-channel hard rule)' -Violation 'make_latest: true'
}
# TODO-414: versionCode = build.gradle versionCodeBase + 100 * <build-number> + abiOffset,
# where the build number is JUST the monotonic commit count. The old
# `PUBSPEC_BUILD * 1000000 + seq` build number produced versionCode ~6.6e9
# (overflows int32 / exceeds Android's 2.1e9 ceiling), so the Android build
# number must be the bare release sequence and never multiply by 1000000.
Require-Text $androidBuild $androidChannel 'ANDROID_BUILD_NUMBER=$RELEASE_SEQUENCE' 'Android build number must be the bare monotonic release sequence (versionCode base is applied in build.gradle)'
Forbid-Pattern $androidBuild $androidWorkflow 'PUBSPEC_BUILD \* 1000000' 'the *1000000 build number overflowed int32 / exceeded Android''s 2.1e9 versionCode ceiling (TODO-414)' -Violation 'BUILD=$((PUBSPEC_BUILD * 1000000))'

# TODO-705: both release workflows must publish the mirror update manifest
# (latest-<channel>.json on the update-manifest branch) so beta/debug in-China
# update checks succeed (BUG-292). Guard that each consumes the SHARED release
# sequence (never a workflow run_number) and that the manifest step is wired in.
foreach ($relativePath in $workflowPaths) {
  $content = Read-RepoFile $relativePath
  Require-Text $relativePath $content 'tool/publish_update_manifest.sh' 'release workflows must publish the mirror update manifest (TODO-705)'
  Require-Text $relativePath $content 'RELEASE_SEQUENCE: ${{ steps.channel.outputs.release_sequence }}' 'manifest publisher must consume the shared release sequence, not run_number (TODO-705)'
}

$manifestScript = Read-RepoFile 'tool/publish_update_manifest.sh'
Require-Text 'tool/publish_update_manifest.sh' $manifestScript 'releases/download/' 'manifest asset URLs must be releases/download/<tag>/<name> (TODO-705)'
# The manifest is a DATA FILE on a git branch, NOT a GitHub Release: it must
# never invoke the release API nor promote Latest.
Forbid-Pattern 'tool/publish_update_manifest.sh' $manifestScript 'make_latest' 'the mirror manifest is a data file on a git branch, not a GitHub Release; it must never set make_latest (TODO-705)' -Violation 'gh api -f make_latest=true'
Forbid-Pattern 'tool/publish_update_manifest.sh' $manifestScript '\brun_number\b' 'manifest sequence must be the shared git release sequence, never a workflow run_number (TODO-705)' -Violation 'SEQ=${{ github.run_number }}'

# TODO-1049: the debug channel publishes to ONE fixed rolling GitHub Release
# tag (`debug-rolling`) so debug builds no longer pile up one prerelease per
# push. Guard the invariants that keep this safe AND keep the client update
# check working:
#   1. Both workflows publish the managed release under `publish_tag`
#      (the actual git tag: `debug-rolling` for debug, the version tag
#      otherwise) -- NOT the raw versioned `tag`.
#   2. The debug channel maps PUBLISH_TAG to the fixed rolling tag.
#   3. Asset download URLs resolve under DOWNLOAD_TAG = publish_tag, while the
#      manifest's `tag` field still carries the versioned/seq `tag` output the
#      client compares. This decoupling in publish_update_manifest.sh is what
#      lets one rolling release coexist with a monotonically advancing manifest.
#   4. The rolling debug tag must still be prerelease + non-Latest (no hardcoded
#      make_latest:true -- already forbidden above, re-stated here for the tag).
Require-Text 'tool/publish_update_manifest.sh' $manifestScript 'DOWNLOAD_TAG' 'manifest download URLs must resolve under the actual release tag (DOWNLOAD_TAG), decoupled from the versioned manifest tag (TODO-1049)'
foreach ($relativePath in $workflowPaths) {
  $content = $releaseSources[$relativePath]
  Require-Text $relativePath $content 'tag_name: ${{ steps.channel.outputs.publish_tag }}' 'the managed release must publish under publish_tag (rolling `debug-rolling` for debug), not the versioned tag (TODO-1049)'
  Require-Text $relativePath $content 'PUBLISH_TAG="$ROLLING_DEBUG_TAG"' 'debug channel PUBLISH_TAG must be the rolling tag so debug prereleases stop accumulating (TODO-1049)'
  Require-Text $relativePath $content 'DOWNLOAD_TAG: ${{ steps.channel.outputs.publish_tag }}' 'manifest publisher must form asset URLs under the actual release tag (publish_tag), not the versioned tag (TODO-1049)'
  Require-Text $relativePath $content 'echo "tag=$TAG"' 'the versioned tag must still be emitted so the manifest `tag` field drives client version comparison (TODO-1049)'
}

# TODO-1049 + BUG-1481: the rolling debug tag used to be asserted as the literal
# `ROLLING_DEBUG_TAG=debug-rolling`. That literal encoded THREE invariants at
# once and BUG-1481 had to change one of them, so assert the invariants directly
# instead of the spelling:
#   1. It is a fixed literal (no seq/sha/expression) -- that is what stops debug
#      builds from piling up one prerelease per push (TODO-1049).
#   2. Android and desktop use the SAME value, so both platforms' assets for one
#      commit land on ONE release. The old literal enforced this by accident;
#      losing it would silently split each debug build across two releases.
#   3. It is product-scoped, i.e. NOT the bare historical `debug-rolling`
#      (BUG-1481). That name is frozen for the `app.hibiki.reader` family; if
#      Fushi took it back, both families' assets would share one release again
#      and the prune step -- which groups candidates by PLATFORM only -- would
#      delete the lower-sequence family's assets on every build.
$rollingTags = @{}
foreach ($relativePath in $workflowPaths) {
  $content = $releaseSources[$relativePath]
  $found = [regex]::Matches($content, 'ROLLING_DEBUG_TAG=(\S+)')
  if ($found.Count -eq 0) {
    $failures.Add("${relativePath}: missing a ROLLING_DEBUG_TAG assignment (the debug channel must publish to one fixed rolling release tag, TODO-1049)")
    continue
  }
  $values = @($found | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
  if ($values.Count -ne 1) {
    $failures.Add("${relativePath}: ROLLING_DEBUG_TAG is assigned conflicting values ($($values -join ', ')); all debug jobs in one workflow must publish to the same rolling release (TODO-1049)")
    continue
  }
  $tag = $values[0]
  if ($tag -notmatch '^[A-Za-z0-9._-]+$') {
    $failures.Add("${relativePath}: ROLLING_DEBUG_TAG='$tag' is not a fixed literal; a computed tag reintroduces one prerelease per push (TODO-1049)")
  }
  if (-not $tag.EndsWith('debug-rolling')) {
    $failures.Add("${relativePath}: ROLLING_DEBUG_TAG='$tag' must end with 'debug-rolling' so the rolling debug release stays recognizable (TODO-1049)")
  }
  if ($tag -eq 'debug-rolling') {
    $failures.Add("${relativePath}: ROLLING_DEBUG_TAG='debug-rolling' is frozen for the app.hibiki.reader family; Fushi must use a product-scoped rolling tag or the two families share one release and prune deletes the lower-sequence family (BUG-1481)")
  }
  $rollingTags[$relativePath] = $tag
}
$distinctRollingTags = @($rollingTags.Values | Sort-Object -Unique)
if ($rollingTags.Count -eq $workflowPaths.Count -and $distinctRollingTags.Count -gt 1) {
  $failures.Add(".github/workflows: release.yml and release-desktop.yml disagree on ROLLING_DEBUG_TAG ($($distinctRollingTags -join ' vs ')); Android and desktop must land on the SAME rolling release for one commit (TODO-1049)")
}

$buildGradle = Read-RepoFile 'fushi/android/app/build.gradle'
Require-Text 'fushi/android/app/build.gradle' $buildGradle 'def versionCodeBase = 1000000000' 'one-time versionCode migration floor must stay above every historically-shipped versionCode (TODO-414)'
Require-Text 'fushi/android/app/build.gradle' $buildGradle 'def maxVersionCode = 2100000000' 'versionCode ceiling guard must match Android''s 2.1e9 limit (TODO-414)'
Require-Text 'fushi/android/app/build.gradle' $buildGradle 'output.versionCodeOverride = computed' 'versionCode must be the bounds-checked computed value (TODO-414)'

Require-Text '.github/workflows/_build-windows.yml' $builds.windows 'flutter build windows --release' 'desktop workflow must still publish Windows'
Require-Text '.github/workflows/_build-macos.yml' $builds.macos 'flutter build macos --release' 'desktop workflow must publish macOS app zips'
Require-Text '.github/workflows/_build-ios.yml' $builds.ios 'flutter build ios --release --no-codesign' 'desktop workflow must publish unsigned iOS IPA artifacts without requiring Apple signing'
Require-Text '.github/workflows/release-desktop.yml' $desktopWorkflow 'fushi-*-windows-setup.exe' 'desktop workflow must upload Windows installer assets'
Require-Text '.github/workflows/release-desktop.yml' $desktopWorkflow 'fushi-*-macos-arm64.zip' 'desktop workflow must upload macOS (Apple Silicon) zip assets'
Require-Text '.github/workflows/release-desktop.yml' $desktopWorkflow 'fushi-*-macos-arm64.dmg' 'desktop workflow must upload macOS (Apple Silicon) dmg assets for manual install'
Require-Text '.github/workflows/release-desktop.yml' $desktopWorkflow 'fushi-*-ios.ipa' 'desktop workflow must upload iOS IPA assets'
Require-Text '.github/workflows/release-desktop.yml' $desktopWorkflow 'Publish mirror update manifest (Apple assets)' 'Apple release assets must merge into the update manifest'
# BUG-5515：Inno 安装包的签名必须走 ISCC 编译期 SignTool。只在编完后签 setup.exe 外壳时，
# 运行时解到 %TEMP% 的 .tmp 安装程序与现生成的 unins000.exe 没有签名，开着智能应用控制的
# Windows 11 报 4551 拒绝启动安装器。
$innoScript = Read-RepoFile 'fushi/windows/installer/fushi.iss'
Require-Text 'fushi/windows/installer/fushi.iss' $innoScript 'SignTool=fushisign' 'installer must be signed by ISCC SignTool so the extracted .tmp setup program is signed too (BUG-5515)'
Require-Text 'fushi/windows/installer/fushi.iss' $innoScript 'SignedUninstaller=yes' 'generated unins000.exe must carry our signature (BUG-5515)'
Require-Text '.github/workflows/_build-windows.yml' $builds.windows '/DFushiSignTool' 'ISCC must be invoked with the SignTool define when signing credentials exist (BUG-5515)'
Require-Text '.github/workflows/_build-windows.yml' $builds.windows '/Sfushisign=' 'ISCC must receive the fushisign sign command (BUG-5515)'
# ISCC 的 /S 签名命令里不能写字面引号：pwsh 7 把内嵌 " 转义成 \" 传给原生 exe，ISCC 不认反斜杠转义，
# 脚本路径会多出前后两个 \。引号一律写成 Inno 的 $q。
Forbid-Pattern '.github/workflows/_build-windows.yml' $builds.windows '/Sfushisign=[^\r\n]*`"' 'ISCC /S sign-tool commands must quote with Inno $q; pwsh 7 escapes an embedded " as \" and ISCC keeps the backslashes (BUG-5515)' -Violation '/Sfushisign=sign.exe sign `"$f`"'
Forbid-Pattern '.github/workflows/_build-windows.yml' $builds.windows "-notlike 'unins\*\.exe'" 'installed-payload verification must not exempt the uninstaller from the signature check (BUG-5515)' -Violation '$_.Name -notlike ''unins*.exe'''
# Apple 签名链路：细粒度不变式由 fushi/test/tools/apple_signing_workflow_guard_test.dart
# 守（每个 PR 都跑）。这里只锁发布策略层面的一条：手动 dispatch 那条门必须显式判事件。
# develop 的 push debug 通道每次都传（2026-11-02 用户拍板，取代「发布序列 % 3 == 0 才传」），
# 构建号 = 共享发布序列，沿 develop 单调递增；main 的 push 不传（序列低于 develop 已传号段）。
Require-Text '.github/workflows/_build-ios.yml' $builds.ios '[ "$GITHUB_EVENT_NAME" = workflow_dispatch ]' 'manual TestFlight upload must be gated on workflow_dispatch'

# Both modes package the same offline helper and Magpie. The install path
# must use the same mode selector as the Windows Flutter build (BUG-1449).
$windowsPath = '.github/workflows/_build-windows.yml'
Require-Text $windowsPath $builds.windows 'BUILD_CONFIGURATION: ${{ inputs.mode == ''release'' && ''Release'' || ''Debug'' }}' 'the release installer must receive the Release payload, PR builds the Debug payload'
Require-Text $windowsPath $builds.windows 'flutter build windows --debug' 'Windows PRs must build the Debug bundle'
Require-Text $windowsPath $builds.windows 'uses: ./.github/actions/build-galgame-helper' 'Windows builds must include the offline helper'
$helperPath = '.github/actions/build-galgame-helper/action.yml'
$helper = Read-RepoFile $helperPath
Require-Text $helperPath $helper 'native/galgame_hook/tools/build_distribution.ps1 -RunTests' 'Windows bundles must build the bundled offline galgame helper from the in-tree source'
Require-Text $helperPath $helper 'install_into_bundle.ps1 -BundleDirectory "$PWD\fushi\build\windows\x64\runner\$env:BUILD_CONFIGURATION"' 'both helper architectures must be installed in the selected bundle (BUG-1449)'

# Magpie has no runtime download path. Missing the archive or its sidecar
# makes upscaling unavailable after a successful install (BUG-1292).
Require-Text $windowsPath $builds.windows 'tools/build_magpie_slim.ps1' 'Windows bundles must build the slim Magpie archive from the in-tree script (BUG-1217/BUG-1292)'
Require-Text $windowsPath $builds.windows '$env:BUILD_CONFIGURATION\magpie_bundle' 'Windows bundle payload must contain magpie_bundle/ or window upscaling can never install (BUG-1292)'
Require-Text $windowsPath $builds.windows 'Magpie-hibiki-slim-x64.zip.sha256' 'the bundled Magpie archive must ship with its sha256 sidecar; the installer refuses an unverified package (BUG-1292)'

# release-server.yml (headless server) is a separate product line: no update
# manifest; since 2026-11-24 it has the app's three channels (formal / beta / a
# rolling `debug-rolling` debug release) and the app's version number, chosen by
# tool/server_release_plan.py on a schedule (channel: auto), and pushes the Docker
# image after the release. It shares the release sequence
# source, and since 2026-09-14 it is a workflow_call reusable workflow that ONLY the
# standalone release repo hajisensai/fushi-server invokes; releases land there.
# The app stable-channel updater resolves THIS repo's releases/latest, so a server
# release published here would stall every app's update check. That used to be
# enforced by "make_latest is always false"; now it is enforced structurally:
#   1. no workflow_dispatch / push entry point in this repo (workflow_call only);
#   2. the channel job refuses to run when github.repository is the app repo;
#   3. every checkout pins repository: hajisensai/Fushi so the caller repo's
#      own tree is never mistaken for the source.
# 2026-11-27 暂停调试版发布：仓库变量 FUSHI_PAUSE_DEBUG_RELEASE = 'true' 时停 debug 通道的两个入口
# （push 事件、2026-11-28 起加上 workflow_dispatch channel=debug）的构建与发布；dispatch 的 beta / formal
# 与 release 事件一律不看它。每一处引用都必须是同一个「变量 && debug 入口」整体表达式，裸 vars.FUSHI_PAUSE_DEBUG_RELEASE 会把手动
# beta / formal 一并停掉。release.yml 只挡 build / publish-android / desktop（tests 系 job 是 develop 唯一的
# app 全量单测门，必须照跑）；release-desktop.yml 每个 job 都挡（publish 带 always()，不会随 needs 跳过）。
# release.yml 里另一处是 publish-settings-catalog 的取反 `!!(…)`：暂停时 build 被跳过，设置目录照发
# （它 needs build 只为等全部检查 job，ci_step_independence 规则 9）。
# Dart 侧同一不变式（逐 job 核对）：fushi/test/build/release_debug_pause_guard_test.dart。
$debugPauseExpr = "!(vars.FUSHI_PAUSE_DEBUG_RELEASE == 'true' && (github.event_name == 'push' || github.event.inputs.channel == 'debug'))"
$debugPauseExpected = @{
  '.github/workflows/release.yml'         = 4
  '.github/workflows/release-desktop.yml' = 8
}
foreach ($relativePath in $debugPauseExpected.Keys) {
  $content = Read-RepoFile $relativePath
  $varRefs = [regex]::Matches($content, 'vars\.FUSHI_PAUSE_DEBUG_RELEASE').Count
  $exprRefs = [regex]::Matches($content, [regex]::Escape($debugPauseExpr)).Count
  if ($varRefs -ne $exprRefs) {
    $failures.Add("${relativePath}: every vars.FUSHI_PAUSE_DEBUG_RELEASE reference must be the debug-only pause expression ($debugPauseExpr); a bare reference would also stop manual beta / formal releases")
  }
  if ($exprRefs -ne $debugPauseExpected[$relativePath]) {
    $failures.Add("${relativePath}: expected the debug pause expression on $($debugPauseExpected[$relativePath]) job-level if: lines, found $exprRefs")
  }
}

$serverWorkflow = '.github/workflows/release-server.yml'
$serverContent = Read-RepoFile $serverWorkflow
Require-Text $serverWorkflow $serverContent 'PAUSE_DEBUG_RELEASE: ${{ vars.FUSHI_PAUSE_DEBUG_RELEASE }}' 'automatic server debug releases must honor the same pause switch as the app workflows'
Require-Text $serverWorkflow $serverContent 'concurrency:' 'server publisher must serialize same-tag runs'
Require-Text $serverWorkflow $serverContent 'cancel-in-progress: false' 'a server publish must run to completion'
Require-Text $serverWorkflow $serverContent 'fetch-depth: 0' 'release sequence uses full git history'
Require-Text $serverWorkflow $serverContent 'RELEASE_SEQUENCE=$(bash tool/release_sequence.sh)' 'server release sequence must come from the shared script'
# The asr_onnx_ffi dependency only compiles with the one-line archive compat patch from
# ci/patches (see CLAUDE.md); the first real run of this workflow failed on both
# platforms because the patch step was missing. The patched packages are path
# overrides on links ci/apply-patches.sh creates before `flutter pub get`. This workflow
# builds an arbitrary app commit (source_sha), so that recipe lives in the checked-out
# source (the prepare subcommand of each platform's bundle script), never inline here:
# inline, a new recipe would run against old sources. Older sources are kept out by
# SERVER_BUILD_FLOOR in tool/server_release_plan.py.
Require-Text $serverWorkflow $serverContent 'run: bash packages/fushi_server/tool/build_linux_bundle.sh prepare' 'the linux server job prepares the workspace (patched packages before pub get) through the source tree''s bundle script'
Require-Text $serverWorkflow $serverContent 'run: ./packages/fushi_server/tool/build_windows_bundle.ps1 prepare' 'the windows server job prepares the workspace (patched packages before pub get) through the source tree''s bundle script'
# The bundle's required-file list (which libraries back the capabilities the server
# advertises, e.g. PDFium for PDF import) changes with the source, so it lives in the
# same scripts (verify subcommand).
Require-Text $serverWorkflow $serverContent 'run: bash packages/fushi_server/tool/build_linux_bundle.sh verify' 'the linux server job checks the bundle against the source tree''s required-file list'
Require-Text $serverWorkflow $serverContent 'run: ./packages/fushi_server/tool/build_windows_bundle.ps1 verify' 'the windows server job checks the bundle against the source tree''s required-file list'
Forbid-Pattern $serverWorkflow $serverContent 'ci/apply-patches\.sh' 'release-server.yml builds source_sha: the patch / pub get recipe must come from that checkout (build_*_bundle prepare), not from this workflow' -Violation 'run: bash ci/apply-patches.sh'

Require-Text $serverWorkflow $serverContent 'workflow_call:' 'the server publisher is a reusable workflow invoked from hajisensai/fushi-server'
Require-Text $serverWorkflow $serverContent 'if [ "${CALLER_REPO,,}" = "${SOURCE_REPO,,}" ]; then' 'the channel job must refuse to publish a server release into the app repo (its releases/latest drives the app updater)'
Require-Text $serverWorkflow $serverContent 'SOURCE_REPO: hajisensai/Fushi' 'the source repo identity must be one named constant'
Require-Text $serverWorkflow $serverContent 'make_latest: ${{ needs.channel.outputs.make_latest }}' 'make_latest must flow from the channel output (never a literal)'
Require-Text $serverWorkflow $serverContent 'v[0-9]*) : ;;' 'server release tags must be validated as v<version>[-beta.<seq>]'
Forbid-Pattern $serverWorkflow $serverContent 'RELEASE_SEQUENCE=\$\(git rev-list' 'release sequence must go through tool/release_sequence.sh' -Violation 'RELEASE_SEQUENCE=$(git rev-list --count HEAD)'
Forbid-Pattern $serverWorkflow $serverContent 'GITHUB_RUN_NUMBER' 'workflow-local run_number is not a release sequence' -Violation 'N=$GITHUB_RUN_NUMBER'
Forbid-Pattern $serverWorkflow $serverContent 'github\.run_number' 'workflow-local run_number is not a release sequence' -Violation 'n: ${{ github.run_number }}'
Forbid-Pattern $serverWorkflow $serverContent 'make_latest:\s*true' 'make_latest must be the channel output, never a literal' -Violation 'make_latest: true'
Forbid-Pattern $serverWorkflow $serverContent '(?m)^\s+push:' 'server releases come from hajisensai/fushi-server (schedule / dispatch there); no push trigger here' -Violation "on:`n  push:`n"
Require-Text $serverWorkflow $serverContent 'run: python3 tool/server_release_plan.py' 'automatic server releases are planned by tool/server_release_plan.py (single source of the polling rules)'
Require-Text $serverWorkflow $serverContent 'VERSION=$(grep ''^version:'' fushi/pubspec.yaml' 'server releases carry the app version (fushi/pubspec.yaml)'
# The image is pushed only after its GitHub Release exists, so every GHCR tag maps to a release.
if ($serverContent -notmatch '(?ms)^  docker:\s*\n.*?needs:\s*\n\s+- channel\s*\n\s+- publish\s*\n') {
  $failures.Add("${serverWorkflow}: the docker job must need [channel, publish] (push the image only after the release is published)")
}
Forbid-Pattern $serverWorkflow $serverContent '(?m)^\s+workflow_dispatch:' 'no dispatch entry in the app repo: a server release here would become the app updater''s releases/latest; dispatch from hajisensai/fushi-server' -Violation "on:`n  workflow_dispatch:`n"
# Every checkout must pin the source repo (match the whole step block: `if:` / `env:` may come
# before `with:`); a bare `actions/checkout` in a reusable
# workflow checks out the CALLER (fushi-server), which has no source at all.
$serverCheckouts = [regex]::Matches($serverContent, '(?m)^(?<dash>[ ]+)- uses: actions/checkout@[0-9a-f]{40}[^\n]*\n(?:\k<dash>[ ]{2}[^\n]*\n)*')
if ($serverCheckouts.Count -eq 0) {
  $failures.Add("${serverWorkflow}: no actions/checkout step found")
}
foreach ($m in $serverCheckouts) {
  if ($m.Value -notmatch 'repository: hajisensai/Fushi') {
    $failures.Add("${serverWorkflow}: a checkout step does not pin repository: hajisensai/Fushi (reusable workflow would check out the caller repo)")
  }
}

$buildDoc = Read-RepoFile 'docs/agent/release.md'
Require-Text 'docs/agent/release.md' $buildDoc 'cross-workflow release sequence' 'durable docs must describe the shared sequence rule'
Require-Text 'docs/agent/release.md' $buildDoc 'git rev-list --count HEAD' 'durable docs must name the sequence source'
Require-Text 'docs/agent/release.md' $buildDoc 'single GitHub Release' 'durable docs must state Android and desktop assets merge'

if ($failures.Count -gt 0) {
  Write-Error ("Release policy guard failed:`n- " + ($failures -join "`n- "))
  exit 1
}

Write-Host 'Release policy guard passed.'
