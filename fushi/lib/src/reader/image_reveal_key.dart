import 'package:fushi/src/reader/reader_settings.dart' show ReaderCustomFontCss;
import 'package:fushi_engine/epub/epub_book.dart'
    show foldEpubImageKey, normalizeEpubImageKey;

/// EPUB 图片防剧透遮罩「已揭开」状态的稳定归一化 key（BUG-898）。
///
/// 阅读器 WebView 的 JS `__fushiImageRevealKey` 回传的是 `fushi.local` 虚拟域名下的
/// 绝对资源 URL（`https://fushi.local/epub/OEBPS/images/foo%20bar.jpg`，macOS/iOS 为自定义
/// scheme 变体）或解压根相对路径；图片库 [IllustrationsViewerPage] 与歌词插图用的是解析器
/// 扫出来的 `EpubImageRef.revealKey`（[normalizeEpubImageKey]）。要让各端共享同一份持久化
/// 揭开状态（Drift `revealed_images` 表），两边必须归一到**同一个 key**。
///
/// 统一 key = **extractDir 相对、percent-decode、正斜杠** 的路径
/// （如 `OEBPS/images/foo bar.jpg`），与 `EpubParser` 全程使用的 relPath、以及资源拦截器
/// `/epub/` 之后 decode 的形态完全一致；最后一步折叠与越界拒绝只有一份实现
/// [foldEpubImageKey]。
class ImageRevealKey {
  const ImageRevealKey._();

  /// 资源虚拟域名（与 [ReaderCustomFontCss.kReaderResourceHost] 一致）。
  static const String host = ReaderCustomFontCss.kReaderResourceHost;

  static const String _epubPrefix = '/epub/';

  /// 把阅读器侧回传的原始 key [raw] 归一到稳定 key。
  ///
  /// - [raw] 是 `fushi.local` 资源绝对 URL（任意 scheme）→ 取 path、剥 `/epub/` 前缀
  ///   （path 已 percent-decode）→ extractDir 相对路径。
  /// - [raw] 已是 extractDir 相对路径（改造后的 JS 常态）→ 仅做正斜杠 / `.` / `..` 归一。
  ///
  /// 空串 / 越界 / 无法识别返回 `null`（调用方跳过，绝不写脏 key）。
  static String? normalize(String raw) {
    if (raw.isEmpty) return null;
    final Uri? uri = Uri.tryParse(raw);
    // fushi.local 绝对 URL：uri.path 是 **未解码** 的（保留 %20 等），剥 `/epub/` 前缀后
    // 必须 decodeComponent 才能与磁盘真实文件名（真实空格）对齐（与 JS 侧 decodeURIComponent
    // 对称）。
    if (uri != null && uri.host == host) {
      final int i = uri.path.indexOf(_epubPrefix);
      if (i < 0) return null;
      final String encoded = uri.path.substring(i + _epubPrefix.length);
      return foldEpubImageKey(Uri.decodeComponent(encoded));
    }
    // 已是相对路径（Uri 解析出的 host 为空）。
    return foldEpubImageKey(raw);
  }

  /// 某图当前是否应显示防剧透遮罩：有归一 [revealKey] + 未在已揭集 [revealed]，
  /// 且满足以下**任一**遮罩理由——
  /// - 总开关 [blurEnabled] 开：一律遮到用户点开为止（阅读器正文的既有语义）；
  /// - [unreadAhead]：这张图还没读到（`EpubImageRef` 的章号 + 章内偏移落在当前
  ///   阅读位置之后）。插图册据此在开关关着时也挡住后文剧透，阅读器正文不用它
  ///   （正文本来就只显示读到的地方）。
  ///
  /// 「点一下揭开」对两种理由是同一条路径：揭开写进 [revealed]（并落 Drift），
  /// 此后无论哪个理由都不再遮。
  static bool shouldBlur({
    required bool blurEnabled,
    required String? revealKey,
    required Set<String> revealed,
    bool unreadAhead = false,
  }) =>
      (blurEnabled || unreadAhead) &&
      revealKey != null &&
      !revealed.contains(revealKey);
}
