#!/usr/bin/env bash
# Linux x86_64 版 libfushi_fsrs.so（无头服务端 bundle 随包：bin/../lib/libfushi_fsrs.so；
# 社区维护的 Linux 桌面由 fushi/linux/CMakeLists.txt 装进 bundle/lib/，登记表 required: always，缺库配置期失败）。
#
# 用法: build_linux_so.sh [target]   缺省 x86_64-unknown-linux-gnu
# 产物: prebuilt/linux-x64/libfushi_fsrs.so（git 忽略，不入库）
# 环境变量 FUSHI_FSRS_FEATURES（可选，逗号分隔）：额外的 cargo feature，只给测试用的库——`raw_sql`（测试专用的原始
# SQL 通道，Cargo.toml）、`id_audit`（Dart 经桥执行的 SQL 绑了文本 UUID / 写进文本 UUID 就报错，见 src/store/ids.rs
# `audit`）。随包发布的构建不设它（verify_abi.sh 核对产物里没有原始通道）。每份产物编完都按「这一份该带什么」
# 核对原始通道与审计（verify_raw_sql.sh / verify_id_audit.sh，与 build_windows_dll.ps1 同一口径）：变量被读到却没
# 传进 cargo 这类回归在这里就红，而不是等几十个测试文件成片报 kSrsRawSqlAbsent。
# 环境变量 FUSHI_FSRS_ID_AUDIT_VARIANT=1（可选）：另编一份带 `id_audit`（外加 FUSHI_FSRS_FEATURES）的库到
# prebuilt/linux-x64/id_audit/libfushi_fsrs.so。只给本机的调试构建与测试宿主用（Dart 侧 packages/fushi_srs 的
# kFushiFsrsIdAuditDir：断言开着才去找它），不随包——fushi/linux/CMakeLists.txt 与服务端 bundle 只拷上一级目录里
# 的普通库。tool/bootstrap.sh 设它；发布流水线不设，产物与以前相同。不设它重编时，普通库落位后只删
# id_audit/libfushi_fsrs.so 这一个过期文件（存在才删，不删目录）：那份库对应的是上一次的源码，留着会被调试构建优先加载。
# 两份产物都先拷到同目录的唯一临时名（$out.$$.tmp）、在临时文件上核对，最后 mv 一次原子改名落位：测试进程可能正映射着
# 旧库，cp 原地截断它会让进程崩。
set -euo pipefail

TARGET="${1:-x86_64-unknown-linux-gnu}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="$SCRIPT_DIR/prebuilt/linux-x64"
FEATURES=()
if [ -n "${FUSHI_FSRS_FEATURES:-}" ]; then
  FEATURES=(--features "$FUSHI_FSRS_FEATURES")
fi

# 普通库按 FUSHI_FSRS_FEATURES 编：里头写了哪个 feature，产物里就该有哪个，没写的不该有。
want_raw=absent
want_audit=absent
case ",${FUSHI_FSRS_FEATURES:-}," in *,raw_sql,*) want_raw=present ;; esac
case ",${FUSHI_FSRS_FEATURES:-}," in *,id_audit,*) want_audit=present ;; esac

# verify_built <产物> <审计 absent|present>：原始通道两份口径相同（都跟 FUSHI_FSRS_FEATURES 走）。
verify_built() {
  bash "$SCRIPT_DIR/verify_raw_sql.sh" "$1" "$want_raw"
  bash "$SCRIPT_DIR/verify_id_audit.sh" "$1" "$2"
}

cd "$SCRIPT_DIR"
# The audited library is compiled at the same time, in its own target directory (see below): nearly all of either
# build is one thread of fat LTO, so one after the other takes twice as long. It is placed below, once this is done.
audit_features="id_audit${FUSHI_FSRS_FEATURES:+,$FUSHI_FSRS_FEATURES}"
audit_pid=""
audit_log="$SCRIPT_DIR/target/id_audit.$$.log"
if [ "${FUSHI_FSRS_ID_AUDIT_VARIANT:-}" = 1 ]; then
  mkdir -p target
  cargo build --release --target "$TARGET" --target-dir target/id_audit --features "$audit_features" > "$audit_log" 2>&1 &
  audit_pid=$!
fi
out="$OUT_DIR/libfushi_fsrs.so"
tmp="$out.$$.tmp"
audit_tmp=""
trap 'rm -f "${tmp:-}" "${audit_tmp:-}" "$audit_log"; [ -z "$audit_pid" ] || kill "$audit_pid" 2> /dev/null || true' EXIT
echo "==> cargo build --release --target $TARGET ${FEATURES[*]:-}"
cargo build --release --target "$TARGET" ${FEATURES[@]+"${FEATURES[@]}"}
mkdir -p "$OUT_DIR"
cp -f "target/$TARGET/release/libfushi_fsrs.so" "$tmp"
verify_built "$tmp" "$want_audit"
mv -f "$tmp" "$out"
echo "==> Done: $OUT_DIR/libfushi_fsrs.so ($(wc -c < "$OUT_DIR/libfushi_fsrs.so") bytes)"

if [ "${FUSHI_FSRS_ID_AUDIT_VARIANT:-}" != 1 ]; then
  # 不设变量：只删这一个过期文件，不动目录（别的进程可能正映射着目录里的库）。
  rm -f "$OUT_DIR/id_audit/libfushi_fsrs.so"
else
  # 两份各用各的 target 目录（见下）；这一份编完核对它确实带审计（与原始通道）。
  echo "==> cargo build --release --target $TARGET --features $audit_features (id_audit variant: debug builds / test hosts only, never bundled)"
  # Its own target directory: sharing one with the plain library relinks both every time (the cdylib
  # name carries no feature hash; measured 2026-11-30 on Windows: an unchanged rebuild after the other
  # variant still took 201 s).
  rc=0
  wait "$audit_pid" || rc=$?
  audit_pid=""
  cat "$audit_log"
  [ "$rc" -eq 0 ] || exit "$rc"
  mkdir -p "$OUT_DIR/id_audit"
  audit_out="$OUT_DIR/id_audit/libfushi_fsrs.so"
  audit_tmp="$audit_out.$$.tmp"
  cp -f "target/id_audit/$TARGET/release/libfushi_fsrs.so" "$audit_tmp"
  verify_built "$audit_tmp" present
  mv -f "$audit_tmp" "$audit_out"
  echo "==> Done: $OUT_DIR/id_audit/libfushi_fsrs.so ($(wc -c < "$OUT_DIR/id_audit/libfushi_fsrs.so") bytes)"
fi
