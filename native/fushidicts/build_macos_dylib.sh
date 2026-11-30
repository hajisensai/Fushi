#!/usr/bin/env bash
# macOS 版词典引擎 libfushidicts_ffi.dylib（只出 Apple Silicon arm64，与其它主机测试库一致），
# 单独编出来给 `flutter test` / `dart test` 的测试宿主加载（native/crates.json：host_test_lib，
# 由 tool/bootstrap.sh、dist worker 的 worker_prepare.sh、.github/actions/host-test-libs 按登记表
# 调用）。macOS app 不用这份：Runner 的 Xcode 构建阶段用同一份 CMakeLists 在 app 构建里编并拷进
# Contents/Frameworks。
#
# 前提：cmake + Xcode 命令行工具（C++23 标准库：std::expected / std::ranges::to，CMakeLists 的
# configure 期会先探一次，工具链不够新时直接报错指向编译器）。
#
# 用法: build_macos_dylib.sh [build-dir]
#   产物: prebuilt/macos/libfushidicts_ffi.dylib（git 忽略，不入库；install name =
#         @rpath/libfushidicts_ffi.dylib，由 CMakeLists 的 INSTALL_NAME_DIR 设好）
#   build-dir 默认 $RUNNER_TEMP/fushidicts-macos（CI）或脚本旁 build-macos。
#
# 部署目标与 fushi/macos/Runner.xcodeproj 的 MACOSX_DEPLOYMENT_TARGET 对齐（13.4），与 Xcode
# 构建阶段编的那份同一个取值。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
artifact=libfushidicts_ffi.dylib
default_build_dir="$SCRIPT_DIR/build-macos"
if [[ -n "${RUNNER_TEMP:-}" ]]; then
  default_build_dir="$RUNNER_TEMP/fushidicts-macos"
fi
build_dir="${1:-$default_build_dir}"
deployment_target="${MACOSX_DEPLOYMENT_TARGET:-13.4}"

command -v cmake >/dev/null 2>&1 || {
  echo "error: cmake not found. native/fushidicts (C++) is a required native dependency; install CMake (brew install cmake) and re-run." >&2
  exit 1
}

echo "==> cmake configure (Release, arm64, macOS $deployment_target)"
cmake -S "$SCRIPT_DIR" -B "$build_dir" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  "-DCMAKE_OSX_DEPLOYMENT_TARGET=$deployment_target"
cmake --build "$build_dir" --target fushidicts_ffi --config Release

built="$build_dir/$artifact"
[[ -f "$built" ]] || { echo "missing artifact: $built" >&2; exit 1; }

out_dir="$SCRIPT_DIR/prebuilt/macos"
mkdir -p "$out_dir"
out="$out_dir/$artifact"
tmp="$out.$$.tmp"
trap 'rm -f "${tmp:-}"' EXIT
# 在与目标同目录的唯一临时名上加工，最后 mv 一次原子改名落位：测试进程可能正映射着旧库，原地覆盖会让它崩。
cp -f "$built" "$tmp"
# 去本地符号用 Apple 的 strip（写绝对路径，免得 PATH 上的 llvm-strip 顶替；理由见
# native/fushi_p2p/build_macos_dylib.sh）。strip 会使链接器的 ad-hoc 签名失效，arm64 上没有
# 有效签名的 Mach-O 不许加载，所以重签一次。
/usr/bin/strip -x "$tmp"
codesign --force --sign - "$tmp"

install_name="$(otool -D "$tmp" | tail -n +2)"
if [[ "$install_name" != "@rpath/$artifact" ]]; then
  echo "unexpected install name: $install_name (want @rpath/$artifact)" >&2
  exit 1
fi
# 真加载一次并建 / 销毁一个引擎：坏掉的 Mach-O、缺导出只有 dlopen 才暴露。
python3 - "$tmp" <<'PY'
import ctypes
import sys

lib = ctypes.CDLL(sys.argv[1])
lib.fushidicts_create.restype = ctypes.c_void_p
lib.fushidicts_destroy.argtypes = [ctypes.c_void_p]
handle = lib.fushidicts_create()
if not handle:
    raise SystemExit("fushidicts_create returned null")
lib.fushidicts_destroy(handle)
print("fushidicts dylib smoke ok")
PY
lipo -info "$tmp"
otool -L "$tmp"
mv -f "$tmp" "$out"
echo "==> Done: $out ($(wc -c < "$out") bytes)"
