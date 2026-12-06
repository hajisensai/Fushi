// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../helpers/scan_scale.dart';
import '../../helpers/source_guard.dart';

/// H3 `SubtitleTrackRef`（审计 subtitle-slot-typed-source）：字幕选择的冻结字符串编码
/// （`off:` / `embedded:<n>` / `hostsidecar:<名>` / 路径）只由
/// `packages/fushi_subtitle_ref/lib/fushi_subtitle_ref.dart` 的 `SubtitleTrackRefCodec` 解释。
///
/// 旧形态是约 90 处各自嗅前缀（`isOff` / `isEmbeddedPersisted` /
/// `isHostSidecarPersisted` / `startsWith(embeddedPrefix)` / 库搬迁里另抄一份前缀常量 /
/// CLI 里再抄一份），每处对畸形值、host 外挂编码的处理各不相同（库搬迁与数据根迁移
/// 漏判 `hostsidecar:`，补字幕的「当前外挂选择」把 `hostsidecar:` 当本机路径）。
/// 库层也曾各抄一份（fushi_core 的 `SubtitleSourceShape` 哨兵常量漏了 `hostsidecar:`，
/// 换根时把 host 外挂选择当路径改写，BUG-5861；库列类型 `StoredSubtitleSource` 另有一套
/// 解析，BUG-5840）：codec 下沉到最底层的 `fushi_subtitle_ref` 包后，两处都从它派生。
/// 本守卫让同类写法写不出来：除 codec 本身外，产品代码里不得再出现这几个前缀的字面量。
void main() {
  const String codecFile =
      'packages/fushi_subtitle_ref/lib/fushi_subtitle_ref.dart';
  final String repoRoot = p.normalize(p.join(Directory.current.path, '..'));

  /// 把前缀当代码用的字面量：`'embedded:$n'`、`'embedded:'`、`'hostsidecar:'`、`'off:'`。
  /// 说明性文字（如 `'embedded:<n> / 关闭 = off: …'`）不算。
  final RegExp frozenPrefixLiteral = RegExp(
    r'''['"](?:embedded|hostsidecar):(?:\$|['"])|['"]off:['"]''',
  );

  List<File> productFiles() {
    final List<Directory> roots = <Directory>[
      Directory(p.join(repoRoot, 'fushi', 'lib')),
      ...Directory(p.join(repoRoot, 'packages'))
          .listSync()
          .whereType<Directory>()
          .map((Directory d) => Directory(p.join(d.path, 'lib')))
          .where((Directory d) => d.existsSync()),
    ];
    return <File>[
      for (final Directory root in roots)
        ...root
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart')),
    ];
  }

  test('字幕选择编码只由 SubtitleTrackRefCodec 解释，产品代码不再嗅前缀', () {
    final List<File> files = productFiles();
    expectScanScale(
      files.length,
      what: 'fushi/lib + packages/*/lib 的 Dart 文件',
      atLeast: 4000,
      measured: 4994,
    );
    final List<String> offenders = <String>[];
    for (final File file in files) {
      final String rel = p
          .relative(file.path, from: repoRoot)
          .replaceAll(r'\', '/');
      if (rel == codecFile) continue;
      final List<String> lines = file.readAsLinesSync();
      // 注释掩成等长空白（行尾 / 块注释也算），按行与原文对齐。
      final List<String> code = maskComments(lines.join('\n')).split('\n');
      for (int i = 0; i < lines.length; i++) {
        if (frozenPrefixLiteral.hasMatch(code[i])) {
          offenders.add('$rel:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '按前缀嗅 / 拼字幕选择编码要改成 `switch (SubtitleTrackRef.parse(v))` 或 '
          '`SubtitleTrackEmbedded(n).persisted` 等（$codecFile）。',
    );
  });

  test('codec 文件仍持有这几个前缀（守卫没有扫空）', () {
    final String codec = File(p.join(repoRoot, codecFile)).readAsStringSync();
    expect(
      frozenPrefixLiteral.allMatches(codec).length,
      greaterThanOrEqualTo(3),
    );
  });
}
