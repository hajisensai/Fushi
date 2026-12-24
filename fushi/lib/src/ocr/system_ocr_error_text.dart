/// 系统 OCR 语言不可用时的统一本地化提示（Windows 缺语言包 / Apple Vision 不支持）。
///
/// 悬浮球截屏识字、浏览器图片 OCR、AI 读屏、漫画 OCR 共用这一个出口，避免各处
/// 各自拼接文案或漏归一化空语言。纯文案映射，与设计系统无关。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ocr/screen_ocr_language.dart'
    show resolveScreenOcrLanguage;
import 'package:fushi/src/utils/components/content_language_picker.dart'
    show contentLanguageLabelOf;

/// 指定 [language] 缺少系统 OCR 识别器时的本地化引导文案；空或纯空白按
/// [resolveScreenOcrLanguage] 回落默认日语。
String systemOcrLanguageUnavailableMessage(String? language) =>
    t.floating_ball_ocr_language_pack_missing(
      language: contentLanguageLabelOf(
        resolveScreenOcrLanguage(language ?? ''),
      ),
    );
