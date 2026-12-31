// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/scratch_root_reach.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// lib 里的辅助 isolate 默认用 `spawnOwnedIsolate` 起（随所有者退出），`spawnJobScopedIsolate`（不绑所有者）只留给
/// 按任务起的。裸 `Isolate.spawn` 一处都不许有（两个入口都把根登记带进子 isolate，lint
/// `fushi_isolate_with_roots`，BUG-5814），这里只管「绑不绑所有者」。
///
/// `Isolate.spawn` 出来的 isolate 不随起它的 isolate 退出。常驻池（按 isolate 一份的静态单例）与归对象所有、
/// 靠 close 收尾的 isolate，在所有者寿命短于进程、又没调 close 时都会漏：`dart test` 每个测试文件一个
/// isolate、跑完 kill，SRS 内核 worker 每个文件留下一整个 isolate 组，fushi_engine 全包从约 1 GB 涨到
/// 12 GB 封顶崩溃（2026-11-30，packages/fushi_core/lib/src/utils/owned_isolate.dart）。
///
/// 规则：lib 里调 `spawnJobScopedIsolate` 的文件必须登记在 [_jobScoped]：按任务起，任务结束 isolate 自己退出
/// （或调用方在 finally 里 kill），不常驻、不归任何对象。其余一律 `spawnOwnedIsolate`，close 照旧负责正常
/// 收尾，所有者退出是兜底。
const Set<String> _jobScoped = <String>{
  'packages/fushi_engine/lib/media/audio_cd/audio_cd_ripper.dart',
  'packages/fushi_engine/lib/media/audiobook/text_chapter_preview.dart',
  'packages/fushi_engine/lib/media/video/metadata/anidb_ed2k.dart',
  'packages/fushi_music/lib/src/music_scanner.dart',
  'fushi/lib/src/dictionary/dict_resource_materializer.dart',
};

/// 两个入口的定义处（它定义而不是调用 `spawnJobScopedIsolate`）。
const String _helper = 'packages/fushi_core/lib/src/utils/owned_isolate.dart';

/// [text] 的代码（注释不算）里是否用了 `spawnJobScopedIsolate`（带嵌套泛型的调用 `identifierCall` 认不出，按标识符判）。
bool _spawns(String text) => containsIdentifier(text, 'spawnJobScopedIsolate');

void main() {
  test('lib 里 spawnJobScopedIsolate 只出现在登记的按任务起的文件里', () {
    // 只有依赖闭包里有 fushi_core 的包调得到 spawnJobScopedIsolate；名单与
    // fushi_isolate_with_roots 的作用域同源（scratch_root_reach.dart）。其余包（如
    // fushi_lints 规则自己的提示文案）提到这个名字不是调用。根从 `packages/` 的目录
    // 枚举出来再按名单筛（扫描面 `packages/*/lib/**` 追得到根，选测才选得中本守卫）。
    final Set<String> reach = scratchRootReachPackages();
    final List<String> roots = <String>[
      'lib',
      for (final Directory pkg in Directory(
        '../packages',
      ).listSync().whereType<Directory>())
        if (reach.contains(p.basename(pkg.path)) &&
            Directory(p.join(pkg.path, 'lib')).existsSync())
          p.join(pkg.path, 'lib').replaceAll(r'\', '/'),
    ];
    final Set<String> seen = <String>{};
    int owned = 0;
    for (final SourceFile f in <SourceFile>[
      for (final String corpusRoot in roots) ...dartSourcesUnder(corpusRoot),
    ]) {
      final String text = f.text;
      if (containsIdentifierCall(text, 'spawnOwnedIsolate')) owned++;
      String rel = f.path;
      rel = rel.startsWith('../') ? rel.substring(3) : 'fushi/$rel';
      if (rel == _helper || !_spawns(text)) continue;
      seen.add(rel);
    }
    expect(
      seen.difference(_jobScoped).toList()..sort(),
      isEmpty,
      reason:
          '这些文件用 spawnJobScopedIsolate 起了不绑所有者的辅助 isolate。常驻的、归对象 close 的改用 spawnOwnedIsolate'
          '（随所有者退出）；确实按任务起、任务结束自己退出的登记进 _jobScoped。',
    );
    expect(
      _jobScoped.difference(seen).toList()..sort(),
      isEmpty,
      reason: '登记的文件已不再调 spawnJobScopedIsolate（或改了路径）：删掉或改正登记',
    );
    expect(
      File('../$_helper').existsSync(),
      isTrue,
      reason: '两个入口的实现挪走了：改正 _helper',
    );
    // 扫描规模哨兵：常驻池与归对象关闭的 isolate 现有 11 个文件走 spawnOwnedIsolate，扫不到就是扫描面塌了。
    expect(owned, greaterThanOrEqualTo(11));
  });
}
