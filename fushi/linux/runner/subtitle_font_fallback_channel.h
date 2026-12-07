#ifndef RUNNER_SUBTITLE_FONT_FALLBACK_CHANNEL_H_
#define RUNNER_SUBTITLE_FONT_FALLBACK_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>

// 注册 `app.fushi.reader/subtitle_font_fallback`（`resolveFallbackFaces`，见
// subtitle_font_fallback.h；与 Windows / macOS 同一契约）。face 列表活到进程结束
// （libass faces[] 语义）；返回新建的 channel，调用方持有引用（用完
// g_object_unref）。
FlMethodChannel* fushi_subtitle_font_fallback_channel_new(
    FlBinaryMessenger* messenger);

#endif  // RUNNER_SUBTITLE_FONT_FALLBACK_CHANNEL_H_
