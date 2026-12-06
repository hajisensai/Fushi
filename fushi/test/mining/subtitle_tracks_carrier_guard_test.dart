// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

/// 制卡载体「带了制卡句就得带主 / 副字幕原文」的类级守卫（拍板台
/// `design-di6Ket2Np7-web-queue`）。
///
/// `{primary-subtitle}` / `{secondary-subtitle}` 的值沿 [载体] 一路传到落卡：视频页、遥控、
/// 网页档入队 / 重放、YouTube 直裁、浏览器扩展 `/api/mine`、转发、暂存、回看草稿。PR #4952
/// 只接了视频页那几条，网页档与扩展路径上两个占位符一直悄悄渲染成空串——根因是**任何一处
/// 构造载体时漏传就静默变空**，没有东西会红。这里把规则收成一条：凡是构造载体时传了
/// `cueSentence:`（= 这是一条带字幕句的制卡路径）的调用，必须同时表态 `subtitleTracks:`
/// （没有字幕流就显式传 null）。新加一个制卡入口忘了接，这里就红。显式写了非视频来源
/// （`source: AnkiMiningSource.book` 等）的构造点除外——那里的 `cueSentence` 不是字幕句。
///
/// 网页档队列入口 `WebMineQueueStore.enqueue` 另由类型守住（`subtitleTracks` 是必填命名参数）。
void main() {
  /// 承载主 / 副字幕原文的制卡载体（构造调用即守卫对象）。
  const List<String> carriers = <String>[
    'AnkiMiningContext',
    'ImmersionMiningRequest',
    'ImmersionMinePayload',
    'ForwardedMinePayload',
  ];

  /// 带制卡句、但来源**本来就没有字幕流**的构造点（`文件:载体` → 理由）。只许减不许随手加：
  /// 加一条要写清楚为什么那条路不存在主 / 副字幕。
  const Map<String, String> noSubtitleStream = <String, String>{
    // galgame 外部窗口制卡：句子来自 Hook 文本，没有字幕流。
    'fushi/lib/src/mining/external_window_mining.dart:ImmersionMiningRequest':
        'galgame Hook 文本，无字幕流',
    // 收藏批量制卡：收藏行只记了一句文本，不记它出自主 / 副哪条流，也不记另一条流的原文；
    // 补上要改收藏的持久化形状（拍板台 design-di6Ket2Np7-web-queue 的回报里登记为后续项）。
    'fushi/lib/src/media/favorites/favorite_batch_mining_runner.dart:ImmersionMiningRequest':
        '收藏行不记字幕流',
    'fushi/lib/src/media/favorites/favorite_batch_mining_runner.dart:AnkiMiningContext':
        '收藏行不记字幕流',
  };

  final RegExp cueSentenceArg = RegExp(r'(?<![A-Za-z0-9_$])cueSentence\s*:');
  // 显式声明了非视频来源（书 / 音乐歌词 / 漫画…）的构造点不在本规则里：那些来源的
  // `cueSentence` 不是字幕句，本来就没有主 / 副字幕流。来源是变量 / 未写的照样检查。
  final RegExp nonVideoSource = RegExp(
    r'(?<![A-Za-z0-9_$])source\s*:\s*AnkiMiningSource\.(?!video\b)[A-Za-z_]',
  );
  final RegExp subtitleTracksArg = RegExp(
    r'(?<![A-Za-z0-9_$])subtitleTracks\s*:',
  );

  List<File> dartSources() {
    final Directory repo = Directory('..');
    final List<Directory> roots = <Directory>[
      Directory(p.join(repo.path, 'fushi', 'lib')),
      for (final FileSystemEntity e in Directory(
        p.join(repo.path, 'packages'),
      ).listSync())
        if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
          Directory(p.join(e.path, 'lib')),
    ];
    return <File>[
      for (final Directory root in roots)
        for (final FileSystemEntity e in root.listSync(recursive: true))
          if (e is File &&
              e.path.endsWith('.dart') &&
              !e.path.endsWith('.g.dart'))
            e,
    ];
  }

  String repoRelative(File f) =>
      p.relative(f.path, from: '..').replaceAll(r'\', '/');

  test('构造制卡载体时带了 cueSentence 就必须表态 subtitleTracks', () {
    final List<String> violations = <String>[];
    final Set<String> seenExempt = <String>{};
    int checked = 0;
    for (final File file in dartSources()) {
      final String src = file.readAsStringSync();
      final String code = maskComments(src);
      for (final String carrier in carriers) {
        for (final RegExpMatch m in identifierCall(
          carrier,
          allowNamedConstructor: false,
        ).allMatches(code)) {
          final EnclosingCall call = enclosingCall(src, m.end);
          final String args = maskComments(call.text);
          if (!cueSentenceArg.hasMatch(args)) continue;
          if (nonVideoSource.hasMatch(args)) continue;
          checked++;
          final String key = '${repoRelative(file)}:$carrier';
          if (subtitleTracksArg.hasMatch(args)) continue;
          if (noSubtitleStream.containsKey(key)) {
            seenExempt.add(key);
            continue;
          }
          final int line =
              '\n'.allMatches(src.substring(0, m.start)).length + 1;
          violations.add('${repoRelative(file)}:$line $carrier(...)');
        }
      }
    }
    // 扫描本身没塌（找到了带制卡句的构造点）。
    expect(checked, greaterThan(15));
    expect(
      violations,
      isEmpty,
      reason:
          '这些制卡载体带了 cueSentence 却没传 subtitleTracks，'
          '{primary-subtitle} / {secondary-subtitle} 会悄悄变空串',
    );
    // 豁免表不留死条目：对应构造点改好了 / 删了就把豁免一起删掉。
    expect(seenExempt, noSubtitleStream.keys.toSet());
  });
}
