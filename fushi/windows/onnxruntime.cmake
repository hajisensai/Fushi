# ONNX Runtime 随包（Windows）。
#
# app 在桌面三端经 dart:ffi 后端 fushi_asr_onnx_ffi（hajisensai/fushi-subtitles）跑
# ONNX，运行时由它按「已绑定 > 选中的 core > 可执行文件同级」解析；这里负责把
# **最新 CPU core** 放到可执行文件旁边（BUG-5667 / 拍板台 design-arch-L3：以前由
# flutter_onnxruntime 插件的 windows/CMakeLists.txt 下载并随包，插件桌面平台删掉后
# 由 app 接手）。
#
# 为什么是 Microsoft.ML.OnnxRuntime 1.31.0（CPU）：它与官方 CUDA plugin EP v0.3.0
# 同一个 ORT revision——app 的 CUDA 是随包 core 不换、运行时注册下载来的插件 EP
# （fushi_asr_onnx_ffi CudaPluginEp），插件发布说明警告 core 与插件的 contrib op
# schema 不一致时「可能算错且发现不了」。DirectML 不随包：它只在
# Microsoft.ML.OnnxRuntime.DirectML（最后一版 1.24.4）里，由 app 按需下载并在任何
# ORT 调用前经 OrtRuntime.selectCore 选中（gpu_acceleration.dart）。
#
# 升版本：先把 CUDA 插件 EP 升到同一 ORT revision 构建的那版（及 gpu_runtime_pack.dart
# 里的清单），再改这里的版本与 nupkg sha256；onnxruntime_providers_shared.dll 不能丢
# （共享 provider 在 EP 注册时按名字加载它）。
set(FUSHI_ORT_VERSION "1.31.0")
set(FUSHI_ORT_NUPKG_SHA256 "7E35FDB4F5ADB62F01E60798E2E5ED05108F5FBBE1CCA03FBCC37903CF7C5E3B")

if(CMAKE_GENERATOR_PLATFORM STREQUAL "ARM64" OR CMAKE_SYSTEM_PROCESSOR MATCHES "^(ARM64|arm64|aarch64)$")
  set(FUSHI_ORT_RID "win-arm64")
else()
  set(FUSHI_ORT_RID "win-x64")
endif()

set(FUSHI_ORT_DIR "${CMAKE_BINARY_DIR}/onnxruntime-${FUSHI_ORT_VERSION}")
set(FUSHI_ORT_NATIVE_DIR "${FUSHI_ORT_DIR}/runtimes/${FUSHI_ORT_RID}/native")
if(NOT EXISTS "${FUSHI_ORT_NATIVE_DIR}/onnxruntime.dll"
   OR NOT EXISTS "${FUSHI_ORT_NATIVE_DIR}/onnxruntime_providers_shared.dll")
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
endif()

foreach(_fushi_ort_file onnxruntime.dll onnxruntime_providers_shared.dll)
  if(NOT EXISTS "${FUSHI_ORT_NATIVE_DIR}/${_fushi_ort_file}")
    message(FATAL_ERROR "ONNX Runtime artifact missing: ${FUSHI_ORT_NATIVE_DIR}/${_fushi_ort_file}")
  endif()
  install(FILES "${FUSHI_ORT_NATIVE_DIR}/${_fushi_ort_file}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach()
