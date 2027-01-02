/// 内容语言三档解析（纯函数）。
///
/// 从 app 的 `content_font_chain.dart` 拆出：字体链选择是 UI 关心的事，但
/// 「这本书 / 这个视频的内容语言是什么」是全仓唯一入口，引擎里的字幕语言偏好
/// 与 EPUB 导入都要用。app 的 `content_font_chain.dart` re-export 本函数，调用方
/// 不动。
library;

// HTML `lang` 判据下沉到 `fushi_core`（生成 EPUB 的装配器也要用），这里原样转出，调用方不动。
export 'package:fushi_core/fushi_core.dart' show htmlLanguageTag;

/// 内容语言解析。三档优先级：
/// 1. [explicit] 该媒体显式设置的内容语言；
/// 2. [metadata] 媒体自带元数据声明的语言（EPUB `dc:language` / 视频刮削）；
/// 3. [globalDefault] 全局设置里的默认内容语言。
///
/// 三档全空返回 null = 语言未知，由调用方决定是保持原样还是用硬编码兜底链。
/// 空串、纯空白与 BCP-47 的「未确定」`und` 一律视为「没设」——偏好默认值是空串，DB 列
/// 可能存进空串；`und` 是生成的书在语言未知时写进 `dc:language` 的值，存量 EPUB 里也
/// 会出现，它挡在前面会让全局默认这一档永远轮不到。
String? resolveContentLanguage({
  String? explicit,
  String? metadata,
  String? globalDefault,
}) {
  for (final String? candidate in <String?>[
    explicit,
    metadata,
    globalDefault,
  ]) {
    final String trimmed = candidate?.trim() ?? '';
    if (trimmed.isNotEmpty && trimmed.toLowerCase() != 'und') return trimmed;
  }
  return null;
}

/// 内容语言归一成主语言子标签小写（`zh-Hant-TW` / `zh_TW` / `ZH` → `zh`，`ja-JP` →
/// `ja`）：同一种语言写法不同不分家。空、`und`、不像语言标签的值（数字、单字母、
/// 超过 8 位）归为空串 = 未知。
///
/// 「同名不同语言的版本」一律按它分：书籍系列归组按语言拆组、刮封面按版本语言挑卷图、
/// 朗读声音按「系列 + 语言」记，判据只有这一份。
String contentLanguageKey(String? raw) {
  final String trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return '';
  final String primary = trimmed
      .replaceAll('_', '-')
      .split('-')
      .first
      .toLowerCase();
  if (primary.length < 2 || primary.length > 8 || primary == 'und') return '';
  for (final int unit in primary.codeUnits) {
    if (unit < 0x61 || unit > 0x7a) return '';
  }
  return primary;
}

/// [text] 里有没有「只属于一种语言的表音文字」：含假名 = `ja`、含谚文 = `ko`，
/// 都没有 = null。汉字（中 / 日 / 韩共用）、拉丁字母（拼音 / 粤拼 / 罗马字 / IPA
/// 与多数语言共用）、注音符号都不算。
///
/// 供系统语音选语言（`resolveSystemTtsLanguageTag`）、单词音频 TTS 念读音判据
/// （`wordAudioTtsText`）与制卡历史导入按语言筛选共用同一份结构性证据。
String? phoneticScriptLanguageOf(String text) {
  for (final int rune in text.runes) {
    final bool kana =
        (rune >= 0x3041 && rune <= 0x309F) || // 平假名
        (rune >= 0x30A0 && rune <= 0x30FF) || // 片假名
        (rune >= 0x31F0 && rune <= 0x31FF) || // 片假名音标扩展
        (rune >= 0xFF66 && rune <= 0xFF9D); // 半角片假名
    if (kana) return 'ja';
    final bool hangul =
        (rune >= 0xAC00 && rune <= 0xD7A3) || // 谚文音节
        (rune >= 0x1100 && rune <= 0x11FF) || // 谚文字母
        (rune >= 0x3130 && rune <= 0x318F); // 谚文兼容字母
    if (hangul) return 'ko';
  }
  return null;
}
