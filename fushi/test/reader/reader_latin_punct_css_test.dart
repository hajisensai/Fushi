import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

/// BUG-6213：英文书在 CJK 界面语言的 Windows 上，正文 `font-family: serif` 被 Chromium
/// 按界面语言解析成 CJK 字体，’ “ ” ‘ 取全角字形（「don’ t」）。正文 CSS 必须给已知
/// 非 CJK 语言钉拉丁 face 并请求 `pwid`，三种阅读模式（同一份 CSS 生成器的三套 body
/// 规则）都一样；日文书与语言未知时不变。
void main() {
  late FushiDatabase db;
  late ReaderSettings settings;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    settings = ReaderSettings(db);
    await settings.refreshFromDb();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await db.close();
  });

  /// 正文 `body { ... }` 规则里的 font-family 值与整条规则文本。
  ({String family, String rule}) bodyOf(String css) {
    final RegExpMatch m = RegExp(
      r'\nbody \{([^}]*font-family: ([^;]*) !important;[^}]*)\}',
    ).firstMatch(css)!;
    return (family: m.group(2)!.trim(), rule: m.group(1)!);
  }

  Future<String> cssFor(String? language, ReaderViewMode mode) async {
    await settings.setViewMode(mode);
    await settings.setWritingMode(
      language == 'ja' ? 'vertical-rl' : 'horizontal-tb',
    );
    return ReaderContentStyles.css(
      settings: settings,
      contentLanguage: language,
    );
  }

  for (final ReaderViewMode mode in <ReaderViewMode>[
    ReaderViewMode.paginated,
    ReaderViewMode.continuous,
    ReaderViewMode.vn,
  ]) {
    test('${mode.storedName}：英文书钉拉丁 face + pwid（Windows）', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final ({String family, String rule}) body = bodyOf(
        await cssFor('en', mode),
      );
      expect(
        body.family,
        '"Literata", "Noto Serif", "Georgia", "Times New Roman", serif',
      );
      expect(
        body.rule,
        contains('font-variant-east-asian: proportional-width;'),
      );
    });

    test('${mode.storedName}：日文书与语言未知不变', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final ({String family, String rule}) ja = bodyOf(
        await cssFor('ja', mode),
      );
      expect(ja.family, isNot(contains('Times New Roman')));
      expect(ja.family, contains('"Yu Mincho"'));
      expect(ja.rule, isNot(contains('font-variant-east-asian')));

      final ({String family, String rule}) unknown = bodyOf(
        await cssFor(null, mode),
      );
      expect(unknown.family, 'serif');
      expect(unknown.rule, isNot(contains('font-variant-east-asian')));
    });
  }

  test('用户正文字体（如 CJK 字体）仍排第一，拉丁 face 跟在后面', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await settings.setCustomFonts(<Map<String, dynamic>>[
      <String, dynamic>{'name': 'Noto Serif JP'},
    ]);
    final ({String family, String rule}) body = bodyOf(
      await cssFor('en', ReaderViewMode.paginated),
    );
    expect(
      body.family,
      '"Noto Serif JP", "Literata", "Noto Serif", "Georgia", "Times New Roman", serif',
    );
    expect(body.rule, contains('font-variant-east-asian: proportional-width;'));
  });

  test('非 Windows 平台英文书也先挑好看的西文字体', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final ({String family, String rule}) body = bodyOf(
      await cssFor('en', ReaderViewMode.paginated),
    );
    expect(
      body.family,
      '"Literata", "Noto Serif", "Georgia", "Times New Roman", serif',
    );
  });
}
