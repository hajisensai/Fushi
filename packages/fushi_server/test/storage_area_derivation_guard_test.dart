import 'dart:io';

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:test/test.dart';

// 与 app 侧守卫共用同一套扫描口径（只依赖 dart:io 的纯函数）。
import '../../../fushi/test/helpers/storage_derivation_scan.dart';

/// D1 守卫（服务端半边）：`data_dir` 下的目录从登记表（[kServerStorageAreas]）派生。
///
/// 与 app 侧守卫用**同一条**判据（`storage_derivation_scan.dart` 的 [rootDerivations]），
/// 同样零容忍、没有基线：服务端存量的派生点已经全部登记成区域（两个宿主都有的在引擎，
/// 服务端独有的在 [ServerStorageArea]）。
void main() {
  late final List<File> sources = dartSourcesUnder('lib');

  test('扫描规模哨兵（cwd = packages/fushi_server/）', () {
    expect(sources.length, greaterThanOrEqualTo(80), reason: '实测 110 左右');
  });

  test('已登记区域的目录名不在登记表之外的路径构造里手写', () {
    final Set<String> areaNames = <String>{
      for (final StorageArea a in kServerStorageAreas.areas) ...a.topLevelNames,
    };
    expect(
      registeredNameLiterals(
        sources,
        areaNames: areaNames,
        registryFiles: const <String>{'lib/src/server_paths.dart'},
      ),
      isEmpty,
      reason: '拼路径时手写了已登记区域的目录名，改成从 ServerPaths / 区域取',
    );
  });

  test('没有不经登记表从数据根手拼的目录 / 状态文件', () {
    expect(
      rootDerivations(sources),
      isEmpty,
      reason:
          '新增了从数据根手拼的目录派生点。先登记成区域（两个宿主都有的放引擎的 '
          'EngineStorageArea / HostSubsystemArea，服务端独有的放 server_paths.dart 的 '
          'ServerStorageArea），再经 ServerPaths.area 取。这里没有基线可加。',
    );
  });
}
