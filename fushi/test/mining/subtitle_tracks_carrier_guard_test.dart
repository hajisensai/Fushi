// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**

import 'package:flutter_test/flutter_test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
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

  List<SourceFile> dartSources() => productDartSources();

  // 语料路径相对 fushi/；这里相对仓库根（`fushi/lib/...`、`packages/<包>/lib/...`）。
  String repoRelative(SourceFile f) =>
      f.path.startsWith('../') ? f.path.substring(3) : 'fushi/${f.path}';

  test('构造制卡载体时带了 cueSentence 就必须表态 subtitleTracks', () {
    final List<String> violations = <String>[];
    final Set<String> seenExempt = <String>{};
    int checked = 0;
    for (final SourceFile file in dartSources()) {
      final String src = file.text;
      final String code = file.masked;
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

  test('落卡上下文 / 转发载荷带了片段时间窗就必须表态 subtitleTimings', () {
    final RegExp clipArg = RegExp(r'(?<![A-Za-z0-9_$])clipStartMs\s*:');
    final RegExp timingsArg = RegExp(r'(?<![A-Za-z0-9_$])subtitleTimings\s*:');
    final List<String> violations = <String>[];
    int checked = 0;
    for (final SourceFile file in dartSources()) {
      for (final String carrier in <String>[
        'AnkiMiningContext',
        'ForwardedMinePayload',
      ]) {
        for (final RegExpMatch m in identifierCall(
          carrier,
          allowNamedConstructor: false,
        ).allMatches(file.masked)) {
          final String args = maskComments(
            enclosingCall(file.text, m.end).text,
          );
          if (!clipArg.hasMatch(args)) continue;
          checked++;
          if (!timingsArg.hasMatch(args)) {
            violations.add('${repoRelative(file)} $carrier(...)');
          }
        }
      }
    }
    expect(checked, greaterThan(5));
    expect(violations, isEmpty, reason: '漏传会让 {subtitle-timings} 静默变空');
  });
}
