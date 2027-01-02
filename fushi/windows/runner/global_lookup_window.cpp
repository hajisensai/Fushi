#include "global_lookup_window.h"

#include <bcrypt.h>  // Fushi bridge lock: BCryptGenRandom token
#include <dwmapi.h>
#include <shlwapi.h>
#include <wincodec.h>  // WIC：CapturePreview 压缩流 → BGRA8 直通 alpha 位图
#include <windowsx.h>  // GET_X_LPARAM / GET_KEYSTATE_WPARAM（composition 鼠标转发）

#include "gal_direct_card_geometry.h"
#include "game_client_extent.h"
#include "low_level_mouse_hook.h"
#include "native_glog.h"
#include "resource.h"
#include "window_activation_policy.h"

// v14 游戏内查词的输入 kind 取值真相源。只为下面那组 static_assert 而 include：
// InjectLookupInput 的 [kind] 是跨进程契约的一部分，在这里手抄 0..4 就又造一个漂移源。
#include "../../../native/galgame_hook/include/voice_hook_ipc.h"

#include <algorithm>
#include <cmath>
#include <charconv>
#include <fstream>
#include <memory>
#include <sstream>

#pragma comment(lib, "Shlwapi.lib")

// 防截屏 — SetWindowDisplayAffinity 的 WDA_EXCLUDEFROMCAPTURE 需 Win10 2004+ SDK。
// 老 SDK 头文件里没有这些常量时兜底定义（运行时 Win10<2004 会让 API 返回失败，
// ApplyBlockCapture 再回退 WDA_MONITOR）。SetWindowDisplayAffinity 本体在 user32，
// windows.h 已声明。
#ifndef WDA_NONE
#define WDA_NONE 0x00000000
#endif
#ifndef WDA_MONITOR
#define WDA_MONITOR 0x00000001
#endif
#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

using Microsoft::WRL::Callback;
using Microsoft::WRL::Make;

namespace {

constexpr wchar_t kClassName[] = L"FushiGlobalLookupWindow";

// 进程客户区查询已收成唯一原语（game_client_extent.h）：reader 在发 hit 时也要
// 量同一个东西，两份实现必然漂。
using fushi::game_client_extent::FindProcessClientWindow;

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) {
    return std::wstring();
  }
  int size = MultiByteToWideChar(CP_UTF8, 0, value.data(),
                                 static_cast<int>(value.size()), nullptr, 0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring result(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), size);
  return result;
}

std::string WideToUtf8(const std::wstring& value) {
  if (value.empty()) {
    return std::string();
  }
  int size = WideCharToMultiByte(CP_UTF8, 0, value.data(),
                                 static_cast<int>(value.size()), nullptr, 0,
                                 nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::string result(size, '\0');
  WideCharToMultiByte(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), size,
                      nullptr, nullptr);
  return result;
}

bool IsJsonWhitespace(char value) {
  return value == ' ' || value == '\t' || value == '\r' || value == '\n';
}

size_t SkipJsonWhitespace(const std::string& json, size_t cursor) {
  while (cursor < json.size() && IsJsonWhitespace(json[cursor])) {
    ++cursor;
  }
  return cursor;
}

bool SkipJsonString(const std::string& json, size_t* cursor) {
  if (cursor == nullptr || *cursor >= json.size() || json[*cursor] != '"') {
    return false;
  }
  size_t current = *cursor + 1;
  while (current < json.size()) {
    const char value = json[current++];
    if (value == '"') {
      *cursor = current;
      return true;
    }
    if (value == '\\') {
      if (current >= json.size()) {
        return false;
      }
      const char escaped = json[current++];
      if (escaped == 'u') {
        if (json.size() - current < 4) {
          return false;
        }
        current += 4;
      }
    }
  }
  return false;
}

bool ParseJsonString(const std::string& json, size_t* cursor,
                     std::string* result) {
  if (cursor == nullptr || result == nullptr || *cursor >= json.size() ||
      json[*cursor] != '"') {
    return false;
  }
  result->clear();
  size_t current = *cursor + 1;
  while (current < json.size()) {
    const char value = json[current++];
    if (value == '"') {
      *cursor = current;
      return true;
    }
    if (value != '\\') {
      result->push_back(value);
      continue;
    }
    if (current >= json.size()) {
      return false;
    }
    const char escaped = json[current++];
    switch (escaped) {
      case '"':
      case '\\':
      case '/':
        result->push_back(escaped);
        break;
      case 'b':
        result->push_back('\b');
        break;
      case 'f':
        result->push_back('\f');
        break;
      case 'n':
        result->push_back('\n');
        break;
      case 'r':
        result->push_back('\r');
        break;
      case 't':
        result->push_back('\t');
        break;
      default:
        // Route keys and source values are ASCII literals emitted by our host.
        // Treat any other escape as malformed instead of guessing its value.
        return false;
    }
  }
  return false;
}

bool SkipJsonValue(const std::string& json, size_t* cursor) {
  if (cursor == nullptr) {
    return false;
  }
  size_t current = SkipJsonWhitespace(json, *cursor);
  if (current >= json.size()) {
    return false;
  }
  if (json[current] == '"') {
    if (!SkipJsonString(json, &current)) {
      return false;
    }
    *cursor = current;
    return true;
  }
  if (json[current] == '{' || json[current] == '[') {
    std::vector<char> closings;
    while (current < json.size()) {
      if (json[current] == '"') {
        if (!SkipJsonString(json, &current)) {
          return false;
        }
        continue;
      }
      if (json[current] == '{') {
        closings.push_back('}');
      } else if (json[current] == '[') {
        closings.push_back(']');
      } else if (json[current] == '}' || json[current] == ']') {
        if (closings.empty() || closings.back() != json[current]) {
          return false;
        }
        closings.pop_back();
        if (closings.empty()) {
          *cursor = current + 1;
          return true;
        }
      }
      ++current;
    }
    return false;
  }
  while (current < json.size() && json[current] != ',' &&
         json[current] != '}') {
    ++current;
  }
  *cursor = current;
  return true;
}

bool FindTopLevelJsonValue(const std::string& json, const char* field,
                           size_t* value_cursor) {
  if (field == nullptr || value_cursor == nullptr) {
    return false;
  }
  size_t current = SkipJsonWhitespace(json, 0);
  if (current >= json.size() || json[current] != '{') {
    return false;
  }
  ++current;
  while (current < json.size()) {
    current = SkipJsonWhitespace(json, current);
    if (current < json.size() && json[current] == ',') {
      current = SkipJsonWhitespace(json, current + 1);
    }
    if (current >= json.size() || json[current] == '}') {
      return false;
    }
    std::string key;
    if (!ParseJsonString(json, &current, &key)) {
      return false;
    }
    current = SkipJsonWhitespace(json, current);
    if (current >= json.size() || json[current] != ':') {
      return false;
    }
    current = SkipJsonWhitespace(json, current + 1);
    if (key == field) {
      *value_cursor = current;
      return true;
    }
    if (!SkipJsonValue(json, &current)) {
      return false;
    }
  }
  return false;
}

bool ReadTopLevelJsonString(const std::string& json, const char* field,
                            std::string* value) {
  size_t cursor = 0;
  return FindTopLevelJsonValue(json, field, &cursor) &&
         ParseJsonString(json, &cursor, value);
}

bool ReadTopLevelJsonInt64(const std::string& json, const char* field,
                           int64_t* value) {
  if (value == nullptr) {
    return false;
  }
  size_t cursor = 0;
  if (!FindTopLevelJsonValue(json, field, &cursor)) {
    return false;
  }
  const char* begin = json.data() + cursor;
  const char* end = json.data() + json.size();
  int64_t parsed = 0;
  const auto converted = std::from_chars(begin, end, parsed);
  if (converted.ec != std::errc() || converted.ptr == begin) {
    return false;
  }
  const size_t next = SkipJsonWhitespace(
      json, static_cast<size_t>(converted.ptr - json.data()));
  if (next < json.size() && json[next] != ',' && json[next] != '}') {
    return false;
  }
  *value = parsed;
  return true;
}

bool ReadTopLevelJsonArrayInt64(const std::string& json, const char* field,
                                size_t index, int64_t* value) {
  if (value == nullptr) {
    return false;
  }
  size_t cursor = 0;
  if (!FindTopLevelJsonValue(json, field, &cursor) || cursor >= json.size() ||
      json[cursor] != '[') {
    return false;
  }
  ++cursor;
  for (size_t current_index = 0; current_index <= index; ++current_index) {
    cursor = SkipJsonWhitespace(json, cursor);
    if (current_index > 0) {
      if (cursor >= json.size() || json[cursor] != ',') {
        return false;
      }
      cursor = SkipJsonWhitespace(json, cursor + 1);
    }
    const char* begin = json.data() + cursor;
    const char* end = json.data() + json.size();
    int64_t parsed = 0;
    const auto converted = std::from_chars(begin, end, parsed);
    if (converted.ec != std::errc() || converted.ptr == begin) {
      return false;
    }
    const size_t next = SkipJsonWhitespace(
        json, static_cast<size_t>(converted.ptr - json.data()));
    if (next >= json.size() ||
        (json[next] != ',' && json[next] != ']')) {
      return false;
    }
    if (current_index == index) {
      *value = parsed;
      return true;
    }
    cursor = next;
  }
  return false;
}

bool ScriptResultIsTrue(HRESULT error_code, LPCWSTR result_json) {
  return SUCCEEDED(error_code) && result_json != nullptr &&
         std::wstring(result_json) == L"true";
}

// 大结果词条的取回地址（Dart `GlobalLookupEntriesStore.urlPrefix`，两处字面量由
// fushi/test/lookup/global_lookup_entries_fetch_test.dart 钉成一致）。卡片 iframe 的
// 文档在 https://hibiki.popup，这是跨源 fetch：响应必须带
// Access-Control-Allow-Origin，且一次性字节不进 HTTP 缓存。
constexpr char kGlobalLookupEntriesUrlPrefix[] =
    "https://fushi.local/popup-entries/glookup/";

bool IsGlobalLookupEntriesUrl(const std::string& url) {
  return url.rfind(kGlobalLookupEntriesUrlPrefix, 0) == 0;
}

// Response headers for an intercepted resource. The Content-Type is whatever
// Dart sent with the bytes (review-overlay-mime-single-source); this side only
// adds the transport policy of the entries url (cross-origin fetch from the
// card iframe, one-shot bytes never cached).
std::wstring MediaResponseHeaders(const std::string& url,
                                  const std::string& content_type) {
  std::wstring headers = L"Content-Type: " + Utf8ToWide(content_type);
  if (IsGlobalLookupEntriesUrl(url)) {
    headers += L"\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store";
  }
  return headers;
}

}  // namespace

// TODO-1153 -- native diagnostic logger for the overlay bring-up. The runner is
// a WIN32 GUI exe with no console, so a failed WebView2 environment/controller
// create otherwise vanishes. Appends timestamped lines to the SAME file the Dart
// side uses (glog -> <systemTemp>/hibiki_glookup.log) so both halves of the
// trigger correlate in one log. Best-effort: never throws, never blocks.
void NativeGlog(const std::string& message) {
  wchar_t temp_dir[MAX_PATH];
  DWORD n = GetTempPathW(MAX_PATH, temp_dir);
  if (n == 0 || n >= MAX_PATH) {
    return;
  }
  std::wstring path(temp_dir, n);
  path += L"hibiki_glookup.log";
  std::ofstream out(path, std::ios::app | std::ios::binary);
  if (!out) {
    return;
  }
  SYSTEMTIME st;
  GetLocalTime(&st);
  char stamp[32];
  _snprintf_s(stamp, sizeof(stamp), _TRUNCATE, "%04d-%02d-%02dT%02d:%02d:%02d",
              st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond);
  out << stamp << "  [native] " << message << "\n";
}

namespace {

// TODO-1153 -- dedicated WebView2 user data folder for the app-external overlay.
//
// Root cause: the overlay's environment registers the image:// + dictmedia://
// custom schemes (SetCustomSchemeRegistrations below), but was created against
// the process DEFAULT user data folder (userDataFolder == nullptr) -- the SAME
// folder the in-app fork WebView2 environments use. WebView2 forbids two
// environments sharing one user data folder with DIFFERENT CreateOptions and
// fails the second create with 0x8007139F (ERROR_INVALID_STATE). That failure
// was swallowed (the completion callback never fired, the synchronous HRESULT
// was discarded), so the overlay never navigated, webview_ready_ stayed false,
// and the reveal showed a blank transparent window ("no popup").
//
// Giving the overlay its OWN folder makes it an INDEPENDENT WebView2 profile
// scope whose options never have to match any other environment. The folder is
// under %LOCALAPPDATA% (writable per-user) and distinct from the fork's default
// folder, so there is no collision regardless of what schemes the in-app
// environments register. Falls back to %TEMP% then to empty (default) as a last
// resort; empty only re-risks the conflict, which the added error logging then
// surfaces instead of swallowing.
// |leaf| is the profile directory name (GlobalLookupWebView2); its own folder
// keeps the overlay environment options independent of the in-app fork's
// (same-folder different-options fails the second create with 0x8007139F).
std::wstring OverlayUserDataFolder(const std::wstring& leaf) {
  wchar_t buf[MAX_PATH];
  DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", buf, MAX_PATH);
  std::wstring base;
  if (n > 0 && n < MAX_PATH) {
    base.assign(buf, n);
  } else {
    DWORD t = GetEnvironmentVariableW(L"TEMP", buf, MAX_PATH);
    if (t > 0 && t < MAX_PATH) {
      base.assign(buf, t);
    }
  }
  if (base.empty()) {
    return std::wstring();
  }
  return base + L"\\Fushi\\" + leaf;
}

// v14 游戏内查词 — 把 CapturePreview 吐出的压缩图像流解成契约规定的
// **BGRA8 / 直通（非预乘）alpha / 自顶向下**（voice_hook_ipc.h 的 v14 查词区注释）。
//
// 🔴 必须是 `GUID_WICPixelFormat32bppBGRA` 而**不是** `…32bppPBGRA`：后者是预乘。
// 注入侧 KiriKiri 的 `ltAlpha` 是直通合成模式（预乘对应的是 `ltAddAlpha`）。写成预乘不会
// 报任何错，只会让卡片的半透明边缘（圆角、阴影、文字抗锯齿）整体发暗，症状是"看起来
// 有点脏"，在真机上极难归因到像素格式。
//
// pitch 恒为 width*4（正数）、行序自顶向下：这块共享内存是我们自己的，不继承任何一侧
// 的行序怪癖（游戏 Layer 的 pitch 可能为负，那是注入侧搬运时的事）。
//
// [max_width]/[max_height] 是硬裁剪上界（不是缩放）：超出就按左上角切，并置 [clamped]。
// 缩放会让卡片文字糊掉，而卡片的价值就是"与 Fushi 自身像素一致"——宁可切也不缩。
// 全程 HRESULT 校验、零异常（runner 以 _HAS_EXCEPTIONS=0 编译）。
bool DecodeCaptureStreamToStraightBgra(IStream* stream, uint32_t max_width,
                                       uint32_t max_height,
                                       std::vector<uint8_t>* out,
                                       uint32_t* out_width,
                                       uint32_t* out_height,
                                       uint32_t* out_pitch,
                                       bool* out_clamped) {
  if (stream == nullptr || out == nullptr || out_width == nullptr ||
      out_height == nullptr || out_pitch == nullptr || out_clamped == nullptr) {
    return false;
  }
  out->clear();
  *out_width = 0;
  *out_height = 0;
  *out_pitch = 0;
  *out_clamped = false;
  if (max_width == 0 || max_height == 0) {
    return false;
  }
  LARGE_INTEGER origin;
  origin.QuadPart = 0;
  HRESULT hr = stream->Seek(origin, STREAM_SEEK_SET, nullptr);
  if (FAILED(hr)) {
    return false;
  }
  wil::com_ptr<IWICImagingFactory> factory;
  hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                        IID_PPV_ARGS(&factory));
  if (FAILED(hr) || factory == nullptr) {
    return false;
  }
  wil::com_ptr<IWICBitmapDecoder> decoder;
  hr = factory->CreateDecoderFromStream(stream, nullptr,
                                        WICDecodeMetadataCacheOnDemand,
                                        &decoder);
  if (FAILED(hr) || decoder == nullptr) {
    return false;
  }
  wil::com_ptr<IWICBitmapFrameDecode> frame;
  hr = decoder->GetFrame(0, &frame);
  if (FAILED(hr) || frame == nullptr) {
    return false;
  }
  UINT src_w = 0;
  UINT src_h = 0;
  hr = frame->GetSize(&src_w, &src_h);
  if (FAILED(hr) || src_w == 0 || src_h == 0) {
    return false;
  }
  UINT width = src_w;
  UINT height = src_h;
  if (width > max_width) {
    width = static_cast<UINT>(max_width);
    *out_clamped = true;
  }
  if (height > max_height) {
    height = static_cast<UINT>(max_height);
    *out_clamped = true;
  }
  wil::com_ptr<IWICBitmapSource> converted;
  // 直通 alpha（见函数头注释）。PNG 会保留源 alpha；JPEG 先得到全不透明像素，
  // 随后由 galCard 的精确 shell mask 重建边界 alpha。改成 32bppPBGRA 会静默地
  // 把卡片边缘弄暗。
  hr = WICConvertBitmapSource(GUID_WICPixelFormat32bppBGRA, frame.get(),
                              &converted);
  if (FAILED(hr) || converted == nullptr) {
    return false;
  }
  const uint64_t pitch = static_cast<uint64_t>(width) * 4u;
  const uint64_t needed = pitch * height;
  // 上界纯防御：调用方给的 max_* 已经把它压到 3MiB 量级，这里只挡住溢出/畸形帧。
  if (needed == 0 || needed > 0x20000000ull) {  // 512MiB 硬顶
    return false;
  }
  out->resize(static_cast<size_t>(needed));
  WICRect rect;
  rect.X = 0;
  rect.Y = 0;
  rect.Width = static_cast<INT>(width);
  rect.Height = static_cast<INT>(height);
  hr = converted->CopyPixels(&rect, static_cast<UINT>(pitch),
                             static_cast<UINT>(needed), out->data());
  if (FAILED(hr)) {
    out->clear();
    return false;
  }
  *out_width = static_cast<uint32_t>(width);
  *out_height = static_cast<uint32_t>(height);
  *out_pitch = static_cast<uint32_t>(pitch);
  return true;
}

// BUG-1609 — CapturePreview captures the WebView2 composition surface, not the
// HWND region installed by SetWindowRgn.  A promoted iframe/scrollbar gutter can
// therefore leave square opaque pixels outside the host shell even though the
// desktop window itself has a correct rounded HRGN.  galCard sends that BGRA
// buffer straight into the game, so enforce the host's per-shell silhouette on
// the pixels at the final boundary.
//
// The buffer uses STRAIGHT alpha.  For anti-aliased edge pixels we multiply only
// alpha (never RGB); fully transparent pixels are cleared to black as well so a
// texture sampler cannot bleed the old square canvas colour into the curve.
struct PhysicalRoundedShell {
  double left = 0.0;
  double top = 0.0;
  double right = 0.0;
  double bottom = 0.0;
  double radius = 0.0;
};

double RoundedShellCoverage(const PhysicalRoundedShell& shell, double x,
                            double y) {
  if (x < shell.left || x >= shell.right || y < shell.top ||
      y >= shell.bottom) {
    return 0.0;
  }

  // Signed-distance coverage for a rounded rectangle, sampled at the pixel
  // centre.  The 0.5px ramp preserves a smooth edge without changing the
  // straight-alpha RGB contract.
  const double inner_left = shell.left + shell.radius;
  const double inner_right = shell.right - shell.radius;
  const double inner_top = shell.top + shell.radius;
  const double inner_bottom = shell.bottom - shell.radius;
  const double nearest_x = std::clamp(x, inner_left, inner_right);
  const double nearest_y = std::clamp(y, inner_top, inner_bottom);
  const double dx = x - nearest_x;
  const double dy = y - nearest_y;
  const double distance_squared = dx * dx + dy * dy;
  const double fully_covered = shell.radius - 0.5;
  if (fully_covered >= 0.0 &&
      distance_squared <= fully_covered * fully_covered) {
    return 1.0;
  }
  const double fully_clear = shell.radius + 0.5;
  if (distance_squared >= fully_clear * fully_clear) {
    return 0.0;
  }
  // sqrt is needed only in the one-pixel anti-aliasing band; the overwhelming
  // majority of a captured card takes one of the squared-distance fast paths.
  return std::clamp(fully_clear - std::sqrt(distance_squared), 0.0, 1.0);
}

void ApplyRoundedShellUnionAlphaMask(
    const std::vector<std::array<double, 4>>& shell_rects_css, double dpr,
    std::vector<uint8_t>* bgra, uint32_t width, uint32_t height,
    uint32_t pitch) {
  if (bgra == nullptr || shell_rects_css.empty() || !std::isfinite(dpr) ||
      dpr <= 0.0 || width == 0 || height == 0 ||
      pitch < static_cast<uint64_t>(width) * 4u ||
      bgra->size() < static_cast<uint64_t>(pitch) * height) {
    return;
  }

  std::vector<PhysicalRoundedShell> shells;
  shells.reserve(shell_rects_css.size());
  for (const std::array<double, 4>& rect : shell_rects_css) {
    if (!std::isfinite(rect[0]) || !std::isfinite(rect[1]) ||
        !std::isfinite(rect[2]) || !std::isfinite(rect[3]) || rect[2] <= 0.0 ||
        rect[3] <= 0.0) {
      continue;
    }
    PhysicalRoundedShell shell;
    shell.left = rect[0] * dpr;
    shell.top = rect[1] * dpr;
    shell.right = (rect[0] + rect[2]) * dpr;
    shell.bottom = (rect[1] + rect[3]) * dpr;
    shell.radius = std::min(10.0 * dpr,
                            std::min((shell.right - shell.left) * 0.5,
                                     (shell.bottom - shell.top) * 0.5));
    if (shell.radius > 0.0 && shell.right > 0.0 && shell.bottom > 0.0 &&
        shell.left < static_cast<double>(width) &&
        shell.top < static_cast<double>(height)) {
      shells.push_back(shell);
    }
  }
  if (shells.empty()) {
    return;
  }

  for (uint32_t y = 0; y < height; ++y) {
    uint8_t* row = bgra->data() + static_cast<size_t>(y) * pitch;
    const double sample_y = static_cast<double>(y) + 0.5;
    for (uint32_t x = 0; x < width; ++x) {
      const double sample_x = static_cast<double>(x) + 0.5;
      double coverage = 0.0;
      for (const PhysicalRoundedShell& shell : shells) {
        coverage =
            std::max(coverage, RoundedShellCoverage(shell, sample_x, sample_y));
        if (coverage >= 1.0) {
          break;
        }
      }
      uint8_t* pixel = row + static_cast<size_t>(x) * 4u;
      if (coverage <= 0.0) {
        pixel[0] = 0;
        pixel[1] = 0;
        pixel[2] = 0;
        pixel[3] = 0;
      } else if (coverage < 1.0) {
        const uint32_t mask_alpha =
            static_cast<uint32_t>(std::lround(coverage * 255.0));
        // Treat the geometry mask as an alpha ceiling.  min() is idempotent when
        // Chromium already anti-aliased the same curve; multiplying would clip
        // that edge twice (for example 0.5 -> 0.25) and create a dark/thin halo.
        const uint8_t masked_alpha = static_cast<uint8_t>(
            std::min(static_cast<uint32_t>(pixel[3]), mask_alpha));
        if (masked_alpha == 0) {
          pixel[0] = 0;
          pixel[1] = 0;
          pixel[2] = 0;
        }
        pixel[3] = masked_alpha;
      }
    }
  }
}

// BUG-2651 (issue #1581) — 卡片内选区的 Ctrl+C 热键 id（应用自有区间 0..0xBFFF）与
// 「把 ContextMenuRequested 挪出 COM 回调栈再弹菜单」的窗口私有消息。菜单是模态
// 循环，直接在 WebView2 事件回调里 TrackPopupMenu 会把 WebView2 自己的派发挂住
// （同 beginWindowResize 必须 PostMessage 的道理）。
constexpr int kCopySelectionHotkeyId = 0xA1C0;
constexpr UINT kShowContextMenuMessage = WM_APP + 0x70;
// 卡内改句子时失去前台：在 WM_ACTIVATE 里直接藏窗会与系统正在进行的激活切换重入，
// 投递出来再判。
constexpr UINT kTextInputFocusLostMessage = WM_APP + 0x71;
constexpr UINT kContextMenuCopyCommand = 1;
constexpr UINT kContextMenuSelectAllCommand = 2;

// ExecuteScript 回来的结果是一个 JSON 值；这里只认 JSON 字符串字面量，按 UTF-16
// 还原（含 \uXXXX 转义——选区里的控制字符、行分隔符会以这种形式出现）。其余类型
// 一律视为「没有文本」。
bool DecodeJsonStringLiteral(const std::wstring& json, std::wstring* out) {
  if (out == nullptr) {
    return false;
  }
  out->clear();
  if (json.size() < 2 || json.front() != L'"' || json.back() != L'"') {
    return false;
  }
  const size_t end = json.size() - 1;
  size_t i = 1;
  while (i < end) {
    const wchar_t value = json[i++];
    if (value != L'\\') {
      out->push_back(value);
      continue;
    }
    if (i >= end) {
      return false;
    }
    const wchar_t escaped = json[i++];
    switch (escaped) {
      case L'"':
      case L'\\':
      case L'/':
        out->push_back(escaped);
        break;
      case L'b':
        out->push_back(L'\b');
        break;
      case L'f':
        out->push_back(L'\f');
        break;
      case L'n':
        out->push_back(L'\n');
        break;
      case L'r':
        out->push_back(L'\r');
        break;
      case L't':
        out->push_back(L'\t');
        break;
      case L'u': {
        if (i + 4 > end) {
          return false;
        }
        unsigned int unit = 0;
        for (size_t k = 0; k < 4; ++k) {
          const wchar_t hex = json[i++];
          unit <<= 4;
          if (hex >= L'0' && hex <= L'9') {
            unit |= static_cast<unsigned int>(hex - L'0');
          } else if (hex >= L'a' && hex <= L'f') {
            unit |= static_cast<unsigned int>(hex - L'a' + 10);
          } else if (hex >= L'A' && hex <= L'F') {
            unit |= static_cast<unsigned int>(hex - L'A' + 10);
          } else {
            return false;
          }
        }
        out->push_back(static_cast<wchar_t>(unit));
        break;
      }
      default:
        return false;
    }
  }
  return true;
}

// 把文本以 CF_UNICODETEXT 写进系统剪贴板。卡片永不拿焦点，页面内的
// execCommand('copy') / navigator.clipboard 都不可靠，所以复制统一在 native 落地。
bool WriteClipboardUnicodeText(HWND owner, const std::wstring& text) {
  if (text.empty() || !OpenClipboard(owner)) {
    return false;
  }
  bool written = false;
  if (EmptyClipboard()) {
    const size_t bytes = (text.size() + 1) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (memory != nullptr) {
      void* locked = GlobalLock(memory);
      if (locked != nullptr) {
        memcpy(locked, text.c_str(), bytes);
        GlobalUnlock(memory);
        // 成功后内存归剪贴板所有；失败才由我们释放。
        written = SetClipboardData(CF_UNICODETEXT, memory) != nullptr;
      }
      if (!written) {
        GlobalFree(memory);
      }
    }
  }
  CloseClipboard();
  return written;
}

}  // namespace

GlobalLookupWindow* GlobalLookupWindow::s_hook_owner_ = nullptr;
HHOOK GlobalLookupWindow::s_activation_guard_hook_ = nullptr;

// BUG-2788 — 卡片与 WebView2 的 Chromium 子窗都在本线程。触摸经 SendPointerInput
// 进 WebView2 后 Chromium 会 SetFocus 子窗，连带激活 WS_EX_NOACTIVATE 的卡片
// （实测 HCBT_SETFOCUS(Chrome_WidgetWin_0) → HCBT_ACTIVATE(卡片)）；鼠标走
// SendMouseInput 没有这一步。这里在焦点 / 激活落地前否决，卡片不再抢游戏的前台。
LRESULT CALLBACK GlobalLookupWindow::ActivationGuardProc(int code,
                                                         WPARAM wparam,
                                                         LPARAM lparam) {
  if (code == HCBT_ACTIVATE || code == HCBT_SETFOCUS) {
    const HWND target = reinterpret_cast<HWND>(wparam);
    // 焦点给子窗时判的是它所在的顶层卡片。
    const HWND root =
        target != nullptr ? GetAncestor(target, GA_ROOT) : nullptr;
    wchar_t class_name[64] = {};
    const bool is_lookup_class =
        root != nullptr &&
        GetClassNameW(root, class_name, ARRAYSIZE(class_name)) > 0 &&
        wcscmp(class_name, kClassName) == 0;
    const auto* self =
        is_lookup_class ? reinterpret_cast<const GlobalLookupWindow*>(
                              GetWindowLongPtr(root, GWLP_USERDATA))
                        : nullptr;
    if (ShouldVetoOverlayActivation(
            self != nullptr, GetWindowLongPtr(root, GWL_EXSTYLE),
            GetForegroundWindow() == root,
            self != nullptr && self->self_activation_allowed_)) {
      NativeGlog("lookup activation vetoed code=" + std::to_string(code) +
                 " tick=" + std::to_string(GetTickCount64()));
      return 1;
    }
  }
  return CallNextHookEx(nullptr, code, wparam, lparam);
}

void GlobalLookupWindow::EnsureActivationGuard() {
  // 线程级钩子：装在创建查词窗的平台线程上，进程内一次、随进程存活。
  if (s_activation_guard_hook_ != nullptr) return;
  s_activation_guard_hook_ =
      SetWindowsHookExW(WH_CBT, &GlobalLookupWindow::ActivationGuardProc,
                        nullptr, GetCurrentThreadId());
  if (s_activation_guard_hook_ == nullptr) {
    NativeGlog("lookup activation guard install failed err=" +
               std::to_string(GetLastError()));
  }
}

void CALLBACK GlobalLookupWindow::ForegroundHookProc(HWINEVENTHOOK, DWORD,
                                                     HWND hwnd, LONG, LONG,
                                                     DWORD, DWORD) {
  GlobalLookupWindow* self = s_hook_owner_;
  // The user activated another window (click outside the card). Own-process
  // events are skipped via WINEVENT_SKIPOWNPROCESS, so this never fires for our
  // own overlay/main window.
  if (self == nullptr) {
    return;
  }
  // BUG-2651 — 自绘右键菜单结束后，我们把为弹菜单而临时抢来的前台还给原窗口；
  // 那一下是本进程主动交还，不是用户点了卡外，不能关卡。只放过这一次、只认
  // 那个窗口：用户在菜单开着时点进别的应用，那是另一个 hwnd，照常关卡。
  if (self->expected_foreground_return_ != nullptr &&
      hwnd == self->expected_foreground_return_) {
    self->expected_foreground_return_ = nullptr;
    return;
  }
  if (fushi::global_lookup::ShouldHideOnForegroundChange(
          self->IsShowing(), self->reveal_state_.pending_reveal,
          self->lookup_pinned_, hwnd == self->hwnd_)) {
    self->Hide();
  }
}

void GlobalLookupWindow::HandleGlobalClick(POINT screen_pt,
                                           bool inside_window, bool consumed) {
  // BUG-2710 — 一次被钩子吞掉、却既不关卡也不转发的点击对用户就是「点了没反应」。
  // 把收到这一击时卡片的真实状态记下来，才能区分「卡片已隐藏但绑定还在」与别的路径。
  NativeGlog("global click tick=" + std::to_string(GetTickCount64()) +
             " inside=" + std::to_string(inside_window ? 1 : 0) +
             " consumed=" + std::to_string(consumed ? 1 : 0) +
             " showing=" + std::to_string(IsShowing() ? 1 : 0) +
             " visible=" + std::to_string(visible_ ? 1 : 0) +
             " revealed=" + std::to_string(revealed_ ? 1 : 0) +
             " offscreen=" + std::to_string(offscreen_active_ ? 1 : 0) +
             " direct=" + std::to_string(direct_process_client_active_ ? 1 : 0) +
             " winVisible=" +
             std::to_string(hwnd_ != nullptr && IsWindowVisible(hwnd_) ? 1 : 0) +
             " armed=" + std::to_string(mouse_hook_armed_ ? 1 : 0));
  // BUG-2651 — 自绘右键菜单的模态循环里，点菜单项那一下常落在卡片 rect 之外；
  // 菜单自己负责「点菜单外即收起」，这里不能把它当成点卡外去关卡（那会在菜单
  // 命令生效前就把宿主窗口藏掉）。卡内改句子时同理：点输入法候选窗不是点卡外。
  if (!fushi::global_lookup::ShouldHandleCardOrPendingClick(
          IsShowing(), reveal_state_.pending_reveal, context_menu_active_,
          lookup_pinned_, text_input_active_)) {
    return;
  }
  // TODO-867 P3c C4/E2 — the window is now the whole nested-stack bounding
  // box (E1): the transparent area BETWEEN cards is inside the HWND rect, so
  // a coarse "PtInRect -> Hide" would wrongly close on a click in that gap.
  // Split the decision: a click OUTSIDE the whole window rect dismisses the
  // overlay (clicked another app); a click INSIDE the window is forwarded to
  // the web host, which owns the per-shell geometry truth and decides whether
  // to keep (hit a card) or dismiss the root (gap between cards). C++ only
  // feeds coordinates; the host hit-tests (no shell geometry duplicated here).
  if (!IsShowing() || !inside_window) {
    Hide();  // Click outside (or before card reveal) -> dismiss.
  } else {
    ForwardGlobalClickToHost(screen_pt.x, screen_pt.y);
  }
}

// BUG-1166 — 钩子吞下来的滚轮，在窗口线程还原成一条真滚轮消息交给 WebView2。
//
// 为什么不能把它 PostMessage 回 hwnd_ 了事：windowed 模式下 WebView2 的输入落在
// **子 HWND** 上，本窗的 WndProc 对 WM_MOUSEWHEEL 只会走 DefWindowProc（顶层窗
// 的 DefWindowProc 不往下传），卡片一样滚不动。所以按模式各走各的既有输入路。
void GlobalLookupWindow::HandleGlobalWheel(POINT screen_pt,
                                           const fushi::MouseHookWheel& wheel) {
  if (!IsShowing() || hwnd_ == nullptr || wheel.delta == 0) return;
  const UINT message = wheel.horizontal ? WM_MOUSEHWHEEL : WM_MOUSEWHEEL;
  // 与真滚轮消息同构：wparam 高字 = delta / 低字 = MK_* 修饰键；
  // lparam = **屏幕**坐标（WM_MOUSEWHEEL 的契约，ForwardCompositionMouse 也按此
  // 做 ScreenToClient）。
  const WPARAM wparam = MAKEWPARAM(static_cast<WORD>(wheel.keys),
                                   static_cast<WORD>(wheel.delta));
  const LPARAM lparam = MAKELPARAM(static_cast<WORD>(screen_pt.x),
                                   static_cast<WORD>(screen_pt.y));
  // ── 分流点（复审推翻原始假设后的根因修复）──────────────────────────────
  // 带 Ctrl / Alt 的滚轮**不能**走下面任何一条「合成 WM_MOUSEWHEEL」的路：
  // WebView2/Chromium 取修饰键读的是 GetKeyState 而非 wparam 的 MK_ 位，而合成消息
  // 不更新键状态表（详见 low_level_mouse_hook.h 的 MouseHookWheel 注释）。结果就是
  // e.ctrlKey / e.altKey 恒 false —— PR#462（BUG-1139）刚修好的 Ctrl+滚轮缩放会
  // 静默退化成普通滚动，Alt+滚轮换词条（弹窗 WheelBinding）更是结构上带不过去。
  //
  // 所以把修饰键当**数据**显式送进 web 层，由已有的 JS 监听按用户绑定自行判定：
  //   Ctrl → _globalLookupZoomWheelJs → callHandler('popupZoomFontStep')
  //          → jsMessage → Dart maybeHandleOverlayZoomFontStep（PR#462 原链路整条复用）
  //   Alt  → popup.js popupWheelAction（绑定真值 __fushiPopupWheelBindings 在 JS，
  //          用户可改键位，C++ 不得复制这份语义 —— 这里只做传输，不做策略）
  // 裸滚轮 / 仅 Shift 不绕道：那条原生路本来就是对的，绕道反而丢掉浏览器自己的
  // 平滑滚动与 Shift→deltaX 横滚转换。
  if (wheel.ctrl || wheel.alt) {
    ForwardGlobalWheelToHost(screen_pt, wheel);
    return;
  }
  if (composition_active_) {
    ForwardCompositionMouse(message, wparam, lparam);
    return;
  }
  // windowed：投给光标真正压着的那个窗（= 没被吞时系统本来会投的那个）。
  // WindowFromPoint 认不出来（跨进程子窗层级异常）就退回第一个子窗，仍认不出
  // 就投给本窗——最坏情况是这一格滚轮被丢掉，但游戏依旧收不到，不会回退成穿透。
  HWND hit = WindowFromPoint(screen_pt);
  if (hit == nullptr || (hit != hwnd_ && !IsChild(hwnd_, hit))) {
    hit = GetWindow(hwnd_, GW_CHILD);
  }
  if (hit == nullptr) hit = hwnd_;
  PostMessage(hit, message, wparam, lparam);
}

// BUG-1166 — 带修饰键的滚轮：把「坐标 + 方向 + 修饰键」作为**数据**交给 host JS，
// 由 host 派发一条带显式 ctrlKey/altKey/shiftKey 的 WheelEvent 到命中的那张卡片。
//
// 与 ForwardGlobalClickToHost 同一条既有边界约定（屏幕物理 px → 窗口内 CSS px），
// 复用同一套 dpr 换算：host 侧的几何真值全程是 CSS px。
void GlobalLookupWindow::ForwardGlobalWheelToHost(
    POINT screen_pt, const fushi::MouseHookWheel& wheel) {
  if (webview_ == nullptr || hwnd_ == nullptr || wheel.delta == 0) {
    return;
  }
  RECT rc;
  GetWindowRect(hwnd_, &rc);
  UINT dpi = GetDpiForWindow(hwnd_);
  if (dpi == 0) {
    dpi = 96;
  }
  const double dpr = static_cast<double>(dpi) / 96.0;
  const double local_x = static_cast<double>(screen_pt.x - rc.left) / dpr;
  const double local_y = static_cast<double>(screen_pt.y - rc.top) / dpr;
  // Win32 delta 与 DOM delta **方向相反**：WM_MOUSEWHEEL 正值 = 向前/向上滚，
  // 而 DOM 的 WheelEvent.deltaY 向上滚是负值。在这里一次转成 DOM 约定，
  // 让 JS 侧（popupWheelAction 的 deltaY 符号、缩放的 deltaY<0 = 放大）
  // 与真滚轮完全同构，JS 不需要知道自己收的是合成事件。
  const double dom_delta_y = -static_cast<double>(wheel.delta);
  std::wstring script =
      L"window.__globalLookupHost && "
      L"window.__globalLookupHost.handleGlobalWheel(" +
      std::to_wstring(local_x) + L", " + std::to_wstring(local_y) + L", " +
      std::to_wstring(dom_delta_y) + L", " +
      std::wstring(wheel.ctrl ? L"true" : L"false") + L", " +
      std::wstring(wheel.alt ? L"true" : L"false") + L", " +
      std::wstring((wheel.keys & MK_SHIFT) != 0 ? L"true" : L"false") + L");";
  webview_->ExecuteScript(script.c_str(), nullptr);
}

GlobalLookupWindow::GlobalLookupWindow() = default;

bool GlobalLookupWindow::SetRouteContext(std::string source,
                                         int64_t route_epoch,
                                         int64_t lookup_epoch) {
  bool route_changed = false;
  if (!reveal_state_.BindRoute(
          {std::move(source), route_epoch, lookup_epoch}, &route_changed)) {
    return false;
  }
  route_context_ = {reveal_state_.route.source,
                    reveal_state_.route.route_epoch,
                    reveal_state_.route.lookup_epoch};
  route_context_bound_ = true;
  if (route_changed) {
    // A lookup created while an older card is capture-suppressed owns the HWND
    // from this point on.  Retire the old restoration token without showing
    // anything; ShowAt/Reveal for the new route will establish its own state.
    CancelCaptureSuppression();
    ClearPendingShellGeometry();
    direct_process_client_active_ = false;
    direct_game_hwnd_ = nullptr;
    direct_root_anchor_x_ = 0;
    direct_root_anchor_y_ = 0;
    direct_bbox_dx_ = 0;
    direct_bbox_dy_ = 0;
    direct_view_width_ = 0;
    direct_view_height_ = 0;
    ResetDirectRootPin();
  }
  return true;
}

void GlobalLookupWindow::ArmPendingDismissHooks() {
  if (!OwnsLiveWindow() || pending_outside_click_owner_ != nullptr) {
    return;
  }
  s_hook_owner_ = this;
  if (foreground_hook_ == nullptr) {
    foreground_hook_ = SetWinEventHook(
        EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, nullptr,
        &GlobalLookupWindow::ForegroundHookProc, 0, 0,
        WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  }
  if (!mouse_hook_armed_) {
    fushi::ArmLowLevelMouseHook(hwnd_);
    mouse_hook_armed_ = true;
  }
}

void GlobalLookupWindow::ArmPendingDismiss() {
  if (IsShowing() ||
      !reveal_state_.BeginPendingLookup(pending_outside_click_owner_ !=
                                        nullptr)) {
    return;
  }
  ArmPendingDismissHooks();
}

bool GlobalLookupWindow::BeginGeometryRequest(int64_t geometry_epoch) {
  if (geometry_epoch < 0) {
    return false;
  }
  // Epoch zero is the compatibility path for an older Dart/host bundle. Once a
  // routed document has emitted a real epoch, a delayed legacy command is stale
  // and must not move a live direct HWND behind the current host geometry.
  if (geometry_epoch == 0) {
    return latest_geometry_epoch_ == 0;
  }
  if (geometry_epoch < latest_geometry_epoch_) {
    return false;
  }
  // Record the highest REQUEST, not merely the highest successful resize. If a
  // newer SetWindowPos fails, an older command arriving afterwards must still be
  // unable to roll the visible HWND back and manufacture a stale host ack.
  if (geometry_epoch > latest_geometry_epoch_) {
    latest_geometry_epoch_ = geometry_epoch;
  }
  return true;  // Equal epochs are bounded capture/readiness retries.
}

bool GlobalLookupWindow::CommitPendingShellGeometry(
    int64_t geometry_epoch) {
  if (!shell_geometry_pending_) {
    return false;
  }
  // A newer bbox-only request may legitimately commit the latest pending
  // shellRects. An older/stale resize must never acknowledge them.
  const bool matches = pending_shell_geometry_epoch_ == 0
                           ? geometry_epoch == 0
                           : geometry_epoch >= pending_shell_geometry_epoch_;
  if (!matches) {
    return false;
  }
  shell_rects_css_ = std::move(pending_shell_rects_css_);
  pending_shell_rects_css_.clear();
  shell_geometry_pending_ = false;
  pending_shell_geometry_epoch_ = 0;
  return true;
}

void GlobalLookupWindow::FinalizePendingShellGeometry(
    int64_t geometry_epoch, double clamp_dx_css, double clamp_dy_css) {
  if (!OwnsLiveWindow()) {
    ClearPendingShellGeometry();
    return;
  }
  if (!CommitPendingShellGeometry(geometry_epoch)) {
    return;
  }
  // RevealStack shifts the DOM when the work-area clamp moves the HWND away
  // from its intended bbox origin. shellRects were announced before that
  // clamp, so apply the same correction only to the newly committed rects.
  // Both the Win32 hit/paint region and the shadow must follow the visible DOM.
  if (clamp_dx_css != 0.0 || clamp_dy_css != 0.0) {
    for (std::array<double, 4>& rect : shell_rects_css_) {
      rect[0] -= clamp_dx_css;
      rect[1] -= clamp_dy_css;
    }
  }
  // The host layer shift has executed, so committed shell rects and visible DOM
  // now share one window-local origin. Only here may HRGN and shadow consume the
  // transaction; applying pending rects on the preceding layer clips the parent.
  ApplyRoundedRegion();
  SyncShadow();
}

void GlobalLookupWindow::ClearPendingShellGeometry() {
  shell_geometry_pending_ = false;
  pending_shell_geometry_epoch_ = 0;
  pending_shell_rects_css_.clear();
}

GlobalLookupWindow::RouteContext GlobalLookupWindow::RouteForMessage(
    const std::string& json) const {
  RouteContext route = route_context_;
  std::string source;
  if (ReadTopLevelJsonString(json, "__source", &source) &&
      (source == "desktop" || source == "galCard")) {
    route.source = std::move(source);
  }
  int64_t epoch = 0;
  if (ReadTopLevelJsonInt64(json, "__routeEpoch", &epoch) && epoch >= 0) {
    route.route_epoch = epoch;
  }
  if (ReadTopLevelJsonInt64(json, "__lookupEpoch", &epoch) && epoch >= 0) {
    route.lookup_epoch = epoch;
  }
  return route;
}

GlobalLookupWindow::~GlobalLookupWindow() {
  ReleaseDismissHooks();
  if (copy_hotkey_registered_ && hwnd_ != nullptr) {
    UnregisterHotKey(hwnd_, kCopySelectionHotkeyId);
    copy_hotkey_registered_ = false;
  }
  if (controller_) {
    controller_->Close();
  }
  if (hwnd_ != nullptr) {
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  // spec 2026-07-10 — the window class is PROCESS-scoped and shared by all
  // instances (lookup overlay + gal card renderer), so no instance may
  // UnregisterClassW it: destroying one window would rip the class out from
  // under the other. The class stays registered for the process lifetime
  // (registered once in EnsureWindowClass; the OS reclaims it at exit).
}

void GlobalLookupWindow::EnsureWindowClass() {
  // Process-level once-guard: two instances share one class registration. The
  // old per-instance bool re-ran RegisterClassExW (harmless but dirty) and let
  // either destructor unregister the class the OTHER live window still used.
  static bool s_class_registered = false;
  if (s_class_registered) {
    return;
  }
  EnsureActivationGuard();
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = GlobalLookupWindow::WndProc;
  wc.hInstance = GetModuleHandle(nullptr);
  wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
  // 面板任务栏图标 — 类图标供任务栏按钮 / Alt-Tab 使用（瞬态覆盖窗是
  // TOOLWINDOW 不上任务栏，带图标无副作用）。
  wc.hIcon = LoadIcon(wc.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
  wc.hIconSm = wc.hIcon;
  wc.lpszClassName = kClassName;
  RegisterClassExW(&wc);
  s_class_registered = true;
}

int GlobalLookupWindow::OffscreenX() const {
  // Just past the right edge of the whole virtual desktop: the window is shown
  // (so WebView2 renders + the page can self-measure) but invisible to the
  // user. Avoids the flicker of sizing a *visible* window through the
  // measure->resize convergence. Reveal() moves it to the cursor once stable.
  return GetSystemMetrics(SM_XVIRTUALSCREEN) +
         GetSystemMetrics(SM_CXVIRTUALSCREEN) + 200;
}

void GlobalLookupWindow::ReparkOffscreenIfParked() {
  // SW_HIDE 的窗不在屏上，挪不挪无所谓；只有「显示着但没 Reveal」的停放窗
  // （PrewarmWebView / ShowAt 的离屏测量 / ResizeOffscreen 的 gal 采集面）会被
  // 变宽的桌面吞进来。不带 SWP_SHOWWINDOW、不改尺寸与 Z 序：只换位置。
  if (!OwnsLiveWindow() || revealed_ || !IsWindowVisible(hwnd_)) {
    return;
  }
  RECT rc;
  if (!GetWindowRect(hwnd_, &rc)) {
    return;
  }
  const int off_x = OffscreenX();
  if (rc.left == off_x && rc.top == 0) {
    return;
  }
  NativeGlog("lookup repark offscreen from=" + std::to_string(rc.left) + "," +
             std::to_string(rc.top) + " to=" + std::to_string(off_x) + ",0");
  SetWindowPos(hwnd_, nullptr, off_x, 0, 0, 0,
               SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                   SWP_NOOWNERZORDER);
}

bool GlobalLookupWindow::OwnsLiveWindow() const {
  if (hwnd_ == nullptr || !IsWindow(hwnd_)) {
    return false;
  }
  // IsWindow() alone is not enough: Windows recycles HWND values, so a stale
  // hwnd_ could name a DIFFERENT live window. Confirm the handle still points
  // back at us via the GWLP_USERDATA we stamped in WM_NCCREATE.
  return reinterpret_cast<GlobalLookupWindow*>(
             GetWindowLongPtr(hwnd_, GWLP_USERDATA)) == this;
}

// BUG-1471 / BUG-2746 — 上屏前同步 Arm 的钩子，在上屏失败（Arm 未确认 / 滚轮 source
// 未确认 / SetWindowPos 失败）时的唯一撤销出口。Reveal 与 RevealStack 的四条失败
// 路径都走这里，解钩只剩「常规 ReleaseDismissHooks」与「上屏失败回滚」两处。
void GlobalLookupWindow::RollBackRevealArm() {
  fushi::DisarmLowLevelMouseHook(hwnd_);
  mouse_hook_armed_ = false;
}

void GlobalLookupWindow::ReleaseDismissHooks() {
  if (foreground_hook_ != nullptr) {
    UnhookWinEvent(foreground_hook_);
    foreground_hook_ = nullptr;
  }
  // BUG-2613 — 覆盖窗口登记随 dismiss 钩子一起撤（Hide / 死句柄 / 析构三条路都
  // 经这里）。先撤登记再 Disarm：Disarm 的宽限期卸载会问「还有没有登记」。
  if (hwnd_ != nullptr) {
    fushi::UnregisterOverlayClickShield(hwnd_);
  }
  if (mouse_hook_armed_) {
    fushi::DisarmLowLevelMouseHook(hwnd_);
    mouse_hook_armed_ = false;
  }
  // Only clear the hook owner if it is OURS: another instance's Hide() must
  // not disarm the transient lookup overlay's live click-outside callbacks.
  if (s_hook_owner_ == this) {
    s_hook_owner_ = nullptr;
  }
}

void GlobalLookupWindow::ForgetDeadWindow() {
  if (hwnd_ == nullptr || OwnsLiveWindow()) {
    return;
  }
  // BUG-1471: the hooks were armed against this now-dead HWND. Releasing them
  // here is what keeps arm/disarm balanced across the crash path — otherwise
  // the mouse hook's liveness timer re-arms a dead pass-through hook forever.
  ReleaseDismissHooks();
  // HWND 已死，定时器随它一起没了；清掉 id 免得下次 Start 以为还开着（BUG-1479）。
  topmost_guard_timer_ = 0;
  text_input_active_ = false;
  text_input_return_foreground_ = nullptr;
  // BUG-2651 — 热键挂在死 HWND 上，随它一起失效；重建的新窗口从「未注册」起步。
  UnregisterHotKey(hwnd_, kCopySelectionHotkeyId);
  copy_hotkey_registered_ = false;
  selection_present_ = false;
  // The HWND was destroyed out from under us (WebView2 runtime crash/update,
  // owner teardown, or any external DestroyWindow) yet hwnd_ stayed non-null,
  // so every later ShowAt took the SetWindowPos(else) branch against a corpse
  // and the app-external lookup/panel window "never came back without an app
  // restart". Drop the dangling handle + the now-dead WebView2 proxies (the
  // same release RecoverDeadWebView does) so the next ShowAt/PrewarmWebView
  // rebuilds a fresh window from scratch. Surface it so the destroyer is
  // diagnosable in the device log instead of a silent no-show.
  if (error_cb_) {
    error_cb_(
        "overlay window found destroyed (external teardown) — rebuilding on "
        "this lookup");
  }
  hwnd_ = nullptr;
  controller_ = nullptr;
  webview_ = nullptr;
  env_ = nullptr;
  // 背景逐像素透明：DComp target/visual + composition controller 绑在这个已死的
  // HWND 上，必须一并释放，下次重建从头再建（d3d/dcomp 设备无 HWND 绑定，保留复用）。
  composition_controller_ = nullptr;
  dcomp_target_ = nullptr;
  dcomp_visual_ = nullptr;
  webview_ready_ = false;
  recovering_ = false;
  visible_ = false;
  revealed_ = false;
  reveal_state_.MarkHide(false);
  CancelCaptureSuppression();
  offscreen_active_ = false;
  latest_geometry_epoch_ = 0;
  direct_process_client_active_ = false;
  direct_game_hwnd_ = nullptr;
  shell_rects_css_.clear();  // BUG-749 — stale rects must not clip a rebuild.
  ClearPendingShellGeometry();
  // 锚窗已死，投影窗不能留在桌面上变成"孤儿影子"。
  shadow_.Hide();
}

bool GlobalLookupWindow::ShowAt(int x, int y, int width, int height,
                                HWND owner) {
  if (!reveal_state_.BeginShowAt(pending_outside_click_owner_ != nullptr)) {
    NativeGlog("lookup showAt rejected: route already dismissed");
    return false;
  }
  EnsureWindowClass();
  // A previously-created window may have been destroyed out from under us; drop
  // the dangling handle so the guard below rebuilds instead of SetWindowPos-ing
  // a corpse (root cause of "second lookup / reopen shows nothing").
  ForgetDeadWindow();
  // Remember where the card should ultimately appear; Reveal() uses it.
  pending_x_ = x;
  pending_y_ = y;
  revealed_ = false;
  direct_process_client_active_ = false;
  direct_game_hwnd_ = nullptr;
  direct_root_anchor_x_ = 0;
  direct_root_anchor_y_ = 0;
  direct_bbox_dx_ = 0;
  direct_bbox_dy_ = 0;
  direct_view_width_ = 0;
  direct_view_height_ = 0;
  ResetDirectRootPin();
  // Render OFF-SCREEN at the requested size. The page measures itself there and
  // Dart calls Reveal() with the final size, so the user only ever sees the
  // settled card (no width/height jitter on screen).
  const int off_x = OffscreenX();
  if (hwnd_ == nullptr) {
    // No WS_EX_LAYERED: WebView2 brings its own composition surface and does not
    // coexist with a layered window. WS_EX_NOACTIVATE keeps the foreground app's
    // keyboard focus intact when the card appears (design §5 guarantee 3).
    // 背景逐像素透明 — composition 模式下 OverlayCreateExStyle 带
    // WS_EX_NOREDIRECTIONBITMAP（透明像素经 DComp 上桌面）。
    hwnd_ = CreateWindowExW(
        OverlayCreateExStyle(), kClassName, window_title_.c_str(), WS_POPUP,
        off_x, 0, width, height, owner, nullptr, GetModuleHandle(nullptr),
        this);
    if (hwnd_ == nullptr) {
      return false;
    }
    // 防截屏 — 新窗口一建立就按最后一次 SetBlockCapture 的值置 display affinity，
    // 故 ForgetDeadWindow / 崩溃恢复重建后仍然生效（默认 false = 不影响）。
    ApplyBlockCapture();
    EnsureWebView();
  } else {
    SetWindowPos(hwnd_, HWND_TOPMOST, off_x, 0, width, height, SWP_NOACTIVATE);
  }
  // A previous gal cascade can intentionally leave controller Bounds at its
  // deep-stack high-water after the HWND has collapsed. If this fresh lookup's
  // root happens to request the same HWND size, SetWindowPos emits no WM_SIZE;
  // explicitly converge the new session's Chromium viewport to the real client
  // instead of inheriting the old large innerWidth/innerHeight.
  if (controller_) {
    RECT client = {};
    RECT current = {};
    if (GetClientRect(hwnd_, &client) &&
        (!SUCCEEDED(controller_->get_Bounds(&current)) ||
         !EqualRect(&client, &current))) {
      controller_->put_Bounds(client);
      if (composition_active_ && dcomp_device_ != nullptr) {
        dcomp_device_->Commit();
      }
    }
  }
  // Shown (so WebView2 lays out + renders) but parked off-screen and NOT yet
  // "visible_" — keep outside-click hooks armed only as pass-through pending
  // cancellation for ordinary desktop lookups so a 0..150ms outside click can
  // still abort before Reveal().
  ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  visible_ = false;
  offscreen_active_ = false;
  if (reveal_state_.pending_reveal) {
    ArmPendingDismissHooks();
  }
  return true;
}

void GlobalLookupWindow::PrewarmWebView(int width, int height, HWND owner) {
  // TODO-1079 — root-cause fix for the app-external lookup popup "sometimes does
  // not appear". The overlay's WebView2 used to be created LAZILY on the first
  // ShowAt (EnsureWebView), so the very first hotkey raced a cold create chain
  // (CreateCoreWebView2Environment -> controller -> Navigate host.html -> load
  // the popup.html child iframes), commonly >450ms, while the Dart 450ms safety
  // reveal / host overlaySize fired against a not-yet-ready surface -> "window
  // present but blank" or the foreground hook self-closed it. Prewarming builds
  // the window + WebView2 ONCE off-screen at startup and navigates to host.html,
  // so webview_ready_ is set before the user ever presses the hotkey and the hot
  // path only renders + reveals. Semantics mirror the in-app keepWebViewWarm hot
  // slot, but for THIS bare overlay window (webview_prewarm.dart only warms the
  // in-app HeadlessInAppWebView, never this window — that gap was the root cause).
  ForgetDeadWindow();  // A stale prewarm handle that died must be rebuilt.
  if (hwnd_ != nullptr) {
    return;  // Already warm (window + WebView2 exist) — idempotent.
  }
  EnsureWindowClass();
  const int off_x = OffscreenX();
  const int w = width > 0 ? width : 420;
  const int h = height > 0 ? height : 600;
  // 背景逐像素透明 — composition 模式带 WS_EX_NOREDIRECTIONBITMAP（见 ShowAt）。
  hwnd_ = CreateWindowExW(
      OverlayCreateExStyle(), kClassName, window_title_.c_str(), WS_POPUP, off_x,
      0, w, h, owner, nullptr, GetModuleHandle(nullptr), this);
  if (hwnd_ == nullptr) {
    return;
  }
  // 防截屏 — 预热窗同样一建立就套用（见 ShowAt 同名调用）。
  ApplyBlockCapture();
  EnsureWebView();
  // Show off-screen (so WebView2 lays out + navigates and NavigationCompleted
  // fires -> webview_ready_) but keep visible_ false: the click-outside hooks
  // stay disarmed and the user sees nothing until a real lookup reveals it.
  ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  visible_ = false;
  revealed_ = false;
  offscreen_active_ = false;
}

void GlobalLookupWindow::Reveal(int width, int height,
                                bool clamp_to_work_area,
                                HWND consume_outside_owner,
                                RevealLayerOrigin layer_origin) {
  if (!OwnsLiveWindow() || !reveal_state_.CanReveal(capture_suppressed_)) {
    return;
  }
  if (layer_origin == RevealLayerOrigin::kCursorSingleCard &&
      !reveal_state_.CanRevealLegacyDesktop(
          capture_suppressed_,
          !shell_rects_css_.empty() || !pending_shell_rects_css_.empty())) {
    NativeGlog("lookup reveal declined: no card geometry");
    Hide(true);
    return;
  }
  // attached 表面打开的桌面 route：Dart 事先经 SetOutsideClickConsumeOwner 记下
  // 游戏 HWND，这里当作 direct galCard 同款 consume owner 走同步吞点击 Arm。
  // direct galCard 自己显式传参，不会落到这个分支。
  if (consume_outside_owner == nullptr) {
    consume_outside_owner = pending_outside_click_owner_;
  }
  if (width <= 0 || height <= 0) {
    RECT rc;
    GetWindowRect(hwnd_, &rc);
    width = rc.right - rc.left;
    height = rc.bottom - rc.top;
  }
  int x = pending_x_;
  int y = pending_y_;
  // Clamp the final card to the cursor monitor's work area (same math as
  // ResizeTo) so a tall/edge-anchored card stays fully on-screen.
  POINT cursor = {pending_x_, pending_y_};
  if (clamp_to_work_area) {
    HMONITOR monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi = {};
    mi.cbSize = sizeof(mi);
    if (GetMonitorInfo(monitor, &mi)) {
      const int work_w = mi.rcWork.right - mi.rcWork.left;
      const int work_h = mi.rcWork.bottom - mi.rcWork.top;
      width = width < work_w ? width : work_w;
      height = height < work_h ? height : work_h;
      if (x + width > mi.rcWork.right) x = mi.rcWork.right - width;
      if (y + height > mi.rcWork.bottom) y = mi.rcWork.bottom - height;
      if (x < mi.rcWork.left) x = mi.rcWork.left;
      if (y < mi.rcWork.top) y = mi.rcWork.top;
    }
  }
  // BUG-1882 — direct galCard cannot be shown until the dedicated hook thread
  // has acknowledged a live HHOOK. The normal desktop route deliberately stays
  // asynchronous: it never consumes the underlying app click. At this point all
  // geometry work is done, so the successful direct binding is published only
  // a few instructions before SetWindowPos makes the off-screen renderer visible.
  bool prearm_direct_click_swallow = consume_outside_owner != nullptr;
  NativeGlog("lookup reveal tick=" + std::to_string(GetTickCount64()) +
             " consume_owner=" +
             std::to_string(consume_outside_owner != nullptr ? 1 : 0) +
             " visible=" + std::to_string(visible_ ? 1 : 0));
  if (prearm_direct_click_swallow) {
    if (!fushi::ArmLowLevelMouseHookAndWait(hwnd_, consume_outside_owner)) {
      RollBackRevealArm();
      if (fushi::LowLevelMouseWheelSourceRequired(consume_outside_owner) ||
          consume_outside_owner != pending_outside_click_owner_) {
        if (fushi::LowLevelMouseWheelSourceRequired(consume_outside_owner)) Hide();
        NativeGlog(
            "gal direct reveal declined: mouse hook install was not "
            "acknowledged");
        return;
      }
      // attached 表面的桌面弹窗：吞点击 Arm 失败（HHOOK 未确认 / 引擎 sampled
      // shield 未就绪）只降级成原桌面异步 Arm——卡片照常显示，点外关闭那一记
      // 点击会穿透，与改动前行为一致；记日志让降级可见。
      NativeGlog(
          "attached desktop reveal: consume-owner arm was not acknowledged; "
          "falling back to pass-through arm");
      prearm_direct_click_swallow = false;
    } else {
      mouse_hook_armed_ = true;
    }
  }
  if (!SetWindowPos(hwnd_, HWND_TOPMOST, x, y, width, height,
                    SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_SHOWWINDOW)) {
    // The direct route published its game-click binding immediately before
    // this call. A failed move/show must revoke that binding before returning
    // to RevealOverProcessClient's bitmap fallback; otherwise the still
    // off-screen prewarm HWND reports no card while continuing to eat clicks.
    if (prearm_direct_click_swallow) {
      RollBackRevealArm();
    }
    revealed_ = false;
    visible_ = false;
    NativeGlog("lookup reveal declined: SetWindowPos failed");
    return;
  }
  ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  revealed_ = true;
  visible_ = true;
  offscreen_active_ = false;
  reveal_state_.MarkRevealed();
  // BUG-2651 — 选区若在卡片离屏期间就已存在，上屏这一刻补注册 Ctrl+C。
  UpdateCopyHotkey();
  // BUG-2123：这条 legacy 路径把窗口放在**光标处、单卡尺寸**，而不是 bbox 原点 +
  // bbox 尺寸。首帧预落位（host 的 measureAndReport 在 postToHost('overlaySize') 之前
  // 把图层推了 (-minLeft,-minTop)，为的是消掉「先闪在工作区左上角」）只对后者成立：
  // 不复位，根卡就被推到窗口之外，用户看到一个**空白弹窗**。
  //
  // 这里是唯一合适的复位点——Dart 侧那两个调用点（450ms READY-SAFETY 兜底 /
  // reveal(scalar)）都不知道自己最终会走哪条 C++ 路径，而本函数正是「窗口按光标 +
  // 单卡尺寸摆好了」这个事实的发生地。RevealStack 走 commitLayerShift，不经过这里。
  //
  // BUG-4355 — 直连游戏内卡（RevealOverProcessClient）也借这个函数上屏，但它把窗口放在
  // **已提交几何的 union bbox 原点 + union 尺寸**，图层平移由同一几何的
  // commitLayerShift(bbox) 写好。嵌套 resize 后 Dart 每次都会重投 present，这里若照样
  // 复位，子卡向上 / 向左翻出（bbox 原点为负）时整叠卡被画回 window-local 原点：子卡
  // 顶部越出窗口被裁、根卡上移盖到子卡底下，而 HRGN / 投影仍按 shellRects 留在原位
  // ——两张卡下方各露出一截透明区（反馈 SDbJAx1Db6）。所以只有 legacy 单卡语义才复位。
  if (webview_ != nullptr &&
      layer_origin == RevealLayerOrigin::kCursorSingleCard) {
    webview_->ExecuteScript(
        L"(function(){var h=window.__globalLookupHost;"
        L"if(h&&typeof h.resetLayerOffsetForLegacyReveal==='function'){"
        L"h.resetLayerOffsetForLegacyReveal();}})();",
        nullptr);
  }
  // BUG-1479：只设一次不够——同置顶带里「最后一次 SetWindowPos 的赢」，
  // 而大量 galgame 会周期性重申自己的置顶。
  StartTopmostGuard();
  // Arm the click-outside dismiss only now that the card is on-screen (skip our
  // own process so interacting with the card / main window does not close it).
  s_hook_owner_ = this;
  if (foreground_hook_ == nullptr) {
    foreground_hook_ = SetWinEventHook(
        EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, nullptr,
        &GlobalLookupWindow::ForegroundHookProc, 0, 0,
        WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  }
  // BUG-1048 — 钩子跑在专用线程上（见 low_level_mouse_hook.h）：装在 platform 线程
  // 时，全系统每个鼠标事件都要排在 Flutter 的帧后面，游戏里鼠标一动就卡。
  if (!prearm_direct_click_swallow) {
    fushi::ArmLowLevelMouseHook(hwnd_);
    mouse_hook_armed_ = true;
  }
  // BUG-2613 — 卡片上屏即登记为覆盖窗口：落在卡上的物理左键要向注入侧发布
  // Popup 护盾请求，采样型引擎（HUNEX/Leaf 的 GetAsyncKeyState、SGRE 的
  // DirectInput）才不会把点卡当成点游戏。没有 galgame 会话时登记是空操作。
  fushi::RegisterOverlayClickShield(hwnd_);
  // 投影：上面 SetWindowPos 触发的 WM_WINDOWPOSCHANGED 到达时 revealed_ 还是
  // false（置位在其后），漏斗那次同步判为隐藏——首帧必须在标志置位后显式补一次。
  SyncShadow();
}

void GlobalLookupWindow::RevealStack(int dx, int dy, int width, int height,
                                     double bbox_left, double bbox_top,
                                     int64_t geometry_epoch) {
  if (!OwnsLiveWindow() || !reveal_state_.CanReveal(capture_suppressed_) ||
      !BeginGeometryRequest(geometry_epoch) || width <= 0 || height <= 0) {
    return;
  }
  if (shell_rects_css_.empty() && pending_shell_rects_css_.empty()) {
    NativeGlog("lookup revealStack declined: no card geometry");
    Hide(true);
    return;
  }
  if (webview_ == nullptr && shell_rects_css_.empty()) {
    NativeGlog("lookup revealStack declined: webview unavailable");
    Hide(true);
    return;
  }
  // The window moves to (cursor + dx, cursor + dy) and grows to the bbox size.
  // The host (global_lookup_host.js) shifted its layer by (-bbox.left, -bbox.top)
  // so the ROOT card stays pinned at the cursor while the whole cascade fits in
  // the window. Clamp to the cursor monitor work area like Reveal/ResizeTo.
  int x = pending_x_ + dx;
  int y = pending_y_ + dy;
  const int intended_x = x;
  const int intended_y = y;
  POINT cursor = {pending_x_, pending_y_};
  HMONITOR monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(mi);
  if (GetMonitorInfo(monitor, &mi)) {
    const int work_w = mi.rcWork.right - mi.rcWork.left;
    const int work_h = mi.rcWork.bottom - mi.rcWork.top;
    width = width < work_w ? width : work_w;
    height = height < work_h ? height : work_h;
    if (x + width > mi.rcWork.right) x = mi.rcWork.right - width;
    if (y + height > mi.rcWork.bottom) y = mi.rcWork.bottom - height;
    if (x < mi.rcWork.left) x = mi.rcWork.left;
    if (y < mi.rcWork.top) y = mi.rcWork.top;
  }
  if (width <= 0 || height <= 0) {
    return;
  }
  bool consume_armed = false;
  if (pending_outside_click_owner_ != nullptr) {
    consume_armed = fushi::ArmLowLevelMouseHookAndWait(
        hwnd_, pending_outside_click_owner_);
    if (!consume_armed) {
      RollBackRevealArm();
      if (fushi::LowLevelMouseWheelSourceRequired(pending_outside_click_owner_)) {
        Hide();
        NativeGlog("lookup revealStack declined: wheel source not acknowledged");
        return;
      }
      NativeGlog("attached desktop revealStack: consume-owner arm was not acknowledged; falling back to pass-through arm");
    }
  }
  if (fushi::global_lookup::ShouldUseEmptyHitRegionWhilePendingCommit(
          !shell_rects_css_.empty(), shell_geometry_pending_, resizing_)) {
    // Install an empty hit region BEFORE moving onto the desktop (even if
    // SetWindowPos keeps the same size and emits no WM_SIZE). Once
    // commitLayerShift acknowledges true, FinalizePendingShellGeometry swaps in
    // the exact rounded shell-union HRGN.
    ApplyRoundedRegion();
  }
  if (!SetWindowPos(hwnd_, HWND_TOPMOST, x, y, width, height,
                    SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_SHOWWINDOW)) {
    if (consume_armed) {
      RollBackRevealArm();
    }
    // A geometry epoch is an acknowledgement of the HWND bounds, not merely of
    // native control flow. Leave the host gate closed so the same epoch can be
    // retried instead of revealing into the preceding window rectangle.
    return;
  }
  ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  revealed_ = true;
  visible_ = true;
  offscreen_active_ = false;
  reveal_state_.MarkRevealed();
  // BUG-2651 — 选区若在卡片离屏期间就已存在，上屏这一刻补注册 Ctrl+C。
  UpdateCopyHotkey();
  // BUG-1479：只设一次不够——同置顶带里「最后一次 SetWindowPos 的赢」，
  // 而大量 galgame 会周期性重申自己的置顶。
  StartTopmostGuard();
  // TODO-1231 P2 — now that the window sits at the new bbox origin, tell the host
  // to apply the compensating layer shift (pin the ROOT card at the cursor while
  // the window covers the whole cascade). Done AFTER SetWindowPos so the window
  // move and the content shift are causally ordered (window first, content ~1
  // frame later) instead of the host shifting its layer a full Dart round-trip
  // BEFORE the window moved (the cross-vsync "几何跳动"). bbox_left/top are
  // window-local CSS px (the host negates them for the layer translate).
  // std::to_wstring on a double yields a plain decimal literal JS parses.
  //
  // BUG-859 — fold any work-area CLAMP delta into the layer shift. The clamp
  // above can silently move the window origin off the intended (pending + dx/dy)
  // position; the host's layer shift was computed against the INTENDED origin,
  // so an un-reported clamp shifted every card (root + nested) on screen by the
  // clamp amount. Adding the delta (converted to CSS px with this window's own
  // dpr, matching the host's coordinate scale) keeps on-screen positions exact:
  // screen = clampedOrigin + dpr·(−(bbox+delta) + shell) = intended + dpr·shell.
  // The Dart reserve-to-edge floor normally makes the clamp a no-op (delta 0 →
  // byte-identical script), so this only engages in the degraded cases (stale
  // work-area data, monitor scale changes mid-lookup).
  if (webview_ != nullptr) {
    const double dpr = GetDpiForWindow(hwnd_) / 96.0;
    const double clamp_dx_css = dpr > 0 ? (x - intended_x) / dpr : 0.0;
    const double clamp_dy_css = dpr > 0 ? (y - intended_y) / dpr : 0.0;
    std::wstring shift_script =
        L"window.__globalLookupHost && "
        L"window.__globalLookupHost.commitLayerShift(" +
        std::to_wstring(bbox_left + clamp_dx_css) + L", " +
        std::to_wstring(bbox_top + clamp_dy_css) + L", " +
        std::to_wstring(geometry_epoch) + L");";
    const RouteContext shifted_route = route_context_;
    const HRESULT shift_hr = webview_->ExecuteScript(
        shift_script.c_str(),
        Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
            [this, geometry_epoch, clamp_dx_css, clamp_dy_css, shifted_route](
                HRESULT error_code, LPCWSTR result_json) -> HRESULT {
              const bool same_route =
                  route_context_.source == shifted_route.source &&
                  route_context_.route_epoch == shifted_route.route_epoch &&
                  route_context_.lookup_epoch == shifted_route.lookup_epoch &&
                  !reveal_state_.route_dismissed;
              if (!same_route || !OwnsLiveWindow()) {
                return S_OK;
              }
              if (ScriptResultIsTrue(error_code, result_json)) {
                // Keep HRGN/shadow in the clamped HWND's coordinate system,
                // exactly matching commitLayerShift's adjusted DOM origin.
                FinalizePendingShellGeometry(geometry_epoch, clamp_dx_css,
                                             clamp_dy_css);
              } else if (fushi::global_lookup::ShouldRollbackOnCommitFailure(
                             !shell_rects_css_.empty(), geometry_epoch,
                             latest_geometry_epoch_, same_route,
                             capture_suppressed_)) {
                NativeGlog("lookup revealStack rollback: commitLayerShift "
                           "rejected or failed");
                Hide(true);
              }
              return S_OK;
            })
            .Get());
    if (FAILED(shift_hr)) {
      ReportOverlayError("overlay layer-shift ExecuteScript call failed",
                         shift_hr);
      if (fushi::global_lookup::ShouldRollbackOnCommitFailure(
              !shell_rects_css_.empty(), geometry_epoch, latest_geometry_epoch_,
              true, capture_suppressed_)) {
        Hide(true);
      }
    }
  }
  // Arm the click-outside dismiss hooks now that the stack is on-screen (the
  // first reveal arms; later resizes are idempotent re-arms).
  s_hook_owner_ = this;
  if (foreground_hook_ == nullptr) {
    foreground_hook_ = SetWinEventHook(
        EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, nullptr,
        &GlobalLookupWindow::ForegroundHookProc, 0, 0,
        WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  }
  // BUG-1048 — 钩子跑在专用线程上（见 low_level_mouse_hook.h）：装在 platform 线程
  // 时，全系统每个鼠标事件都要排在 Flutter 的帧后面，游戏里鼠标一动就卡。
  //
  // attached 表面打开的桌面 route（pending_outside_click_owner_ 非空）：点卡外
  // 关闭的 down/up 必须成对吞掉、不得推进游戏，改走与 direct galCard 同款的
  // 同步 Arm 已在上屏前完成；其它桌面 route 沿用异步 Arm。
  if (!consume_armed) {
    fushi::ArmLowLevelMouseHook(hwnd_);
  }
  mouse_hook_armed_ = true;
  // BUG-2613 — 与 Reveal 同一条登记（级联卡片是同一个 HWND 换区域，幂等）。
  fushi::RegisterOverlayClickShield(hwnd_);
  // 投影：与 Reveal 同因——上面 SetWindowPos 触发漏斗时 revealed_ 还是 false，
  // 标志置位后显式补一次，首帧才有影。
  SyncShadow();
}

void GlobalLookupWindow::SetOutsideClickConsumeOwner(HWND owner) {
  pending_outside_click_owner_ = owner;
}

void GlobalLookupWindow::ResizeTo(int width, int height) {
  if (!OwnsLiveWindow() || !IsShowing() || reveal_state_.route_dismissed ||
      width <= 0 || height <= 0) {
    return;
  }
  RECT rc;
  GetWindowRect(hwnd_, &rc);
  int x = rc.left;
  int y = rc.top;

  HMONITOR monitor = MonitorFromWindow(hwnd_, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(mi);
  if (GetMonitorInfo(monitor, &mi)) {
    const int work_w = mi.rcWork.right - mi.rcWork.left;
    const int work_h = mi.rcWork.bottom - mi.rcWork.top;
    width = width < work_w ? width : work_w;
    height = height < work_h ? height : work_h;
    if (x + width > mi.rcWork.right) {
      x = mi.rcWork.right - width;
    }
    if (y + height > mi.rcWork.bottom) {
      y = mi.rcWork.bottom - height;
    }
    if (x < mi.rcWork.left) x = mi.rcWork.left;
    if (y < mi.rcWork.top) y = mi.rcWork.top;
  }
  SetWindowPos(hwnd_, HWND_TOPMOST, x, y, width, height,
               SWP_NOACTIVATE | SWP_NOOWNERZORDER);
}

bool GlobalLookupWindow::ResizeOffscreen(int width, int height) {
  if (hwnd_ == nullptr || width <= 0 || height <= 0) {
    return false;
  }
  // ResizeTo deliberately clamps its current rectangle into the nearest
  // monitor's work area. That is correct for desktop overlays, but it moves the
  // galgame capture surface from OffscreenX() back onto the desktop. Keep this
  // HWND shown (WebView2 must continue laying out and painting for capture),
  // while parking it outside the virtual desktop and keeping reveal semantics
  // explicitly false.
  if (!SetWindowPos(hwnd_, HWND_TOPMOST, OffscreenX(), 0, width, height,
                    SWP_NOACTIVATE | SWP_NOOWNERZORDER)) {
    return false;
  }
  visible_ = false;
  revealed_ = false;
  offscreen_active_ = true;
  return true;
}

void GlobalLookupWindow::ResizeStackForGal(int dx, int dy, int width,
                                            int height, double bbox_left,
                                            double bbox_top,
                                            int64_t geometry_epoch,
                                            int root_height) {
  if (!reveal_state_.CanReveal(capture_suppressed_) ||
      !BeginGeometryRequest(geometry_epoch)) {
    return;
  }
  // 游戏内嵌查词耗时诊断：Dart 的 revealStack 何时真正到达平台线程、对应脚本何时在
  // 页面里执行完，两个 QPC 微秒读数与 gal-latency 行同一时钟。
  const uint64_t resize_enter_qpc_us = fushi_voice_hook::QpcMicrosNow();
  NativeGlog("gal resize enter epoch=" + std::to_string(geometry_epoch) +
             " qpc=" + std::to_string(resize_enter_qpc_us));
  // BUG-2921 — 根卡实测高度随每次 revealStack 到达（0 = 旧 Dart 未上报），贴字形时用它
  // 而不是 union 高度。
  if (root_height > 0) {
    direct_root_height_ = root_height;
  }
  // BUG-1835 — layout already used the FULL game viewport; width/height is the
  // resulting all-card union, not the single-card cap. If direct composition is
  // active, resize/reposition the currently visible HWND around the frozen root
  // anchor and never park it at OffscreenX between nested frames. Before direct
  // activation (or in bitmap fallback), the same geometry is prepared off-screen.
  const bool was_direct_visible = direct_process_client_active_ && visible_ &&
                                  revealed_ && hwnd_ != nullptr &&
                                  IsWindowVisible(hwnd_);
  bool resized_in_place = false;
  bool transient_direct_failure = false;
  if (was_direct_visible &&
      (direct_game_hwnd_ == nullptr || !IsWindow(direct_game_hwnd_) ||
       direct_view_width_ == 0 || direct_view_height_ == 0 || width <= 0 ||
       height <= 0)) {
    transient_direct_failure = true;
  } else if (was_direct_visible) {
    RECT client = {};
    POINT origin = {0, 0};
    if (!GetClientRect(direct_game_hwnd_, &client) ||
        !ClientToScreen(direct_game_hwnd_, &origin)) {
      transient_direct_failure = true;
    } else {
      const int client_width = client.right - client.left;
      const int client_height = client.bottom - client.top;
      if (client_width <= 0 || client_height <= 0) {
        transient_direct_failure = true;
      }
      // 与 PresentDirect 同一套映射：画布等比缩放进客户区并居中，只换算位置，卡片
      // 保持自身物理像素。缩放 HWND 才会 WM_SIZE -> put_Bounds 让 Chromium 重排，
      // 这里不缩放，所以非 1:1 也是安全的（1:1 时 scale==1、信箱边为 0——那是映射的
      // 恒等性质，不代表落点不变，见 gal_direct_card_geometry.h 头部的对照表）。
      const double scale = fushi::gal_direct_card_geometry::CanvasToClientScale(
          client_width, client_height, direct_view_width_, direct_view_height_);
      if (!transient_direct_failure && scale <= 0.0) {
        transient_direct_failure = true;
      }
      if (!transient_direct_failure) {
        const double content_left =
            fushi::gal_direct_card_geometry::LetterboxOffset(
                client_width, direct_view_width_, scale);
        const double content_top =
            fushi::gal_direct_card_geometry::LetterboxOffset(
                client_height, direct_view_height_, scale);
        const int screen_width = std::max(1, width);
        const int screen_height = std::max(1, height);
        // 嵌套 resize 必须复用 present 时的同一贴附基准，否则同一次查词里卡片会跳位。
        // BUG-2921 — 贴字形的是根卡：union 原点由根卡位置 + bbox 偏移推出，绝不拿
        // union 尺寸重新贴字形（那会在子卡出现时把根卡整体挪走）。
        int clamped_x = 0;
        int clamped_y = 0;
        if (direct_glyph_valid_ && direct_root_pin_valid_) {
          const auto placed =
              fushi::gal_direct_card_geometry::PlaceDirectUnionAroundRoot(
                  direct_glyph_left_, direct_glyph_top_, direct_glyph_width_,
                  direct_glyph_height_, direct_root_width_,
                  direct_root_height_, direct_root_local_left_,
                  direct_root_local_top_, dx, dy, screen_width, screen_height,
                  client_width, client_height);
          clamped_x = placed.union_x;
          clamped_y = placed.union_y;
        } else {
          const double local_x =
              content_left + (direct_root_anchor_x_ + dx) * scale;
          const double local_y =
              content_top + (direct_root_anchor_y_ + dy) * scale;
          clamped_x = fushi::gal_direct_card_geometry::ClampDirectCardOrigin(
              local_x, screen_width, client_width);
          clamped_y = fushi::gal_direct_card_geometry::ClampDirectCardOrigin(
              local_y, screen_height, client_height);
        }
        const int screen_x = origin.x + clamped_x;
        const int screen_y = origin.y + clamped_y;
        if (SetWindowPos(hwnd_, HWND_TOPMOST, screen_x, screen_y, screen_width,
                         screen_height,
                         SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_SHOWWINDOW)) {
          pending_x_ = screen_x;
          pending_y_ = screen_y;
          visible_ = true;
          revealed_ = true;
          offscreen_active_ = false;
          resized_in_place = true;
          UpdateCopyHotkey();  // BUG-2651 — 同上屏补注册。
        } else {
          transient_direct_failure = true;
        }
      }
    }
  }
  if (!resized_in_place) {
    if (was_direct_visible) {
      // 失败绝不能把还活着的直连 HWND 停到 OffscreenX：那就是用户报过的整卡闪烁。
      // 现在非 1:1 已由几何映射直接支持，剩下的只有可在有界重试里自愈的瞬时 Win32
      // 失败（窗口查询或 SetWindowPos），所以保留旧 HWND 等下一拍。
      if (transient_direct_failure) {
        NativeGlog(
            "gal direct resize retained old HWND: transient game-window query "
            "or SetWindowPos failure");
      }
      return;
    }
    direct_process_client_active_ = false;
    direct_game_hwnd_ = nullptr;
    if (!ResizeOffscreen(width, height)) {
      return;
    }
  }
  if (hwnd_ == nullptr || width <= 0 || height <= 0 || webview_ == nullptr) {
    return;
  }
  // shellRects can change while the HWND bbox stays identical, in which case
  // Win32 may emit no useful resize notification. With pending geometry this is
  // a cheap deferred sync; the ExecuteScript completion below performs the one
  // real final sync. Without pending geometry it keeps the existing same-bbox
  // shadow/Z-order guarantee.
  if (resized_in_place) {
    SyncShadow();
  }
  // Only successful direct/off-screen HWND geometry becomes the anchor truth
  // used by a later direct presentation. A failed epoch must preserve the last
  // committed root/bbox relationship.
  direct_bbox_dx_ = dx;
  direct_bbox_dy_ = dy;
  // Nested cards share the normal popup renderer. Their union may extend beyond
  // the root card inside the FULL game viewport, so both output modes need the
  // same compensating layer translation. In direct-active mode the HWND has just
  // expanded/repositioned in place around the frozen root; in bitmap fallback it
  // remains at OffscreenX. Neither path applies a desktop monitor-clamp delta.
  const std::wstring route_script =
      L"{source:'" + Utf8ToWide(route_context_.source) +
      L"',routeEpoch:" + std::to_wstring(route_context_.route_epoch) +
      L",lookupEpoch:" + std::to_wstring(route_context_.lookup_epoch) + L"}";
  // Keep an inline double-rAF fallback for a WebView that is still running the
  // previous host asset during an app update/hot restart.  A guarded no-op here
  // would be fatal for galCard: Dart has already committed this resize and is
  // waiting exclusively for captureReady, so its old reveal safety cannot fire.
  // The fallback preserves the old commitLayerShift when present, then posts the
  // same route-stamped message after a paint opportunity.  The production path
  // remains the host helper, which additionally rejects a stale active route.
  std::wstring shift_script =
      L"(function(host,route,w,h,epoch){"
      L"if(host&&typeof host.commitLayerShiftAndArmCapture==='function'){"
      L"var helperAccepted=host.commitLayerShiftAndArmCapture(" +
      std::to_wstring(bbox_left) + L"," + std::to_wstring(bbox_top) +
      L",route,w,h,epoch);if(helperAccepted!==false)return;}"
      L"if(host&&typeof host.commitLayerShift==='function'){var accepted=host.commitLayerShift(" +
      std::to_wstring(bbox_left) + L"," + std::to_wstring(bbox_top) +
      L",epoch);if(accepted===false)return;}"
      L"var token=(window.__fushiGalCaptureReadyToken||0)+1;"
      L"window.__fushiGalCaptureReadyToken=token;"
      L"var done=false;var timer=null;"
      L"var post=function(){if(done||window.__fushiGalCaptureReadyToken!==token)"
      L"return;done=true;if(timer!==null&&typeof window.clearTimeout==='function')"
      L"{try{window.clearTimeout(timer);}catch(e){}timer=null;}"
      L"try{window.chrome.webview.postMessage({"
      L"handler:'captureReady',args:[w,h,epoch],__source:route.source,"
      L"__routeEpoch:route.routeEpoch,__lookupEpoch:route.lookupEpoch});"
      L"}catch(e){}};"
      L"if(typeof window.setTimeout==='function'){"
      L"try{timer=window.setTimeout(post,120);}catch(e){timer=null;}}"
      L"if(typeof window.requestAnimationFrame==='function'){"
      L"try{window.requestAnimationFrame(function(){"
      L"try{window.requestAnimationFrame(post);}catch(e){post();}});"
      L"}catch(e){post();}}else{post();}"
      L"})(window.__globalLookupHost," +
      route_script + L"," + std::to_wstring(width) + L"," +
      std::to_wstring(height) + L"," + std::to_wstring(geometry_epoch) +
      L");";
  // ExecuteScript completion only proves that JavaScript ran, not that WebView2
  // presented the shifted layer. The host posts captureReady after two
  // animation frames (with a bounded fallback when an off-screen WebView2
  // suspends rAF); WebMessageReceived commits the matching HRGN/shadow
  // immediately before forwarding that paint-ready ack to Dart.
  const HRESULT shift_hr = webview_->ExecuteScript(
      shift_script.c_str(),
      Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
          [geometry_epoch, resize_enter_qpc_us](HRESULT, LPCWSTR) -> HRESULT {
            const uint64_t done = fushi_voice_hook::QpcMicrosNow();
            NativeGlog("gal resize script done epoch=" +
                       std::to_string(geometry_epoch) + " after_us=" +
                       std::to_string(done - resize_enter_qpc_us));
            return S_OK;
          })
          .Get());
  if (FAILED(shift_hr)) {
    ReportOverlayError("gal layer-shift ExecuteScript call failed", shift_hr);
  }
}

// BUG-1479 — 显示期间周期性重申置顶。
namespace {
constexpr UINT_PTR kTopmostGuardTimerId = 0xA11D;
// 800ms：够快到用户看不出被压过（游戏重申置顶通常在切场景/取焦点时），
// 又慢到一次 SetWindowPos 的开销可以忽略。
constexpr UINT kTopmostGuardIntervalMs = 800;
}  // namespace

void GlobalLookupWindow::ReassertTopmost() {
  if (hwnd_ == nullptr || !IsShowing()) {
    return;
  }
  // 打字时不重申：同置顶带里会反复盖住输入法候选窗。
  if (text_input_active_) {
    return;
  }
  SetWindowPos(hwnd_, HWND_TOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
}

void GlobalLookupWindow::StartTopmostGuard() {
  if (hwnd_ == nullptr || topmost_guard_timer_ != 0) {
    return;
  }
  topmost_guard_timer_ =
      SetTimer(hwnd_, kTopmostGuardTimerId, kTopmostGuardIntervalMs, nullptr);
}

void GlobalLookupWindow::StopTopmostGuard() {
  if (hwnd_ == nullptr || topmost_guard_timer_ == 0) {
    return;
  }
  KillTimer(hwnd_, kTopmostGuardTimerId);
  topmost_guard_timer_ = 0;
}

void GlobalLookupWindow::SetBlockCapture(bool block) {
  block_capture_ = block;
  ApplyBlockCapture();
}

void GlobalLookupWindow::ApplyBlockCapture() {
  if (hwnd_ == nullptr) {
    return;
  }
  // 投影窗与锚窗联动排除捕获：录屏里"凭空一圈影子"同样泄露卡片轮廓。
  shadow_.SetBlockCapture(block_capture_);
  // WDA_EXCLUDEFROMCAPTURE：窗口对用户可见但从截图 / 录屏 / 屏幕共享里排除
  // （查词内容不外泄）。Win10<2004 该值不被支持 -> API 失败，回退 WDA_MONITOR
  // （被捕获处画成黑块，同样不泄露内容）。关闭时 WDA_NONE 恢复正常可截。
  if (!block_capture_) {
    SetWindowDisplayAffinity(hwnd_, WDA_NONE);
    return;
  }
  if (!SetWindowDisplayAffinity(hwnd_, WDA_EXCLUDEFROMCAPTURE)) {
    SetWindowDisplayAffinity(hwnd_, WDA_MONITOR);
  }
}

void GlobalLookupWindow::Hide(bool notify) {
  lookup_pinned_ = false;
  // 正在卡里打字就关窗：前台先交还原程序再藏，否则系统会从 Z 序里另挑一个窗口激活。
  EndTextInput();
  // Capture BEFORE clearing: the HiddenCallback must only fire on a transition
  // FROM on-screen (was_showing) so a double dismiss (mouse hook then foreground
  // hook, both fire on one click-outside) does not double-notify Dart.
  const bool was_showing = visible_ || offscreen_active_;
  const bool was_pending_reveal = reveal_state_.MarkHide(notify);
  const RouteContext hidden_route = route_context_;
  NativeGlog("lookup hide tick=" + std::to_string(GetTickCount64()) +
             " notify=" + std::to_string(notify ? 1 : 0) +
             " was_showing=" + std::to_string(was_showing ? 1 : 0) +
             " armed=" + std::to_string(mouse_hook_armed_ ? 1 : 0));
  // A genuine/programmatic dismissal wins over a pending capture restore.  Do
  // this before clearing visible_ so RestoreAfterCapture can never reopen a
  // card that was dismissed while the screenshot was in flight.
  CancelCaptureSuppression();
  visible_ = false;
  revealed_ = false;
  offscreen_active_ = false;
  direct_process_client_active_ = false;
  direct_game_hwnd_ = nullptr;
  // BUG-749 — drop the per-shell region rects: the next lookup renders a new
  // cascade and re-posts fresh rects (the host resets its de-dup key in
  // beginLookup), so a stale region can never clip the next card.
  shell_rects_css_.clear();
  ClearPendingShellGeometry();
  // attached 表面设置的 consume owner 只活一次查词：Hide 即清，下一次普通桌面
  // 查词（不设 owner）绝不能继承上一次的游戏 HWND 去吞点击。窗口属性
  // （kConsumeOutsideOwnerProperty）由 DisarmLowLevelMouseHook 一并撤销。
  pending_outside_click_owner_ = nullptr;
  ReleaseDismissHooks();
  StopTopmostGuard();
  // BUG-2651 — 卡片一离屏就交还 Ctrl+C（visible_ 已清，UpdateCopyHotkey 必然注销）：
  // 隐藏的卡片绝不能继续截走用户在别的应用里的复制。菜单还开着（例如用户 Alt+Tab
  // 走了）就一并收起，别留一个宿主已隐藏的孤儿菜单。
  UpdateCopyHotkey();
  if (context_menu_active_) {
    EndMenu();
  }
  expected_foreground_return_ = nullptr;
  // 投影窗随卡片同步隐藏（WM_WINDOWPOSCHANGED 也会兜到，这里显式先藏，
  // 避免"卡没了影子晚一拍"）。
  shadow_.Hide();
  if (OwnsLiveWindow()) {
    ShowWindow(hwnd_, SW_HIDE);
    // Clearing the C++ vectors does not remove the HRGN that user32 took
    // ownership of. Remove it while hidden so a same-size fresh lookup cannot
    // inherit a deep-stack clip when no WM_SIZE is generated.
    SetWindowRgn(hwnd_, nullptr, FALSE);
  }
  // TODO-1233 -- tell Dart the overlay dismissed. The foreground hook, the
  // click-outside mouse hook and the JS 'dismiss'/'tapOutside' path all funnel
  // through Hide() (notify defaults true), so this is the single dismissal
  // funnel. The programmatic reset that GlobalLookupController runs right BEFORE
  // a fresh lookup passes notify=false, so the between-lookups collapse to
  // known-hidden never looks like a user dismissal (which would spuriously
  // resume a paused video mid re-lookup). Fires on the platform thread (hooks
  // post to the creating thread's loop; the JS path is already there), so the
  // channel InvokeMethod wired to this callback is safe.
  if (notify && was_showing && hidden_cb_) {
    hidden_cb_(hidden_route);
  } else if (notify && was_pending_reveal && hidden_cb_) {
    // Issue #6309: a desktop lookup canceled during the 0..150ms pre-reveal
    // window must still notify Dart once so its active route and timers retire.
    hidden_cb_(hidden_route);
  }
}

bool GlobalLookupWindow::IsShowing() const {
  // OwnsLiveWindow() (not a bare hwnd_ != nullptr) so a dangling/recycled handle
  // can never report the overlay as showing — otherwise Dart's re-check skips
  // the rebuild and renders into a window that no longer exists.
  return visible_ && OwnsLiveWindow() && IsWindowVisible(hwnd_);
}

HWND GlobalLookupWindow::TopmostCeilingHandle() const {
  // 复用 IsShowing() 的 OwnsLiveWindow 判据：句柄悬空 / 被系统回收时返回 nullptr，
  // 否则调用方会把台词浮窗插到一个已经不存在的窗口下面（SetWindowPos 对失效句柄
  // 不抛异常，只是静默失败——浮窗于是一次都没被抬起来）。
  return IsShowing() ? hwnd_ : nullptr;
}

bool GlobalLookupWindow::CaptureRouteIsCurrent() const {
  return route_context_bound_ &&
         capture_route_.source == route_context_.source &&
         capture_route_.route_epoch == route_context_.route_epoch &&
         capture_route_.lookup_epoch == route_context_.lookup_epoch;
}

void GlobalLookupWindow::CancelCaptureSuppression() {
  capture_suppressed_ = false;
  capture_was_window_visible_ = false;
  capture_generation_ = 0;
  capture_route_ = RouteContext{};
}

bool GlobalLookupWindow::SuspendForCapture(int64_t capture_generation) {
  if (capture_generation <= 0 || !route_context_bound_) {
    return false;
  }
  if (capture_suppressed_) {
    return capture_generation_ == capture_generation &&
           CaptureRouteIsCurrent();
  }

  capture_generation_ = capture_generation;
  capture_route_ = route_context_;
  capture_was_window_visible_ =
      OwnsLiveWindow() && IsWindowVisible(hwnd_) != FALSE;
  capture_suppressed_ = true;

  // The shadow is a separate top-level HWND and must leave the compositor in
  // the same transaction as the card, otherwise a captured frame can retain a
  // one-frame outline even though the WebView itself is gone.
  shadow_.Hide();
  if (OwnsLiveWindow()) {
    ShowWindow(hwnd_, SW_HIDE);
  }
  const HRESULT barrier = DwmFlush();
  if (FAILED(barrier)) {
    // A failed barrier cannot prove screenshot cleanliness.  Restore the exact
    // card immediately and make the mining caller fail closed.
    if (capture_was_window_visible_ && CaptureRouteIsCurrent() &&
        OwnsLiveWindow() && visible_ && revealed_) {
      ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
      SyncShadow();
    }
    CancelCaptureSuppression();
    return false;
  }
  return true;
}

bool GlobalLookupWindow::RestoreAfterCapture(int64_t capture_generation,
                                             HWND return_foreground) {
  if (!capture_suppressed_ || capture_generation <= 0 ||
      capture_generation_ != capture_generation || !CaptureRouteIsCurrent()) {
    return false;
  }
  const bool restore = capture_was_window_visible_ && OwnsLiveWindow() &&
                       visible_ && revealed_;
  CancelCaptureSuppression();
  // 反馈 6RETmKY1TH：先交还前台、再放回卡片（SW_SHOWNOACTIVATE 不改前台）。前台
  // 已经是它（主窗收起时系统已按 Z 序交给它）就不再调，免得登记一个等不来的放行。
  if (return_foreground != nullptr && IsWindow(return_foreground) &&
      GetForegroundWindow() != return_foreground) {
    expected_foreground_return_ = return_foreground;
    if (!SetForegroundWindow(return_foreground)) {
      expected_foreground_return_ = nullptr;
    }
  }
  if (restore) {
    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
    ReassertTopmost();
    SyncShadow();
  }
  return SUCCEEDED(DwmFlush());
}

std::wstring GlobalLookupWindow::LoadAdapterScript() const {
  if (popup_assets_dir_.empty()) {
    return std::wstring();
  }
  std::wstring path = popup_assets_dir_ + L"\\popup_bridge_adapter.js";
  std::ifstream file(path.c_str(), std::ios::binary);
  if (!file) {
    return std::wstring();
  }
  std::ostringstream ss;
  ss << file.rdbuf();
  return Utf8ToWide(ss.str());
}

// TODO-867 P3c — load the app-OUTSIDE nested-stack host script. Injected into
// the top-level WebView2 document (global_lookup_host.html) so
// window.__globalLookupHost.renderStack exists; the single-frame and nested
// lookups both render through the host iframe stack (no top-level direct
// renderPopup). Mirrors LoadAdapterScript exactly (read + UTF8->Wide).
std::wstring GlobalLookupWindow::LoadHostScript() const {
  if (popup_assets_dir_.empty()) {
    return std::wstring();
  }
  std::wstring path = popup_assets_dir_ + L"\\global_lookup_host.js";
  std::ifstream file(path.c_str(), std::ios::binary);
  if (!file) {
    return std::wstring();
  }
  std::ostringstream ss;
  ss << file.rdbuf();
  return Utf8ToWide(ss.str());
}

// TODO-1153 -- single failure sink for the overlay WebView2 bring-up. Writes the
// message + HRESULT (hex) to the native diagnostic log AND routes it to Dart's
// ErrorLogService via the error callback (wired in RegisterGlobalLookupChannel),
// so an app-external "no popup" failure is user-visible/diagnosable exactly like
// the TODO-1086 hotkey-registration failure, instead of being silently dropped.
// Runs on the platform thread (WebView2 posts completion callbacks to the
// creating thread's loop), so invoking the channel callback here is safe.
void GlobalLookupWindow::ReportOverlayError(const std::string& message,
                                            HRESULT hr) {
  char hr_buf[16];
  _snprintf_s(hr_buf, sizeof(hr_buf), _TRUNCATE, "0x%08lX",
              static_cast<unsigned long>(hr));
  const std::string full = message + " hr=" + hr_buf;
  NativeGlog(full);
  if (error_cb_) {
    error_cb_(full);
  }
}

// 背景逐像素透明 — 建 D3D11 + DirectComposition 设备（无需 HWND，可在建窗前探测
// 能力）。硬件设备失败回退 WARP（远程桌面/无 GPU），仍失败则整条回退 windowed
// （composition_active_=false），面板照常工作、只是不透明。幂等（已建则直接 true）。
bool GlobalLookupWindow::InitCompositionDevice() {
  if (dcomp_device_ != nullptr) {
    return true;
  }
  const UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
  D3D_FEATURE_LEVEL feature_level = D3D_FEATURE_LEVEL_11_0;
  HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
                                 flags, nullptr, 0, D3D11_SDK_VERSION,
                                 &d3d_device_, &feature_level, nullptr);
  if (FAILED(hr) || d3d_device_ == nullptr) {
    // 无硬件 GPU / 远程桌面：WARP 软件设备兜底。
    hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, flags,
                           nullptr, 0, D3D11_SDK_VERSION, &d3d_device_,
                           &feature_level, nullptr);
  }
  if (FAILED(hr) || d3d_device_ == nullptr) {
    ReportOverlayError("composition: D3D11CreateDevice failed", hr);
    return false;
  }
  wil::com_ptr<IDXGIDevice> dxgi_device;
  hr = d3d_device_->QueryInterface(IID_PPV_ARGS(&dxgi_device));
  if (FAILED(hr) || dxgi_device == nullptr) {
    ReportOverlayError("composition: QI IDXGIDevice failed", hr);
    d3d_device_ = nullptr;
    return false;
  }
  hr = DCompositionCreateDevice(dxgi_device.get(),
                                IID_PPV_ARGS(&dcomp_device_));
  if (FAILED(hr) || dcomp_device_ == nullptr) {
    ReportOverlayError("composition: DCompositionCreateDevice failed", hr);
    d3d_device_ = nullptr;
    dcomp_device_ = nullptr;
    return false;
  }
  return true;
}

// 背景逐像素透明 — 为已创建的 hwnd_ 建 DComp target + 承载 WebView 的根 visual。
// composition controller 的 put_RootVisualTarget 挂到这个 visual，Commit 后透明像素
// 上桌面。幂等。失败返回 false（调用方回退 / 报错）。
bool GlobalLookupWindow::EnsureCompositionTargetVisual() {
  if (dcomp_device_ == nullptr || hwnd_ == nullptr) {
    return false;
  }
  if (dcomp_target_ != nullptr && dcomp_visual_ != nullptr) {
    return true;
  }
  HRESULT hr =
      dcomp_device_->CreateTargetForHwnd(hwnd_, TRUE, &dcomp_target_);
  if (FAILED(hr) || dcomp_target_ == nullptr) {
    ReportOverlayError("composition: CreateTargetForHwnd failed", hr);
    return false;
  }
  hr = dcomp_device_->CreateVisual(&dcomp_visual_);
  if (FAILED(hr) || dcomp_visual_ == nullptr) {
    ReportOverlayError("composition: CreateVisual failed", hr);
    return false;
  }
  dcomp_target_->SetRoot(dcomp_visual_.get());
  return true;
}

DWORD GlobalLookupWindow::OverlayCreateExStyle() {
  // 背景逐像素透明：composition 请求下先探测 D3D11+DComp 设备能力（无需 HWND），
  // 成功才带 WS_EX_NOREDIRECTIONBITMAP（无重定向表面，透明像素经 DComp 上桌面）。
  // 探测失败回退 composition_active_=false（windowed），面板不透明但照常工作。
  if (composition_mode_ && !composition_active_) {
    composition_active_ = InitCompositionDevice();
  }
  return WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE |
         (composition_active_ ? WS_EX_NOREDIRECTIONBITMAP : 0);
}

// 背景逐像素透明（composition）— 把本窗收到的鼠标消息转发给 composition controller。
// windowed 模式 WebView2 子窗自动收输入，不走这里。坐标：非滚轮消息 lParam 已是
// 客户区物理像素（窗口 per-monitor DPI 感知，bounds 用 RAW_PIXELS，客户区=WebView 坐标）；
// 滚轮消息 lParam 是屏幕坐标，需 ScreenToClient。virtualKeys 与 MK_* 位值一一对应，
// 直接 cast。mouseData：滚轮=WHEEL_DELTA 倍数，其余 0。
void GlobalLookupWindow::ForwardCompositionMouse(UINT message, WPARAM wparam,
                                                 LPARAM lparam) {
  if (composition_controller_ == nullptr) {
    return;
  }
  const bool is_wheel =
      (message == WM_MOUSEWHEEL || message == WM_MOUSEHWHEEL);
  POINT point{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
  UINT32 mouse_data = 0;
  COREWEBVIEW2_MOUSE_EVENT_KIND kind = COREWEBVIEW2_MOUSE_EVENT_KIND_MOVE;
  if (is_wheel) {
    ScreenToClient(hwnd_, &point);  // 滚轮 lParam 是屏幕坐标。
    mouse_data =
        static_cast<UINT32>(GET_WHEEL_DELTA_WPARAM(wparam));
    kind = (message == WM_MOUSEWHEEL)
               ? COREWEBVIEW2_MOUSE_EVENT_KIND_WHEEL
               : COREWEBVIEW2_MOUSE_EVENT_KIND_HORIZONTAL_WHEEL;
  } else {
    switch (message) {
      case WM_MOUSEMOVE:
        kind = COREWEBVIEW2_MOUSE_EVENT_KIND_MOVE;
        break;
      case WM_LBUTTONDOWN:
        kind = COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_DOWN;
        break;
      case WM_LBUTTONUP:
        kind = COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_UP;
        break;
      case WM_LBUTTONDBLCLK:
        kind = COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_DOUBLE_CLICK;
        break;
      case WM_RBUTTONDOWN:
        kind = COREWEBVIEW2_MOUSE_EVENT_KIND_RIGHT_BUTTON_DOWN;
        break;
      case WM_RBUTTONUP:
        kind = COREWEBVIEW2_MOUSE_EVENT_KIND_RIGHT_BUTTON_UP;
        break;
      case WM_MBUTTONDOWN:
        kind = COREWEBVIEW2_MOUSE_EVENT_KIND_MIDDLE_BUTTON_DOWN;
        break;
      case WM_MBUTTONUP:
        kind = COREWEBVIEW2_MOUSE_EVENT_KIND_MIDDLE_BUTTON_UP;
        break;
      default:
        return;
    }
  }
  const auto keys = static_cast<COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS>(
      GET_KEYSTATE_WPARAM(wparam));
  composition_controller_->SendMouseInput(kind, keys, mouse_data, point);
}

// BUG-2770 — 触屏 / 触控笔。composition 窗口没有子 HWND，手指落在卡片上时本窗先收
// WM_POINTER*；交给 DefWindowProc 的话系统把它提升成鼠标消息，经上面的
// SendMouseInput 进页面后 pointerType 恒为 'mouse'：popup.js 的触摸手势（下拉 / 横滑
// 关闭、手指滚动）全部认不出来，关闭偏好也按鼠标那半判。这里改把触摸 / 触控笔原样
// 经 SendPointerInput 送进 WebView2（WebView2 官方 ViewComponent::OnPointerMessage
// 同款），处理掉的消息不再提升，鼠标路径保持不变。
bool GlobalLookupWindow::ForwardCompositionPointer(UINT message,
                                                   WPARAM wparam) {
  if (!composition_active_ || composition_controller_ == nullptr ||
      env_ == nullptr || hwnd_ == nullptr) {
    return false;
  }
  // COREWEBVIEW2_POINTER_EVENT_KIND 的取值就是对应的 WM_POINTER* 消息号。
  static_assert(COREWEBVIEW2_POINTER_EVENT_KIND_DOWN == WM_POINTERDOWN,
                "pointer event kind drift");
  static_assert(COREWEBVIEW2_POINTER_EVENT_KIND_UPDATE == WM_POINTERUPDATE,
                "pointer event kind drift");
  static_assert(COREWEBVIEW2_POINTER_EVENT_KIND_UP == WM_POINTERUP,
                "pointer event kind drift");
  static_assert(COREWEBVIEW2_POINTER_EVENT_KIND_ENTER == WM_POINTERENTER,
                "pointer event kind drift");
  static_assert(COREWEBVIEW2_POINTER_EVENT_KIND_LEAVE == WM_POINTERLEAVE,
                "pointer event kind drift");
  if (message != WM_POINTERDOWN && message != WM_POINTERUPDATE &&
      message != WM_POINTERUP && message != WM_POINTERENTER &&
      message != WM_POINTERLEAVE) {
    return false;
  }
  const UINT32 pointer_id = GET_POINTERID_WPARAM(wparam);
  POINTER_INPUT_TYPE type = PT_POINTER;
  if (!GetPointerType(pointer_id, &type) ||
      (type != PT_TOUCH && type != PT_PEN)) {
    return false;
  }
  wil::com_ptr<ICoreWebView2Environment3> env3;
  wil::com_ptr<ICoreWebView2PointerInfo> info;
  if (FAILED(env_->QueryInterface(IID_PPV_ARGS(&env3))) ||
      FAILED(env3->CreateCoreWebView2PointerInfo(&info)) || info == nullptr) {
    return false;
  }
  POINTER_INFO pointer{};
  if (type == PT_TOUCH) {
    POINTER_TOUCH_INFO touch{};
    if (!GetPointerTouchInfo(pointer_id, &touch)) return false;
    pointer = touch.pointerInfo;
    RECT contact = touch.rcContact;
    RECT contact_raw = touch.rcContactRaw;
    MapWindowPoints(nullptr, hwnd_, reinterpret_cast<POINT*>(&contact), 2);
    MapWindowPoints(nullptr, hwnd_, reinterpret_cast<POINT*>(&contact_raw), 2);
    info->put_TouchFlags(touch.touchFlags);
    info->put_TouchMask(touch.touchMask);
    info->put_TouchContact(contact);
    info->put_TouchContactRaw(contact_raw);
    info->put_TouchOrientation(touch.orientation);
    info->put_TouchPressure(touch.pressure);
  } else {
    POINTER_PEN_INFO pen{};
    if (!GetPointerPenInfo(pointer_id, &pen)) return false;
    pointer = pen.pointerInfo;
    info->put_PenFlags(pen.penFlags);
    info->put_PenMask(pen.penMask);
    info->put_PenPressure(pen.pressure);
    info->put_PenRotation(pen.rotation);
    info->put_PenTiltX(pen.tiltX);
    info->put_PenTiltY(pen.tiltY);
  }
  // 屏幕 → 本窗客户区（= WebView 坐标，bounds 用 RAW_PIXELS 铺满客户区）。
  POINT location = pointer.ptPixelLocation;
  POINT location_raw = pointer.ptPixelLocationRaw;
  ScreenToClient(hwnd_, &location);
  ScreenToClient(hwnd_, &location_raw);
  // HIMETRIC 按设备的 himetric/显示矩形比例从客户区像素换算；取不到设备矩形时
  // 退回 1px = 1 单位（Chromium 只拿它做精度补充，坐标以像素为准）。
  POINT himetric = location;
  POINT himetric_raw = location_raw;
  RECT himetric_rect{};
  RECT display_rect{};
  if (GetPointerDeviceRects(pointer.sourceDevice, &himetric_rect,
                            &display_rect) &&
      display_rect.right > display_rect.left &&
      display_rect.bottom > display_rect.top) {
    const double sx =
        static_cast<double>(himetric_rect.right - himetric_rect.left) /
        (display_rect.right - display_rect.left);
    const double sy =
        static_cast<double>(himetric_rect.bottom - himetric_rect.top) /
        (display_rect.bottom - display_rect.top);
    himetric = {static_cast<LONG>(location.x * sx),
                static_cast<LONG>(location.y * sy)};
    himetric_raw = {static_cast<LONG>(location_raw.x * sx),
                    static_cast<LONG>(location_raw.y * sy)};
  }
  info->put_PointerKind(static_cast<DWORD>(type));
  info->put_PointerId(pointer_id);
  info->put_FrameId(pointer.frameId);
  info->put_PointerFlags(pointer.pointerFlags);
  info->put_PixelLocation(location);
  info->put_PixelLocationRaw(location_raw);
  info->put_HimetricLocation(himetric);
  info->put_HimetricLocationRaw(himetric_raw);
  info->put_Time(pointer.dwTime);
  info->put_HistoryCount(pointer.historyCount);
  info->put_InputData(pointer.InputData);
  info->put_KeyStates(pointer.dwKeyStates);
  info->put_PerformanceCount(pointer.PerformanceCount);
  info->put_ButtonChangeKind(static_cast<INT32>(pointer.ButtonChangeType));
  return SUCCEEDED(composition_controller_->SendPointerInput(
      static_cast<COREWEBVIEW2_POINTER_EVENT_KIND>(message), info.get()));
}

// v14 游戏内查词 — 注入侧转发来的 kind 与本地映射必须锁死在契约上。手抄 0..4 就等于
// 在 host 侧复制一份枚举，注入侧改了这边不会红——所以直接对真相源做 static_assert。
static_assert(fushi_voice_hook::kLookupInputMove == 0, "lookup input kind drift");
static_assert(fushi_voice_hook::kLookupInputLeftDown == 1,
              "lookup input kind drift");
static_assert(fushi_voice_hook::kLookupInputLeftUp == 2,
              "lookup input kind drift");
static_assert(fushi_voice_hook::kLookupInputWheel == 3,
              "lookup input kind drift");
static_assert(fushi_voice_hook::kLookupInputLeave == 4,
              "lookup input kind drift");
static_assert(fushi_voice_hook::kLookupInputDismissOutside == 5,
              "lookup input kind drift");
static_assert(
    fushi_voice_hook::kLookupInputVirtualKeyLeftButton ==
        static_cast<uint32_t>(
            COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_LEFT_BUTTON),
    "lookup input left-button key drift");
static_assert(
    fushi_voice_hook::kLookupInputVirtualKeyShift ==
        static_cast<uint32_t>(COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_SHIFT),
    "lookup input shift key drift");
static_assert(
    fushi_voice_hook::kLookupInputVirtualKeyControl ==
        static_cast<uint32_t>(COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_CONTROL),
    "lookup input control key drift");

bool GlobalLookupWindow::InjectLookupInput(uint32_t kind, int32_t x, int32_t y,
                                           int32_t wheel, uint32_t keys) {
  // 游戏内卡片没有子 HWND，输入只能经 composition controller 进 WebView2。
  // windowed 实例在这里返回 false 而不是"看起来成功"，是为了让上层的
  // "卡片点不动" 立刻定位到"像素源实例没开 composition"，而不是去猜坐标换算。
  if (composition_controller_ == nullptr) {
    return false;
  }
  COREWEBVIEW2_MOUSE_EVENT_KIND event_kind =
      COREWEBVIEW2_MOUSE_EVENT_KIND_MOVE;
  UINT32 mouse_data = 0;
  POINT point{static_cast<LONG>(x), static_cast<LONG>(y)};
  switch (kind) {
    case fushi_voice_hook::kLookupInputMove:
      event_kind = COREWEBVIEW2_MOUSE_EVENT_KIND_MOVE;
      break;
    case fushi_voice_hook::kLookupInputLeftDown:
      event_kind = COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_DOWN;
      break;
    case fushi_voice_hook::kLookupInputLeftUp:
      event_kind = COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_UP;
      break;
    case fushi_voice_hook::kLookupInputWheel:
      event_kind = COREWEBVIEW2_MOUSE_EVENT_KIND_WHEEL;
      // WebView2 与 WM_MOUSEWHEEL 同款：mouseData 是 WHEEL_DELTA 的倍数（有符号，
      // 经 UINT32 传递）。注入侧填的就是游戏那边的原始 delta，这里不做二次缩放。
      mouse_data = static_cast<UINT32>(wheel);
      break;
    case fushi_voice_hook::kLookupInputLeave:
      event_kind = COREWEBVIEW2_MOUSE_EVENT_KIND_LEAVE;
      // SDK 契约：LEAVE 必须带 (0,0)，否则 SendMouseInput 返回 E_INVALIDARG。
      point.x = 0;
      point.y = 0;
      break;
    default:
      return false;
  }
  // Producers publish WebView2's bit layout directly. Normalize the button
  // transition here as a final contract fence, and keep LEAVE at NONE as
  // required by SendMouseInput even if an older producer leaked modifiers.
  if (kind == fushi_voice_hook::kLookupInputLeftDown) {
    keys |= fushi_voice_hook::kLookupInputVirtualKeyLeftButton;
  } else if (kind == fushi_voice_hook::kLookupInputLeftUp) {
    keys &= ~fushi_voice_hook::kLookupInputVirtualKeyLeftButton;
  } else if (kind == fushi_voice_hook::kLookupInputLeave) {
    keys = fushi_voice_hook::kLookupInputVirtualKeyNone;
  }
  const auto virtual_keys =
      static_cast<COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS>(keys);
  const bool injected = SUCCEEDED(composition_controller_->SendMouseInput(
      event_kind, virtual_keys, mouse_data, point));
  if (injected && webview_ != nullptr) {
    // SendMouseInput only means the event reached WebView2; it does not mean
    // the renderer has painted the resulting scroll/hover/button state.  Ask
    // the host to publish a route-stamped dirty signal after two animation
    // frames.  Dart captures only in response to that signal, never directly
    // from the MethodChannel input acknowledgement.
    const std::wstring dirty_script =
        L"window.__globalLookupHost && "
        L"window.__globalLookupHost.armGalFrameDirty && "
        L"window.__globalLookupHost.armGalFrameDirty({source:'" +
        Utf8ToWide(route_context_.source) + L"',routeEpoch:" +
        std::to_wstring(route_context_.route_epoch) + L",lookupEpoch:" +
        std::to_wstring(route_context_.lookup_epoch) + L"});";
    webview_->ExecuteScript(dirty_script.c_str(), nullptr);
  }
  return injected;
}

void GlobalLookupWindow::CaptureBgraAsync(uint32_t max_width,
                                          uint32_t max_height,
                                          BgraFrameCallback done) {
  if (!done) {
    return;
  }
  // 失败一律走同一条出口：调用方永远收得到一次 continuation，绝不出现"投帧请求
  // 石沉大海"——那会让 Dart 侧的 present 调用永远挂着不回。
  auto fail = [&done]() {
    done(false, false, std::vector<uint8_t>(), 0, 0, 0);
  };
  if (webview_ == nullptr || !webview_ready_ || recovering_) {
    fail();
    return;
  }
  wil::com_ptr<IStream> stream;
  stream.attach(SHCreateMemStream(nullptr, 0));
  if (stream == nullptr) {
    fail();
    return;
  }
  // WRL 的 Callback 要求可调用对象可拷贝，而 BgraFrameCallback 只保证可移动语义可用；
  // 包一层 shared_ptr 既满足可拷贝，又保证 continuation 只有一份状态。
  auto sink = std::make_shared<BgraFrameCallback>(std::move(done));
  // Snapshot geometry at the same instant CapturePreview is issued. The image
  // completion is asynchronous; a later lookup may already have replaced the
  // member rects by then, and using those would cut the captured older frame
  // with a different card's silhouette.
  std::vector<std::array<double, 4>> capture_shell_rects;
  double capture_dpr = 1.0;
  if (route_context_.source == "galCard" && !shell_rects_css_.empty()) {
    capture_shell_rects = shell_rects_css_;
    UINT dpi = hwnd_ == nullptr ? 96 : GetDpiForWindow(hwnd_);
    if (dpi == 0) {
      dpi = 96;
    }
    capture_dpr = static_cast<double>(dpi) / 96.0;
  }
  // BUG-1833 — PNG CapturePreview is catastrophically slow for a 1592x1020
  // text-heavy card: the live SGRE path measured 180-230 ms for every full
  // frame, so wheel scrolling could only update at about 5 FPS. WebView2 has no
  // raw-texture capture API in the pinned SDK; JPEG is its only lower-latency
  // capture format. It drops alpha, but once shell geometry is present the
  // existing per-shell mask below reconstructs the exact transparent outside
  // region and rounded corners. If geometry is not ready, retain PNG rather
  // than risk publishing an opaque rectangular card.
  const bool use_fast_opaque_capture = !capture_shell_rects.empty();
  const COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT capture_format =
      use_fast_opaque_capture
          ? COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_JPEG
          : COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG;
  const HRESULT hr = webview_->CapturePreview(
      capture_format, stream.get(),
      Callback<ICoreWebView2CapturePreviewCompletedHandler>(
          [stream, sink, max_width, max_height,
           capture_shell_rects = std::move(capture_shell_rects),
           capture_dpr](HRESULT result) -> HRESULT {
            std::vector<uint8_t> bgra;
            uint32_t width = 0;
            uint32_t height = 0;
            uint32_t pitch = 0;
            bool clamped = false;
            const bool ok =
                SUCCEEDED(result) &&
                DecodeCaptureStreamToStraightBgra(
                    stream.get(), max_width, max_height, &bgra, &width,
                    &height, &pitch, &clamped);
            if (ok && !capture_shell_rects.empty()) {
              ApplyRoundedShellUnionAlphaMask(capture_shell_rects, capture_dpr,
                                              &bgra, width, height, pitch);
            }
            (*sink)(ok, clamped, bgra, width, height, pitch);
            return S_OK;
          })
          .Get());
  if (FAILED(hr)) {
    // 同步失败 => 完成回调不会被调用，必须在这里补一次 continuation。
    (*sink)(false, false, std::vector<uint8_t>(), 0, 0, 0);
  }
}

bool GlobalLookupWindow::RevealOverProcessClient(
    uint32_t pid, int32_t anchor_x, int32_t anchor_y, uint32_t card_width,
    uint32_t card_height, uint32_t view_width, uint32_t view_height,
    int32_t glyph_x, int32_t glyph_y, uint32_t glyph_w, uint32_t glyph_h,
    uint32_t* out_client_width, uint32_t* out_client_height,
    int32_t* out_root_client_x, int32_t* out_root_client_y) {
  ForgetDeadWindow();
  if (capture_suppressed_) return false;
  if (hwnd_ == nullptr || composition_controller_ == nullptr ||
      !webview_ready_ || card_width == 0 || card_height == 0) {
    return false;
  }
  HWND game = FindProcessClientWindow(pid);
  if (game == nullptr) {
    direct_process_client_active_ = false;
    direct_game_hwnd_ = nullptr;
    return false;
  }
  RECT client = {};
  if (!GetClientRect(game, &client)) return false;
  const int client_width = client.right - client.left;
  const int client_height = client.bottom - client.top;
  if (client_width <= 0 || client_height <= 0) return false;
  // 回报给 Dart：卡片尺寸的上界要按**游戏客户区**算。Dart 手上只有画布(view)尺寸，
  // 拿画布像素去夹屏幕像素会把卡片系统性压小（真机上纵向被钉在 0.6×720=432）。
  if (out_client_width != nullptr) {
    *out_client_width = static_cast<uint32_t>(client_width);
  }
  if (out_client_height != nullptr) {
    *out_client_height = static_cast<uint32_t>(client_height);
  }

  if (view_width == 0 || view_height == 0) {
    direct_process_client_active_ = false;
    direct_game_hwnd_ = nullptr;
    return false;
  }

  // 画布(primaryLayer) → 客户区的映射。引擎把画布等比缩放进客户区并居中，所以
  // scale 取两轴较小者，content_* 就是信箱边；1:1 时 scale==1、content_*==0。
  // （这只是映射本身的恒等性质。1:1 下卡片的**落点**仍然变了，因为下面的字形贴附
  // 接管了定位——对照表见 gal_direct_card_geometry.h 头部。）
  //
  // 关键：**只映射位置，不缩放卡片**。卡片是屏幕空间的真实窗口，保持它自身的物理
  // 像素既是它清晰的原因，也让它与台词浮窗同一尺度。缩放 HWND 会改 Chromium 视口
  // 并让卡片重排——那正是原先把直连锁死在 1:1 的顾虑，这里不做，所以顾虑不成立。
  // 输入也不需要逆映射：直连成功时宿主不再推位图帧（见 _present 的 directSurface
  // 分支），引擎 Layer 是空的，鼠标由系统直接投递给这个窗口。
  const double scale = fushi::gal_direct_card_geometry::CanvasToClientScale(
      client_width, client_height, view_width, view_height);
  if (scale <= 0.0) {
    direct_process_client_active_ = false;
    direct_game_hwnd_ = nullptr;
    return false;
  }
  const double content_left = fushi::gal_direct_card_geometry::LetterboxOffset(
      client_width, view_width, scale);
  const double content_top = fushi::gal_direct_card_geometry::LetterboxOffset(
      client_height, view_height, scale);
  POINT origin = {0, 0};
  if (!ClientToScreen(game, &origin)) return false;
  const int screen_width = std::max(1, static_cast<int>(card_width));
  const int screen_height = std::max(1, static_cast<int>(card_height));

  // 贴附基准。字形有效时以它在屏幕上的矩形重排（卡片不是画布单位，anchor 不能直接乘
  // scale——那正是卡片飘到字形上方一大截的原因）。**字形有效就无条件接管**，1:1 也不
  // 例外：此时落点与旧路径不同（水平中心对齐 vs 左对齐、垂直优先上方 vs 下方），这是
  // 有意的策略变更。只有字形缺失（glyph_w/h == 0）才退回旧的 anchor 映射，那条路径在
  // 1:1 下与旧行为逐像素相同。
  direct_glyph_valid_ = glyph_w > 0 && glyph_h > 0;
  // BUG-2921 — 本次查词第一次直连上屏时只有根卡（union == 根卡），以此钉住根卡在
  // window-local 里的位置与宽度。之后的 present（嵌套 resize 后的重投、制卡截图后的
  // 恢复）都复用这枚钉子，union 跟着 bbox 平移，根卡在屏幕上不动。
  if (!direct_root_pin_valid_) {
    direct_root_pin_valid_ = true;
    direct_root_local_left_ = direct_bbox_dx_;
    direct_root_local_top_ = direct_bbox_dy_;
    direct_root_width_ = screen_width;
    if (direct_root_height_ <= 0) direct_root_height_ = screen_height;
  }
  int clamped_x = 0;
  int clamped_y = 0;
  int root_client_x = 0;
  int root_client_y = 0;
  if (direct_glyph_valid_) {
    direct_glyph_left_ = content_left + glyph_x * scale;
    direct_glyph_top_ = content_top + glyph_y * scale;
    direct_glyph_width_ = glyph_w * scale;
    direct_glyph_height_ = glyph_h * scale;
    const auto placed =
        fushi::gal_direct_card_geometry::PlaceDirectUnionAroundRoot(
            direct_glyph_left_, direct_glyph_top_, direct_glyph_width_,
            direct_glyph_height_, direct_root_width_, direct_root_height_,
            direct_root_local_left_, direct_root_local_top_, direct_bbox_dx_,
            direct_bbox_dy_, screen_width, screen_height, client_width,
            client_height);
    clamped_x = placed.union_x;
    clamped_y = placed.union_y;
    root_client_x = placed.root_x;
    root_client_y = placed.root_y;
  } else {
    const double local_x = content_left + anchor_x * scale;
    const double local_y = content_top + anchor_y * scale;
    clamped_x = fushi::gal_direct_card_geometry::ClampDirectCardOrigin(
        local_x, screen_width, client_width);
    clamped_y = fushi::gal_direct_card_geometry::ClampDirectCardOrigin(
        local_y, screen_height, client_height);
    root_client_x = clamped_x + direct_root_local_left_ - direct_bbox_dx_;
    root_client_y = clamped_y + direct_root_local_top_ - direct_bbox_dy_;
  }
  if (out_root_client_x != nullptr) *out_root_client_x = root_client_x;
  if (out_root_client_y != nullptr) *out_root_client_y = root_client_y;
  const int screen_x = origin.x + clamped_x;
  const int screen_y = origin.y + clamped_y;

  // Popup owner 与父子窗口不同：不改 Fushi/WebView2 的线程与 DPI 上下文，只让 Z 序
  // 跟随游戏。WS_EX_NOACTIVATE 保证点卡片时游戏仍持有键盘焦点。
  SetLastError(ERROR_SUCCESS);
  const LONG_PTR previous_owner = SetWindowLongPtrW(
      hwnd_, GWLP_HWNDPARENT, reinterpret_cast<LONG_PTR>(game));
  if (previous_owner == 0 && GetLastError() != ERROR_SUCCESS) return false;
  pending_x_ = screen_x;
  pending_y_ = screen_y;
  // The union was already clamped to the FULL game client viewport. Desktop
  // rcWork excludes the taskbar and would move/trim a borderless/fullscreen game
  // card a second time, so keep the common reveal lifecycle but bypass only that
  // desktop clamp.
  // BUG-1882 — Direct galCard is the only route whose outside click must be
  // consumed. Pass the bound game HWND into the same reveal transaction that
  // makes the popup visible, so there is no first-frame window where the hook
  // is armed with desktop click-through semantics.
  // BUG-4355 — the HWND lands on the committed union bbox origin (not the legacy
  // cursor + single-card spot), so the host layer must keep the
  // commitLayerShift(bbox) translation that ResizeStackForGal / the off-screen
  // RevealStack already applied for this exact geometry.
  Reveal(screen_width, screen_height, false, game,
         RevealLayerOrigin::kCommittedBBox);
  const bool shown = revealed_ && visible_ && IsWindowVisible(hwnd_);
  if (shown) {
    direct_process_client_active_ = true;
    direct_game_hwnd_ = game;
    // Dart presents the UNION origin (root+bbox). Subtract the bbox most recently
    // sent through revealStack to retain the fixed root anchor for the next
    // in-place nested resize.
    direct_root_anchor_x_ = anchor_x - direct_bbox_dx_;
    direct_root_anchor_y_ = anchor_y - direct_bbox_dy_;
    direct_view_width_ = view_width;
    direct_view_height_ = view_height;
  } else {
    direct_process_client_active_ = false;
    direct_game_hwnd_ = nullptr;
  }
  return shown;
}

void GlobalLookupWindow::ResetDirectRootPin() {
  direct_root_pin_valid_ = false;
  direct_root_local_left_ = 0;
  direct_root_local_top_ = 0;
  direct_root_width_ = 0;
  direct_root_height_ = 0;
}

void GlobalLookupWindow::EnsureWebView() {
  CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  auto options = Make<CoreWebView2EnvironmentOptions>();
  // BUG-1091: mirror the in-app fork (in_app_webview.cpp) — WebView2 has no
  // per-view autoplay setting, so allow media autoplay process-wide for this
  // overlay environment. The overlay popup plays word audio via its own HTML5
  // <audio>; without this, an auto-read on a never-clicked overlay document
  // would be rejected by Chromium's autoplay policy exactly like in-app.
  options->put_AdditionalBrowserArguments(
      L"--autoplay-policy=no-user-gesture-required");
  // Register image:// AND dictmedia:// as custom schemes so WebResourceRequested
  // fires for them (non file/http(s) schemes are otherwise ignored). Must mirror
  // the in-app InAppWebView which registers BOTH schemes (see
  // dictionary_webview_media.dart dictionaryMediaCustomSchemes = [image,
  // dictmedia]). image:// serves gaiji/img bytes; dictmedia:// serves the
  // dictionary's <link> stylesheets (+ their relative font/bg resources). Mirrors
  // the fork's webview_environment.cpp:69-76.
  wil::com_ptr<ICoreWebView2EnvironmentOptions4> options4;
  if (SUCCEEDED(options->QueryInterface(IID_PPV_ARGS(&options4)))) {
    auto image_reg = Make<CoreWebView2CustomSchemeRegistration>(L"image");
    image_reg->put_TreatAsSecure(TRUE);
    image_reg->put_HasAuthorityComponent(TRUE);
    auto dictmedia_reg =
        Make<CoreWebView2CustomSchemeRegistration>(L"dictmedia");
    dictmedia_reg->put_TreatAsSecure(TRUE);
    dictmedia_reg->put_HasAuthorityComponent(TRUE);
    ICoreWebView2CustomSchemeRegistration* regs[] = {image_reg.Get(),
                                                     dictmedia_reg.Get()};
    options4->SetCustomSchemeRegistrations(2, regs);
  }

  // TODO-1153 -- create the overlay environment against its OWN user data folder
  // (see OverlayUserDataFolder above) so the image:// + dictmedia:// custom
  // schemes never clash with the in-app fork environments on the shared default
  // folder (0x8007139F), which previously failed this create silently and left
  // the overlay a blank window.
  const std::wstring overlay_folder = OverlayUserDataFolder(user_data_leaf_);
  HRESULT create_hr = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, overlay_folder.empty() ? nullptr : overlay_folder.c_str(),
      options.Get(),
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [this](HRESULT env_hr, ICoreWebView2Environment* env) -> HRESULT {
            // TODO-1153 -- do NOT swallow a failed environment create. A null
            // env here (or a failing HRESULT) means WebView2 could not build the
            // overlay environment; dereferencing it would crash, and ignoring it
            // leaves webview_ready_ false forever (blank popup). Surface it.
            if (FAILED(env_hr) || env == nullptr) {
              ReportOverlayError("WebView2 environment create failed (async)",
                                 env_hr);
              return env_hr;
            }
            env_ = env;
            // 背景逐像素透明 — composition 分区：QI env3 + DComp target/visual +
            // composition controller，透明像素经 DComp 上桌面（背景全透、文字实心）。
            // 瞬态窗 composition_active_=false，走下面 windowed 原路（一字不改）。任一
            // 步失败仅在 InitCompositionDevice 已成功后才可能（composition_active_=true、
            // 窗口已带 NOREDIRECTIONBITMAP），落到 windowed 也渲染不出——极罕见，已记日志。
            if (composition_active_ && EnsureCompositionTargetVisual()) {
              wil::com_ptr<ICoreWebView2Environment3> env3;
              if (SUCCEEDED(env_->QueryInterface(IID_PPV_ARGS(&env3))) &&
                  env3 != nullptr) {
                HRESULT cc_call_hr =
                    env3->CreateCoreWebView2CompositionController(
                        hwnd_,
                        Callback<
                            ICoreWebView2CreateCoreWebView2CompositionControllerCompletedHandler>(
                            [this](HRESULT cc_hr,
                                   ICoreWebView2CompositionController* cc)
                                -> HRESULT {
                              if (FAILED(cc_hr) || cc == nullptr) {
                                ReportOverlayError(
                                    "composition controller create failed",
                                    cc_hr);
                                return S_OK;
                              }
                              composition_controller_ = cc;
                              wil::com_ptr<ICoreWebView2Controller> base;
                              if (FAILED(composition_controller_->QueryInterface(
                                      IID_PPV_ARGS(&base))) ||
                                  base == nullptr) {
                                ReportOverlayError(
                                    "composition: QI ICoreWebView2Controller "
                                    "failed",
                                    E_NOINTERFACE);
                                return S_OK;
                              }
                              controller_ = base;
                              controller_->get_CoreWebView2(&webview_);
                              controller_->put_IsVisible(TRUE);
                              // 透明背景色（A=0）：只有实心像素画，其余透到桌面。
                              wil::com_ptr<ICoreWebView2Controller2> controller2;
                              if (SUCCEEDED(controller_->QueryInterface(
                                      IID_PPV_ARGS(&controller2)))) {
                                COREWEBVIEW2_COLOR transparent = {0, 0, 0, 0};
                                controller2->put_DefaultBackgroundColor(
                                    transparent);
                              }
                              // BUG-1104 — BoundsMode=RAW_PIXELS + 按窗口 DPI
                              // 钉死光栅缩放。原来这段是 composition 路径的内联
                              // 代码，windowed 回退路径没有对应物；现在两条路径
                              // 共用 ApplyDpiScale()。
                              ApplyDpiScale();
                              // WebView 的 visual 挂到 DComp 视觉树 → Commit 上桌面。
                              composition_controller_->put_RootVisualTarget(
                                  dcomp_visual_.get());
                              // 光标形状：composition 无子窗自动管光标，靠 WebView2
                              // 的 CursorChanged 通知 + WM_SETCURSOR 应用（hover 链接
                              // /文本时光标正确）。
                              composition_controller_->add_CursorChanged(
                                  Callback<
                                      ICoreWebView2CursorChangedEventHandler>(
                                      [this](
                                          ICoreWebView2CompositionController*
                                              sender,
                                          IUnknown*) -> HRESULT {
                                        HCURSOR cursor = nullptr;
                                        if (sender != nullptr &&
                                            SUCCEEDED(
                                                sender->get_Cursor(&cursor))) {
                                          composition_cursor_ = cursor;
                                          SetCursor(cursor);
                                        }
                                        return S_OK;
                                      })
                                      .Get(),
                                  nullptr);
                              RECT rc;
                              GetClientRect(hwnd_, &rc);
                              controller_->put_Bounds(rc);
                              if (dcomp_device_ != nullptr) {
                                dcomp_device_->Commit();
                              }
                              ConfigureWebView();
                              wil::com_ptr<ICoreWebView2_3> wv3;
                              if (webview_ &&
                                  SUCCEEDED(webview_->QueryInterface(
                                      IID_PPV_ARGS(&wv3))) &&
                                  !popup_assets_dir_.empty()) {
                                wv3->SetVirtualHostNameToFolderMapping(
                                    L"hibiki.popup", popup_assets_dir_.c_str(),
                                    COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_ALLOW);
                              }
                              if (webview_) {
                                webview_->Navigate(
                                    L"https://hibiki.popup/"
                                    L"global_lookup_host.html");
                              }
                              return S_OK;
                            })
                            .Get());
                if (FAILED(cc_call_hr)) {
                  ReportOverlayError(
                      "CreateCoreWebView2CompositionController call failed",
                      cc_call_hr);
                }
                return S_OK;  // composition 路径已接管，不再走 windowed。
              }
            }
            HRESULT ctrl_hr = env_->CreateCoreWebView2Controller(
                hwnd_,
                Callback<
                    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                    [this](HRESULT ctrl_hr,
                           ICoreWebView2Controller* ctrl) -> HRESULT {
                      // TODO-1153 -- a null controller (or failing HRESULT) is a
                      // real failure, not a benign no-op: log it instead of
                      // silently returning S_OK so the blank-popup cause is
                      // diagnosable.
                      if (FAILED(ctrl_hr) || ctrl == nullptr) {
                        ReportOverlayError(
                            "WebView2 controller create failed", ctrl_hr);
                        return S_OK;
                      }
                      controller_ = ctrl;
                      controller_->get_CoreWebView2(&webview_);
                      controller_->put_IsVisible(TRUE);
                      // TODO-893 — paint the WebView2 composition surface
                      // TRANSPARENT (symptom 1, white-background half). The
                      // default DefaultBackgroundColor is opaque white, so the
                      // area OUTSIDE the rounded card shell (the host document
                      // has no body background of its own) shows as a hard white
                      // box — most visible once E1 enlarges the window into the
                      // cascade bounding box, where the white shows around the
                      // shell. ICoreWebView2Controller2::put_DefaultBackgroundColor
                      // with A=0 makes the surface transparent so only the shell
                      // (its theme card fill) paints. Available since WebView2
                      // 1.0.774+ (well below our SDK floor); a no-op if the
                      // interface is absent on an ancient runtime.
                      wil::com_ptr<ICoreWebView2Controller2> controller2;
                      if (SUCCEEDED(controller_->QueryInterface(
                              IID_PPV_ARGS(&controller2)))) {
                        COREWEBVIEW2_COLOR transparent = {0, 0, 0, 0};
                        controller2->put_DefaultBackgroundColor(transparent);
                      }
                      // BUG-1104 — windowed 回退路径过去**完全没有** DPI 处理：
                      // composition 路径钉了 RasterizationScale 并关掉自动探测，
                      // 这条路径却任由 WebView2 自己探测 monitor scale。于是同一
                      // 个窗在两条路径下位图缩放的真值来源不同，多屏 / 非 100%
                      // 缩放时可以差一档，亚像素取整误差被放大（BUG-1098 备注里
                      // 记的“放大器”）。统一到同一个入口。
                      ApplyDpiScale();
                      RECT rc;
                      GetClientRect(hwnd_, &rc);
                      controller_->put_Bounds(rc);
                      ConfigureWebView();

                      wil::com_ptr<ICoreWebView2_3> wv3;
                      if (webview_ &&
                          SUCCEEDED(webview_->QueryInterface(
                              IID_PPV_ARGS(&wv3))) &&
                          !popup_assets_dir_.empty()) {
                        wv3->SetVirtualHostNameToFolderMapping(
                            L"hibiki.popup", popup_assets_dir_.c_str(),
                            COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_ALLOW);
                      }
                      if (webview_) {
                        webview_->Navigate(L"https://hibiki.popup/global_lookup_host.html");
                      }
                      // webview_ready_ is set in NavigationCompleted (popup.js
                      // must be loaded before renderPopup() exists).
                      return S_OK;
                    })
                    .Get());
            if (FAILED(ctrl_hr)) {
              ReportOverlayError("CreateCoreWebView2Controller call failed",
                                 ctrl_hr);
            }
            return S_OK;
          })
          .Get());
  // TODO-1153 -- capture the SYNCHRONOUS HRESULT. On an options/user-data-folder
  // conflict the create fails synchronously (the completion callback never
  // fires), so this is the only place the 0x8007139F is observable.
  if (FAILED(create_hr)) {
    ReportOverlayError(
        "CreateCoreWebView2EnvironmentWithOptions call failed (sync)",
        create_hr);
  }
}

// BUG-1104 — 两条 WebView2 创建路径的 DPI 处理必须同源。
//
// 窗口坐标、shell 卡矩形、commitLayerShift 的 CSS px 换算，全部按
// GetDpiForWindow(hwnd_) 算；而 WebView2 默认打开 ShouldDetectMonitorScaleChanges，
// 自己去探测 monitor scale。这是两个独立的真值来源——单屏 100% 时恰好相等，多屏
// 或非 100% 缩放时可以差一档，差出来的就是被放大的亚像素取整误差。composition
// 路径当年已经钉死了这一项，windowed 回退路径没有，于是同一个窗走哪条路径出来
// 的渲染都不完全一样。
//
// 解法是消除“两个来源”，而不是给 windowed 打补丁：真值只有一个——这个 HWND 的
// DPI，两条创建路径和 WM_DPICHANGED 都从这里读。关掉自动探测之后跟随 DPI 变化
// 就成了我们自己的责任，见 HandleMessage 的 WM_DPICHANGED。
//
// 老 runtime 拿不到 ICoreWebView2Controller3 时直接返回：保持它自己的默认行为，
// 绝不半套地只设一项。
void GlobalLookupWindow::ApplyDpiScale() {
  if (!controller_ || hwnd_ == nullptr) {
    return;
  }
  UINT dpi = GetDpiForWindow(hwnd_);
  if (dpi == 0) {
    dpi = 96;
  }
  wil::com_ptr<ICoreWebView2Controller3> controller3;
  if (FAILED(controller_->QueryInterface(IID_PPV_ARGS(&controller3))) ||
      controller3 == nullptr) {
    return;
  }
  controller3->put_BoundsMode(COREWEBVIEW2_BOUNDS_MODE_USE_RAW_PIXELS);
  controller3->put_ShouldDetectMonitorScaleChanges(FALSE);
  controller3->put_RasterizationScale(static_cast<double>(dpi) / 96.0);
}

void GlobalLookupWindow::ConfigureWebView() {
  if (!webview_) {
    return;
  }

  // BUG-1097 — turn off the WebView2 status bar (the link-target preview).
  //
  // Yomitan structured content writes dictionary-internal links straight into
  // href (assets/popup/popup.js: element.setAttribute('href', node.href)), so
  // hovering a glossary cross-reference makes WebView2 paint
  // "https://hibiki.popup/popup.html?query=…&wildcards=off" in the bottom-left
  // corner of ITS OWN surface. The overlay host is a topmost frameless window
  // stretched over the whole cascade bounding box, so that strip reads to the
  // user as a stray URL in the bottom-left of the app. The href itself must
  // stay (the click handler needs it, and preventDefault only cancels the
  // click — it can never cancel the hover preview), so the fix is to disable
  // the preview surface.
  //
  // put_IsStatusBarEnabled lives on the BASE ICoreWebView2Settings, so no
  // version QI is needed. ConfigureWebView() is the single funnel for both
  // creation paths (composition + windowed) and for the BUG-693 self-heal
  // rebuild, so this one call covers every surface this window ever owns.
  wil::com_ptr<ICoreWebView2Settings> settings;
  HRESULT status_bar_hr = webview_->get_Settings(&settings);
  if (SUCCEEDED(status_bar_hr) && settings != nullptr) {
    status_bar_hr = settings->put_IsStatusBarEnabled(FALSE);
  } else if (SUCCEEDED(status_bar_hr)) {
    status_bar_hr = E_POINTER;  // get_Settings said OK but handed back null.
  }
  if (FAILED(status_bar_hr)) {
    // Never swallow it: a failure here means the stray URL is back, and we do
    // not want to re-investigate that from zero.
    ReportOverlayError("put_IsStatusBarEnabled(FALSE) failed", status_bar_hr);
  }

  // BUG-2651 (issue #1581) — WebView2 自带的右键菜单在这个置顶卡片**下面**弹出
  // （用户看到的是「菜单被弹窗盖住」），菜单里的「复制」于是永远点不到。接管
  // ContextMenuRequested，由本窗用 Win32 弹出菜单（#32768 菜单窗天然在置顶带之上）。
  // 同样走 ConfigureWebView 这个单一漏斗，BUG-693 自愈重建后照样生效。
  wil::com_ptr<ICoreWebView2_11> webview11;
  if (SUCCEEDED(webview_->QueryInterface(IID_PPV_ARGS(&webview11))) &&
      webview11 != nullptr) {
    const HRESULT menu_hr = webview11->add_ContextMenuRequested(
        Callback<ICoreWebView2ContextMenuRequestedEventHandler>(
            [this](ICoreWebView2*,
                   ICoreWebView2ContextMenuRequestedEventArgs* args)
                -> HRESULT {
              HandleContextMenuRequested(args);
              return S_OK;
            })
            .Get(),
        nullptr);
    if (FAILED(menu_hr)) {
      ReportOverlayError("add_ContextMenuRequested failed", menu_hr);
    }
  } else {
    ReportOverlayError("ICoreWebView2_11 unavailable; overlay context menu "
                       "stays under the topmost card",
                       E_NOINTERFACE);
  }

  // BUG-1139 — 关掉 WebView2 自带的页面缩放（Ctrl+滚轮 / Ctrl+加减 / 触控板捏合）。
  //
  // 这个窗的几何链**整条**按「CSS px @ zoom=1」算：host 的 measureAndReport 用
  // shell.style.left/width + body.scrollHeight 报 bbox 与 shellRects（CSS px），
  // Dart 按 `逻辑宽 × appUiScale × dpr` 定物理窗口大小（global_lookup_controller
  // .dart 的 _applyOverlayBox / ShowAt），C++ 再用同一批数值 SetWindowPos + 裁
  // window region（ApplyRoundedRegion）。WebView2 的 ZoomFactor 不在这条链的任何
  // 一环里——它只放大**绘制**，不改这些 CSS px 读数。
  //
  // 而 ForwardCompositionMouse 把 WM_MOUSEWHEEL 连同 MK_CONTROL 原样
  // SendMouseInput 给 WebView2，popup.js 的滚轮监听又明确 `if (e.ctrlKey) return`
  // 把 Ctrl+滚轮让给原生。于是用户在 app 外浮窗上 Ctrl+滚轮 → 内容按 z 放大绘制，
  // 窗口和 region 仍是 z=1 的尺寸 → 卡片被窗口边缘竖着切掉、region 外直接露出底下
  // 的应用（用户报的「左边是空的」）。
  //
  // 这里断掉原生缩放这个「看不见的第二真值来源」，与 in-app 弹窗的
  // `supportZoom: false`（dictionary_popup_webview.dart 的 InAppWebViewSettings）
  // 对齐；缩放能力不丢：Ctrl+滚轮改由 popup_settings_injection 注入的监听回传
  // popupZoomFontStep，Dart 改「词典字号」后整栈重渲，排版沿现有链路自然更新，
  // 几何链一行不用改。
  //
  // put_ZoomFactor(1.0) 是必须的第二步，不是保险：WebView2 的缩放档位按 origin
  // **持久记忆**在用户数据目录里，只关 IsZoomControlEnabled 不会复位已经缩过的
  // 那一档——老用户升级后窗口照样是切的。IsZoomControlEnabled 在基础
  // ICoreWebView2Settings 上、ZoomFactor 在 ICoreWebView2Controller 上，两者都无需
  // 版本 QI。ConfigureWebView 是两条创建路径 + BUG-693 自愈重建的唯一漏斗，所以
  // 这个窗曾经拥有的每个 surface 都被覆盖。
  if (settings != nullptr) {
    HRESULT zoom_ctl_hr = settings->put_IsZoomControlEnabled(FALSE);
    if (FAILED(zoom_ctl_hr)) {
      ReportOverlayError("put_IsZoomControlEnabled(FALSE) failed", zoom_ctl_hr);
    }
  }
  if (controller_ != nullptr) {
    HRESULT zoom_reset_hr = controller_->put_ZoomFactor(1.0);
    if (FAILED(zoom_reset_hr)) {
      ReportOverlayError("put_ZoomFactor(1.0) failed", zoom_reset_hr);
    }
  }

  // BUG-1887 ② —— 网页发起的权限请求一律拒绝（定位 / 麦克风 / 摄像头 / 通知 /
  // 剪贴板读 / 传感器…）。
  //
  // in-app 的 fork 早就有这道门（in_app_webview.cpp 的 add_PermissionRequested：
  // Dart 侧不接管时默认 put_State(DENY)），但 runner 自有的这两个裸 WebView2
  // （app 外查词浮窗 + 剪贴板面板）从来没装，等于「不处理」——WebView2 的默认行为
  // 是弹系统权限提示条。这个窗是无边框置顶浮窗、还开了防截屏，弹出来的提示条既
  // 不该出现也没地方交互。
  //
  // 这与 ① 是两件事，别合并理解：① 拦的是浏览器进程启动期自己去占定位能力
  // （Windows 显示「正在使用定位」的真正来源），② 拦的是页面运行期发起的请求。
  // 只做 ② 修不掉系统显示；只做 ① 则将来某个词典/漫画页面（用户可导入任意 HTML
  // 内容）请求麦克风时会弹提示条。两道门都要。
  //
  // put_State(DENY) 即拒绝且不显示默认 UI，无需 QI Args2 去设 Handled。
  // ConfigureWebView 是两条创建路径（composition / windowed）+ BUG-693 自愈重建的
  // 唯一漏斗，所以这个窗曾经拥有的每个 surface 都被覆盖。
  webview_->add_PermissionRequested(
      Callback<ICoreWebView2PermissionRequestedEventHandler>(
          [](ICoreWebView2*,
             ICoreWebView2PermissionRequestedEventArgs* args) -> HRESULT {
            if (args != nullptr) {
              args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
            }
            return S_OK;
          })
          .Get(),
      nullptr);

  // Fushi bridge lock — a (re)configured surface starts unlocked, and every new
  // TOP-LEVEL document commit (Navigate, BUG-693 Reload, ...) unlocks again.
  // ContentLoading is top-level only and skips same-document navigations; the
  // token is deliberately NOT cleared on NavigationStarting, because a started
  // navigation can still be cancelled while the locked document lives on.
  bridge_lock_token_.clear();
  bridge_lock_source_.clear();
  webview_->add_ContentLoading(
      Callback<ICoreWebView2ContentLoadingEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2ContentLoadingEventArgs*) -> HRESULT {
            bridge_lock_token_.clear();
            bridge_lock_source_.clear();
            return S_OK;
          })
          .Get(),
      nullptr);

  // Inject the bridge adapter at document start so popup.js's
  // window.flutter_inappwebview.callHandler maps to chrome.webview.postMessage.
  std::wstring adapter = LoadAdapterScript();
  if (!adapter.empty()) {
    webview_->AddScriptToExecuteOnDocumentCreated(adapter.c_str(), nullptr);
  }

  // TODO-867 P3c — inject the nested-stack host AFTER the adapter (host.js does
  // not depend on the adapter, but keeping adapter-first is the stable order).
  // AddScriptToExecuteOnDocumentCreated runs on EVERY frame incl. child iframes;
  // host.js bails on sub-frames via its `window.top !== window.self` guard so it
  // only installs on the top-level host document.
  std::wstring host = LoadHostScript();
  if (!host.empty()) {
    webview_->AddScriptToExecuteOnDocumentCreated(host.c_str(), nullptr);
  }

  // Render only after popup.html (and popup.js) finished loading, otherwise
  // window.renderPopup() does not exist yet.
  webview_->add_NavigationCompleted(
      Callback<ICoreWebView2NavigationCompletedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2NavigationCompletedEventArgs*) -> HRESULT {
            webview_ready_ = true;
            // TODO-1268 (BUG-693) -- a recovery rebuild (RecoverDeadWebView)
            // completes here: the new surface is ready, further renders may
            // execute directly again.
            recovering_ = false;
            if (!pending_json_.empty()) {
              std::string json = pending_json_;
              pending_json_.clear();
              RenderJson(json);
            }
            return S_OK;
          })
          .Get(),
      nullptr);

  // TODO-1268 (BUG-693) -- self-heal a dead overlay WebView2 process tree.
  //
  // The overlay is a prewarmed, hidden, hours-lived surface: it is created once
  // at startup and only SW_HIDE'd between lookups for the rest of the app
  // session. When its render or browser process dies mid-session (WebView2
  // runtime update, GPU reset, OOM kill, renderer crash), the COM proxies here
  // stayed alive and webview_ready_ stayed TRUE, so every later lookup
  // ExecuteScript'ed into a dead page: the host never posted
  // overlaySize/popupRendered again and Dart could only blank-reveal via the
  // READY-SAFETY fallback until the app was restarted. That is the exact
  // device-log signature of TODO-1268 ("lookupText -> searched -> showAt ->
  // reveal: READY-SAFETY" with ZERO host messages, while the SAME session's
  // earlier hotkey lookup worked): the floating-subtitle strip tap is the
  // overlay's main mid-session consumer, so it was the reporter, but the
  // global hotkey dies identically once the process is gone.
  //
  // Recovery follows the documented WebView2 contract:
  //   - BROWSER_PROCESS_EXITED kills every COM object under env_ -> drop them
  //     and rebuild the environment/controller/webview against the SAME hwnd_
  //     (EnsureWebView -> ConfigureWebView re-registers these handlers on the
  //     new instance and re-navigates the host document).
  //   - RENDER_PROCESS_EXITED / RENDER_PROCESS_UNRESPONSIVE keep the browser
  //     process alive -> Reload() the host document.
  //   - Any other (extended) kind - GPU / utility / frame helper failures -
  //     does not tear down the page: log only, and critically do NOT clear
  //     webview_ready_ (nothing would re-arm it without a navigation).
  // For the two recovered kinds webview_ready_ goes FALSE first, so
  // RenderJson() caches the next lookup's script in pending_json_ instead of
  // executing into the dead page, and NavigationCompleted (above) re-arms
  // ready + flushes it -- the very next tap renders a REAL card again.
  webview_->add_ProcessFailed(
      Callback<ICoreWebView2ProcessFailedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2ProcessFailedEventArgs* args) -> HRESULT {
            COREWEBVIEW2_PROCESS_FAILED_KIND kind =
                COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED;
            if (args != nullptr) {
              args->get_ProcessFailedKind(&kind);
            }
            ReportOverlayError(
                "overlay WebView2 process failed, kind=" +
                    std::to_string(static_cast<int>(kind)) + "; recovering",
                E_FAIL);
            switch (kind) {
              case COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED:
              case COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED:
              case COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_UNRESPONSIVE:
                // Same single rebuild path as the ExecuteScript liveness check
                // (see RecoverDeadWebView): keep whatever render is already
                // cached and rebuild the surface. Extended kinds (GPU/utility
                // helper failures) do not tear down the page: log only, and
                // critically do NOT clear webview_ready_ (nothing would re-arm
                // it without a navigation).
                RecoverDeadWebView(pending_json_);
                break;
              default:
                break;
            }
            return S_OK;
          })
          .Get(),
      nullptr);

  // Receive JS postMessage (callHandler bridge + dismiss/audio).
  webview_->add_WebMessageReceived(
      Callback<ICoreWebView2WebMessageReceivedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
            // Fushi bridge lock — this event only carries the TOP-LEVEL
            // document's chrome.webview.postMessage (an iframe's postMessage
            // raises ICoreWebView2Frame::WebMessageReceived, which this window
            // never subscribes). popup.html iframes reach native only through
            // global_lookup_host.js re-posting on the top document, so Source
            // is always the host document; get_Source is still checked as the
            // second gate next to the token (spec item 7).
            std::wstring message_source;
            {
              wil::unique_cotaskmem_string source_raw;
              if (SUCCEEDED(args->get_Source(&source_raw)) && source_raw) {
                message_source = source_raw.get();
              }
            }
            wil::unique_cotaskmem_string json;
            if (SUCCEEDED(args->get_WebMessageAsJson(&json))) {
              std::string body = WideToUtf8(json.get());
              std::string bridge_handler;
              if (ReadTopLevelJsonString(body, "handler", &bridge_handler) &&
                  bridge_handler == "_fushiLockBridge") {
                // Handled natively, never forwarded to Dart.
                HandleBridgeLockRequest(message_source);
                return S_OK;
              }
              if (!AuthorizeLockedBridgeMessage(message_source, &body)) {
                return S_OK;
              }
              if (bridge_handler == "pinLookup" || bridge_handler == "unpinLookup") {
                const RouteContext pin_route = RouteForMessage(body);
                if (visible_ && pin_route.source == "desktop" &&
                    pin_route.source == route_context_.source &&
                    pin_route.route_epoch == route_context_.route_epoch &&
                    pin_route.lookup_epoch == route_context_.lookup_epoch) {
                  lookup_pinned_ = bridge_handler == "pinLookup";
                }
                return S_OK;
              }
              // Phase C — host-chrome window resize. The client area is fully
              // covered by the WebView2 child HWND, so WM_NCHITTEST never
              // reaches this window; the root card grip posts
              // {handler:'beginWindowResize'} instead and we enter the modal
              // size loop via the WM_NCLBUTTONDOWN/HTBOTTOMRIGHT trick.
              // 真机修复：必须 PostMessage 而非 SendMessage——SendMessage 在
              // WebMessageReceived 的 COM 回调栈里同步进模态循环，会把 WebView2
              // 的消息派发挂在回调里（真机表现=拖不动）。PostMessage 让模态
              // 循环从消息泵正常入口启动；拖/拉结束后由 WM_EXITSIZEMOVE（见
              // HandleMessage）统一回报最终 rect 给 Dart 持久化。Matching
              // quoted handler names keeps glossary text that merely mentions
              // the words from triggering this.
              // BUG-749 — the transient host reports its per-shell card rects
              // (window-relative CSS px) whenever the cascade layout changes.
              // Handled fully natively (region update is pure Win32 state, no
              // Dart decision involved) and NOT forwarded, so the Dart message
              // log is not spammed once per measure pass.
              if (body.find("\"handler\":\"shellRects\"") !=
                  std::string::npos) {
                // A CapturePreview completion uses a by-value geometry snapshot.
                // Do not let a delayed shellRects message from the preceding
                // lookup replace the current route's mask before that snapshot
                // is taken.
                const RouteContext shell_route = RouteForMessage(body);
                if (!route_context_bound_ ||
                    (shell_route.source == route_context_.source &&
                     shell_route.route_epoch == route_context_.route_epoch &&
                     shell_route.lookup_epoch == route_context_.lookup_epoch)) {
                  SetShellRectsFromCsv(body);
                }
                return S_OK;
              }
              if (body.find("\"handler\":\"captureReady\"") !=
                  std::string::npos) {
                const RouteContext capture_route = RouteForMessage(body);
                int64_t geometry_epoch = 0;
                if ((!route_context_bound_ ||
                     (capture_route.source == route_context_.source &&
                      capture_route.route_epoch == route_context_.route_epoch &&
                      capture_route.lookup_epoch ==
                          route_context_.lookup_epoch)) &&
                    ReadTopLevelJsonArrayInt64(body, "args", 2,
                                               &geometry_epoch) &&
                    geometry_epoch > 0) {
                  // captureReady follows the host's double-rAF paint gate.
                  // Commit before Dart can capture/present this exact epoch.
                  FinalizePendingShellGeometry(geometry_epoch);
                }
              }
              // BUG-2651 — host 汇总的「卡片里有无非空选区」。纯 Win32 状态（是否
              // 临时接管 Ctrl+C），native 就地消费、不转发 Dart。
              if (body.find("\"handler\":\"overlaySelection\"") !=
                  std::string::npos) {
                OnOverlaySelectionChanged(
                    body.find("\"args\":[true]") != std::string::npos);
                return S_OK;
              }
              if (body.find("\"handler\":\"beginWindowResize\"") !=
                  std::string::npos) {
                if (hwnd_ != nullptr) {
                  ReleaseCapture();
                  PostMessage(hwnd_, WM_NCLBUTTONDOWN, HTBOTTOMRIGHT, 0);
                }
                return S_OK;
              }
              if (message_cb_) {
                message_cb_(body, RouteForMessage(body));
              }
              // Resolve the callHandler promise so popup.js await-points never
              // hang. Most handlers are read-only here and get an immediate
              // null. The AUDIO handlers, however, need a real reply from the
              // main Dart engine (audio URL / play result), so they are
              // DEFERRED: native does not resolve them; Dart computes the reply
              // and calls back ResolveBridge(id, json). The id is the integer
              // after "__bridgeId":.
              // TODO-1188 — favoriteEntry/favoriteCheck are ALSO deferred: the
              // main Dart engine toggles/reads the FavoriteWords row and returns
              // the new ☆/★ state via ResolveBridge. An immediate null here would
              // resolve the popup.js Promise with null BEFORE Dart's real reply,
              // so the star never flips (the earlier "favorite button does
              // nothing" bug). The reply is routed back to the SOURCE iframe by
              // the host bridge router (global_lookup_host.js).
              // TODO-1188 follow-up — mineEntry/duplicateCheck are DEFERRED for
              // the SAME reason: the +/mine button awaits mineEntry's real
              // {ankiConnect,noteId} (repo.mineEntry via AnkiConnect/AnkiDroid)
              // and then duplicateCheck's real bool to flip +/mine into the
              // already-mined check. An immediate null here would resolve
              // mineEntry with null (parseMineResult -> no card / no refresh) and
              // duplicateCheck with null (never mined), so app-external mining
              // silently did nothing. Dart computes both replies and
              // ResolveBridge()s them; the host router returns each reply to the
              // source iframe (no host.js change needed).
              // TODO-1225 follow-up -- overwriteTargetNoteId + updateEntry are the
              // OTHER half of the overwrite (✓↩) panel and are now DEFERRED
              // too: popup.js awaits overwriteTargetNoteId's real note id (Dart
              // repo.findOverwriteTargetNoteId; non-null only when overwrite scope =
              // all) to promote an existing card to the editable ✓↩ state,
              // and awaits updateEntry's real {ankiConnect,noteId}
              // (repo.updateMinedNote) to overwrite that note in place. An immediate
              // null here would resolve overwriteTargetNoteId with null (card never
              // promoted, no overwrite affordance) and updateEntry with null
              // (parseMineResult -> overwrite silently did nothing), so app-external
              // overwrite could never work.
              // BUG-1064 -- minedCardAction (the "overwrite which / add duplicate /
              // view" action panel) still stays NON-deferred -> immediate null, for
              // the SAME unchanged reason: it is a Flutter dialog and the main window
              // is backgrounded behind the external app, so it cannot be presented
              // here. What WAS broken is that popup.js took that null as "the host
              // handled it" and did nothing at all, so clicking an already-mined ✓
              // outside the app was visibly DEAD (the user could neither overwrite an
              // older card nor add a duplicate). popup.js now renders the action panel
              // INSIDE its own WebView whenever the host has no native dialog
              // (window.__fushiMinedCardActionNative false), and that panel needs two
              // DEFERRED data bridges: findMinedMatches (repo.findMatchingNotes -> the
              // existing cards) and openMinedNote (repo.openNoteInAnki). Its overwrite
              // / add-duplicate actions reuse the already-deferred updateEntry /
              // mineEntry, so this adds NO new write path.
              // BUG-2051 -- openInAnki (the ↗ button) is DEFERRED for the same
              // reason and is now the ONLY lane for it, in-app and out: Dart
              // filters Anki's browser to the cards Anki itself calls duplicates
              // of this word (repo.openWordInAnki -- the same criterion that
              // paints the ✓) and replies with the outcome name, which popup.js
              // turns into an inline hint. It used to resolve to an immediate
              // null out here, which popup.js read as "the host handled it", so
              // the app-external ↗ fell back to an in-page panel whose lookup
              // (findMatchingNotes, by field NAME) could not see a duplicate
              // living in a different note type -- ✓ said mined, ↗ said no card.
              // playWordAudio removed from this list: the bridge is dead —
              // popup.js plays the resolved URL itself (see bridge-shim.js) and
              // the Dart handler branch was deleted (it could only fail: a
              // data: URL fed to playAudioRef classifies as a local file).
              const bool deferred =
                  body.find("\"resolveWordAudio\"") != std::string::npos ||
                  body.find("\"listWordAudioSources\"") != std::string::npos ||
                  body.find("\"queryLocalAudio\"") != std::string::npos ||
                  body.find("\"favoriteEntry\"") != std::string::npos ||
                  body.find("\"favoriteCheck\"") != std::string::npos ||
                  body.find("\"mineEntry\"") != std::string::npos ||
                  body.find("\"duplicateCheck\"") != std::string::npos ||
                  body.find("\"overwriteTargetNoteId\"") != std::string::npos ||
                  body.find("\"updateEntry\"") != std::string::npos ||
                  // review-gal-overlay-mine-fail: popup.js asks queueOverwrite
                  // when the user clicks a "queued" (written-in-background) ✓
                  // again. An immediate null here read as "host refused, still
                  // writing" forever -- even after that background write had
                  // already FAILED, so the same card kept saying "still
                  // writing". Dart answers from the background-mine ledger
                  // (pending / landed / failed + reason).
                  body.find("\"queueOverwrite\"") != std::string::npos ||
                  // ...and once that background write has FAILED with the frame
                  // and sentence audio still in hand, the card's + becomes
                  // "retry": Dart answers {accepted} from the same one-shot
                  // retry slot the main-window toast's "retry" uses.
                  body.find("\"retryQueuedMine\"") != std::string::npos ||
                  body.find("\"findMinedMatches\"") != std::string::npos ||
                  body.find("\"openMinedNote\"") != std::string::npos ||
                  body.find("\"swapMainDefinition\"") != std::string::npos ||
                  body.find("\"miningSchemeDecks\"") != std::string::npos ||
                  body.find("\"miningDecks\"") != std::string::npos ||
                  body.find("\"popupSettings\"") != std::string::npos ||
                  body.find("\"openInAnki\"") != std::string::npos ||
                  // Cross-app audio cache: the "adjust sentence audio" panel is
                  // drawn by popup.js inside THIS card (no foreground steal from
                  // the game); the main Dart engine answers whether this lookup
                  // captured any audio and ships the waveform + preview WAV.
                  body.find("\"crossAppAudioAvailable\"") != std::string::npos ||
                  body.find("\"crossAppAudioPreview\"") != std::string::npos ||
                  // Editing the sentence inside the card: Dart lends this
                  // window the keyboard (setCardTextInput) and replies with
                  // the sentence the card would mine.
                  body.find("\"cardTextInput\"") != std::string::npos ||
                  // Fushi review (SRS) word status + open-card badge: the main
                  // Dart engine answers from the SRS store (or null / false
                  // while the review module is off).
                  body.find("\"srsTermStatus\"") != std::string::npos ||
                  body.find("\"srsOpenCard\"") != std::string::npos ||
                  body.find("\"srsTermStatusBatch\"") != std::string::npos ||
                  body.find("\"kanjiStrokes\"") != std::string::npos ||
                  // BUG-6132 -- dictionary script source / dictionary media
                  // bytes (mime + base64) for inlining into the sandboxed
                  // dictionary iframe's srcdoc: an isolated sandbox frame's
                  // startup-time image:// / dictmedia:// requests never reach
                  // WebResourceRequested. The main Dart engine answers from the
                  // same exit that serves those schemes.
                  // Popup in-content search inflection matching (take -> took):
                  // the main Dart engine lemmatizes the popup's word forms in one
                  // batch (popupLemmasBridgeReply). An immediate null would only
                  // degrade to substring matching, never break the popup.
                  body.find("\"popupLemmas\"") != std::string::npos ||
                  body.find("\"getDictAsset\"") != std::string::npos ||
                  // Dictionary scripts' localStorage (decision c3n-b6Qmjg):
                  // the sandboxed dictionary iframe's storage snapshot and
                  // writes, answered by the main Dart engine
                  // (dictStorageBridgeReply).
                  body.find("\"dictStorage\"") != std::string::npos;
              const std::string key = "\"__bridgeId\":";
              size_t pos = body.find(key);
              if (!deferred && pos != std::string::npos) {
                pos += key.size();
                size_t end = pos;
                while (end < body.size() && body[end] >= '0' &&
                       body[end] <= '9') {
                  ++end;
                }
                if (end > pos && webview_) {
                  std::string id = body.substr(pos, end - pos);
                  std::wstring script = L"window.__fushiBridgeResolve && "
                                        L"window.__fushiBridgeResolve(" +
                                        Utf8ToWide(id) + L", null);";
                  webview_->ExecuteScript(script.c_str(), nullptr);
                }
              }
            }
            return S_OK;
          })
          .Get(),
      nullptr);

  // Intercept image:// and dictmedia:// and route the bytes from the main
  // Dart engine (the in-app InAppWebView handles both schemes).
  //
  // BUG-6132: same filter as the in-app fork (in_app_webview.cpp). The legacy
  // AddWebResourceRequestedFilter never matches requests from out-of-process
  // iframes, and the popup's sandboxed srcdoc iframes are isolated into their
  // own renderer process, so their dictionary media never reached this handler.
  wil::com_ptr<ICoreWebView2_22> webview22;
  if (SUCCEEDED(webview_->QueryInterface(IID_PPV_ARGS(&webview22)))) {
    webview22->AddWebResourceRequestedFilterWithRequestSourceKinds(
        L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL,
        COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_DOCUMENT);
  } else {
    NativeGlog("[webview2][warn] ICoreWebView2_22 unavailable: sandboxed "
               "dictionary iframes cannot load image:// / dictmedia:// "
               "(BUG-6132)");
    webview_->AddWebResourceRequestedFilter(
        L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
  }
  webview_->add_WebResourceRequested(
      Callback<ICoreWebView2WebResourceRequestedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2WebResourceRequestedEventArgs* args) -> HRESULT {
            wil::com_ptr<ICoreWebView2WebResourceRequest> req;
            args->get_Request(&req);
            wil::unique_cotaskmem_string uri;
            req->get_Uri(&uri);
            std::string url = WideToUtf8(uri.get());
            // Route BOTH custom schemes through the main Dart engine, matching
            // the in-app InAppWebView (image:// gaiji/img bytes + dictmedia://
            // dictionary stylesheets). Anything else is a popup asset served by
            // the virtual host.
            const bool is_image = url.rfind("image://", 0) == 0;
            const bool is_dictmedia = url.rfind("dictmedia://", 0) == 0;
            // 大结果词条的取回（in-app P1-B 的应用外版本）走同一个 Dart 解析器。
            const bool is_entries = IsGlobalLookupEntriesUrl(url);
            if (!is_image && !is_dictmedia && !is_entries) {
              return S_OK;  // Let the virtual host serve popup assets.
            }
            if (!media_resolver_) {
              return S_OK;
            }
            wil::com_ptr<ICoreWebView2Deferral> deferral;
            args->GetDeferral(&deferral);
            // Keep args + deferral alive until Dart replies. Both this callback
            // and the resolver's reply run on the platform thread, so building
            // the response here is safe.
            wil::com_ptr<ICoreWebView2WebResourceRequestedEventArgs> args_keep =
                args;
            // Bytes AND Content-Type both come from Dart (the in-app
            // DictionaryMediaRequest.contentType), never guessed from the URL.
            media_resolver_(
                url, [this, deferral, args_keep, url](MediaReply reply) {
                  const bool found =
                      !reply.bytes.empty() && !reply.content_type.empty();
                  wil::com_ptr<IStream> stream = SHCreateMemStream(
                      found ? reply.bytes.data() : nullptr,
                      found ? static_cast<UINT>(reply.bytes.size()) : 0);
                  const std::wstring headers =
                      found ? MediaResponseHeaders(url, reply.content_type)
                            : std::wstring();
                  wil::com_ptr<ICoreWebView2WebResourceResponse> resp;
                  env_->CreateWebResourceResponse(
                      stream.get(), found ? 200 : 404,
                      found ? L"OK" : L"Not Found", headers.c_str(), &resp);
                  args_keep->put_Response(resp.get());
                  deferral->Complete();
                });
            return S_OK;
          })
          .Get(),
      nullptr);
}

void GlobalLookupWindow::DispatchGamepadAction(const std::string& action,
                                               double dy) {
  if (recovering_ || !webview_ready_ || !webview_) {
    return;
  }
  // 动作名白名单：本方法把字符串拼进 ExecuteScript，绝不透传任意输入。
  static const char* const kAllowedActions[] = {"next", "prev", "mine", "audio",
                                                "scroll"};
  bool allowed = false;
  for (const char* const candidate : kAllowedActions) {
    if (action == candidate) {
      allowed = true;
      break;
    }
  }
  if (!allowed) {
    return;
  }
  const std::wstring action_w(action.begin(), action.end());
  const std::wstring script =
      L"window.__globalLookupHost && "
      L"window.__globalLookupHost.gamepadAction('" + action_w + L"', " +
      std::to_wstring(dy) + L");";
  webview_->ExecuteScript(script.c_str(), nullptr);
}

void GlobalLookupWindow::SettleQueuedMine(const std::string& json_literal) {
  if (recovering_ || !webview_ready_ || !webview_) {
    // The card page (and every "queued" mark it held) is gone or not built
    // yet: nothing to settle. Dart already toasted the outcome in the main
    // window, so dropping this is lossless.
    return;
  }
  // |json_literal| is a JS string literal (Dart double-encodes the settlement,
  // same as ResolveBridge); the host JSON.parses it. Never splice raw objects.
  if (json_literal.empty() || json_literal.front() != '"' ||
      json_literal.back() != '"') {
    return;
  }
  const std::wstring script =
      L"window.__globalLookupHost && "
      L"window.__globalLookupHost.settleQueuedMine(" +
      Utf8ToWide(json_literal) + L");";
  webview_->ExecuteScript(script.c_str(), nullptr);
}

void GlobalLookupWindow::RenderJson(const std::string& full_script) {
  if (reveal_state_.route_dismissed) {
    return;
  }
  // full_script is the complete JS built in Dart (settings + lookupEntries +
  // renderPopup), mirroring dictionary_popup_webview._pushResults. Cached until
  // the page finishes loading (renderPopup must exist).
  if (recovering_ || !webview_ready_ || !webview_) {
    pending_json_ = full_script;
    return;
  }
  // TODO-1268 (BUG-693) -- deterministic dead-surface detection. The overlay
  // WebView2 is prewarmed once and lives (hidden) for the whole app session;
  // when its process tree dies mid-session (runtime update, GPU reset, OOM
  // kill, crash) the COM proxies stay alive and webview_ready_ stays TRUE, so
  // this ExecuteScript used to be fired blind into a dead page: the host never
  // posted overlaySize/popupRendered again and every later lookup could only
  // blank-reveal via the Dart READY-SAFETY fallback until app restart -- the
  // TODO-1268 device-log signature (lookupText -> searched -> showAt ->
  // READY-SAFETY, zero host messages). The webview-level ProcessFailed event
  // alone is NOT a reliable trigger for this (a force-killed process tree was
  // observed to raise no event at all in the offscreen harness), so liveness
  // is checked HERE, on the call itself: a FAILED synchronous HRESULT or a
  // FAILED completion HRESULT can only mean an infra-dead surface (JS
  // exceptions still complete with S_OK), and either one triggers
  // RecoverDeadWebView which caches this script and rebuilds the
  // environment/controller/webview; NavigationCompleted then replays it, so
  // the very lookup that DISCOVERS the dead surface still renders a real card.
  const std::string script_copy = full_script;
  HRESULT sync_hr = webview_->ExecuteScript(
      Utf8ToWide(full_script).c_str(),
      Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
          [this, script_copy](HRESULT error_code, LPCWSTR) -> HRESULT {
            if (FAILED(error_code)) {
              ReportOverlayError(
                  "overlay ExecuteScript completed with failure; recovering",
                  error_code);
              RecoverDeadWebView(script_copy);
            }
            return S_OK;
          })
          .Get());
  if (FAILED(sync_hr)) {
    ReportOverlayError("overlay ExecuteScript call failed; recovering",
                       sync_hr);
    RecoverDeadWebView(full_script);
  }
}

// TODO-1268 (BUG-693) -- rebuild a dead overlay WebView2 in place.
//
// [replay_script] is cached into pending_json_ (last-wins, the same contract
// the not-ready path uses) and re-executed by NavigationCompleted once the
// rebuilt surface finishes loading the host document. A burst of failed
// renders (or a ProcessFailed racing the ExecuteScript failure path) triggers
// exactly ONE rebuild via the recovering_ guard; later calls only refresh the
// replay payload. The window itself (hwnd_) survives -- only the WebView2
// environment/controller/webview are torn down and recreated, and
// ConfigureWebView re-registers every handler on the new instance.
void GlobalLookupWindow::RecoverDeadWebView(const std::string& replay_script) {
  if (!replay_script.empty()) {
    pending_json_ = replay_script;
  }
  webview_ready_ = false;
  // The replacement host document restarts its JS geometry counter. Retaining
  // the retired document's high-water mark would reject every valid epoch from
  // the recovered realm even though the immutable lookup route is unchanged.
  latest_geometry_epoch_ = 0;
  shell_rects_css_.clear();
  ClearPendingShellGeometry();
  if (recovering_) {
    return;
  }
  recovering_ = true;
  // The old proxies point into a dead process tree; releasing them is safe.
  controller_ = nullptr;
  webview_ = nullptr;
  env_ = nullptr;
  // 背景逐像素透明：composition controller 也在死进程里，释放它让重建分支重造并
  // 重新 put_RootVisualTarget。hwnd_ 仍活，dcomp target/visual 保留复用（幂等）。
  composition_controller_ = nullptr;
  if (hwnd_ != nullptr) {
    EnsureWebView();
  }
}

namespace {

// The only document allowed to lock (and then talk to) this bridge: the
// virtual-host page ConfigureWebView navigates to.
constexpr wchar_t kGlobalLookupHostDocumentUrl[] =
    L"https://hibiki.popup/global_lookup_host.html";
constexpr char kBridgeTokenField[] = "__fushiBridgeToken";

bool IsExpectedBridgeLockSource(const std::wstring& source) {
  const std::wstring expected(kGlobalLookupHostDocumentUrl);
  if (source.size() < expected.size() ||
      source.compare(0, expected.size(), expected) != 0) {
    return false;
  }
  // Exact document, optionally followed by a query / fragment only.
  return source.size() == expected.size() ||
         source[expected.size()] == L'?' || source[expected.size()] == L'#';
}

// >=128 bit random token: 32 bytes from the system-preferred RNG, lower hex.
bool GenerateBridgeLockToken(std::string* out) {
  unsigned char bytes[32] = {};
  if (!BCRYPT_SUCCESS(BCryptGenRandom(nullptr, bytes,
                                      static_cast<ULONG>(sizeof(bytes)),
                                      BCRYPT_USE_SYSTEM_PREFERRED_RNG))) {
    return false;
  }
  static const char kHex[] = "0123456789abcdef";
  std::string token;
  token.reserve(sizeof(bytes) * 2);
  for (unsigned char b : bytes) {
    token.push_back(kHex[b >> 4]);
    token.push_back(kHex[b & 0x0F]);
  }
  SecureZeroMemory(bytes, sizeof(bytes));
  *out = std::move(token);
  return true;
}

bool BridgeTokensEqual(const std::string& a, const std::string& b) {
  if (a.size() != b.size()) {
    return false;
  }
  unsigned char diff = 0;
  for (size_t i = 0; i < a.size(); ++i) {
    diff |= static_cast<unsigned char>(a[i]) ^ static_cast<unsigned char>(b[i]);
  }
  return diff == 0;
}

}  // namespace

// Fushi bridge lock — global_lookup_host.js forwards a popup document's
// callHandler('_fushiLockBridge') as { handler: '_fushiLockBridge' } from the
// top-level host document. Grant once per top-level document; the token goes
// back ONLY to the host closure via window.__fushiBridgeLockResult (the host
// then stamps it on every outbound message and answers the popup realm).
void GlobalLookupWindow::HandleBridgeLockRequest(const std::wstring& source) {
  if (!webview_) {
    return;
  }
  std::string token;
  bool granted = false;
  if (!bridge_lock_token_.empty()) {
    NativeGlog("[bridge-lock][warn] refused _fushiLockBridge: already locked");
  } else if (!IsExpectedBridgeLockSource(source)) {
    NativeGlog("[bridge-lock][warn] refused _fushiLockBridge from source=" +
               WideToUtf8(source));
  } else if (!GenerateBridgeLockToken(&token)) {
    NativeGlog("[bridge-lock][warn] refused _fushiLockBridge: "
               "BCryptGenRandom failed");
  } else {
    bridge_lock_token_ = token;
    bridge_lock_source_ = source;
    granted = true;
  }
  // The token is lower-case hex, safe to splice as a JS string literal.
  std::wstring script =
      L"window.__fushiBridgeLockResult && window.__fushiBridgeLockResult(" +
      (granted ? L"'" + Utf8ToWide(token) + L"'" : std::wstring(L"false")) +
      L");";
  webview_->ExecuteScript(script.c_str(), nullptr);
}

bool GlobalLookupWindow::AuthorizeLockedBridgeMessage(const std::wstring& source,
                                                      std::string* body) {
  if (bridge_lock_token_.empty()) {
    return true;  // Unlocked: legacy behaviour, byte-for-byte.
  }
  std::string token;
  if (source != bridge_lock_source_ ||
      !ReadTopLevelJsonString(*body, kBridgeTokenField, &token) ||
      !BridgeTokensEqual(token, bridge_lock_token_)) {
    NativeGlog("[bridge-lock][warn] dropped message on locked bridge "
               "(missing/invalid token or unexpected source=" +
               WideToUtf8(source) + ")");
    return false;
  }
  // The host puts the token FIRST; strip it so Dart (and its message log)
  // never sees it. Any other layout is still authorized, just not stripped.
  const std::string prefix =
      std::string("{\"") + kBridgeTokenField + "\":\"" + token + "\"";
  if (body->compare(0, prefix.size(), prefix) == 0) {
    const size_t next = prefix.size();
    if (next < body->size() && (*body)[next] == ',') {
      *body = "{" + body->substr(next + 1);
    } else if (next < body->size() && (*body)[next] == '}') {
      *body = "{" + body->substr(next);
    }
  }
  return true;
}

void GlobalLookupWindow::ResolveBridge(int64_t id,
                                       const std::string& json_value) {
  if (!webview_) {
    return;
  }
  // json_value is a ready JS string literal (Dart double-encodes it) — the
  // overlay adapter does JSON.parse on it. Splice it in verbatim.
  std::wstring script = L"window.__fushiBridgeResolve && "
                        L"window.__fushiBridgeResolve(" +
                        std::to_wstring(id) + L", " + Utf8ToWide(json_value) +
                        L");";
  webview_->ExecuteScript(script.c_str(), nullptr);
}

LRESULT CALLBACK GlobalLookupWindow::WndProc(HWND hwnd, UINT message,
                                             WPARAM wparam,
                                             LPARAM lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto* create = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(hwnd, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    auto* self = static_cast<GlobalLookupWindow*>(create->lpCreateParams);
    self->hwnd_ = hwnd;
    return DefWindowProc(hwnd, message, wparam, lparam);
  }
  auto* self = reinterpret_cast<GlobalLookupWindow*>(
      GetWindowLongPtr(hwnd, GWLP_USERDATA));
  if (self != nullptr) {
    return self->HandleMessage(message, wparam, lparam);
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
}

// TODO-867 P2: apply a rounded-rectangle window region so the opaque WebView2
// lookup window has rounded corners that match popup.css's 10px card radius.
// Called on every WM_SIZE. The corner diameter (2 * radius) is scaled by the
// window DPI so the rounding stays a constant ~10 logical px across monitors.
//
// BUG-749 — when the host has reported per-shell rects (transient cascade
// mode), the region is the UNION of those rounded card rects instead of the
// full window. Root cause chain: the TODO-1345 reserved cascade floor makes
// the revealed window span ~the whole work area (so a nested child never
// moves the window = BUG-583 zero-motion); this window is OPAQUE (no
// WS_EX_LAYERED, WebView2 composition), so a full-window region both painted
// a near-fullscreen sheet AND swallowed every click meant for the app below —
// the user's "click the next word in the clipboard panel → the card just
// vanishes and the click is eaten" regression. Clipping the region to the
// real cards keeps the window geometry 100% untouched (zero-motion holds)
// while gap clicks physically pass through to whatever is beneath.
void GlobalLookupWindow::ApplyRoundedRegion() {
  if (!OwnsLiveWindow()) {
    return;
  }
  RECT rc = {};
  if (!GetClientRect(hwnd_, &rc)) {
    return;
  }
  const int width = rc.right - rc.left;
  const int height = rc.bottom - rc.top;
  if (width <= 0 || height <= 0) {
    return;
  }
  UINT dpi = GetDpiForWindow(hwnd_);
  if (dpi == 0) {
    dpi = 96;
  }
  // 10 logical px radius -> diameter = 20 logical px, scaled to physical px.
  const int diameter = MulDiv(20, static_cast<int>(dpi), 96);
  // Phase C（弹窗尺寸精细化 2026-07-13）— 用户正拖右下角 grip 调整瞬态窗尺寸时，跳过
  // shell 卡矩形裁剪、临时用整窗区域，让窗口可见地随拖拽增长（否则区域钉死在旧卡矩形，
  // 拖拽毫无视觉变化）。WM_EXITSIZEMOVE 结束时 resizing_=false 并重新 ApplyRoundedRegion
  // 复原 shell 裁剪。面板实例 shell_rects_css_ 恒空，本就走整窗区域，此条件对它是 no-op。
  // Pending rects describe the DOM *after* commitLayerShift.  WM_SIZE,
  // WM_DPICHANGED and WM_EXITSIZEMOVE can all run synchronously inside the
  // preceding SetWindowPos, while the WebView still presents the committed
  // layer.  Consuming pending rects from any of those paths clips the old
  // parent for one frame and then installs the same HRGN a second time in
  // FinalizePendingShellGeometry.  Keep every incidental region rebuild on the
  // committed geometry; the finalizer moves pending -> committed first and is
  // the only place allowed to expose the new hit/paint region.
  const std::vector<std::array<double, 4>>& region_rects = shell_rects_css_;
  if (fushi::global_lookup::ShouldUseEmptyHitRegionWhilePendingCommit(
          !region_rects.empty(), shell_geometry_pending_, resizing_)) {
    // Keep the HWND click-through until commitLayerShift confirms the card
    // origin and FinalizePendingShellGeometry installs the real rounded union.
    HRGN empty_region = CreateRectRgn(0, 0, 0, 0);
    if (empty_region != nullptr &&
        SetWindowRgn(hwnd_, empty_region, FALSE) == 0) {
      DeleteObject(empty_region);
    }
    return;
  }
  if (!region_rects.empty() && !resizing_) {
    const double dpr = static_cast<double>(dpi) / 96.0;
    HRGN union_region = CreateRectRgn(0, 0, 0, 0);
    if (union_region != nullptr) {
      bool any = false;
      for (const std::array<double, 4>& r : region_rects) {
        if (r[2] <= 0 || r[3] <= 0) {
          continue;
        }
        const int l = static_cast<int>(std::floor(r[0] * dpr));
        const int t = static_cast<int>(std::floor(r[1] * dpr));
        const int rt = static_cast<int>(std::ceil((r[0] + r[2]) * dpr));
        const int b = static_cast<int>(std::ceil((r[1] + r[3]) * dpr));
        HRGN shell = CreateRoundRectRgn(l, t, rt + 1, b + 1, diameter, diameter);
        if (shell != nullptr) {
          CombineRgn(union_region, union_region, shell, RGN_OR);
          DeleteObject(shell);
          any = true;
        }
      }
      if (any) {
        // SetWindowRgn takes ownership on success; the system frees it.
        // DComp presents pixels independently. FALSE avoids asking user32 to
        // repaint the whole WebView while still updating its Win32 hit region;
        // windowed overlays retain the normal redraw request.
        const BOOL redraw_region = composition_active_ ? FALSE : TRUE;
        if (SetWindowRgn(hwnd_, union_region, redraw_region) != 0) {
          return;
        }
      }
      // Ownership stays with us on failure (and when no valid card existed).
      DeleteObject(union_region);
    }
    // Region build failed -> fall through to the full-window region (worse UX,
    // never a missing/garbage region).
  }
  HRGN region =
      CreateRoundRectRgn(0, 0, width + 1, height + 1, diameter, diameter);
  if (region != nullptr) {
    // SetWindowRgn takes ownership of the region on success; the system frees it.
    const BOOL redraw_region = composition_active_ ? FALSE : TRUE;
    if (SetWindowRgn(hwnd_, region, redraw_region) == 0) {
      DeleteObject(region);
    }
  }
}

// 2026-08-23 弹窗观感 — 投影同步单漏斗（调用点：WM_WINDOWPOSCHANGED /
// WM_EXITSIZEMOVE；Hide 与 ForgetDeadWindow 直接
// shadow_.Hide()）。
//
// 可见性判据 = revealed_ && visible_：离屏渲染（ShowAt 的 OffscreenX 停靠、
// PrewarmWebView、gal 采集面 ResizeOffscreen）全程不带影；卡片真正上屏
// （Reveal/RevealStack 置位）后影子才出现。卡矩形用 shellRects（BUG-749 的
// 卡片几何真相源，瞬态级联逐卡画影）；面板实例 shellRects 恒空 → 整窗一影。
// 模态 resize 循环（resizing_）中卡矩形已失真且每帧重画会拖慢拖拽：传
// defer_repaint 让影子窗"几何脏了就先藏"，WM_EXITSIZEMOVE 复原。半径 10
// 与 ApplyRoundedRegion 的 10 逻辑 px（diameter 20）同源，两者必须一起改。
void GlobalLookupWindow::SyncShadow() {
  // shellRects has announced a future DOM origin but the current root/shadow is
  // still correct on screen. Keep that existing layered bitmap in place until
  // the paint-ready finalize instead of hiding it on the intermediate HWND
  // resize and synchronously rasterising it twice.
  if (shell_geometry_pending_) {
    return;
  }
  const bool show = revealed_ && visible_ && OwnsLiveWindow() &&
                    IsWindowVisible(hwnd_);
  // Match the visible DOM/HRGN transaction.  A topmost guard or
  // WM_WINDOWPOSCHANGED may call this between shellRects and layer-shift
  // completion; using pending rects there would hide or move the correct old
  // shadow before the new pixels exist.
  const std::vector<std::array<double, 4>>& shadow_rects = shell_rects_css_;
  shadow_.Sync(hwnd_, show,
               resizing_ ? std::vector<std::array<double, 4>>{}
                         : shadow_rects,
               10, resizing_);
}

// BUG-749 / BUG-1833 — parse
// {handler:'shellRects', args:['l,t,w,h;l,t,w,h;…', geometryEpoch]}.
// shellRects announces the bbox transaction before Dart's revealStack arrives.
// Advancing the native epoch high-water here prevents a delayed A resize from
// moving the HWND after B's newer region was already observed. Legacy one-arg
// payloads retain epoch zero until this host document starts versioned geometry.
void GlobalLookupWindow::SetShellRectsFromCsv(const std::string& body) {
  const std::string args_marker = "\"args\":[\"";
  const size_t args_at = body.find(args_marker);
  if (args_at == std::string::npos) {
    return;
  }
  const size_t start = args_at + args_marker.size();
  const size_t end = body.find('"', start);
  if (end == std::string::npos || end <= start) {
    return;
  }
  int64_t geometry_epoch = 0;
  size_t cursor = end + 1;
  while (cursor < body.size() &&
         (body[cursor] == ' ' || body[cursor] == '\t')) {
    ++cursor;
  }
  if (cursor < body.size() && body[cursor] == ',') {
    ++cursor;
    while (cursor < body.size() &&
           (body[cursor] == ' ' || body[cursor] == '\t')) {
      ++cursor;
    }
    const char* first = body.data() + cursor;
    const char* last = body.data() + body.size();
    const auto parsed = std::from_chars(first, last, geometry_epoch);
    if (parsed.ec != std::errc() || parsed.ptr == first || geometry_epoch <= 0) {
      return;
    }
  }
  const std::string csv = body.substr(start, end - start);
  std::vector<std::array<double, 4>> rects;
  size_t pos = 0;
  while (pos < csv.size()) {
    size_t next = csv.find(';', pos);
    if (next == std::string::npos) {
      next = csv.size();
    }
    const std::string rect_str = csv.substr(pos, next - pos);
    std::array<double, 4> rect{};
    int idx = 0;
    size_t p = 0;
    bool ok = true;
    while (idx < 4 && p <= rect_str.size()) {
      size_t comma = rect_str.find(',', p);
      if (comma == std::string::npos) {
        comma = rect_str.size();
      }
      try {
        rect[idx] = std::stod(rect_str.substr(p, comma - p));
      } catch (...) {
        ok = false;
        break;
      }
      ++idx;
      p = comma + 1;
    }
    if (ok && idx == 4) {
      rects.push_back(rect);
    }
    pos = next + 1;
  }
  if (rects.empty()) {
    return;
  }
  if (!BeginGeometryRequest(geometry_epoch)) {
    return;
  }
  pending_shell_rects_css_ = std::move(rects);
  pending_shell_geometry_epoch_ = geometry_epoch;
  shell_geometry_pending_ = true;
  // Do not apply pending HRGN here. The HWND and WebView layer still use the
  // preceding origin; applying the new card-local rects now is the exact
  // root→child opening flash. matching reveal/resize executes commitLayerShift,
  // then its completion calls FinalizePendingShellGeometry once both origins
  // agree. Keeping HRGN (rather than disabling it for DComp) is required so
  // transparent gaps remain true Win32 click/wheel pass-through regions.
  // BUG-1833 — shellRects 是即将到来的同 epoch resize 的几何预告。此刻 HWND
  // 仍是旧尺寸；同步重画不仅会提交错误事务的影子，还会在 overlaySize 消息送达
  // Dart 之前阻塞 UI 线程。matching resize/reveal 成功后会以新 HWND 尺寸和刚
  // 提交的 shell_rects_css_ 显式同步一次；WM_WINDOWPOSCHANGED 若已先画过，几何
  // 指纹会让该同步免重栅格，因此这里不得抢跑。
}

void GlobalLookupWindow::ForwardGlobalClickToHost(int screen_x, int screen_y) {
  if (webview_ == nullptr || hwnd_ == nullptr) {
    return;
  }
  RECT rc;
  GetWindowRect(hwnd_, &rc);
  // Screen physical px -> window-local physical px -> host CSS px (÷ dpr). This
  // is the documented "WH_MOUSE_LL physical -> web CSS px" boundary; the host
  // layout math stays in CSS px throughout. Window DPI (96-based) gives dpr.
  UINT dpi = GetDpiForWindow(hwnd_);
  if (dpi == 0) {
    dpi = 96;
  }
  const double dpr = static_cast<double>(dpi) / 96.0;
  const double local_x = static_cast<double>(screen_x - rc.left) / dpr;
  const double local_y = static_cast<double>(screen_y - rc.top) / dpr;
  std::wstring script =
      L"window.__globalLookupHost && "
      L"window.__globalLookupHost.handleGlobalClick(" +
      std::to_wstring(local_x) + L", " + std::to_wstring(local_y) + L");";
  webview_->ExecuteScript(script.c_str(), nullptr);
}

// 拍板 7kbmnugTRi-window — 卡内改句子：键盘的借与还。
bool GlobalLookupWindow::SetTextInputActive(bool active) {
  if (!active) {
    EndTextInput();
    return false;
  }
  if (!IsShowing() || !revealed_ || direct_process_client_active_ ||
      controller_ == nullptr) {
    return false;
  }
  const HWND previous_foreground = GetForegroundWindow();
  const bool self_activation_was_allowed = self_activation_allowed_;
  self_activation_allowed_ = true;
  if (previous_foreground != hwnd_ && !SetForegroundWindow(hwnd_)) {
    // 点卡片的那一下由 WebView2 的浏览器进程收走，系统可能不认本进程「刚收到输入」
    // 而拒绝。借当前前台线程的输入状态再试一次。
    const DWORD foreground_thread =
        previous_foreground != nullptr
            ? GetWindowThreadProcessId(previous_foreground, nullptr)
            : 0;
    const DWORD self_thread = GetCurrentThreadId();
    if (foreground_thread != 0 && foreground_thread != self_thread &&
        AttachThreadInput(self_thread, foreground_thread, TRUE)) {
      SetForegroundWindow(hwnd_);
      AttachThreadInput(self_thread, foreground_thread, FALSE);
    }
  }
  const bool focused =
      GetForegroundWindow() == hwnd_ &&
      SUCCEEDED(controller_->MoveFocus(
          COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC));
  self_activation_allowed_ = self_activation_was_allowed;
  if (previous_foreground != hwnd_) {
    text_input_return_foreground_ = previous_foreground;
  }
  if (GetForegroundWindow() == hwnd_) {
    text_input_active_ = true;
    UpdateCopyHotkey();
  }
  NativeGlog("lookup text input begin focused=" +
             std::to_string(focused ? 1 : 0) +
             " active=" + std::to_string(text_input_active_ ? 1 : 0));
  return focused;
}

void GlobalLookupWindow::EndTextInput() {
  const HWND return_foreground = text_input_return_foreground_;
  text_input_return_foreground_ = nullptr;
  if (!text_input_active_) {
    return;
  }
  // 先清标志再交还：随后的 WM_ACTIVATE/WA_INACTIVE 是本进程主动交还，不算失焦。
  text_input_active_ = false;
  UpdateCopyHotkey();
  if (GetForegroundWindow() != hwnd_ || return_foreground == nullptr ||
      !IsWindow(return_foreground)) {
    return;
  }
  // 前台钩子也会看到这次交还（BUG-2651 同款放行）。
  expected_foreground_return_ = return_foreground;
  if (!SetForegroundWindow(return_foreground)) {
    expected_foreground_return_ = nullptr;
  }
}

void GlobalLookupWindow::HandleTextInputFocusLoss() {
  if (!text_input_active_ || GetForegroundWindow() == hwnd_) {
    return;
  }
  // 用户自己切走了：前台已经是别人的，不交还；没钉住的卡照常关。
  text_input_active_ = false;
  text_input_return_foreground_ = nullptr;
  UpdateCopyHotkey();
  if (!lookup_pinned_ && IsShowing()) {
    Hide();
  }
}

// BUG-2651 (issue #1581) — 卡片内选区复制。
void GlobalLookupWindow::OnOverlaySelectionChanged(bool has_selection) {
  selection_present_ = has_selection;
  UpdateCopyHotkey();
}

void GlobalLookupWindow::UpdateCopyHotkey() {
  // 「卡片在屏 && 卡片里有非空选区」是接管 Ctrl+C 的唯一条件：卡片一离屏
  // （Hide 的所有来路：点卡外、前台切走、程序化重置）立刻交还，用户在别的应用
  // 里的 Ctrl+C 永远不会被截走。
  // 卡内改句子时键盘已经归卡片，输入框自己处理 Ctrl+C，不能再用热键截走。
  const bool wanted = selection_present_ && IsShowing() && !text_input_active_;
  if (wanted == copy_hotkey_registered_) {
    return;
  }
  if (!wanted) {
    if (hwnd_ != nullptr) {
      UnregisterHotKey(hwnd_, kCopySelectionHotkeyId);
    }
    copy_hotkey_registered_ = false;
    return;
  }
  // MOD_NOREPEAT：按住不放不连发。修饰键精确匹配，Ctrl+Shift+C 等组合不受影响。
  if (RegisterHotKey(hwnd_, kCopySelectionHotkeyId, MOD_CONTROL | MOD_NOREPEAT,
                     'C')) {
    copy_hotkey_registered_ = true;
  } else {
    // 另一个进程已占用全局 Ctrl+C 热键：只能退回「Ctrl+C 归前台应用」的旧行为，
    // 右键菜单的复制仍然可用。
    ReportOverlayError("RegisterHotKey(Ctrl+C) for overlay selection failed",
                       HRESULT_FROM_WIN32(GetLastError()));
  }
}

// BUG-5310 — 卡片里的选区 + 查词热键 = 在卡片里嵌套查词。判据与 Ctrl+C 接管同源
// （selection_present_ && IsShowing()），所以「卡片已收起 / 没选区」时一律回 false，
// Dart 照旧抓前台程序的选区。接没接手以 host `lookupSelection()` 的返回值为准：
// 上报与现场不一致（选区已清 / 只选中空白或注音 / realm 没有桥）时 host 回 false，
// 这次按键退回前台抓取，而不是被吞掉。
void GlobalLookupWindow::LookupOverlaySelection(
    std::function<void(bool)> done) {
  if (!selection_present_ || !IsShowing() || webview_ == nullptr ||
      !webview_ready_) {
    done(false);
    return;
  }
  auto shared_done = std::make_shared<std::function<void(bool)>>(
      std::move(done));
  const HRESULT hr = webview_->ExecuteScript(
      L"(function(){var h=window.__globalLookupHost;"
      L"return !!(h&&typeof h.lookupSelection==='function'&&"
      L"h.lookupSelection());})()",
      Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
          [shared_done](HRESULT error_code, LPCWSTR result_json) -> HRESULT {
            const bool taken = SUCCEEDED(error_code) && result_json != nullptr &&
                               wcscmp(result_json, L"true") == 0;
            (*shared_done)(taken);
            return S_OK;
          })
          .Get());
  if (FAILED(hr)) {
    ReportOverlayError("ExecuteScript(lookupSelection) failed", hr);
    (*shared_done)(false);
  }
}

void GlobalLookupWindow::CopyOverlaySelectionToClipboard() {
  if (webview_ == nullptr || !webview_ready_) {
    return;
  }
  webview_->ExecuteScript(
      L"(function(){var h=window.__globalLookupHost;"
      L"return h&&typeof h.selectedText==='function'?h.selectedText():'';})()",
      Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
          [this](HRESULT error_code, LPCWSTR result_json) -> HRESULT {
            std::wstring text;
            if (SUCCEEDED(error_code) && result_json != nullptr) {
              DecodeJsonStringLiteral(result_json, &text);
            }
            if (text.empty()) {
              // 上报与真实选区不一致（选区在热键落地前被清掉）：以现场为准，
              // 交还 Ctrl+C。host 的「变化才上报」去重状态也必须一起归零，否则
              // 它还停在 true，下一次真选区被当成「没变化」不上报，Ctrl+C 又落回
              // 前台应用（原 bug 复发）。
              OnOverlaySelectionChanged(false);
              if (webview_ != nullptr) {
                webview_->ExecuteScript(
                    L"(function(){var h=window.__globalLookupHost;"
                    L"if(h&&typeof h.resetSelectionReport==='function')"
                    L"h.resetSelectionReport();})()",
                    nullptr);
              }
              return S_OK;
            }
            if (!WriteClipboardUnicodeText(hwnd_, text)) {
              ReportOverlayError("overlay selection clipboard write failed",
                                 HRESULT_FROM_WIN32(GetLastError()));
            }
            return S_OK;
          })
          .Get());
}

void GlobalLookupWindow::HandleContextMenuRequested(
    ICoreWebView2ContextMenuRequestedEventArgs* args) {
  if (args == nullptr) {
    return;
  }
  // 一律接管：WebView2 自带的菜单在这个置顶窗口下面弹，用户根本够不着。
  args->put_Handled(TRUE);
  wil::com_ptr<ICoreWebView2Deferral> deferral;
  if (FAILED(args->GetDeferral(&deferral)) || deferral == nullptr ||
      hwnd_ == nullptr) {
    return;
  }
  // 上一个还没弹出的请求（极快的连续右键）直接收尾，只弹最新的那个。
  if (pending_context_menu_deferral_ != nullptr) {
    pending_context_menu_deferral_->Complete();
  }
  pending_context_menu_args_ = args;
  pending_context_menu_deferral_ = deferral;
  PostMessage(hwnd_, kShowContextMenuMessage, 0, 0);
}

void GlobalLookupWindow::ShowPendingContextMenu() {
  wil::com_ptr<ICoreWebView2ContextMenuRequestedEventArgs> args =
      std::move(pending_context_menu_args_);
  wil::com_ptr<ICoreWebView2Deferral> deferral =
      std::move(pending_context_menu_deferral_);
  if (args == nullptr || deferral == nullptr) {
    return;
  }
  // 选区文本直接取自 WebView2 的菜单目标（右键落点所在 frame 的选区），不经 JS。
  std::wstring selection_text;
  wil::com_ptr<ICoreWebView2ContextMenuTarget> target;
  if (SUCCEEDED(args->get_ContextMenuTarget(&target)) && target != nullptr) {
    BOOL has_selection = FALSE;
    if (SUCCEEDED(target->get_HasSelection(&has_selection)) && has_selection) {
      wil::unique_cotaskmem_string value;
      if (SUCCEEDED(target->get_SelectionText(&value)) && value) {
        selection_text = value.get();
      }
    }
  }
  // 菜单文案沿用 WebView2 自己的本地化标签（跟随系统 UI 语言），只保留对只读
  // 词典卡片有意义的两项：复制 / 全选。「全选」交回 WebView2 原生命令执行。
  std::wstring copy_label;
  std::wstring select_all_label;
  INT32 select_all_command = -1;
  wil::com_ptr<ICoreWebView2ContextMenuItemCollection> items;
  if (SUCCEEDED(args->get_MenuItems(&items)) && items != nullptr) {
    UINT32 count = 0;
    items->get_Count(&count);
    for (UINT32 index = 0; index < count; ++index) {
      wil::com_ptr<ICoreWebView2ContextMenuItem> item;
      if (FAILED(items->GetValueAtIndex(index, &item)) || item == nullptr) {
        continue;
      }
      wil::unique_cotaskmem_string name;
      wil::unique_cotaskmem_string label;
      if (FAILED(item->get_Name(&name)) || !name ||
          FAILED(item->get_Label(&label)) || !label) {
        continue;
      }
      const std::wstring item_name = name.get();
      if (item_name == L"copy") {
        copy_label = label.get();
      } else if (item_name == L"selectAll") {
        select_all_label = label.get();
        item->get_CommandId(&select_all_command);
      }
    }
  }
  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) {
    deferral->Complete();
    return;
  }
  if (!selection_text.empty()) {
    AppendMenuW(menu, MF_STRING, kContextMenuCopyCommand,
                copy_label.empty() ? L"&Copy" : copy_label.c_str());
  }
  if (select_all_command >= 0 && !select_all_label.empty()) {
    AppendMenuW(menu, MF_STRING, kContextMenuSelectAllCommand,
                select_all_label.c_str());
  }
  if (GetMenuItemCount(menu) <= 0 || !IsShowing()) {
    DestroyMenu(menu);
    deferral->Complete();
    return;
  }
  POINT cursor{};
  GetCursorPos(&cursor);
  // TrackPopupMenu 的已知契约：宿主窗口不是前台时，点菜单外不会收起菜单、Esc 也
  // 到不了菜单。卡片是 WS_EX_NOACTIVATE，所以弹菜单期间临时把前台拿过来（刚发生
  // 的右键让本进程有资格这么做），菜单结束后若前台还在我们手里就原样还回去。
  const HWND previous_foreground = GetForegroundWindow();
  // BUG-2788 — 卡片唯一一处主动激活；激活守卫只放行菜单这一窗口期。
  self_activation_allowed_ = true;
  const bool took_foreground = previous_foreground != hwnd_ &&
                               SetForegroundWindow(hwnd_) != FALSE;
  context_menu_active_ = true;
  const UINT command = static_cast<UINT>(TrackPopupMenuEx(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, cursor.x, cursor.y,
      hwnd_, nullptr));
  context_menu_active_ = false;
  self_activation_allowed_ = false;
  // 同一契约的后半截：让菜单循环确实退出后再继续。
  PostMessage(hwnd_, WM_NULL, 0, 0);
  DestroyMenu(menu);
  if (command == kContextMenuCopyCommand) {
    if (!WriteClipboardUnicodeText(hwnd_, selection_text)) {
      ReportOverlayError("overlay context-menu clipboard write failed",
                         HRESULT_FROM_WIN32(GetLastError()));
    }
  } else if (command == kContextMenuSelectAllCommand) {
    args->put_SelectedCommandId(select_all_command);
  }
  deferral->Complete();
  if (took_foreground && previous_foreground != nullptr &&
      IsWindow(previous_foreground) && GetForegroundWindow() == hwnd_) {
    // 前台钩子会看到这次交还；它不是用户点卡外，登记一下让钩子放过它。
    expected_foreground_return_ = previous_foreground;
    if (!SetForegroundWindow(previous_foreground)) {
      expected_foreground_return_ = nullptr;
    }
  }
}

LRESULT GlobalLookupWindow::HandleMessage(UINT message, WPARAM wparam,
                                          LPARAM lparam) {
  switch (message) {
    // BUG-1479 — 显示期间周期性重申置顶。见 ReassertTopmost 的注释：查词卡被
    // galgame 盖住不是独占全屏那条 OS 硬限制（那样 Luna 也会中招），是同一置顶带内
    // 「最后一次 SetWindowPos 的赢」而我们只在 Reveal 设过一次。
    case WM_TIMER:
      if (wparam == kTopmostGuardTimerId) {
        ReassertTopmost();
        return 0;
      }
      // 别的定时器（本类目前没有，但别给未来留坑）交回系统。
      // 这里**不能**写 break：本 switch 每个分支都 return，break 会掉到函数尾部
      // 而没有返回值 —— CI 的 /WX 把 C4715 当错误（本机 debug 构建不开 /WX，
      // 所以本地那次 `flutter build windows --debug` 是绿的，别再被它骗一次）。
      return DefWindowProc(hwnd_, message, wparam, lparam);
    case WM_HOTKEY:
      // BUG-2651 — 只在「卡片在屏且里面有非空选区」时注册的 Ctrl+C。
      if (wparam == static_cast<WPARAM>(kCopySelectionHotkeyId)) {
        CopyOverlaySelectionToClipboard();
        return 0;
      }
      return DefWindowProc(hwnd_, message, wparam, lparam);
    case fushi::kLowLevelKeyboardCopyMessage:
      // 反馈 4c0IeCpSjb — 游戏内查词卡在屏时键盘护盾吞掉了 Ctrl+C（游戏看不到 Ctrl，
      // 不再触发快进），热键因此收不到；改由钩子线程投这条消息，走同一个复制出口。
      // 没有选区时与热键未注册时一致：什么都不做。
      if (selection_present_ && IsShowing()) {
        CopyOverlaySelectionToClipboard();
      }
      return 0;
    case kShowContextMenuMessage:
      ShowPendingContextMenu();
      return 0;
    case WM_ACTIVATE:
      if (IsTextInputFocusLoss(wparam, text_input_active_)) {
        PostMessage(hwnd_, kTextInputFocusLostMessage, 0, 0);
      }
      return DefWindowProc(hwnd_, message, wparam, lparam);
    case kTextInputFocusLostMessage:
      HandleTextInputFocusLoss();
      return 0;
    case fushi::kLowLevelMouseClickMessage:
      // BUG-1048 — 钩子线程投递的全局点击（wparam 打包屏幕物理坐标，lparam=是否
      // 落在本窗口 rect 内）。真正的决策（关闭 / 转发给 host）在这里做，钩子线程
      // 只搬坐标：那条线程必须随时能返回，否则整个系统的鼠标输入都跟着它排队。
      HandleGlobalClick(
          fushi::UnpackMouseHookPoint(wparam),
          (lparam & fushi::kLowLevelMouseClickInsideBit) != 0,
          (lparam & fushi::kLowLevelMouseClickConsumedBit) != 0);
      return 0;
    case fushi::kLowLevelMouseWheelMessage:
      // BUG-1166 — 钩子线程已把这一格滚轮从输入流里吞掉（游戏收不到了），这里负责
      // 让卡片照常滚。同样是钩子线程只搬数据、窗口线程做事。
      HandleGlobalWheel(fushi::UnpackMouseHookPoint(wparam),
                         fushi::UnpackMouseHookWheel(lparam));
      return 0;
    case fushi::kLowLevelMouseShieldReleaseMessage:
      // BUG-1882 — matching mouse-up 已由高优先级 hook 线程观测；跨进程
      // DirectInput publication 在本窗口线程撤销，与下一次 Reveal 串行，避免旧 up
      // 删除新 popup 的 gate。
      fushi::FinalizeLowLevelMouseDirectInputShield(hwnd_);
      return 0;
    case WM_WINDOWPOSCHANGED:
      // 2026-08-23 弹窗观感 — 投影同步单漏斗：移动/缩放/显隐/Z 序变化（含
      // ReassertTopmost 的置顶重申与 Reveal/ResizeTo 的每一次 SetWindowPos）
      // 全部经过本消息，投影窗在此一处跟随，杜绝散落的手工同步点漂移。
      // 必须交回 DefWindowProc：WM_SIZE / WM_MOVE 是它在这里派生的。
      SyncShadow();
      return DefWindowProc(hwnd_, message, wparam, lparam);
    case WM_SIZE:
      if (controller_) {
        RECT rc;
        GetClientRect(hwnd_, &rc);
        RECT current = {};
        const bool has_current = SUCCEEDED(controller_->get_Bounds(&current));
        if (direct_process_client_active_ && visible_ && revealed_) {
          // A deep gal cascade may temporarily grow the HWND/WebView viewport.
          // Shrinking the HWND back to root must clip that already-rendered
          // surface, not shrink Chromium's viewport and reflow/repaint the live
          // root card. A fresh lookup clears direct mode before its first size,
          // so normal root/desktop sizing still resets the viewport exactly.
          if (has_current) {
            rc.right = std::max(rc.right, current.right);
            rc.bottom = std::max(rc.bottom, current.bottom);
          }
        }
        // A deep N→1 close deliberately keeps Chromium's larger viewport and
        // clips it with the smaller HWND. Do not call the COM setter with an
        // identical high-water RECT: WebView2 does not promise an equal Bounds
        // assignment is layout-free, and that was the remaining retained-root
        // redraw path.
        if (!has_current || !EqualRect(&rc, &current)) {
          controller_->put_Bounds(rc);
        }
      }
      // 背景逐像素透明（composition）：put_Bounds 后必须 Commit 才把新尺寸的透明帧
      // 推上桌面；且**不**设窗口 region——逐像素透明已让圆角/卡间隙靠 CSS 呈现，
      // 一个不透明的窗口 region 会硬裁并吞掉透明区（游戏区）的点击。windowed 瞬态
      // 窗保持原有 ApplyRoundedRegion（非 layered，圆角只能靠 region）。
      if (composition_active_) {
        if (dcomp_device_ != nullptr) {
          dcomp_device_->Commit();
        }
        return 0;
      }
      // TODO-867 P2: round the actual window corners to match popup.css's hoshi
      // card radius. The window is opaque (no WS_EX_LAYERED — it conflicts with
      // WebView2's composition surface, see ShowAt), so true rounded corners must
      // come from a window region, not CSS. A real drop-shadow is not achievable
      // on a non-layered topmost window — that is a platform limitation; the CSS
      // border supplies the card frame, this region supplies the rounded corners.
      ApplyRoundedRegion();
      return 0;
    case WM_DPICHANGED: {
      // BUG-1104 — 窗口被拖到另一块缩放不同的显示器（或用户改了缩放）。
      //
      // 两条创建路径都关掉了 WebView2 的自动 monitor-scale 探测（理由见
      // ApplyDpiScale），所以跟随 DPI 变化是**我们的**责任；不处理的话光栅缩放
      // 会永远停在建窗那一刻所在的那块屏上——而这个窗是开机预热、整个 app 会话
      // 只隐藏不销毁的长命窗口，"建窗那一刻" 可能是几小时前的事。
      //
      // lparam 是系统按新 DPI 算好的建议矩形，照单全收是官方契约（窗口的物理
      // 观感大小不变）。SWP_NOZORDER | SWP_NOACTIVATE 保证不动 Z 序、不抢焦点；
      // 且不带任何“显示窗口”标志，所以预热期的隐藏窗口不会凭空出现在桌面上
      // （守卫 global_lookup_dpi_scale_guard_test.dart ③ 就是盯这一点）。
      const RECT* suggested = reinterpret_cast<const RECT*>(lparam);
      if (suggested != nullptr && hwnd_ != nullptr) {
        SetWindowPos(hwnd_, nullptr, suggested->left, suggested->top,
                     suggested->right - suggested->left,
                     suggested->bottom - suggested->top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
      }
      ApplyDpiScale();
      // 上面的 SetWindowPos 若真改了尺寸会触发 WM_SIZE 走同样的收尾；尺寸没变时
      // 不会，所以这里显式再收一次（幂等）。
      if (controller_) {
        RECT rc;
        GetClientRect(hwnd_, &rc);
        RECT current = {};
        const bool has_current = SUCCEEDED(controller_->get_Bounds(&current));
        if (direct_process_client_active_ && visible_ && revealed_) {
          if (has_current) {
            rc.right = std::max(rc.right, current.right);
            rc.bottom = std::max(rc.bottom, current.bottom);
          }
        }
        if (!has_current || !EqualRect(&rc, &current)) {
          controller_->put_Bounds(rc);
        }
      }
      if (composition_active_) {
        if (dcomp_device_ != nullptr) {
          dcomp_device_->Commit();
        }
      } else {
        // 圆角区域的直径按 DPI 算（ApplyRoundedRegion），换屏必须重算。
        ApplyRoundedRegion();
      }
      // 系统建议矩形是按旧位置换算的；停放窗要回到新拓扑下的离屏位。
      ReparkOffscreenIfParked();
      return 0;
    }
    case WM_DISPLAYCHANGE:
      ReparkOffscreenIfParked();
      return DefWindowProc(hwnd_, message, wparam, lparam);
    case WM_ENTERSIZEMOVE:
      // Phase C（弹窗尺寸精细化 2026-07-13）— 进入模态 move/size 循环（面板拖动/调整，
      // 或 —— Phase C 起 —— 瞬态覆盖窗拖右下角 grip）。瞬态窗平时按 shell 卡矩形裁剪
      // 窗口区域，裁剪区不随窗口增大 → 拖拽看不到窗口变大；置 resizing_ 并立即重算区域，
      // 拖拽期间改用整窗区域（见 ApplyRoundedRegion）。面板实例区域本就是整窗，此为 no-op。
      resizing_ = true;
      // Phase C（2026-07-14）— 记下拖拽起始的真实窗口物理尺寸；WM_EXITSIZEMOVE 一并回报，
      // Dart 用「结束−起始」增量折算（抵消恒定级联余量）。GetWindowRect 是拖拽前实际尺寸，
      // 比 Dart 侧 last-sent（可能被 clamp）可靠。
      if (hwnd_ != nullptr) {
        RECT sr{};
        if (GetWindowRect(hwnd_, &sr)) {
          resize_start_w_ = sr.right - sr.left;
          resize_start_h_ = sr.bottom - sr.top;
        }
      }
      ApplyRoundedRegion();
      return 0;
    case WM_EXITSIZEMOVE: {
      // 模态 size 循环结束（Phase C 瞬态覆盖窗拖角 resize）：回报最终窗口 rect
      // （物理 px）供 Dart 持久化（windowMoved → overlay 尺寸键，见 controller 的
      // _onJsMessage / windowMoved 分支）。
      // Phase C — 先复原 resize 期间临时挂起的 shell 区域裁剪（resizing_ 归零后重算）。
      resizing_ = false;
      ApplyRoundedRegion();
      // 拖拽期间投影因防掉帧被隐藏（见 SyncShadow），拖完立刻恢复。
      SyncShadow();
      // BUG-1857 — 拖拽期间 host 让 root 卡随 viewport 长（live-fit）；松手先解除，
      // 再回报 windowMoved 让 Dart 权威重排接管 root 尺寸。顺序有意：先解除后回报，
      // Dart 重排到达时 host 已不在 live 态。
      if (webview_ != nullptr) {
        webview_->ExecuteScript(
            L"window.__globalLookupHost && "
            L"window.__globalLookupHost.endLiveResize();",
            nullptr);
      }
      if (message_cb_ && hwnd_ != nullptr) {
        RECT r{};
        GetWindowRect(hwnd_, &r);
        // Phase C（2026-07-14）— 追加拖拽起始尺寸 [startW, startH]，Dart 用「结束−起始」
        // 增量折算 overlay 尺寸（面板实例读 [0..3] 绝对 rect，忽略 [4][5]，向后兼容）。
        const std::string body =
            std::string("{\"handler\":\"windowMoved\",\"args\":[") +
            std::to_string(r.left) + "," + std::to_string(r.top) + "," +
            std::to_string(r.right - r.left) + "," +
            std::to_string(r.bottom - r.top) + "," +
            std::to_string(resize_start_w_) + "," +
            std::to_string(resize_start_h_) + "]}";
        message_cb_(body, RouteForMessage(body));
      }
      return 0;
    }
    // 背景逐像素透明（composition）— 无子 HWND，客户区鼠标消息直达本窗，转发给
    // composition controller（否则透明面板点不动/滚不动）。windowed 瞬态窗
    // composition_active_=false，落 default→DefWindowProc（子窗自动收输入，行为不变）。
    case WM_MOUSEMOVE:
    case WM_LBUTTONDOWN:
    case WM_LBUTTONUP:
    case WM_LBUTTONDBLCLK:
    case WM_RBUTTONDOWN:
    case WM_RBUTTONUP:
    case WM_MBUTTONDOWN:
    case WM_MBUTTONUP:
    case WM_MOUSEWHEEL:
    case WM_MOUSEHWHEEL:
      if (composition_active_) {
        if (message == WM_MOUSEMOVE) {
          // 追踪离开事件（hover-reveal / 悬停状态需要 mouseleave）。
          TRACKMOUSEEVENT tme{sizeof(TRACKMOUSEEVENT), TME_LEAVE, hwnd_, 0};
          TrackMouseEvent(&tme);
        }
        ForwardCompositionMouse(message, wparam, lparam);
        return 0;
      }
      return DefWindowProc(hwnd_, message, wparam, lparam);
    // BUG-2788 — WS_EX_NOACTIVATE 只挡鼠标点击激活。触摸按下时本窗仍会收到
    // WM_POINTERACTIVATE 与（HIWORD(lParam)=WM_POINTERDOWN 的）WM_MOUSEACTIVATE，
    // 交给 DefWindowProc 会回 MA_ACTIVATE，卡片变成前台：游戏失去前台后宿主「点卡外
    // 吞点击」的判据（前台必须是游戏）失效，触屏点过卡片再点卡外就会推进剧情。
    // 卡片永远不因指针按下而激活（自绘右键菜单用 SetForegroundWindow 主动拿前台，
    // 不经过这两条消息）。Chromium 随后的 SetFocus 由 ActivationGuardProc 否决。
    case WM_POINTERACTIVATE:
    case WM_MOUSEACTIVATE:
      return OverlayNoActivateReply(message);
    // BUG-2770：触摸 / 触控笔原样进 WebView2；鼠标指针与失败时落 DefWindowProc，
    // 由系统提升成上面的鼠标消息，行为不变。
    case WM_POINTERDOWN:
    case WM_POINTERUPDATE:
    case WM_POINTERUP:
    case WM_POINTERENTER:
    case WM_POINTERLEAVE:
      if (ForwardCompositionPointer(message, wparam)) {
        return 0;
      }
      return DefWindowProc(hwnd_, message, wparam, lparam);
    case WM_MOUSELEAVE:
      if (composition_active_ && composition_controller_ != nullptr) {
        POINT pt{0, 0};
        composition_controller_->SendMouseInput(
            COREWEBVIEW2_MOUSE_EVENT_KIND_LEAVE,
            COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_NONE, 0, pt);
        return 0;
      }
      return DefWindowProc(hwnd_, message, wparam, lparam);
    case WM_SETCURSOR:
      // composition 无子窗托管光标：客户区内用 WebView2 请求的光标形状。
      if (composition_active_ && LOWORD(lparam) == HTCLIENT &&
          composition_cursor_ != nullptr) {
        SetCursor(composition_cursor_);
        return TRUE;
      }
      return DefWindowProc(hwnd_, message, wparam, lparam);
    // WM_TIMER 只有 kTopmostGuardTimerId 由本窗口消费；其它 timer 和一切未处理
    // 消息都从这里继续走默认窗口过程。这条 default 已覆盖 switch 的全部剩余路径，
    // 所以函数不存在 C4715 无返回路径——switch 之后**不要**再补一条兜底 return，
    // 那条永远到不了，CI 的 /WX 会把 C4702 unreachable code 直接判成错误。
    default:
      return DefWindowProc(hwnd_, message, wparam, lparam);
  }
}
