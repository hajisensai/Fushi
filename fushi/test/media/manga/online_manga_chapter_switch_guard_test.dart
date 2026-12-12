import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart';

/// BUG-1924 的两条链路不变式。两者都住在装载链内部，行为测试够不到
/// （`MangaChapterLoader.openShelfChapter` 要真源站、两个 `catch` 分支都不是可从
/// 外部驱动的 API），所以在源码层钉住。
void main() {
  test('书架在线章必须显式给 start，不得回落到书级 reader_positions', () {
    final String source = File(
      'lib/src/media/manga/reader/page/manga_chapter_loader.dart',
    ).readAsStringSync();
    final String body = methodBody(source, 'Future<void> openShelfChapter({');
    final String code = maskComments(body);

    // 关键判据：声明必须是**非空** `MangaChapterStart`。写成 `MangaChapterStart? start;` 时，未读章
    // 与已读完章都会带着 null 走进 `_loadLocalPayload`，那里
    // （`start == null` 分支）会去读整本**唯一那行** `reader_positions`
    // —— 装的是上一章读到哪。读完第 3 话第 20 页自动换到第 4 话，第 4 话就从
    // 第 20 页开始，整章整章跳过内容。
    // BUG-3222 起往回翻进上一章的起始页是 kMangaLandOnLastPage（越界即末页），
    // 其余仍从 0 起；两种都是非空落点。
    expect(
      code,
      matches(
        RegExp(
          r'MangaChapterStart start = mangaPageStart\(\s*landOnLastPage \? kMangaLandOnLastPage : 0,?\s*\);',
        ),
      ),
      reason: '每章进度的真相源是 manga_chapter_states，不是书级那一行',
    );
    expect(
      code,
      isNot(contains('MangaChapterStart? start')),
      reason: '可空的 start 会把「未读章」交给书级位置行去猜',
    );
    expect(
      RegExp(r'start: start,').allMatches(code),
      hasLength(2),
      reason: '直读与下载两条链路都要传完整落点',
    );
    expect(
      maskComments(source),
      contains('restoredFraction = landing.fraction;'),
      reason: '装载必须采用恢复的页内偏移',
    );
  });

  test('在线漫画的主流失败路径必须记日志（OnlineMangaUnavailable 不是兜底分支）', () {
    final String source = File(
      'lib/src/media/manga/library/manga_series_page.dart',
    ).readAsStringSync();
    final String code = maskComments(source);

    // adapter 把 Mihon/Aidoku 的运行时与网络异常全包成了 OnlineMangaUnavailable，
    // 所以 `on Object` 那支基本收不到东西。这两处不记，用户报「漫画打不开 / 刷
    // 不出来」时事后捞日志就是空的 —— 而 stage/diagnostics 这套东西本来就是为
    // 排障建的。
    expect(
      code.indexOf('} on OnlineMangaUnavailable catch'),
      greaterThanOrEqualTo(0),
    );
    expect(
      code,
      contains(
        "ErrorLogService.instance.log(\n        'MangaSeriesPage.refresh[",
      ),
      reason: 'refresh 的 OnlineMangaUnavailable 分支必须记日志（带 reason 分流）',
    );
    // 开章走与阅读器同一个失败呈现（BUG-5729），日志键是
    // `MangaSeriesPage.openChapter[<reason>]`。
    expect(
      code,
      contains(
        'reportMangaChapterNavigationFailure(\n'
        "        'openChapter[\${error.reason.name}]',",
      ),
      reason: 'openChapter 的 OnlineMangaUnavailable 分支必须经失败呈现记日志（带 reason 分流）',
    );

    // 负向：不得退回「只有兜底 on Object 记日志」的形状。
    expect(
      RegExp(r'\} on OnlineMangaUnavailable catch \(error\) \{').hasMatch(code),
      isFalse,
      reason: '只捕 error 不捕 stack 说明这一支没在记日志',
    );
  });
}
