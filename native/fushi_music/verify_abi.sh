#!/usr/bin/env bash
# 产物校验：刚构建出来的 fushi_music 原生库（或静态链进它的 iOS 伞形库 / Runner 主二进制）
# 必须导出 Dart 绑定要 lookup 的**每一个** ffm_* 符号。
#
# 构建脚本自己只断言「文件存在」，而 FFI 的失败形态恰恰是「文件在、符号不在」：
# iOS 上 -force_load / dead-strip / strip 任何一环不对，符号会被静默去掉，
# `DynamicLibrary.process().lookup` 抛 ArgumentError → 运行时调用该域即抛 NativeLibraryUnavailableError，
# 而构建与只跑 Linux .so 的 CI 全绿。
# 期望集只在一处派生：`tool/native_crates.py abi-expected fushi_music`（绑定包 lib/ 下的 '<前缀>_*' 字面量
# ∪ spec 设了 exportsPrefix 时 NativeCalls.commonSymbolsOf 用插值查的 <p>_free_bytes / _free_string / _last_error
# ∪ 登记表 linked_symbols 的链入符号）。`python tool/native_crates.py check`（每个 PR 的 guards）拿同一个
# 集合核对 Rust 源码（每个名字都要是本 crate 的 #[no_mangle] extern "C" fn / ffi_exports! 条目或登记的链入符号），
# 所以「绑定点名了没导出的符号」不用等构建出产物才红；本脚本只核对产物，不自己扫绑定（check 也守着这条）。
#
# 用法: verify_abi.sh [--no-plugin] <ELF .so | Mach-O dylib / 可执行文件 / ar 静态库> [nm-binary]
#   nm-binary 缺省 `nm`；Android 交叉产物用 NDK 的 llvm-nm 更稳。
#   --no-plugin：产物按 `default-features = false` 编（不带 plugin 特性 = 在线音源插件的 JS 运行时），
#   期望集不含插件绑定（packages/fushi_music/lib/src/plugin/ 下的 ffm_plugin_*）。只给 iOS 用
#   （伞形库 / Runner：App Store 合规，见 StoreRestrictedCapability.onlineMusicSource）；
#   Dart 侧缺这组符号即 MusicPluginNative.isSupported == false。其余平台必须带全。
set -euo pipefail

WITHOUT=()
if [[ "${1:-}" == "--no-plugin" ]]; then
  WITHOUT=(--without src/plugin)
  shift
fi
BIN="${1:?usage: verify_abi.sh [--no-plugin] <binary> [nm-binary]}"
NM="${2:-nm}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

[[ -f "$BIN" ]] || { echo "::error::artifact not found: $BIN" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# 期望集：见文件头。abi-expected 自己判扫描塌缩（集合里没有本库的 abi_symbol 就退 1），这里不另设下界。
PY=""
for candidate in python3 python; do
  if "$candidate" -c '' 2>/dev/null; then PY="$candidate"; break; fi
done
[[ -n "$PY" ]] || { echo "::error::python3 not found (tool/native_crates.py abi-expected derives the expected symbol set)" >&2; exit 1; }
"$PY" "$SCRIPT_DIR/../../tool/native_crates.py" abi-expected fushi_music ${WITHOUT[@]+"${WITHOUT[@]}"} > "$work/expected.txt"
expected_count="$(wc -l < "$work/expected.txt" | tr -d ' ')"
echo "fushi_music: C symbols the artifact must export (tool/native_crates.py abi-expected): $expected_count"

kind="$(file -b "$BIN")"
case "$kind" in
  ELF*) "$NM" -D --defined-only "$BIN" | awk '{ print $NF }' > "$work/raw.txt" ;;
  Mach-O*) "$NM" -gU "$BIN" | awk '{ print $NF }' | sed 's/^_//' > "$work/raw.txt" ;;
  # 静态库（iOS 伞形 .a）：nm 逐成员输出，成员头行只有一个字段，过滤掉。
  # nm 的退出码不作数：rustc 的 compiler_builtins 成员是 bitcode，Xcode 自带 nm 的 LLVM 比 rustc
  # 的旧时读不了（"Unknown attribute kind"）、整体退出 1，pipefail 下脚本会在这里静默挂掉
  # （2026-10-18 在 Mac 上实测）；那些成员里没有 ffm_*，真正的门是下面的「期望符号一个不缺」。
  *ar\ archive*) { "$NM" -gU "$BIN" 2>/dev/null || true; } | awk 'NF >= 2 { print $NF }' | sed 's/^_//' > "$work/raw.txt" ;;
  *) echo "::error::unsupported binary format: $kind" >&2; exit 1 ;;
esac
sort -u "$work/raw.txt" > "$work/exported.txt"

missing="$(comm -23 "$work/expected.txt" "$work/exported.txt")"
if [[ -n "$missing" ]]; then
  echo "::error title=fushi_music C ABI symbols missing::$BIN 没有导出：$(echo "$missing" | tr '\n' ' ')" >&2
  exit 1
fi
# Mach-O LINKEDIT 对齐：64 位 Mach-O 的 LINKEDIT 各表（符号表、字符串表、间接符号表、重定位、
# chained fixups / 导出 trie / 代码签名等）起点必须按 8 字节对齐。rust-objcopy（cargo 的
# strip = true / "debuginfo" 在 Apple 目标上调用它）重排 LINKEDIT 时不补齐：间接符号表
# 项数（每项 4 字节）为奇数时，紧跟其后的字符串表只对齐到 4。用 SDK 27 及以上链接的
# 二进制，macOS 27 的 dyld 会以「mis-aligned LINKEDIT string pool」拒绝加载；SDK 更旧的
# 不校验，所以 CI runner 上 dlopen 照样成功——这条静态检查读出二进制自己记录的链接 SDK，
# 与 runner 系统无关地按 dyld 的真实规则判：SDK ≥ 27 时未对齐判红；更旧的 SDK 只告警
# （dyld 不校验，判红就是把 runner 的 SDK 当成用户机器上的规则）。读不到 SDK 按红处理。
# Xcode 27 的 /usr/bin/strip 会补齐（#2329 实测）；macos-latest runner 的 strip 与 ld 都
# 不保证补齐（2026-10-19 develop 出包实测 fushi_fsrs stroff mod 8 = 4，所以不能只靠
# 「strip 过就一定对齐」）。静态库（ar）的成员会被重新链接，不查。
if [[ "$(file -b "$BIN")" == Mach-O*64-bit* ]] || { [[ "$(file -b "$BIN")" == Mach-O\ universal* ]]; }; then
  misaligned="$(otool -l "$BIN" | awk '
    $1 == "cmd" { cmd = $2; pending = ""; next }
    # 「<名>off <偏移>」后面紧跟它的大小 / 个数；大小为 0 的表不占空间，不查。
    cmd ~ /^LC_(SYMTAB|DYSYMTAB|DYLD_INFO|DYLD_INFO_ONLY|DYLD_CHAINED_FIXUPS|DYLD_EXPORTS_TRIE|FUNCTION_STARTS|DATA_IN_CODE|CODE_SIGNATURE)$/ {
      if (pending != "") {
        if ($2 + 0 > 0 && pendingval % 8 != 0) printf "%s.%s=%d (mod 8 = %d)\n", cmd, pending, pendingval, pendingval % 8
        pending = ""
      }
      if ($1 ~ /off$/ && $1 != "tocoff" && $1 != "modtaboff" && $1 != "extrefsymoff") { pending = $1; pendingval = $2 + 0 }
    }')"
  if [[ -n "$misaligned" ]]; then
    # 链接 SDK：LC_BUILD_VERSION 的 sdk 字段（老格式 LC_VERSION_MIN_MACOSX 也带 sdk），取主版本号。
    sdk="$(otool -l "$BIN" | awk '
      $1 == "cmd" { cmd = $2; next }
      (cmd == "LC_BUILD_VERSION" || cmd == "LC_VERSION_MIN_MACOSX") && $1 == "sdk" { print $2; exit }')"
    sdk_major="${sdk%%.*}"
    detail="$BIN 的 LINKEDIT 表没有按 8 字节对齐：$(echo "$misaligned" | tr '\n' ' ')（链接 SDK ${sdk:-未知}）"
    if [[ "$sdk_major" =~ ^[0-9]+$ ]] && (( sdk_major < 27 )); then
      echo "::warning title=Mach-O LINKEDIT misaligned (SDK < 27)::${detail}——这个 SDK 链出的二进制 macOS 27 的 dyld 不校验，照常加载；升到 SDK 27 链接时会变成错误，那时要换成会补齐的 strip（Xcode 27 的 /usr/bin/strip）。" >&2
    else
      echo "::error title=Mach-O LINKEDIT misaligned::${detail}——macOS 27 的 dyld 会拒绝加载（mis-aligned LINKEDIT string pool）。多半是 rust-objcopy strip 过：macOS 产物关掉 cargo strip（CARGO_PROFILE_RELEASE_STRIP=false），改用 /usr/bin/strip -x，并确认产物对齐。" >&2
      exit 1
    fi
  else
    echo "OK: Mach-O LINKEDIT offsets are 8-byte aligned in $BIN"
  fi
fi

echo "OK: all $expected_count ffm_* symbols exported by $BIN"
