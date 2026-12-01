import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 在线源的「取数」只经 [OnlineSourceSession]（架构重构 M3，审计 ops-reimplements-catalog）。
///
/// 以前源浏览页、AI 操作目录（search / browse / filters）、找片渠道、漫画全局搜索、
/// 发现页热门行各自直接摸 Mihon / LNReader runtime，手工维持「先取源的默认筛选再搜」
/// 之类的调用顺序，有的照做、有的没照做（找片渠道与全局搜索不取默认筛选）。
///
/// 收口靠类型，不靠变量名：取目录的方法（列表 / 搜索 / 筛选）只在完整运行时类型
/// `MihonRuntime` / `AnimeMihonRuntime` / `LnReaderRuntime` 上；`MihonManager.runtime`
/// / `animeRuntime` 与 `LnReaderManager.runtime` 对外只给不带这些方法的窄类型
/// （`MihonHostRuntime` / `AnimeMihonHostRuntime` / `LnReaderHostRuntime`），完整
/// 类型经库私有字段只给同库（part）的 Session。这条守卫钉住剩下的两个口子：
/// 1. 完整类型名只许出现在实现、装配与 Session 所在的文件里——别处既拿不到完整
///    类型的值，也不许 `as` / `is` 把窄类型转回去；
/// 2. 两个 Session 必须是 manager 的 part（不是独立库），否则库私有字段就够不着、
///    有人会把完整运行时重新公开出来。
void main() {
  /// 完整运行时类型（带取目录方法）。
  final RegExp fullRuntimeType = RegExp(
    r'\b(MihonRuntime|AnimeMihonRuntime|LnReaderRuntime)\b',
  );

  /// 允许出现完整运行时类型的文件（相对 `lib/src/`）及理由。
  const Map<String, String> allowed = <String, String>{
    'media/manga/mihon/mihon_runtime.dart': '类型定义处',
    'media/manga/mihon/mihon_bridge_runtime.dart': '桌面 / Android 共用的桥实现',
    'media/manga/mihon/android_mihon_runtime.dart': 'Android 原生宿主实现',
    'media/manga/mihon/desktop_mihon_runtime.dart': '桌面 sidecar 实现',
    'media/manga/mihon/mihon_runtime_factory.dart': '按平台造运行时',
    'media/manga/mihon/mihon_manager.dart': '持有完整运行时，对外只给窄类型',
    'media/manga/mihon/mihon_source_session.dart': 'manager 的 part，唯一取目录处',
    'media/novel/online/lnreader_runtime.dart': '类型定义与 WebView 实现',
    'media/novel/online/lnreader_manager.dart': '持有完整运行时，对外只给窄类型',
    'media/novel/online/lnreader_source_session.dart': 'manager 的 part，唯一取目录处',
    'models/app_model.dart': '装配：造共享运行时交给 manager（_sharedMihonRuntime）',
  };

  test('完整运行时类型（带列表 / 搜索 / 筛选）只在实现、装配与 Session 里出现', () {
    final List<String> offenders = <String>[];
    for (final File file in Directory(
      'lib/src',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final String rel = file.path
          .replaceAll(r'\', '/')
          .replaceFirst('lib/src/', '');
      if (allowed.containsKey(rel)) continue;
      final String code = maskComments(file.readAsStringSync());
      for (final RegExpMatch m in fullRuntimeType.allMatches(code)) {
        final int line = '\n'.allMatches(code.substring(0, m.start)).length + 1;
        offenders.add('$rel:$line ${m.group(0)}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '取源的列表 / 搜索 / 筛选走 MihonSourceSession / LnReaderSourceSession，'
          '调用顺序（先取默认筛选再搜等）只在 Session 里写一次；消费方用 '
          'MihonHostRuntime / AnimeMihonHostRuntime / LnReaderHostRuntime。',
    );
  });

  test('manager 对外只给窄类型，完整类型只经库私有字段给 part 里的 Session', () {
    final String mihon = maskComments(
      File('lib/src/media/manga/mihon/mihon_manager.dart').readAsStringSync(),
    );
    expect(mihon, contains("part 'mihon_source_session.dart';"));
    expect(mihon, contains('MihonHostRuntime get runtime => _runtime;'));
    expect(mihon, contains('AnimeMihonHostRuntime get animeRuntime =>'));
    expect(mihon, isNot(contains('final MihonRuntime runtime;')));
    final String lnReader = maskComments(
      File(
        'lib/src/media/novel/online/lnreader_manager.dart',
      ).readAsStringSync(),
    );
    expect(lnReader, contains("part 'lnreader_source_session.dart';"));
    expect(lnReader, contains('LnReaderHostRuntime get runtime => _runtime;'));
    expect(lnReader, isNot(contains('final LnReaderRuntime runtime;')));
    for (final String part in <String>[
      'lib/src/media/manga/mihon/mihon_source_session.dart',
      'lib/src/media/novel/online/lnreader_source_session.dart',
    ]) {
      expect(
        maskComments(File(part).readAsStringSync()),
        contains('part of '),
        reason: '$part 必须是 manager 的 part，才够得着库私有的完整运行时',
      );
    }
  });

  test('窄类型上没有取目录的方法', () {
    final String mihon = maskComments(
      File('lib/src/media/manga/mihon/mihon_runtime.dart').readAsStringSync(),
    );
    final String lnReader = maskComments(
      File(
        'lib/src/media/novel/online/lnreader_runtime.dart',
      ).readAsStringSync(),
    );
    String body(String code, String header) {
      final int start = code.indexOf(header);
      expect(start, isNonNegative, reason: header);
      return code.substring(start, code.indexOf('\n}\n', start));
    }

    final RegExp catalogue = RegExp(
      r'\b(getFilters|getPopular|getLatest|search|getAnimeFilters|'
      r'getPopularAnime|getLatestAnime|searchAnime|popular)\(',
    );
    for (final String host in <String>[
      body(mihon, 'abstract interface class MihonHostRuntime {'),
      body(mihon, 'abstract interface class AnimeMihonHostRuntime {'),
      body(lnReader, 'abstract interface class LnReaderHostRuntime {'),
    ]) {
      expect(catalogue.hasMatch(host), isFalse, reason: host.split('\n').first);
    }
  });

  test('白名单文件都还在', () {
    for (final String rel in allowed.keys) {
      expect(File('lib/src/$rel').existsSync(), isTrue, reason: rel);
    }
  });
}
