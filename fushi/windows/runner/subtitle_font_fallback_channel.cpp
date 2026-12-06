#include "subtitle_font_fallback_channel.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "fushi_channel_names.h"
#include "subtitle_font_fallback.h"
#include "utils.h"

namespace {

namespace fallback = fushi::subtitle_font_fallback;

// `resolveFallbackFaces`：参数是按字幕文本出现顺序排的码位（Int32List），回
// `{faces: [{family, win32Family, regularWeight, boldWeight}, …],
//   faceIndexes: Int32List}`——faces 是进程内完整 face 列表（只追加、下标不变），
// faceIndexes 与入参逐个对应（-1 = 没有字体能画）。
//
// 平台线程上同步跑：每个新码位先在已有 face（通常 2～4 个）里查 cmap，只有都
// 没有时才排一次单字 TextLayout；一条字幕轨的去重码位一次性送来，实际排版次数
// 等于新加 face 的个数，耗时在毫秒级，不值得开工作线程再回跳平台线程。
class SubtitleFontFallbackHost final
    : public fushi_channels::SubtitleFontFallbackMethodHandler {
 public:
  void SubtitleFontFallbackResolveFallbackFaces(const Call& call,
                                                Result result) override {
    const flutter::EncodableValue* args = call.arguments();
    const auto* raw =
        args == nullptr ? nullptr : std::get_if<std::vector<int32_t>>(args);
    if (raw == nullptr) {
      result->Error("bad-args", "expected Int32List of code points");
      return;
    }
    std::vector<uint32_t> codepoints;
    codepoints.reserve(raw->size());
    for (const int32_t value : *raw) {
      codepoints.push_back(value < 0 ? 0u : static_cast<uint32_t>(value));
    }
    const std::vector<int> indexes = resolver_.Resolve(codepoints);

    flutter::EncodableList faces;
    for (const fallback::FallbackFace& face : resolver_.faces()) {
      faces.emplace_back(flutter::EncodableMap{
          {flutter::EncodableValue("family"),
           flutter::EncodableValue(Utf8FromUtf16(face.family.c_str()))},
          {flutter::EncodableValue("win32Family"),
           flutter::EncodableValue(Utf8FromUtf16(face.win32_family.c_str()))},
          {flutter::EncodableValue("regularWeight"),
           flutter::EncodableValue(face.regular_weight)},
          {flutter::EncodableValue("boldWeight"),
           flutter::EncodableValue(face.bold_weight)},
      });
    }
    std::vector<int32_t> face_indexes(indexes.begin(), indexes.end());
    result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("faces"),
         flutter::EncodableValue(std::move(faces))},
        {flutter::EncodableValue("faceIndexes"),
         flutter::EncodableValue(std::move(face_indexes))},
    }));
  }

 private:
  fallback::Resolver resolver_;
};

}  // namespace

void RegisterSubtitleFontFallbackChannel(flutter::BinaryMessenger* messenger) {
  // 进程级：runner 只有一个主窗口引擎，MethodChannel 析构不碰 messenger
  // （与 system_font_list.cpp 同一做法）。face 列表要跨调用保留（libass 的
  // faces[] 语义），所以 host 也是进程级。
  static SubtitleFontFallbackHost host;
  static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      channel;
  channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, fushi_channels::kSubtitleFontFallback,
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        fushi_channels::DispatchSubtitleFontFallback(host, call,
                                                     std::move(result));
      });
}
