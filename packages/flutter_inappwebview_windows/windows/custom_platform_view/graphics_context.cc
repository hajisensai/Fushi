#include "graphics_context.h"

#include <d3d11_4.h>
#include <cstdio>

#include "../utils/wgc_log.h"

#include "util/d3dutil.h"
#include "util/direct3d11.interop.h"

namespace flutter_inappwebview_plugin
{
  namespace {
    template <typename Factory>
    winrt::com_ptr<Factory> CaptureFactory(rx::RoHelper* helper, PCWSTR name)
    {
      HSTRING class_name;
      HSTRING_HEADER header;
      winrt::com_ptr<Factory> factory;
      HRESULT hr = helper->GetStringReference(name, &class_name, &header);
      if (SUCCEEDED(hr)) {
        hr = helper->GetActivationFactory(class_name, __uuidof(Factory),
          factory.put_void());
      }
      if (FAILED(hr) || !factory) {
        char detail[64];
        std::snprintf(detail, sizeof(detail), "hr=0x%08lX", static_cast<unsigned long>(hr));
        WgcLog::Write("capture-factory-fail", nullptr, detail);
        return nullptr;
      }
      return factory;
    }
  }

  GraphicsContext::GraphicsContext(rx::RoHelper* rohelper) : rohelper_(rohelper)
  {
    device_ = CreateD3DDevice([](const char* attempt, HRESULT hr) {
      char detail[96];
      std::snprintf(detail, sizeof(detail), "attempt=%s hr=0x%08lX", attempt,
        static_cast<unsigned long>(hr));
      WgcLog::Write("d3d-device-fail", nullptr, detail);
    });
    if (!device_) {
      return;
    }

    device_->GetImmediateContext(device_context_.put());
    // BUG-4114：WGC 取帧线程（每个帧池一条）与 Flutter 栅格线程都在这个立即上下文
    // 上提交拷贝。打开 D3D11 的多线程保护，让每次调用在设备内部串行化；取帧线程只
    // 发不依赖管线状态的 CopySubresourceRegion / Flush，不会和栅格线程的着色器管线
    // 状态互相踩。
    if (auto multithread = device_context_.try_as<ID3D11Multithread>()) {
      multithread->SetMultithreadProtected(TRUE);
    }
    const HRESULT interop_hr = CreateDirect3D11DeviceFromDXGIDevice(
      device_.try_as<IDXGIDevice>().get(),
      (IInspectable**)device_winrt_.put());
    if (FAILED(interop_hr)) {
      char detail[32];
      std::snprintf(detail, sizeof(detail), "hr=0x%08lX",
        static_cast<unsigned long>(interop_hr));
      WgcLog::Write("d3d-interop-fail", nullptr, detail);
      return;
    }

    valid_ = true;
  }

  winrt::com_ptr<ABI::Windows::UI::Composition::ICompositor>
    GraphicsContext::CreateCompositor()
  {
    HSTRING className;
    HSTRING_HEADER classNameHeader;

    if (FAILED(rohelper_->GetStringReference(
      RuntimeClass_Windows_UI_Composition_Compositor, &className,
      &classNameHeader))) {
      return nullptr;
    }

    winrt::com_ptr<IActivationFactory> af;
    if (FAILED(rohelper_->GetActivationFactory(
      className, __uuidof(IActivationFactory), af.put_void()))) {
      return nullptr;
    }

    winrt::com_ptr<ABI::Windows::UI::Composition::ICompositor> compositor;
    if (FAILED(af->ActivateInstance(
      reinterpret_cast<IInspectable**>(compositor.put())))) {
      return nullptr;
    }

    return compositor;
  }

  winrt::com_ptr<ABI::Windows::Graphics::Capture::IGraphicsCaptureItem>
    GraphicsContext::CreateGraphicsCaptureItemFromVisual(
      ABI::Windows::UI::Composition::IVisual* visual) const
  {
    const auto capture_item_statics = CaptureFactory<
      ABI::Windows::Graphics::Capture::IGraphicsCaptureItemStatics>(
        rohelper_, RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureItem);
    if (!capture_item_statics) return nullptr;

    winrt::com_ptr<ABI::Windows::Graphics::Capture::IGraphicsCaptureItem>
      capture_item;
    if (FAILED(
      capture_item_statics->CreateFromVisual(visual, capture_item.put()))) {
      return nullptr;
    }

    return capture_item;
  }

  winrt::com_ptr<ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePool>
    GraphicsContext::CreateCaptureFramePool(
      ABI::Windows::Graphics::DirectX::Direct3D11::IDirect3DDevice* device,
      ABI::Windows::Graphics::DirectX::DirectXPixelFormat pixelFormat,
      INT32 numberOfBuffers, ABI::Windows::Graphics::SizeInt32 size) const
  {
    const auto capture_frame_pool_statics = CaptureFactory<
      ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePoolStatics>(
        rohelper_, RuntimeClass_Windows_Graphics_Capture_Direct3D11CaptureFramePool);
    if (!capture_frame_pool_statics) return nullptr;

    winrt::com_ptr<ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePool>
      capture_frame_pool;

    if (FAILED(capture_frame_pool_statics->Create(device, pixelFormat,
      numberOfBuffers, size,
      capture_frame_pool.put()))) {
      return nullptr;
    }

    return capture_frame_pool;
  }

  winrt::com_ptr<ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePool>
    GraphicsContext::CreateFreeThreadedCaptureFramePool(
      ABI::Windows::Graphics::DirectX::Direct3D11::IDirect3DDevice* device,
      ABI::Windows::Graphics::DirectX::DirectXPixelFormat pixelFormat,
      INT32 numberOfBuffers, ABI::Windows::Graphics::SizeInt32 size) const
  {
    const auto capture_frame_pool_statics = CaptureFactory<
      ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePoolStatics2>(
        rohelper_, RuntimeClass_Windows_Graphics_Capture_Direct3D11CaptureFramePool);
    if (!capture_frame_pool_statics) return nullptr;

    winrt::com_ptr<ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePool>
      capture_frame_pool;

    const HRESULT hr = capture_frame_pool_statics->CreateFreeThreaded(
      device, pixelFormat, numberOfBuffers, size, capture_frame_pool.put());
    if (FAILED(hr) || !capture_frame_pool) {
      char detail[96];
      std::snprintf(detail, sizeof(detail), "hr=0x%08lX size=%dx%d",
        static_cast<unsigned long>(hr), size.Width, size.Height);
      WgcLog::Write("create-free-threaded-fail", nullptr, detail);
      return nullptr;
    }

    return capture_frame_pool;
  }

  winrt::com_ptr<ABI::Windows::System::IDispatcherQueue>
    GraphicsContext::GetDispatcherQueueForCurrentThread() const
  {
    HSTRING className;
    HSTRING_HEADER classNameHeader;

    if (FAILED(rohelper_->GetStringReference(
      RuntimeClass_Windows_System_DispatcherQueue, &className,
      &classNameHeader))) {
      return nullptr;
    }

    winrt::com_ptr<ABI::Windows::System::IDispatcherQueueStatics>
      dispatcher_queue_statics;
    if (FAILED(rohelper_->GetActivationFactory(
      className,
      __uuidof(ABI::Windows::System::IDispatcherQueueStatics),
      dispatcher_queue_statics.put_void()))) {
      return nullptr;
    }

    winrt::com_ptr<ABI::Windows::System::IDispatcherQueue> dispatcher_queue;
    if (FAILED(dispatcher_queue_statics->GetForCurrentThread(
      dispatcher_queue.put()))) {
      return nullptr;
    }

    return dispatcher_queue;
  }
}