#include "../utils/log.h"
#include "../utils/wgc_log.h"
#include "custom_platform_view.h"

#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_result_functions.h>

#include <cstdio>
#include <cmath>
#include <limits>
#include <mutex>
#include <string>

#ifdef HAVE_FLUTTER_D3D_TEXTURE
#include "texture_bridge_gpu.h"
#else
#include "texture_bridge_fallback.h"
#endif

namespace flutter_inappwebview_plugin
{
  // BUG-3913：引擎在栅格线程调纹理回调，user_data 是 flutter_texture_ 内部的对象。
  // UnregisterTexture 是异步的：引擎先在平台线程登记注销，再往栅格线程投递「从注册表
  // 摘掉 ExternalTextureD3d」。在那之前栅格线程上一帧（还画着这个 Texture 的旧图层树）
  // 仍可能回调——旧实现析构里传 nullptr 回调、随即连同 flutter_texture_ 和桥一起释放，
  // 这个窗口里的回调落在已释放的内存上；引擎读回来的描述符也指向桥的成员。
  //
  // 回调经这个落点找桥：析构先在锁内把桥摘掉（之后回调只回 nullptr，引擎当这一帧无图），
  // 描述符拷进落点自己的存储（引擎在锁外读它）；落点与 flutter_texture_ 一起活到
  // 注销完成回调。共享纹理本身靠描述符的 AddRef / release_callback 保活，与桥无关。
  struct CustomPlatformView::TextureEndpoint {
    std::mutex mutex;
#ifdef HAVE_FLUTTER_D3D_TEXTURE
    TextureBridgeGpu* bridge = nullptr;
    FlutterDesktopGpuSurfaceDescriptor descriptor = {};
#endif
  };

  constexpr auto kErrorInvalidArgs = "invalidArguments";

  constexpr auto kMethodSetSize = "setSize";
  constexpr auto kMethodSetPosition = "setPosition";
  constexpr auto kMethodSetCursorPos = "setCursorPos";
  constexpr auto kMethodSetPointerUpdate = "setPointerUpdate";
  constexpr auto kMethodSetPointerButton = "setPointerButton";
  constexpr auto kMethodSetScrollDelta = "setScrollDelta";
  constexpr auto kMethodSetPinchDelta = "setPinchDelta";
  constexpr auto kMethodSetFpsLimit = "setFpsLimit";
  constexpr auto kMethodSetShaders = "setShaders";
  constexpr auto kMethodSetWindowedInputEnabled = "setWindowedInputEnabled";
  constexpr auto kMethodSetWindowedInputExclusions = "setWindowedInputExclusions";
  constexpr auto kMethodGetCaptureStats = "getCaptureStats";

  constexpr auto kEventType = "type";
  constexpr auto kEventValue = "value";

  namespace
  {
    std::string CpvDetail(int64_t texture_id, const void* bridge)
    {
      char buffer[192];
      std::snprintf(buffer, sizeof(buffer), "texture_id=%lld bridge=0x%llx",
        static_cast<long long>(texture_id),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(bridge)));
      return std::string(buffer);
    }

    std::string SetSizeDetail(double width, double height, double scale_factor,
      int64_t texture_id, const void* bridge)
    {
      char buffer[256];
      std::snprintf(buffer, sizeof(buffer),
        "width=%.3f height=%.3f scale=%.3f texture_id=%lld bridge=0x%llx",
        width, height, scale_factor, static_cast<long long>(texture_id),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(bridge)));
      return std::string(buffer);
    }

    std::string SurfaceSizeDetail(size_t width, size_t height, int64_t texture_id,
      const void* bridge)
    {
      char buffer[256];
      std::snprintf(buffer, sizeof(buffer),
        "width=%zu height=%zu texture_id=%lld bridge=0x%llx", width, height,
        static_cast<long long>(texture_id),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(bridge)));
      return std::string(buffer);
    }
  }  // namespace

  static COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS KeyboardModifiersFromMask(int32_t mask)
  {
    return static_cast<COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS>(mask &
      (COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_SHIFT |
        COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_CONTROL));
  }

  // [double x, double y, int modifiers]；modifiers 是 Dart 侧
  // webView2KeyboardModifiersOf 的掩码，只认键盘位，鼠标键位仍归 VirtualKeyState。
  static const std::optional<
    std::tuple<double, double, COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS>>
    GetPointAndModifiersFromArgs(const flutter::EncodableValue* args)
  {
    const flutter::EncodableList* list =
      std::get_if<flutter::EncodableList>(args);
    if (!list || list->size() != 3) {
      return std::nullopt;
    }
    const auto x = std::get_if<double>(&(*list)[0]);
    const auto y = std::get_if<double>(&(*list)[1]);
    const auto modifiers = std::get_if<int32_t>(&(*list)[2]);
    if (!x || !y || !modifiers) {
      return std::nullopt;
    }
    return std::make_tuple(*x, *y, KeyboardModifiersFromMask(*modifiers));
  }

  static const std::optional<std::tuple<double, double, double>>
    GetPointAndScaleFactorFromArgs(const flutter::EncodableValue* args)
  {
    const flutter::EncodableList* list =
      std::get_if<flutter::EncodableList>(args);
    if (!list || list->size() != 3) {
      return std::nullopt;
    }
    const auto x = std::get_if<double>(&(*list)[0]);
    const auto y = std::get_if<double>(&(*list)[1]);
    const auto z = std::get_if<double>(&(*list)[2]);
    if (!x || !y || !z) {
      return std::nullopt;
    }
    return std::make_tuple(*x, *y, *z);
  }

  // setSize: [width, height, scale_factor] 或带容量的
  // [width, height, scale_factor, capacity_width, capacity_height]（BUG-3913）。
  // 容量缺省 = 0x0（旧协议，纹理贴身分配）。
  static std::optional<std::tuple<double, double, double, double, double>>
    GetSetSizeArgs(const flutter::EncodableValue* args)
  {
    const flutter::EncodableList* list =
      std::get_if<flutter::EncodableList>(args);
    if (!list || (list->size() != 3 && list->size() != 5)) {
      return std::nullopt;
    }
    double values[5] = { 0.0, 0.0, 0.0, 0.0, 0.0 };
    for (size_t i = 0; i < list->size(); ++i) {
      const auto value = std::get_if<double>(&(*list)[i]);
      if (!value) {
        return std::nullopt;
      }
      values[i] = *value;
    }
    return std::make_tuple(values[0], values[1], values[2], values[3],
      values[4]);
  }

  static const std::string& GetCursorName(const HCURSOR cursor)
  {
    // The cursor names correspond to the Flutter Engine names:
    // in shell/platform/windows/flutter_window_win32.cc
    static const std::string kDefaultCursorName = "basic";
    static const std::pair<std::string, const wchar_t*> mappings[] = {
        {"allScroll", IDC_SIZEALL},
        {kDefaultCursorName, IDC_ARROW},
        {"click", IDC_HAND},
        {"forbidden", IDC_NO},
        {"help", IDC_HELP},
        {"move", IDC_SIZEALL},
        {"none", nullptr},
        {"noDrop", IDC_NO},
        {"precise", IDC_CROSS},
        {"progress", IDC_APPSTARTING},
        {"text", IDC_IBEAM},
        {"resizeColumn", IDC_SIZEWE},
        {"resizeDown", IDC_SIZENS},
        {"resizeDownLeft", IDC_SIZENESW},
        {"resizeDownRight", IDC_SIZENWSE},
        {"resizeLeft", IDC_SIZEWE},
        {"resizeLeftRight", IDC_SIZEWE},
        {"resizeRight", IDC_SIZEWE},
        {"resizeRow", IDC_SIZENS},
        {"resizeUp", IDC_SIZENS},
        {"resizeUpDown", IDC_SIZENS},
        {"resizeUpLeft", IDC_SIZENWSE},
        {"resizeUpRight", IDC_SIZENESW},
        {"resizeUpLeftDownRight", IDC_SIZENWSE},
        {"resizeUpRightDownLeft", IDC_SIZENESW},
        {"wait", IDC_WAIT},
    };

    static std::map<HCURSOR, std::string> cursors;
    static bool initialized = false;

    if (!initialized) {
      initialized = true;
      for (const auto& pair : mappings) {
        HCURSOR cursor_handle = LoadCursor(nullptr, pair.second);
        if (cursor_handle) {
          cursors[cursor_handle] = pair.first;
        }
      }
    }

    const auto it = cursors.find(cursor);
    if (it != cursors.end()) {
      return it->second;
    }
    return kDefaultCursorName;
  }

  CustomPlatformView::CustomPlatformView(flutter::BinaryMessenger* messenger,
    flutter::TextureRegistrar* texture_registrar,
    GraphicsContext* graphics_context,
    HWND hwnd,
    std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> webView)
    : hwnd_(hwnd), view(std::move(webView)), texture_registrar_(texture_registrar)
  {
    if (!view->surface()) {
      // 窗口宿主模式：WebView2 是真子窗口自己绘制，没有 WGC 捕获链路。Dart 侧 Texture
      // widget 仍要一个合法 id 当通道名 / 占位，注册一个永不产帧的像素纹理即可。
      flutter_texture_ =
        std::make_unique<flutter::TextureVariant>(flutter::PixelBufferTexture(
          [](size_t, size_t) -> const FlutterDesktopPixelBuffer* { return nullptr; }));
      texture_id_ = texture_registrar->RegisterTexture(flutter_texture_.get());
    }
    else {
#ifdef HAVE_FLUTTER_D3D_TEXTURE
      texture_bridge_ =
        std::make_unique<TextureBridgeGpu>(graphics_context, view->surface());
      d3d_device_context_.copy_from(graphics_context->d3d_device_context());

      texture_endpoint_ = std::make_shared<TextureEndpoint>();
      texture_endpoint_->bridge =
        static_cast<TextureBridgeGpu*>(texture_bridge_.get());
      flutter_texture_ =
        std::make_unique<flutter::TextureVariant>(flutter::GpuSurfaceTexture(
          kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
          [endpoint = texture_endpoint_](
            size_t width,
            size_t height) -> const FlutterDesktopGpuSurfaceDescriptor*
          {
            const std::lock_guard<std::mutex> lock(endpoint->mutex);
            if (!endpoint->bridge) {
              return nullptr;
            }
            const FlutterDesktopGpuSurfaceDescriptor* descriptor =
              endpoint->bridge->GetSurfaceDescriptor(width, height);
            if (!descriptor) {
              return nullptr;
            }
            endpoint->descriptor = *descriptor;
            return &endpoint->descriptor;
          }));
#else
      texture_bridge_ = std::make_unique<TextureBridgeFallback>(
        graphics_context, webview_->surface());

      flutter_texture_ =
        std::make_unique<flutter::TextureVariant>(flutter::PixelBufferTexture(
          [bridge = static_cast<TextureBridgeFallback*>(texture_bridge_.get())](
            size_t width, size_t height) -> const FlutterDesktopPixelBuffer*
          {
            return bridge->CopyPixelBuffer(width, height);
          }));
#endif

      texture_id_ = texture_registrar->RegisterTexture(flutter_texture_.get());
      texture_bridge_->SetOnFrameAvailable(
        [this]() { texture_registrar_->MarkTextureFrameAvailable(texture_id_); });
    }
    if (texture_bridge_) {
      // SetOutputSize 先固定 Flutter 共享纹理的物理目标尺寸，再经此反馈更新
      // WebView2/WGC 源 surface。两者各自保存尺寸，onSurfaceSizeChanged 只负责让
      // WGC pool 跟随源尺寸，不会反写 output size，避免尺寸反馈环。
      texture_bridge_->SetOnSurfaceSizeChanged(
        [this](Size size, float capture_scale_factor,
          float device_scale_factor)
        {
          if (view && size.width > 0 && size.height > 0 &&
            capture_scale_factor > 0.0f && device_scale_factor > 0.0f) {
            view->setSurfaceSize(size.width, size.height,
              capture_scale_factor, device_scale_factor);
          }
        });
    }

    const auto method_channel_name = "com.pichillilorenzo/custom_platform_view_" + std::to_string(texture_id_);
    method_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        messenger, method_channel_name,
        &flutter::StandardMethodCodec::GetInstance());
    method_channel_->SetMethodCallHandler([this](const auto& call, auto result)
      {
        HandleMethodCall(call, std::move(result));
      });

    const auto event_channel_name = "com.pichillilorenzo/custom_platform_view_" + std::to_string(texture_id_) + "_events";
    event_channel_ =
      std::make_unique<flutter::EventChannel<flutter::EncodableValue>>(
        messenger, event_channel_name,
        &flutter::StandardMethodCodec::GetInstance());

    auto handler = std::make_unique<
      flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
        [this](const flutter::EncodableValue* arguments,
          std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&&
          events)
        {
          event_sink_ = std::move(events);
          RegisterEventHandlers();
          return nullptr;
        },
        [this](const flutter::EncodableValue* arguments)
        {
          return nullptr;
        });

    event_channel_->SetStreamHandler(std::move(handler));
  }

  void CustomPlatformView::UnregisterMethodCallHandler() const
  {
    if (method_channel_) {
      method_channel_->SetMethodCallHandler(nullptr);
      if (view && view->channelDelegate) {
        view->channelDelegate->UnregisterMethodCallHandler();
      }
    }
  }

  CustomPlatformView::~CustomPlatformView()
  {
    debugLog("dealloc CustomPlatformView");
    WgcLog::Write("cpv-dtor-enter", nullptr,
      CpvDetail(texture_id_, texture_bridge_.get()));
    event_sink_ = nullptr;
    // BUG-163/TODO-061：teardown 第一步同步切断「WGC 生产者 -> Flutter texture
    // registrar 消费者」这条边。frame_available_ 捕获 texture_registrar_ 裸指针 +
    // texture_id_；若不切断，优雅引擎拆除（FlutterDesktopViewControllerDestroy）或
    // 中途弹窗销毁期，一个迟到的 WGC 帧仍会 MarkTextureFrameAvailable() 打进正在被
    // 引擎拆除的 registrar，命中 flutter_windows.dll c0000005（2026-06-11 退出 dump
    // 实证）。这是第七修「不显式 Close 帧池、靠在途 deferral 强引用收尾」唯一漏掉的
    // 消费者侧缺口：WGC 侧的 null-delegate 已根除，但消费者边从未断开。置空回调后，
    // 平台线程上报（DeliverFrameLocked，BUG-4114）里的 frame_available_ 守卫直接
    // 短路，取帧线程任何迟到的投递都不再触碰 registrar。先切断、再 Stop（WGC 销毁序见 texture_bridge.cc）、最后
    // 注销 texture——三步单调缩小 teardown 竞态窗口。
    if (texture_endpoint_) {
#ifdef HAVE_FLUTTER_D3D_TEXTURE
      // 先摘桥（见 TextureEndpoint）：此后栅格线程的纹理回调只回 nullptr，桥可以在
      // 本析构里照常释放。
      const std::lock_guard<std::mutex> lock(texture_endpoint_->mutex);
      texture_endpoint_->bridge = nullptr;
#endif
    }
    if (texture_bridge_) {
      texture_bridge_->SetOnFrameAvailable(nullptr);
      WgcLog::Write("stop-start", nullptr,
        CpvDetail(texture_id_, texture_bridge_.get()));
      texture_bridge_->Stop();
      WgcLog::Write("stop-done", nullptr,
        CpvDetail(texture_id_, texture_bridge_.get()));
    }
    WgcLog::Write("unregister-start", nullptr,
      CpvDetail(texture_id_, texture_bridge_.get()));
    // 引擎侧的 ExternalTexture 在栅格线程上摘掉之后才调这个回调：flutter_texture_
    // （引擎回调的 user_data）与落点活到那一刻。回调本身也在栅格线程——插件设备的
    // 立即上下文正是在那里被各个桥拷帧时使用，在这里 Flush 不与它们并发。
    //
    // Flush：D3D11 延迟销毁——Release 掉的资源要等立即上下文下一次 Flush 才真正归还
    // （ID3D11DeviceContext::Flush 文档）。本实例的共享目标纹理、RTV 与 WGC 帧池缓冲
    // 都分配在插件自己的设备上，Stop() 已全部 Release；不 Flush 的话它们只能等别的
    // WebView 恰好来一帧（CopyIntoSurface 末尾的 Flush）才释放，界面静止时一直占着。
    std::shared_ptr<flutter::TextureVariant> retired_texture(
      std::move(flutter_texture_));
    texture_registrar_->UnregisterTexture(texture_id_,
      [retired_texture, endpoint = texture_endpoint_,
        device_context = d3d_device_context_]() mutable
      {
        retired_texture.reset();
        endpoint.reset();
        if (device_context) {
          device_context->Flush();
        }
      });
    WgcLog::Write("unregister-done", nullptr,
      CpvDetail(texture_id_, texture_bridge_.get()));
    WgcLog::Write("cpv-dtor-exit", nullptr,
      CpvDetail(texture_id_, texture_bridge_.get()));
  }

  void CustomPlatformView::RegisterEventHandlers()
  {
    if (!view) {
      return;
    }

    view->onSurfaceSizeChanged([this](size_t width, size_t height)
      {
        WgcLog::Write("surface-size-changed", nullptr,
          SurfaceSizeDetail(width, height, texture_id_, texture_bridge_.get()));
        if (texture_bridge_) {
          texture_bridge_->NotifySurfaceSizeChanged(width, height);
        }
      });

    view->onCursorChanged([this](const HCURSOR cursor)
      {
        const auto& name = GetCursorName(cursor);
        const auto event = flutter::EncodableValue(
          flutter::EncodableMap { {
              flutter::EncodableValue(kEventType),
                flutter::EncodableValue("cursorChanged")
            },
          { flutter::EncodableValue(kEventValue), name }});
        EmitEvent(event);
      });
  }

  void CustomPlatformView::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    const auto& method_name = method_call.method_name();

    // setCursorPos: [double x, double y, int modifiers]
    if (method_name.compare(kMethodSetCursorPos) == 0) {
      const auto point = GetPointAndModifiersFromArgs(method_call.arguments());
      if (point && view) {
        const auto [x, y, modifiers] = point.value();
        view->setCursorPos(x, y, modifiers);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setPointerUpdate:
    // [int pointer, int event, double x, double y, double size, double pressure]
    if (method_name.compare(kMethodSetPointerUpdate) == 0) {
      const flutter::EncodableList* list =
        std::get_if<flutter::EncodableList>(method_call.arguments());
      if (!list || list->size() != 6) {
        return result->Error(kErrorInvalidArgs);
      }

      const auto pointer = std::get_if<int32_t>(&(*list)[0]);
      const auto event = std::get_if<int32_t>(&(*list)[1]);
      const auto x = std::get_if<double>(&(*list)[2]);
      const auto y = std::get_if<double>(&(*list)[3]);
      const auto size = std::get_if<double>(&(*list)[4]);
      const auto pressure = std::get_if<double>(&(*list)[5]);

      if (pointer && event && x && y && size && pressure && view) {
        view->setPointerUpdate(*pointer,
          static_cast<flutter_inappwebview_plugin::InAppWebViewPointerEventKind>(*event),
          *x, *y, *size, *pressure);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setScrollDelta: [double dx, double dy, int modifiers]
    if (method_name.compare(kMethodSetScrollDelta) == 0) {
      const auto delta = GetPointAndModifiersFromArgs(method_call.arguments());
      if (delta && view) {
        const auto [dx, dy, modifiers] = delta.value();
        view->setScrollDelta(dx, dy, modifiers);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setPinchDelta: double（触控板捏合 → Ctrl+滚轮，BUG-2758）
    if (method_name.compare(kMethodSetPinchDelta) == 0) {
      const auto delta = std::get_if<double>(method_call.arguments());
      if (delta && view) {
        view->setPinchDelta(*delta);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setPointerButton: {"button": int, "isDown": bool, "modifiers": int}
    if (method_name.compare(kMethodSetPointerButton) == 0) {
      const auto& map = std::get<flutter::EncodableMap>(*method_call.arguments());

      const auto button = map.find(flutter::EncodableValue("button"));
      const auto isDown = map.find(flutter::EncodableValue("isDown"));
      const auto modifiers = map.find(flutter::EncodableValue("modifiers"));
      if (button != map.end() && isDown != map.end() && modifiers != map.end()) {
        const auto buttonValue = std::get_if<int32_t>(&button->second);
        const auto isDownValue = std::get_if<bool>(&isDown->second);
        const auto modifiersValue = std::get_if<int32_t>(&modifiers->second);
        if (buttonValue && isDownValue && modifiersValue && view) {
          view->setPointerButtonState(
            static_cast<flutter_inappwebview_plugin::InAppWebViewPointerButton>(*buttonValue), *isDownValue,
            KeyboardModifiersFromMask(*modifiersValue));
          return result->Success();
        }
      }
      return result->Error(kErrorInvalidArgs);
    }

    // setSize: [double width, double height, double scale_factor]
    if (method_name.compare(kMethodSetSize) == 0) {
      auto size = GetSetSizeArgs(method_call.arguments());
      if (size && view) {
        const auto [width, height, scale_factor, capacity_width,
          capacity_height] = size.value();

        if (!std::isfinite(width) || !std::isfinite(height) ||
          !std::isfinite(scale_factor) || width < 0.0 || height < 0.0 ||
          scale_factor <= 0.0 || !std::isfinite(capacity_width) ||
          !std::isfinite(capacity_height) || capacity_width < 0.0 ||
          capacity_height < 0.0 ||
          capacity_width > (std::numeric_limits<uint32_t>::max)() ||
          capacity_height > (std::numeric_limits<uint32_t>::max)()) {
          return result->Error(kErrorInvalidArgs);
        }

        // Flutter 布局可能短暂上报 0x0；保留上一张有效 surface，且不要启动一个
        // 无法创建帧池/目标纹理的捕获链。
        if (width == 0.0 || height == 0.0) {
          return result->Success();
        }

        const auto logical_width = static_cast<size_t>(width);
        const auto logical_height = static_cast<size_t>(height);
        const double physical_width = logical_width * scale_factor;
        const double physical_height = logical_height * scale_factor;
        if (logical_width == 0 || logical_height == 0 ||
          physical_width < 1.0 || physical_height < 1.0 ||
          physical_width > (std::numeric_limits<uint32_t>::max)() ||
          physical_height > (std::numeric_limits<uint32_t>::max)()) {
          return result->Error(kErrorInvalidArgs);
        }

        WgcLog::Write("set-size", nullptr,
          SetSizeDetail(width, height, scale_factor, texture_id_,
            texture_bridge_.get()));
        if (texture_bridge_) {
          texture_bridge_->SetOutputSize(logical_width, logical_height,
            static_cast<float>(scale_factor),
            { static_cast<size_t>(capacity_width),
              static_cast<size_t>(capacity_height) });
          texture_bridge_->Start();
        }
        else {
          view->setSurfaceSize(logical_width, logical_height,
            static_cast<float>(scale_factor), static_cast<float>(scale_factor));
        }
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }
    else if (method_name.compare(kMethodSetPosition) == 0) {
      auto position = GetPointAndScaleFactorFromArgs(method_call.arguments());
      if (position && view) {
        const auto [x, y, scale_factor] = position.value();
        if (!std::isfinite(x) || !std::isfinite(y) ||
          !std::isfinite(scale_factor) || scale_factor <= 0.0) {
          return result->Error(kErrorInvalidArgs);
        }

        view->setPosition(x, y, static_cast<float>(scale_factor));

        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }
    // setShaders: [String glslText, ...]（计划 P2；窗口宿主 / 无 GPU 桥 → false）
    else if (method_name.compare(kMethodSetShaders) == 0) {
      const flutter::EncodableList* list =
        std::get_if<flutter::EncodableList>(method_call.arguments());
      if (!list) {
        return result->Error(kErrorInvalidArgs);
      }
      std::vector<std::string> texts;
      for (const auto& item : *list) {
        if (const auto s = std::get_if<std::string>(&item)) {
          texts.push_back(*s);
        }
      }
      const bool ok = texture_bridge_ ? texture_bridge_->SetShaders(texts) : false;
      return result->Success(flutter::EncodableValue(ok));
    }
    else if (method_name.compare(kMethodSetWindowedInputEnabled) == 0) {
      if (const auto value = std::get_if<bool>(method_call.arguments())) {
        const bool ok = view ? view->setWindowedInputEnabled(*value) : false;
        return result->Success(flutter::EncodableValue(ok));
      }
    }
    else if (method_name.compare(kMethodSetWindowedInputExclusions) == 0) {
      // [[left, top, right, bottom, radius], ...]（逻辑 px，相对 WebView 左上角）。
      if (const auto list = std::get_if<flutter::EncodableList>(method_call.arguments())) {
        std::vector<std::array<double, 5>> exclusions;
        for (const auto& item : *list) {
          const auto values = std::get_if<flutter::EncodableList>(&item);
          if (!values || values->size() != 5) {
            continue;
          }
          std::array<double, 5> e{};
          bool valid = true;
          for (size_t i = 0; i < 5; i++) {
            const auto d = std::get_if<double>(&(*values)[i]);
            if (!d) {
              valid = false;
              break;
            }
            e[i] = *d;
          }
          if (valid) {
            exclusions.push_back(e);
          }
        }
        const bool ok = view ? view->setWindowedInputExclusions(exclusions) : false;
        return result->Success(flutter::EncodableValue(ok));
      }
    }
    // getCaptureStats（BUG-5893，只读）：{frames, width, height, samples: [[b,g,r,a] x5]}；
    // 窗口宿主档没有截取链路 → null。
    else if (method_name.compare(kMethodGetCaptureStats) == 0) {
      if (!texture_bridge_) {
        return result->Success();
      }
      const auto stats = texture_bridge_->GetCaptureStats();
      flutter::EncodableList samples;
      for (const auto& sample : stats.samples) {
        samples.push_back(flutter::EncodableValue(flutter::EncodableList{
          flutter::EncodableValue(static_cast<int32_t>(sample[0])),
          flutter::EncodableValue(static_cast<int32_t>(sample[1])),
          flutter::EncodableValue(static_cast<int32_t>(sample[2])),
          flutter::EncodableValue(static_cast<int32_t>(sample[3])) }));
      }
      return result->Success(flutter::EncodableValue(flutter::EncodableMap{
        { flutter::EncodableValue("frames"),
          flutter::EncodableValue(static_cast<int64_t>(stats.frames)) },
        { flutter::EncodableValue("width"),
          flutter::EncodableValue(static_cast<int64_t>(stats.width)) },
        { flutter::EncodableValue("height"),
          flutter::EncodableValue(static_cast<int64_t>(stats.height)) },
        { flutter::EncodableValue("samples"), flutter::EncodableValue(samples) },
      }));
    }
    else if (method_name.compare(kMethodSetFpsLimit) == 0) {
      if (const auto value = std::get_if<int32_t>(method_call.arguments())) {
        if (texture_bridge_) {
          texture_bridge_->SetFpsLimit(*value == 0 ? std::nullopt
            : std::make_optional(*value));
        }
        return result->Success();
      }
    }

    result->NotImplemented();
  }
}
