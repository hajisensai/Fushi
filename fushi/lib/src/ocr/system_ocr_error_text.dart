/// 系统 OCR 语言不可用 / 不受支持时的统一本地化提示：
/// - `LANGUAGE_UNAVAILABLE`（Windows 缺语言包）→ 引导到 Windows 语言设置添加 OCR；
/// - `LANGUAGE_UNSUPPORTED`（Apple Vision 当前系统版本不支持）→ 提示切换引擎或升级系统。
///
/// 悬浮球截屏识字、浏览器图片 OCR、AI 读屏、漫画 OCR 共用这一个出口，避免各处
/// 各自拼接文案或把 Windows 引导误显示在 macOS / iOS 上。纯文案映射，与设计系统无关。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ocr/screen_ocr_language.dart'
    show resolveScreenOcrLanguage;
import 'package:fushi/src/ocr/system_ocr_channel.dart'
    show
        kSystemOcrLanguageUnavailableReason,
        kSystemOcrLanguageUnsupportedReason;
import 'package:fushi/src/utils/components/content_language_picker.dart'
    show contentLanguageLabelOf;

String _resolvedLanguageLabel(String? language) =>
    contentLanguageLabelOf(resolveScreenOcrLanguage(language ?? ''));

/// Windows 缺少 [language] 的系统 OCR 语言包时的本地化引导文案；空或纯空白按
/// [resolveScreenOcrLanguage] 回落默认日语。
String systemOcrLanguageUnavailableMessage(String? language) =>
    t.floating_ball_ocr_language_pack_missing(
      language: _resolvedLanguageLabel(language),
    );

/// 当前系统版本的系统 OCR（如 Apple Vision）不支持 [language] 时的本地化提示；
/// 不提及 Windows 设置，建议切换 OCR 引擎或升级系统。
String systemOcrLanguageUnsupportedMessage(String? language) =>
    t.floating_ball_ocr_language_unsupported(
      language: _resolvedLanguageLabel(language),
    );

/// 按 [SystemOcrUnavailableException.reason] 统一分发系统 OCR 的语言类失败文案；
/// 不是语言类原因（如 `model_unavailable`）时返回 null。
String? systemOcrLanguageErrorMessage(String? reason, String? language) =>
    switch (reason) {
      kSystemOcrLanguageUnavailableReason =>
        systemOcrLanguageUnavailableMessage(language),
      kSystemOcrLanguageUnsupportedReason =>
        systemOcrLanguageUnsupportedMessage(language),
      _ => null,
    };
