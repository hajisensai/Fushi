#!/usr/bin/env bash
# Linux x86_64 版 libfushi_corpus.so（社区维护的 Linux 桌面进 bundle/lib/；CI 的 Linux 单测也用它）。
# 硬依赖：缺了它 Linux 桌面构建失败（无头服务端没有查词弹窗，不随包）。
#
# 用法: build_linux_so.sh [target]   缺省 x86_64-unknown-linux-gnu
# 产物: prebuilt/linux-x64/libfushi_corpus.so（git 忽略，不入库）
set -euo pipefail

TARGET="${1:-x86_64-unknown-linux-gnu}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="$SCRIPT_DIR/prebuilt/linux-x64"

cd "$SCRIPT_DIR"
echo "==> cargo build --release --target $TARGET"
cargo build --release --target "$TARGET"
mkdir -p "$OUT_DIR"
# 在与目标同目录的唯一临时名上加工，最后 mv 一次原子改名落位：测试进程可能正映射着旧库，原地覆盖会让它崩。
out="$OUT_DIR/libfushi_corpus.so"
tmp="$out.$$.tmp"
trap 'rm -f "${tmp:-}"' EXIT
cp -f "target/$TARGET/release/libfushi_corpus.so" "$tmp"
mv -f "$tmp" "$out"
echo "==> Done: $OUT_DIR/libfushi_corpus.so ($(wc -c < "$OUT_DIR/libfushi_corpus.so") bytes)"
