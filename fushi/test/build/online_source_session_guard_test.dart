import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 在线源的「取数」只经 [OnlineSourceSession]（架构重构 M3，审计 ops-reimplements-catalog）。
///
/// 以前源浏览页、AI 操作目录（search / browse / filters）、找片渠道、漫画全局搜索、
/// 发现页热门行各自直接摸 Mihon / LNReader runtime，手工维持「先取源的默认筛选再搜」
/// 之类的调用顺序，有的照做、有的没照做（找片渠道与全局搜索不取默认筛选）。现在每个
/// 宿主只有一个 Session 实现，这条守卫钉住：lib/src 里只有 Session 实现自己能调
/// runtime 的列表 / 搜索 / 筛选入口。详情 / 章节 / 页图不在这条守卫范围内。
void main() {
  /// runtime 的列表 / 搜索 / 筛选入口（允许跨行的链式写法）。
  final RegExp catalogueCall = RegExp(
    r'\b(runtime|animeRuntime)\s*\.\s*'
    r'(search|searchAnime|getPopular|getPopularAnime|getLatest|getLatestAnime|'
    r'getFilters|getAnimeFilters|popular)\s*\(',
  );

  /// 允许直接调的文件（相对 `lib/src/`）。
  const Set<String> allowed = <String>{
    'media/manga/mihon/mihon_source_session.dart',
    'media/novel/online/lnreader_source_session.dart',
  };

  test('在线源列表 / 搜索 / 筛选只经 OnlineSourceSession 取', () {
    final List<String> offenders = <String>[];
    for (final File file in Directory(
      'lib/src',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final String rel = file.path
          .replaceAll(r'\', '/')
          .replaceFirst('lib/src/', '');
      if (allowed.contains(rel)) continue;
      final String code = maskComments(file.readAsStringSync());
      for (final RegExpMatch m in catalogueCall.allMatches(code)) {
        offenders.add('$rel: ${m.group(0)}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '取源的列表 / 搜索 / 筛选走 MihonSourceSession / LnReaderSourceSession，'
          '调用顺序（先取默认筛选再搜等）只在 Session 里写一次。',
    );
  });

  test('白名单文件都还在', () {
    for (final String rel in allowed) {
      expect(File('lib/src/$rel').existsSync(), isTrue, reason: rel);
    }
  });
}
