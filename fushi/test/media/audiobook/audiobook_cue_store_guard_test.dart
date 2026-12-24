// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_audio/lib/**
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

import 'package:test/test.dart';

import '../../helpers/source_corpus.dart';

/// [AudiobookCueStore] 的两条前提：
/// - 版本 = 条数 + 最大行号，只有「cue 从不原地改」才成立；
/// - 会话 / 启动器 / 阅读器取全书 cue 只有共享仓一条路，另起一处直读就又是每次开书多读
///   一整本。
void main() {
  // Tests run with CWD = `fushi/`.
  List<SourceFile> sources(List<String> roots) => <SourceFile>[
    for (final String root in roots) ...dartSourcesUnder(root),
  ];

  test('没有原地改 audio_cues 的写口（迁移除外）', () {
    final RegExp inPlace = RegExp(
      r'update\(\s*(?:\w+\.)*audioCues\s*\)|UPDATE\s+"?audio_cues|'
      r'(?:insertOnConflictUpdate|DoUpdate)[^;]*\baudioCues\b|'
      r'INTO\s+"?audio_cues[^;]*ON CONFLICT',
    );
    expect(inPlace.hasMatch('(update(db.audioCues)..where((t) => t)'), isTrue);
    final List<String> offenders = <String>[
      for (final SourceFile file in sources(<String>[
        'lib',
        '../packages/fushi_audio/lib',
        '../packages/fushi_core/lib',
        '../packages/fushi_engine/lib',
        '../packages/fushi_server/lib',
      ]))
        if (!file.path.replaceAll(r'\', '/').contains('/migrations/') &&
            !file.path.endsWith('.g.dart') &&
            inPlace.hasMatch(file.masked))
          file.path,
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          'cue 只整组替换（replaceCuesForBook）；要原地改，先改 '
          'FushiDatabase.audioCueVersion 的版本判据',
    );
  });

  test('会话、启动器与阅读器不绕开共享仓直读全书 cue', () {
    final RegExp direct = RegExp(r'\.(?:cuesForBook|cuesFor)\(');
    final List<String> offenders = <String>[
      for (final SourceFile file in sources(<String>['lib']))
        if (RegExp(
              r'media/audiobook/audiobook_session|/reader_fushi(?:/|_page)',
            ).hasMatch(file.path.replaceAll(r'\', '/')) &&
            direct.hasMatch(file.masked))
          file.path,
    ];
    expect(
      offenders,
      isEmpty,
      reason: '用 AudiobookCueStore.of(db).cuesOf(...)',
    );
  });
}
