#include "subtitle_font_fallback_channel.h"

#include <cstdint>
#include <vector>

#include "fushi_channel_names.h"
#include "subtitle_font_fallback.h"

namespace {

namespace fallback = fushi::subtitle_font_fallback;

// `resolveFallbackFaces`：参数是按字幕文本出现顺序排的码位（Int32List），回
// `{faces: [{family, win32Family, regularWeight, boldWeight}, …],
//   faceIndexes: Int32List}`——faces 是进程内完整 face 列表（只追加、下标不变），
// faceIndexes 与入参逐个对应（-1 = 没有字体能画）。`win32Family` 是契约里「libass
// get_fallback 返回的族名」那一栏（名字沿用 Windows），fontconfig 上即 FC_FAMILY[0]。
//
// 平台线程上同步跑：每个新码位先在已有 face（通常 2～4 个）的字符集里查，只有都
// 没有时才扫一遍排好序的回退列表；一条字幕轨的去重码位一次性送来，耗时在毫秒级。
class SubtitleFontFallbackHost final
    : public fushi_channels::SubtitleFontFallbackMethodHandler {
 public:
  void SubtitleFontFallbackResolveFallbackFaces(FlMethodCall* call) override {
    FlValue* args = fl_method_call_get_args(call);
    if (args == nullptr ||
        fl_value_get_type(args) != FL_VALUE_TYPE_INT32_LIST) {
      fl_method_call_respond_error(call, "bad-args",
                                   "expected Int32List of code points",
                                   nullptr, nullptr);
      return;
    }
    const int32_t* raw = fl_value_get_int32_list(args);
    const size_t length = fl_value_get_length(args);
    std::vector<uint32_t> codepoints;
    codepoints.reserve(length);
    for (size_t index = 0; index < length; ++index) {
      const int32_t value = raw[index];
      codepoints.push_back(value < 0 ? 0u : static_cast<uint32_t>(value));
    }
    const std::vector<int> indexes = resolver_.Resolve(codepoints);

    g_autoptr(FlValue) faces = fl_value_new_list();
    for (const fallback::FallbackFace& face : resolver_.faces()) {
      FlValue* entry = fl_value_new_map();
      fl_value_set_string_take(entry, "family",
                               fl_value_new_string(face.family.c_str()));
      fl_value_set_string_take(entry, "win32Family",
                               fl_value_new_string(face.libass_family.c_str()));
      fl_value_set_string_take(entry, "regularWeight",
                               fl_value_new_int(face.regular_weight));
      fl_value_set_string_take(entry, "boldWeight",
                               fl_value_new_int(face.bold_weight));
      fl_value_append_take(faces, entry);
    }
    std::vector<int32_t> face_indexes(indexes.begin(), indexes.end());
    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string(result, "faces", faces);
    fl_value_set_string_take(
        result, "faceIndexes",
        fl_value_new_int32_list(face_indexes.data(), face_indexes.size()));
    fl_method_call_respond_success(call, result, nullptr);
  }

 private:
  fallback::Resolver resolver_;
};

// face 列表要跨调用保留（libass 的 faces[] 语义），所以 host 是进程级。
SubtitleFontFallbackHost& Host() {
  static SubtitleFontFallbackHost host;
  return host;
}

void MethodCallCb(FlMethodChannel* channel, FlMethodCall* method_call,
                  gpointer user_data) {
  fushi_channels::DispatchSubtitleFontFallback(Host(), method_call);
}

}  // namespace

FlMethodChannel* fushi_subtitle_font_fallback_channel_new(
    FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel =
      fl_method_channel_new(messenger, fushi_channels::kSubtitleFontFallback,
                            FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, MethodCallCb, nullptr,
                                            nullptr);
  return channel;
}
