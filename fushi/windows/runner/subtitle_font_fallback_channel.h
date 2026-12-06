#ifndef RUNNER_SUBTITLE_FONT_FALLBACK_CHANNEL_H_
#define RUNNER_SUBTITLE_FONT_FALLBACK_CHANNEL_H_

#include <flutter/binary_messenger.h>

// 注册 `app.fushi.reader/subtitle_font_fallback`（`resolveFallbackFaces`，见
// subtitle_font_fallback.h）。通道与 face 列表都活到进程结束；在主窗口 OnCreate
// 里调一次。
void RegisterSubtitleFontFallbackChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_SUBTITLE_FONT_FALLBACK_CHANNEL_H_
