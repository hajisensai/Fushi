#!/usr/bin/env bash
# macOS 版 libfushi_fsrs.dylib（只出 Apple Silicon arm64：macOS 版不再支持 Intel Mac），
# 给 app bundle 的 Contents/Frameworks 用（fushi/macos/bundle_native_libs.sh 在 Xcode
# 构建阶段拷进去）。
#
# 用法: build_macos_dylib.sh
# 前提: rustup target add aarch64-apple-darwin
# 产物: prebuilt/macos/libfushi_fsrs.dylib（git 忽略，不入库；install name = @rpath/libfushi_fsrs.dylib）
# 环境变量 FUSHI_FSRS_ID_AUDIT_VARIANT=1（可选）：另编一份带 ID 审计的库（cargo feature `id_audit`，
# src/store/ids.rs `audit`；外加 FUSHI_FSRS_FEATURES）到 prebuilt/macos/id_audit/libfushi_fsrs.dylib。只给本机的调试构建与测试宿主用
# （Dart 侧 packages/fushi_srs 的 kFushiFsrsIdAuditDir：断言开着才去找它），不随包——
# fushi/macos/bundle_native_libs.sh 只拷上一级目录里的普通库。tool/bootstrap.sh 设它；发布流水线不设，产物与以前
# 相同。不设它重编时，普通库落位后只删 id_audit/libfushi_fsrs.dylib 这一个过期文件（存在才删，不删目录）：那份库对应的是
# 上一次的源码，留着会被调试构建优先加载。两份产物都在同目录的唯一临时名上加工、最后 mv 原子改名落位，不原地覆盖。
#
# 环境变量 FUSHI_FSRS_FEATURES（可选，逗号分隔）：额外的 cargo feature，只给测试用的库（dist worker、本机备库
# 脚本带 `raw_sql`，见 build_linux_so.sh）。随包发布的构建不设它。每份产物编完都按「这一份该带什么」核对原始
# 通道与审计（verify_raw_sql.sh / verify_id_audit.sh，三个主机平台同一口径）。
#
# 部署目标与 fushi/macos/Runner.xcodeproj 的 MACOSX_DEPLOYMENT_TARGET 对齐（13.4），
# 否则链接 Runner 时 ld 会对「dylib 比 app 要求更新的系统」报警、老系统上加载失败。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="$SCRIPT_DIR/prebuilt/macos"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.4}"

target=aarch64-apple-darwin
FEATURES=()
if [ -n "${FUSHI_FSRS_FEATURES:-}" ]; then
  FEATURES=(--features "$FUSHI_FSRS_FEATURES")
fi

cd "$SCRIPT_DIR"
# 只出 cdylib：Cargo.toml 同时声明了 staticlib / rlib（iOS 伞形库用），这里不必为它们再跑一遍 fat LTO。
echo "==> MACOSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET${FUSHI_FSRS_FEATURES:+, features $FUSHI_FSRS_FEATURES}"
# strip 与 install name 的做法有讲究（macOS 27.2 / Xcode 27.1 / rustc 1.95 实测，2026-10-24）：
# dyld-27102 对链接 SDK ≥ 27 的 Mach-O 要求 LINKEDIT 的字符串表（string pool）起点 8 字节对齐，
# 否则 dlopen 报「mis-aligned LINKEDIT string pool」。Apple ld 自己的输出是对齐的；弄坏它的是
# rustc 的 -C strip：它在 Apple 目标上链接后调 rust-objcopy（debuginfo 即 --strip-debug），重排
# LINKEDIT 时字符串表紧跟间接符号表（每项 4 字节），项数为奇数就只对齐到 4——部署目标、依赖
# 一变项数就可能翻奇偶，所以以前「换个写法就好了」都是碰巧。cargo 在 release（debug = 0）下即使
# profile 写 strip = false / "none"（或设 CARGO_PROFILE_RELEASE_STRIP）也照样给最终 crate 传
# -C strip=debuginfo（`cargo rustc -v` 可见），只能在 rustc 参数末尾用 -C strip=none 覆盖（同一
# -C 选项后者生效）。去本地符号交给 Apple 的 /usr/bin/strip -x（输入对齐时输出也对齐；写绝对
# 路径，免得 PATH 上的 llvm-strip 顶替）；install name 在链接时由 ld 的 -install_name 设好，不再
# 事后 install_name_tool 改写。verify_abi.sh 按 dyld 的同一套规则静态核对对齐；下面的 dlopen
# 冒烟只有在 macOS 27 上才测得出这一个问题。
# build_one <产物路径> <absent|present> <target 目录> [额外的 cargo 参数…]：编一份并落到产物路径，并核对它带不带
# 审计（verify_id_audit.sh）与原始通道（verify_raw_sql.sh：两份口径相同，都跟 FUSHI_FSRS_FEATURES 走）。两份
# （普通 / 带审计）各用各的 target 目录：共用一个时 cdylib 同名产物轮流覆盖，cargo 每次都把本 crate 重编、重做
# fat LTO 链接（2026-11-30 在 Windows 上实测：什么都没改，换另一份之后再编仍要 201 秒）。
cargo_one() {
  local target_dir="$1"
  shift
  cargo rustc --release --lib --target "$target" --target-dir "$target_dir" --crate-type cdylib "$@" -- \
    -C strip=none -C "link-arg=-Wl,-install_name,@rpath/libfushi_fsrs.dylib"
}

build_one() {
  local out="$1" audit="$2" target_dir="$3"
  shift 3
  echo "==> cargo rustc --release --lib --target $target --target-dir $target_dir --crate-type cdylib $* -> $out"
  cargo_one "$target_dir" "$@"
  local built="$target_dir/$target/release/libfushi_fsrs.dylib"
  [[ -f "$built" ]] || { echo "missing $built" >&2; exit 1; }

  mkdir -p "$(dirname "$out")"
  # 在与目标同目录的唯一临时名上加工，最后 mv 一次原子改名：测试进程可能正映射着旧库，原地覆盖会让它崩。
  tmp="$out.$$.tmp"
  cp -f "$built" "$tmp"
  /usr/bin/strip -x "$tmp"
  # 真加载一次：坏掉的 LINKEDIT 只有 dlopen 才暴露（nm / otool 照样读得出符号）。
  python3 -c 'import ctypes, sys; ctypes.CDLL(sys.argv[1])' "$tmp" || {
    echo "dlopen failed: $out" >&2
    exit 1
  }
  bash "$SCRIPT_DIR/verify_raw_sql.sh" "$tmp" "$want_raw"
  bash "$SCRIPT_DIR/verify_id_audit.sh" "$tmp" "$audit"
  lipo -info "$tmp"
  otool -L "$tmp"
  mv -f "$tmp" "$out"
  echo "==> Done: $out ($(wc -c < "$out") bytes)"
}

tmp=""
# The audited library is compiled at the same time, in its own target directory: nearly all of either build is one
# thread of fat LTO, so one after the other takes twice as long. The same command below then finds it done.
audit_features="id_audit${FUSHI_FSRS_FEATURES:+,$FUSHI_FSRS_FEATURES}"
audit_pid=""
audit_log="$SCRIPT_DIR/target/id_audit.$$.log"
trap 'rm -f "${tmp:-}" "$audit_log"; [ -z "$audit_pid" ] || kill "$audit_pid" 2> /dev/null || true' EXIT
if [[ "${FUSHI_FSRS_ID_AUDIT_VARIANT:-}" = 1 ]]; then
  mkdir -p target
  cargo_one target/id_audit --features "$audit_features" > "$audit_log" 2>&1 &
  audit_pid=$!
fi
# 普通库按 FUSHI_FSRS_FEATURES 编；它里头显式带了 id_audit 时审计应在，否则不该在。原始通道同理。
want_raw=absent
case ",${FUSHI_FSRS_FEATURES:-}," in *,raw_sql,*) want_raw=present ;; esac
main_audit=absent
case ",${FUSHI_FSRS_FEATURES:-}," in *,id_audit,*) main_audit=present ;; esac
build_one "$OUT_DIR/libfushi_fsrs.dylib" "$main_audit" target ${FEATURES[@]+"${FEATURES[@]}"}
if [[ "${FUSHI_FSRS_ID_AUDIT_VARIANT:-}" != 1 ]]; then
  # 不设变量：只删这一个过期文件，不动目录（别的进程可能正映射着目录里的库）。
  rm -f "$OUT_DIR/id_audit/libfushi_fsrs.dylib"
else
  echo "==> id_audit variant (debug builds / test hosts only, never bundled)"
  rc=0
  wait "$audit_pid" || rc=$?
  audit_pid=""
  cat "$audit_log"
  [ "$rc" -eq 0 ] || exit "$rc"
  build_one "$OUT_DIR/id_audit/libfushi_fsrs.dylib" present target/id_audit --features "$audit_features"
fi
