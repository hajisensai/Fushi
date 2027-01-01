#pragma once

#include <D3d11.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.System.h>

inline HRESULT CreateD3DDevice(D3D_DRIVER_TYPE const type, UINT const flags,
                               winrt::com_ptr<ID3D11Device>& device) {
  WINRT_ASSERT(!device);

  return D3D11CreateDevice(nullptr, type, nullptr, flags, nullptr, 0,
                           D3D11_SDK_VERSION, device.put(), nullptr, nullptr);
}

// BUG-7076：网页视图只用这个设备做取帧拷贝，不用视频 API。带 VIDEO_SUPPORT 建不成
// 就不带再建一次，硬件设备建不成（不论什么错误码）就用 WARP 软件设备；以前只在
// DXGI_ERROR_UNSUPPORTED 时换 WARP，而且仍带 VIDEO_SUPPORT，别的错误码或不支持视频
// 的驱动都会让整个进程建不出网页视图。全部失败时 |report| 收到每一步的错误码。
template <typename Report>
winrt::com_ptr<ID3D11Device> CreateD3DDevice(Report&& report) {
  struct Attempt {
    D3D_DRIVER_TYPE type;
    UINT flags;
    const char* name;
  };
  constexpr UINT kBase = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
  const Attempt attempts[] = {
      {D3D_DRIVER_TYPE_HARDWARE, kBase | D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
       "hardware+video"},
      {D3D_DRIVER_TYPE_HARDWARE, kBase, "hardware"},
      {D3D_DRIVER_TYPE_WARP, kBase, "warp"},
  };
  for (const Attempt& attempt : attempts) {
    winrt::com_ptr<ID3D11Device> device;
    const HRESULT hr = CreateD3DDevice(attempt.type, attempt.flags, device);
    if (SUCCEEDED(hr) && device) return device;
    report(attempt.name, hr);
  }
  return nullptr;
}
