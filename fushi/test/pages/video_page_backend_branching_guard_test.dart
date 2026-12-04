import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 架构重构 H7：播放页不按「现在是哪种后端」分支（`VideoPlaybackBackend`）。
///
/// 两层：
/// - **清零的写法**（出现即红）：伸手拿来源客户端做能力类型判断、按「客户端是不是调用方
///   交进来的」判断后端子形态。能力一律经 `_backend.capability<T>()` 取，按后端不同的
///   决策（收藏来源身份、入库流判定、封面取图器……）是后端上的方法。
/// - **只减不增的存量**（H7 第二步，BUG-5839）：页面里仍按后端类型
///   分支的四类写法。每类的数目必须恰好等于下面的基线：新增一处就红（新代码不许再问后端
///   类型）；收掉一处也红，提醒把基线一起调低，最终四类都到 0 后改成清零守卫。
void main() {
  const String pageDir = 'lib/src/pages/implementations';

  String pageCode() {
    final List<File> files = <File>[
      File('$pageDir/video_fushi_page.dart'),
      ...Directory('$pageDir/video_fushi').listSync().whereType<File>().where(
        (File f) => f.path.endsWith('.part.dart'),
      ),
    ];
    expect(files.length, greaterThan(20), reason: '播放页 part 文件没找到');
    return files
        .map(
          (File f) => f
              .readAsLinesSync()
              .where((String line) => !line.trimLeft().startsWith('//'))
              .join('\n'),
        )
        .join('\n');
  }

  test('页面不伸手拿来源客户端做能力判断，不问客户端是不是交进来的', () {
    final String code = pageCode();
    final Map<String, RegExp> banned = <String, RegExp>{
      '对后端客户端做类型判断（改用 _backend.capability<T>()）': RegExp(
        r'_backend\.remote[?!]?\.client\s+is\b',
      ),
      '把后端客户端退成 Object 再做类型判断（改用 _backend.capability<T>()）': RegExp(
        r'Object\?\s+\w+\s*=\s*_backend\.remote',
      ),
      '对后端客户端 switch 类型（改用 _backend.capability<T>()）': RegExp(
        r'switch\s*\(\s*_backend\.remote',
      ),
      '按客户端是不是调用方交进来的判断后端子形态（改用后端上的决策方法）': RegExp(
        r'_backend\.remote[?!]?\.(?:handedOver|handedOverClient)\b',
      ),
      '页面自己按客户端挑封面取图器（改用 _backend.capability<RemoteCoverFetcher>()）': RegExp(
        r'remoteCoverFetcherFor\(',
      ),
    };
    for (final MapEntry<String, RegExp> entry in banned.entries) {
      expect(
        entry.value.allMatches(code).map((RegExpMatch m) => m.group(0)),
        isEmpty,
        reason: entry.key,
      );
    }
  });

  test('按后端类型分支的存量只减不增（H7 第二步清零）', () {
    final String code = pageCode();
    // 基线（2026-12-04，PR #4878）。收掉一处就把对应数字调低；新增一处不许调高。
    const Map<String, int> baseline = <String, int>{
      'remoteNullCheck': 59,
      'rendersInWebPage': 38,
      'remoteHandle': 34,
      'webOrDiscHandle': 41,
    };
    final Map<String, RegExp> patterns = <String, RegExp>{
      'remoteNullCheck': RegExp(r'_backend\.remote\s*[!=]=\s*null'),
      'rendersInWebPage': RegExp(r'_backend\.rendersInWebPage'),
      'remoteHandle': RegExp(
        r'_backend\.remote[?!]?\.(?:client|info|handedOverInfo)\b',
      ),
      'webOrDiscHandle': RegExp(r'_backend\.(?:webSession|remoteDisc)\b'),
    };
    final Map<String, int> actual = <String, int>{
      for (final MapEntry<String, RegExp> e in patterns.entries)
        e.key: e.value.allMatches(code).length,
    };
    expect(
      actual,
      baseline,
      reason:
          '多了：新代码不许再问「现在是哪种后端」，把决策写进 VideoPlaybackBackend；'
          '少了：把本测试的基线调到实际值（只许调低）。',
    );
  });
}
