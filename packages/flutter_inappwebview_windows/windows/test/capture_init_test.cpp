// Release-mode fault injection. From a VS x64 developer prompt in windows/:
// cl /std:c++17 /EHsc /utf-8 /DNDEBUG /DNOMINMAX /I. custom_platform_view/texture_bridge.cc test/capture_init_test.cpp windowsapp.lib runtimeobject.lib user32.lib
// Link the real bridge against a failing graphics context. No GPU or desktop required.
#include "custom_platform_view/texture_bridge.h"
#include <cstdio>

namespace flutter_inappwebview_plugin {
namespace capture = ABI::Windows::Graphics::Capture;
namespace graphics = ABI::Windows::Graphics;
using Item = capture::IGraphicsCaptureItem;
using Pool = capture::IDirect3D11CaptureFramePool;

static bool missing_item = false;
static bool retained = false;
static int pool_attempts = 0;
static int subscriptions = 0;

class TestItem final : public Microsoft::WRL::RuntimeClass<
  Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::WinRt>, Item> {
  InspectableClass(L"TestItem", BaseTrust);
public:
  HRESULT STDMETHODCALLTYPE get_DisplayName(HSTRING*) override { return E_NOTIMPL; }
  HRESULT STDMETHODCALLTYPE get_Size(graphics::SizeInt32* size) override {
    *size = {320, 240};
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE add_Closed(WgcCaptureItemClosedHandler*,
    EventRegistrationToken* token) override {
    ++subscriptions;
    token->value = 1;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE remove_Closed(EventRegistrationToken) override {
    --subscriptions;
    return S_OK;
  }
};

GraphicsContext::GraphicsContext(rx::RoHelper*) {}
winrt::com_ptr<Item> GraphicsContext::CreateGraphicsCaptureItemFromVisual(
  ABI::Windows::UI::Composition::IVisual*) const {
  winrt::com_ptr<Item> item;
  if (!missing_item) item.attach(Microsoft::WRL::Make<TestItem>().Detach());
  return item;
}
winrt::com_ptr<ABI::Windows::System::IDispatcherQueue>
GraphicsContext::GetDispatcherQueueForCurrentThread() const { return nullptr; }
winrt::com_ptr<Pool> GraphicsContext::CreateFreeThreadedCaptureFramePool(
  graphics::DirectX::Direct3D11::IDirect3DDevice*,
  graphics::DirectX::DirectXPixelFormat, INT32, graphics::SizeInt32) const {
  ++pool_attempts;
  return nullptr;
}
void WgcLog::Write(const char* event, const void*, const std::string&) {
  if (std::string(event) == "active-retain") retained = true;
}
class TestBridge : public TextureBridge {
public:
  using TextureBridge::TextureBridge;
  bool inactive() const { return !is_running_ && !frame_pool_lifetime_; }
};
} // namespace flutter_inappwebview_plugin

int main() {
  using namespace flutter_inappwebview_plugin;
  GraphicsContext context(nullptr);
  for (bool absent : {false, true}) {
    missing_item = absent;
    TestBridge bridge(&context, nullptr);
    if (bridge.Start() || !bridge.inactive() || retained) return 1;
    bridge.Stop();
    if (bridge.Start() || !bridge.inactive() || retained) return 2;
  }
  if (pool_attempts != 2 || subscriptions != 0) return 3;
  std::puts("capture_init_test: failed pool and missing item stay inactive");
  return 0;
}
