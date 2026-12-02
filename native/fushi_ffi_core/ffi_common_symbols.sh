# shellcheck shell=bash
# 产物 ABI 校验（各 crate 的 verify_abi.sh、iOS 伞形库 build_ios_staticlib.sh）共用：Dart 加载器按
# `NativeCalls.commonSymbolsOf(<p>)` 拼名 lookup 的公共导出（`<p>_free_bytes` / `_free_string` /
# `_last_error`，fushi_ffi_core 的 `ffi_exports!` 生成）。
#
# 它们在绑定里不是 `'<p>_xxx'` 字面量（由 `NativeCalls` 按前缀拼出来），按字面量收期望集的校验看不见；
# 缺了任何一个，库照样能 dlopen，开库时 lookup 抛 ArgumentError → 整个库判不可用。所以期望集要
# 另外补上：前缀取自绑定里声明的 `exportsPrefix: '<p>'`（NativeLibrarySpec，带它的库才构造
# NativeCalls），后缀取自 `packages/fushi_ffi_view/lib/src/native_call.dart` 里的 `'${prefix}_xxx'`
# ——唯一真相源在 Dart 那一处，这里不另抄清单。
#
# 用法：source 本文件后 `ffi_common_symbols <绑定目录或文件>...`，逐行输出符号名（没有声明
# exportsPrefix 的绑定输出为空）。后缀解析不出来时报错返回 1（native_call.dart 被大改）。
ffi_common_symbols() {
  local view
  view="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../packages/fushi_ffi_view/lib/src" && pwd)/native_call.dart"
  [[ -f "$view" ]] || { echo "::error::ffi_common_symbols: $view not found" >&2; return 1; }
  local suffixes prefixes p s
  suffixes="$({ grep -oE "'[\$][{]prefix[}]_[a-z0-9_]+'" "$view" || true; } | sed -E 's/^.*[}]//; s/.$//' | sort -u)"
  if [[ "$(echo "$suffixes" | grep -c .)" -lt 3 ]]; then
    echo "::error title=ABI common symbols collapsed::从 $view 只解析出 $(echo "$suffixes" | grep -c .) 个 \${prefix}_* 公共导出（<3），NativeCalls 被大改，不能当通过。" >&2
    return 1
  fi
  prefixes="$({ grep -rhoE --include='*.dart' "exportsPrefix: *'[a-z0-9]+'" "$@" || true; } | sed -E "s/^.*'([a-z0-9]+)'$/\1/" | sort -u)"
  for p in $prefixes; do
    for s in $suffixes; do
      echo "$p$s"
    done
  done
}
