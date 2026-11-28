import 'dart:io';

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:test/test.dart';

// 与 app 侧守卫共用同一套扫描口径（只依赖 dart:io 的纯函数）。
import '../../../fushi/test/helpers/storage_derivation_scan.dart';

/// D1 守卫（服务端半边）：`data_dir` 下的目录从登记表（[kServerStorageAreas]）派生。
///
/// 服务端还有一批派生点没迁（布局与 app 分叉，统一要搬迁存量目录，见 PR #4624 的
/// 「未迁完」）。这里用只减不增的棘轮把它们卡住：新增一个「数据根 + 字面量」就红。
void main() {
  late final List<File> sources = dartSourcesUnder('lib');

  test('扫描规模哨兵（cwd = packages/fushi_server/）', () {
    expect(sources.length, greaterThanOrEqualTo(80), reason: '实测 110 左右');
  });

  test('已登记区域的目录名不在登记表之外的路径构造里手写（只减不增）', () {
    final Set<String> areaNames = <String>{
      for (final StorageArea a in kServerStorageAreas.areas) ...a.topLevelNames,
    };
    final ({Map<String, Set<String>> added, Map<String, Set<String>> stale})
    diff = ratchetDiff(
      actual: registeredNameLiterals(
        sources,
        areaNames: areaNames,
        registryFiles: const <String>{'lib/src/server_paths.dart'},
      ),
      baseline: _registeredNameBaseline,
    );
    expect(
      diff.added,
      isEmpty,
      reason: '拼路径时手写了已登记区域的目录名，改成从 ServerPaths / 区域取：${diff.added}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason: '已经迁走，从 _registeredNameBaseline 里删掉：${diff.stale}',
    );
  });

  test('未登记的「数据根 + 字面量」派生点只减不增', () {
    final ({Map<String, Set<String>> added, Map<String, Set<String>> stale})
    diff = ratchetDiff(
      actual: rootLiteralDerivations(sources),
      baseline: _rootLiteralBaseline,
    );
    expect(
      diff.added,
      isEmpty,
      reason:
          '新增了「数据根 .path + 字面量」的目录派生点。先在 server_paths.dart 登记成 '
          'ServerStorageArea，再经 ServerPaths 取；不要往基线里加：${diff.added}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason: '已经迁走，从 _rootLiteralBaseline 里删掉：${diff.stale}',
    );
  });
}

/// 路径构造里手写的已登记区域名（存量；现在一处都没有，保持为空）。
const Map<String, Set<String>> _registeredNameBaseline =
    <String, Set<String>>{};

/// 未登记的「数据根 + 字面量」派生点（存量；只减不增）。
const Map<String, Set<String>> _rootLiteralBaseline = <String, Set<String>>{
  'lib/src/admin/admin_api.dart': <String>{'upload_ledger.json'},
  'lib/src/anki_landing.dart': <String>{'anki_sync'},
  'lib/src/commands/media_server_commands.dart': <String>{'media_server'},
  'lib/src/commands/ocr_commands.dart': <String>{'manga_panel_detector'},
  'lib/src/commands/subs_commands.dart': <String>{'cli'},
  'lib/src/commands/sync_commands.dart': <String>{'interconnect_client'},
  'lib/src/download_host.dart': <String>{'downloads', 'manual_torrents'},
  'lib/src/headless_host.dart': <String>{
    'fushidicts',
    'graphic_sub_tracks',
    'screen_ocr',
  },
  'lib/src/leaderboard_store.dart': <String>{'leaderboard'},
};
