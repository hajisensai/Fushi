# ONNX Runtime 随包（Linux）。
#
# app 在桌面三端经 dart:ffi 后端 fushi_asr_onnx_ffi（hajisensai/fushi-subtitles）跑
# ONNX；它在 Linux 上按 Flutter bundle 布局找 `<exe 目录>/lib/libonnxruntime.so.1`
# （OrtRuntime.resolveLibraryCandidates）。以前由 flutter_onnxruntime 插件的
# linux/CMakeLists.txt 下载并随包（PATCHES delta 12 / 17），插件桌面平台删掉后由
# app 接手（BUG-5667 / 拍板台 design-arch-L3）。
#
# 取官方 NuGet 包 Microsoft.ML.OnnxRuntime（github.com/microsoft/onnxruntime 的
# release 资产 2026-11-17 起 404），钉 sha256。nupkg 里的 .so 是单个真文件、SONAME
# libonnxruntime.so.1，按 SONAME 文件名装进 bundle/lib（不放符号链接：install(FILES)
# 会把链接原样拷过去，别的机器上就是悬空链接）。最高 GLIBC 符号版本 2.27。
# 升版本同步改 .github/scripts/fetch_onnxruntime_nuget.py 的钉值。
set(FUSHI_ORT_VERSION "1.22.0")
set(FUSHI_ORT_NUPKG_SHA256 "d571e63a2329baacb713f441e65ad75284de354db6e1ac435fe4bebbb417986a")

if(CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64")
  set(FUSHI_ORT_RID "linux-x64")
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64")
  set(FUSHI_ORT_RID "linux-arm64")
else()
  message(FATAL_ERROR "Unsupported architecture for ONNX Runtime: ${CMAKE_SYSTEM_PROCESSOR}")
endif()

set(FUSHI_ORT_DIR "${CMAKE_BINARY_DIR}/onnxruntime-${FUSHI_ORT_VERSION}")
set(FUSHI_ORT_SO "${FUSHI_ORT_DIR}/runtimes/${FUSHI_ORT_RID}/native/libonnxruntime.so")
if(NOT EXISTS "${FUSHI_ORT_SO}")
  set(_fushi_ort_nupkg "${CMAKE_BINARY_DIR}/onnxruntime-${FUSHI_ORT_VERSION}.nupkg")
  file(DOWNLOAD
    "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/${FUSHI_ORT_VERSION}/microsoft.ml.onnxruntime.${FUSHI_ORT_VERSION}.nupkg"
    "${_fushi_ort_nupkg}"
    EXPECTED_HASH "SHA256=${FUSHI_ORT_NUPKG_SHA256}"
    TLS_VERIFY ON
    STATUS _fushi_ort_status)
  list(GET _fushi_ort_status 0 _fushi_ort_code)
  if(NOT _fushi_ort_code EQUAL 0)
    message(FATAL_ERROR "ONNX Runtime ${FUSHI_ORT_VERSION} download failed: ${_fushi_ort_status}")
  endif()
  file(REMOVE_RECURSE "${FUSHI_ORT_DIR}")
  file(MAKE_DIRECTORY "${FUSHI_ORT_DIR}")
  execute_process(
    COMMAND ${CMAKE_COMMAND} -E tar xf "${_fushi_ort_nupkg}"
    WORKING_DIRECTORY "${FUSHI_ORT_DIR}"
    RESULT_VARIABLE _fushi_ort_extract)
  if(NOT _fushi_ort_extract EQUAL 0)
    message(FATAL_ERROR "Extracting ${_fushi_ort_nupkg} failed: ${_fushi_ort_extract}")
  endif()
  file(REMOVE "${_fushi_ort_nupkg}")
  if(NOT EXISTS "${FUSHI_ORT_SO}")
    message(FATAL_ERROR "ONNX Runtime artifact missing: ${FUSHI_ORT_SO}")
  endif()
endif()

install(FILES "${FUSHI_ORT_SO}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "libonnxruntime.so.1"
  COMPONENT Runtime)
