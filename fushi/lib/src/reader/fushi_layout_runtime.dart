import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_engine/epub/epub_book.dart' show EpubBook;
import 'package:fushi_engine/stats/study_char_count.dart' show countStudyChars;
import 'package:fushi_layout/device_fonts.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;

/// `fushi-layout` 桌面自研规范排版宿主的运行时探测、字体链装配与章节口径辅助。
///
/// 职责边界：
/// - 定位 `fl_view_host.exe`（优先环境变量覆盖，其次随包 `fushi.exe` 同级目录，
///   最后本地开发预编译目录）；缺失时明确返回 `null`，调用方无缝回退到 WebView；
/// - 枚举并缓存本机系统字体，与用户配置的自定义字体合并为 `FlDeviceFont` 回退链
///   （最多 12 个字面，由 Rust 校验字体表）；
/// - 提供与 `fl_host/src/endpoint/chapter.rs` `Index::new` 逐文本节点一致的学习单位计数，
///   保证 `loadChapter` 的章节单位校对 100% 命中。
class FushiLayoutRuntime {
  FushiLayoutRuntime._();

  /// `fl_view_host` 单条 JSON 行的 1 MiB 协议上限下，保留安全余量的最大章节 HTML 字节数。
  static const int maxChapterHtmlBytes = 940 * 1024;

  static String? _overrideExecutable;
  static Future<List<FlDeviceFont>>? _cachedCatalog;

  /// 测试钩子：允许单测覆写可执行文件路径或清空缓存。
  @visibleForTesting
  static void setExecutableOverrideForTest(String? path) {
    _overrideExecutable = path;
  }

  /// 当前运行环境是否具备可用的 `fl_view_host` 宿主进程。
  static bool get isAvailable => resolveHostExecutable() != null;

  /// 查找可用的 `fl_view_host` 可执行文件绝对路径；未找到返回 `null`。
  static String? resolveHostExecutable() {
    if (_overrideExecutable != null) {
      return _overrideExecutable!.isEmpty ? null : _overrideExecutable;
    }
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return null;
    }
    final String exeName = Platform.isWindows
        ? 'fl_view_host.exe'
        : 'fl_view_host';
    final List<String> candidates = <String>[];

    final String? envPath = Platform.environment['FL_VIEW_HOST_EXE'];
    if (envPath != null && envPath.trim().isNotEmpty) {
      candidates.add(envPath.trim());
    }

    final String resolvedExeDir = File(Platform.resolvedExecutable).parent.path;
    candidates.add(p.join(resolvedExeDir, exeName));

    // 本地 `flutter run` / 仓库根目录开发态回退：向上查找 native/fushi_layout/prebuilt。
    Directory dir = Directory.current;
    for (int depth = 0; depth < 5; depth++) {
      if (Platform.isWindows) {
        candidates.add(
          p.join(
            dir.path,
            'native',
            'fushi_layout',
            'prebuilt',
            'windows-x64',
            exeName,
          ),
        );
      }
      final Directory parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }

    for (final String raw in candidates) {
      final File file = File(raw);
      if (file.isAbsolute && file.existsSync()) {
        return file.path;
      }
    }
    return null;
  }

  /// 缓存后的系统字体目录扫描结果。
  static Future<List<FlDeviceFont>> systemFontCatalog() {
    return _cachedCatalog ??= FlDeviceFont.enumerate().catchError((Object _) {
      return const <FlDeviceFont>[];
    });
  }

  /// 将用户启用的自定义字体与系统多语种回退字体拼成最多 12 个字面的设备字体链。
  ///
  /// 用户字体排在最前；后续由 [FlDeviceFont.fallback] 补齐东亚、拉丁、阿拉伯、
  /// 希伯来、天城文、韩文、泰文等系统字体，确保图文混排与多语种词典不缺字。
  static Future<List<FlDeviceFont>> resolveDeviceFonts({
    Iterable<Map<String, dynamic>> customFonts = const <Map<String, dynamic>>[],
    bool japaneseFirst = true,
  }) async {
    final List<FlDeviceFont> result = <FlDeviceFont>[];
    final Set<String> seenPaths = <String>{};

    for (final Map<String, dynamic> entry in customFonts) {
      if (entry['enabled'] == false) continue;
      final String? rawPath = entry['path'] as String?;
      if (rawPath == null || rawPath.isEmpty) continue;
      final File file = File(rawPath);
      if (!file.isAbsolute || !file.existsSync()) continue;
      if (!RegExp(
        r'\.(ttf|otf|ttc|otc)$',
        caseSensitive: false,
      ).hasMatch(file.path)) {
        continue;
      }
      final String key = p.canonicalize(file.path).toLowerCase();
      if (!seenPaths.add(key)) continue;
      result.add(FlDeviceFont(file));
      if (result.length >= FlDeviceFont.maxCount) {
        return List<FlDeviceFont>.unmodifiable(result);
      }
    }

    final List<FlDeviceFont> catalog = await systemFontCatalog();
    final List<FlDeviceFont> fallbacks = FlDeviceFont.fallback(
      catalog,
      japaneseFirst: japaneseFirst,
    );
    for (final FlDeviceFont face in fallbacks) {
      final String key =
          '${p.canonicalize(face.file.path).toLowerCase()}#${face.index}';
      if (!seenPaths.add(key)) continue;
      result.add(face);
      if (result.length >= FlDeviceFont.maxCount) break;
    }
    return List<FlDeviceFont>.unmodifiable(result);
  }

  /// 将 Fushi 阅读器主题名映射为 `fushi-layout` 的 `'light'` / `'dark'` 主题。
  static String mapFushiTheme(String themeName) {
    final String lower = themeName.toLowerCase();
    if (lower.contains('dark') ||
        lower.contains('black') ||
        lower.contains('night') ||
        lower.contains('amoled')) {
      return 'dark';
    }
    return 'light';
  }

  /// 根据 EPUB 元数据与当前书写方向推导 BCP 47 文档默认语种回退。
  static String? detectBookDefaultLang(EpubBook book, String writingMode) {
    final String? declared = book.language?.trim();
    if (declared != null && declared.isNotEmpty) {
      return declared;
    }
    if (writingMode.startsWith('vertical')) {
      return 'ja';
    }
    return null;
  }

  /// 根据文本脚本启发式推导查词弹窗的 BCP 47 默认语种回退（优先命中假名/谚文/阿拉伯/希伯来/天城文/泰文）。
  static String? detectTextDefaultLang(String sample) {
    if (sample.isEmpty) return null;
    bool hasHan = false;
    for (final int r in sample.runes) {
      if ((r >= 0x3040 && r <= 0x30FF) || (r >= 0x31F0 && r <= 0x31FF)) {
        return 'ja';
      }
      if ((r >= 0xAC00 && r <= 0xD7AF) || (r >= 0x1100 && r <= 0x11FF)) {
        return 'ko';
      }
      if ((r >= 0x0600 && r <= 0x06FF) || (r >= 0x0750 && r <= 0x077F)) {
        return 'ar';
      }
      if (r >= 0x0590 && r <= 0x05FF) {
        return 'he';
      }
      if (r >= 0x0900 && r <= 0x097F) {
        return 'hi';
      }
      if (r >= 0x0E00 && r <= 0x0E7F) {
        return 'th';
      }
      if (r >= 0x4E00 && r <= 0x9FFF) {
        hasHan = true;
      }
    }
    return hasHan ? 'ja' : 'en';
  }

  /// 按 `fl_host/src/endpoint/chapter.rs` `Index::new` 逐文本节点口径计算章节学习单位总数。
  ///
  /// 与 `EpubBook.chapterCharacterCount` 的差异仅在于：跨元素边界的相邻文本节点
  /// （如 `<em>H</em>ello`）各自独立分词，不跨节点拼接，与 Rust 端 `Index::add` 严格一致。
  static int countHtmlStudyUnitsPerTextNode(String html) {
    final html_dom.Document doc = html_parser.parse(html);
    final html_dom.Element? body = doc.body;
    if (body == null) return 0;
    int total = 0;

    void walk(html_dom.Node node) {
      if (node is html_dom.Element) {
        final String tag = (node.localName ?? '').toLowerCase();
        if (_kSkippedStudyUnitTags.contains(tag) ||
            node.attributes.containsKey('data-fushi-chrome')) {
          return;
        }
        for (final html_dom.Node child in node.nodes) {
          walk(child);
        }
      } else if (node is html_dom.Text) {
        total += countStudyChars(node.text);
      }
    }

    walk(body);
    return total;
  }

  static const Set<String> _kSkippedStudyUnitTags = <String>{
    'rt',
    'rp',
    'rtc',
    'style',
    'script',
    'template',
    'noscript',
    'title',
    'noembed',
    'noframes',
    'datalist',
  };
}
