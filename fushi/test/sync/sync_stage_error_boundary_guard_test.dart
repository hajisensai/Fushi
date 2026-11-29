import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 同步编排的错误边界只有阶段执行器（`SyncStageRunner.execute`）一层。
///
/// 阶段体（`sync_orchestrator.dart` 及其 part 里的方法）里，方法体顶层的
/// `try { … } catch (e) { _noteDimensionError(…); }` 就是「整段失败自己接住再返回」：
/// 执行器看到的是正常返回，只能按「有条目失败」（partial）记，冷却戳照写——整个维度这
/// 一轮没同步，却要等过冷却窗才重试；而且「算 aborted 还是 partial」取决于那个 `try`
/// 恰好包到了哪一行。整段失败一律直接抛给执行器。
///
/// 允许留在方法体顶层的只有下面登记的几处：一个条目的处理方法（失败 = 这一条失败），
/// 或明说尽力而为、失败后阶段主体照常继续的子步骤。循环体里（缩进更深）的逐条目
/// `catch` 不在此列，那正是它该在的地方。
void main() {
  List<File> orchestratorFiles() => <File>[
    File('lib/src/sync/sync_orchestrator.dart'),
    for (final FileSystemEntity e in Directory(
      'lib/src/sync/sync_orchestrator',
    ).listSync())
      if (e is File && e.path.endsWith('.dart')) e,
  ];

  final RegExp method = RegExp(
    r'^  (?:static )?(?:[\w<>?,. ()]+ )?(\w+)\((?:.*)$',
  );
  // 方法体顶层的 catch 子句（`dart format` 之后恰好 4 格缩进）。
  final RegExp topLevelCatch = RegExp(
    r'^    \} (?:on [\w<>.]+ )?catch \(\w+(?:, \w+)?\) \{$',
  );

  /// `方法名` → 方法体顶层「接住后只记一条错误」的 catch 数。
  Map<String, int> swallowingCatches() {
    final Map<String, int> out = <String, int>{};
    for (final File f in orchestratorFiles()) {
      final List<String> lines = f.readAsLinesSync();
      String? current;
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i];
        final RegExpMatch? m = method.firstMatch(line);
        if (m != null &&
            !line.startsWith('   ') &&
            !line.trimLeft().startsWith('//') &&
            !const <String>{'if', 'for', 'while', 'switch'}.contains(m[1])) {
          current = m[1];
        }
        if (!topLevelCatch.hasMatch(line)) continue;
        int j = i + 1;
        while (j < lines.length &&
            (lines[j].trim().isEmpty || lines[j].trimLeft().startsWith('//'))) {
          j++;
        }
        if (j < lines.length &&
            lines[j].trimLeft().startsWith('_noteDimensionError(')) {
          out[current ?? '?'] = (out[current ?? '?'] ?? 0) + 1;
        }
      }
    }
    return out;
  }

  test('正则认得方法体顶层的整段 catch', () {
    expect(topLevelCatch.hasMatch('    } catch (e) {'), isTrue);
    expect(
      topLevelCatch.hasMatch('    } on SyncBackendError catch (e) {'),
      isTrue,
    );
    expect(topLevelCatch.hasMatch('    } catch (e, stack) {'), isTrue);
    // 循环体里的逐条目 catch 缩进更深，不算。
    expect(topLevelCatch.hasMatch('      } catch (e) {'), isFalse);
    expect(orchestratorFiles().length, greaterThan(10));
  });

  test('阶段体不自己接住整段失败：方法体顶层的吞错 catch 只有登记的这些', () {
    expect(swallowingCatches(), <String, int>{
      // ── 一个条目的处理方法：失败 = 这一条失败，其余条目照常 ──
      '_syncOneBookProgressLive': 1,
      '_syncOnePositionLive': 1,
      '_writeLocalAudioIdentityMarker': 1,
      // ── 尽力而为的子步骤：失败后阶段主体照常继续 ──
      // 词典目录缓存刷新失败只是下次查词多一次往返，不影响词典同步本身。
      'runSingleDictionaryTransfer': 1,
      '_syncDictionariesLive': 1,
      // 书级清单读不到 = 这一轮不筛，逐本照常判；发布失败下一轮自动重发。
      '_prepareBookChangeGate': 1,
      '_finishBookChangeGate': 1,
      // 对端能力读不到只影响「这个维度对端不支持」的提示。
      '_notePeerGapLive': 1,
      // 流媒体条目的推与拉互相独立：一边失败另一边照做。
      '_reconcileStreamVideosLive': 2,
      // 读不到 host 墓碑就跳过这一类的推送（不推是安全侧），其余类照常。
      '_loadHostPushVetoTombstones': 1,
    });
  });
}
