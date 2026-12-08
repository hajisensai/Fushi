// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*
// srs.db 的打开不许跑在 UI isolate（3.1.0 安卓启动白屏）：
//
// `ffsrs_store_open` 会把库升级到当前格式（native/fushi_fsrs/src/store/schema.rs `migrate`：v17 ID 编码、
// v18 瘦 JSON 都是单事务整表重建），库大时要几分钟。Android / iOS 上 UI isolate 就跑在平台主线程，
// 在那里同步 `SrsCore.open` = 整段升级期间主线程被占，一帧都出不来、系统启动画面撤不掉。
//
// 所以 app 代码（fushi/lib 与 packages/*/lib）只许 `SrsCore.openInBackground`；同步的 `SrsCore.open`
// 只留给测试与已经身在后台 isolate 的代码（后者要进白名单并写明理由）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 允许同步 `SrsCore.open(` 的 lib 文件（相对仓库根，`/` 分隔）→ 理由。
const Map<String, String> _kAllowed = <String, String>{
  // 离线整机备份（serve 没开复习库时）：`_snapshotSrsOffline` 整段在 `runIsolateWithRoots` 里打开 srs.db、出快照、关掉，
  // 不在调用方 isolate；而且这是无头服务端，没有 UI 主线程。
  'packages/fushi_server/lib/src/backup/server_backup.dart':
      'runIsolateWithRoots 里打开（离线备份快照），无头服务端无 UI isolate',
};

/// 仓库根（测试在 fushi/ 下跑）。
final Directory _repo = Directory.current.parent;

/// 语料路径（相对 `fushi/`）→ 相对仓库根的路径。
String _rel(SourceFile f) => f.path.startsWith('../')
    ? f.path.substring('../'.length)
    : 'fushi/${f.path}';

void main() {
  test('app 代码不在调用方 isolate 同步打开 srs.db', () {
    final RegExp syncOpen = RegExp(r'\bSrsCore\s*\.\s*open\s*\(');
    final List<String> offenders = <String>[];
    bool sawBackgroundOpen = false;
    for (final SourceFile f in productDartSources()) {
      final String src = f.masked;
      final String rel = _rel(f);
      if (rel == 'packages/fushi_engine/lib/srs/srs_storage.dart' &&
          src.contains('SrsCore.openInBackground(')) {
        sawBackgroundOpen = true;
      }
      if (syncOpen.hasMatch(src) && !_kAllowed.containsKey(rel)) {
        offenders.add(rel);
      }
    }
    expect(
      sawBackgroundOpen,
      isTrue,
      reason: 'SrsStorage.open 应经 SrsCore.openInBackground 打开（守卫扫描范围失效？）',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          '这些文件在调用方 isolate 同步打开 srs.db（可能整段跑格式升级、卡死 UI 主线程）；'
          '改用 SrsCore.openInBackground',
    );
  });
}
