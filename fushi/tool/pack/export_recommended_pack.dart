// 官方「推荐词典 + 本地音频」分发包的导出入口（发布杂务，可重复执行）。
//
// 先对白名单之外的数据库内容做公开分发净化，再复用真实的
// [BackupService.createBackup] 处理类别、注册项和资源。普通个人备份不等于
// 公开分发包；仅选择两个类别仍可能留下新表、缓存和未分类的个人偏好。
//
// 用 `flutter test` 跑（backup_service 依赖 package:flutter/foundation，纯
// `dart run` 起不来）：
//
//   flutter test tool/pack/export_recommended_pack.dart --no-pub
//
// 通过环境变量注入路径，未设 [_kDbCopyDirEnv] 时整体 skip（不打扰 CI / 全量测试）：
//
//   FUSHI_PACK_DB_COPY_DIR  主库**副本**所在目录（FushiDatabase 在这里开库）
//   FUSHI_PACK_DB_DIRECTORY 真实 support 目录（读 local_audio/ 下的副本；库里的注册项是
//                           逻辑路径 `fushi-root://support/local_audio/…`，导入侧按本机根解析）
//   FUSHI_PACK_DICT_DIR     dictionaryResources 目录
//   FUSHI_PACK_OUTPUT       输出 zip 路径
//   FUSHI_PACK_APP_VERSION  写进 backup_meta.json 的 appVersion
//   FUSHI_PACK_BASELINE     已发布兼容基线包；禁止静默提高最低 schema 要求。
//                           新库高于基线时用 extend_recommended_pack.py 增补词典。
//
// 为什么 db 和 dbDirectory 分开指：活库正被 app 占用，直接开会触发 drift 迁移，
// 是毁库红线。所以主库开在副本上，而 dbDirectory 仍指真实 support 目录——它只被
// 用来枚举本地音频文件（`_dbPath` 仅在 VACUUM INTO 失败的回退
// 分支才会被读，那条路径会打印 `VACUUM INTO failed`，调用方应据此判失败）。
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'recommended_pack_database.dart';

/// 导出推荐包开的是库的拷贝（`fushi_storage_write_access` 账本登记）。
const StorageWriteAccess _packExportAccess = StorageWriteAccess.exempt(
  '开发工具：在库的拷贝上导出推荐包',
);

const String _kDbCopyDirEnv = 'FUSHI_PACK_DB_COPY_DIR';
const String _kDbDirectoryEnv = 'FUSHI_PACK_DB_DIRECTORY';
const String _kDictDirEnv = 'FUSHI_PACK_DICT_DIR';
const String _kOutputEnv = 'FUSHI_PACK_OUTPUT';
const String _kAppVersionEnv = 'FUSHI_PACK_APP_VERSION';

/// 分发包只带词典和本地音频；其余 8 个类别一律不进包（和 2026-07-15 旧包的
/// `excludedCategories` 一致，避免把个人书库/统计/凭据发出去）。
const Set<BackupCategory> _kPackCategories = <BackupCategory>{
  BackupCategory.dictionary,
  BackupCategory.localAudio,
};

void main() {
  final String? dbCopyDir = Platform.environment[_kDbCopyDirEnv];

  test(
    '导出官方推荐词典 + 本地音频分发包',
    () async {
      final String dbDirectory = _requireEnv(_kDbDirectoryEnv);
      final String dictDirectory = _requireEnv(_kDictDirEnv);
      final String outputPath = _requireEnv(_kOutputEnv);
      final String appVersion = _requireEnv(_kAppVersionEnv);
      final String baselinePath = _requireEnv('FUSHI_PACK_BASELINE');
      final BackupMeta? baseline = await BackupRestoreService.validateBackup(
        baselinePath,
      );
      if (baseline == null) throw StateError('推荐包兼容基线无效：$baselinePath');

      if (p.equals(
        await Directory(dbDirectory).resolveSymbolicLinks(),
        await Directory(dbCopyDir!).resolveSymbolicLinks(),
      )) {
        throw StateError('推荐包导出必须使用数据库副本，不能净化用户活库');
      }
      // 开的是活库的副本：根是本设备的，副本不做升级前快照。
      final FushiDatabase db = FushiDatabase.open(
        dbCopyDir,
        access: _packExportAccess,
        hostContext: AppDatabaseHostContexts.localCopy,
      );
      addTearDown(db.close);
      if (db.schemaVersion > baseline.schemaVersion) {
        throw StateError(
          '当前 schema ${db.schemaVersion} 高于推荐包兼容基线 '
          '${baseline.schemaVersion}。请用 extend_recommended_pack.py '
          '在原始基线结构上增补词典，不可要求用户为推荐包升级应用。',
        );
      }
      await sanitizeRecommendedPackDatabase(db);

      // 备份按存储区域登记表派生内容树的目录（`BackupArchiveTree`），不收调用方传的
      // 目录：词典资源目录是 `<documents>/dictionaryResources`，按它登记 documents 根。
      if (p.basename(dictDirectory) != BackupArchiveTree.dictionaries.prefix) {
        throw StateError(
          '$_kDictDirEnv 必须是 app 的词典资源目录 '
          '<documents>/${BackupArchiveTree.dictionaries.prefix}：$dictDirectory',
        );
      }
      rootRegistry.registerRoots(
        StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: p.dirname(dictDirectory),
          StorageRootId.support: dbDirectory,
        }),
      );
      final BackupService service = BackupService(
        db: db,
        dbDirectory: dbDirectory,
        appVersion: appVersion,
      );

      final Stopwatch sw = Stopwatch()..start();
      final BackupMeta meta = await service.createBackup(
        outputPath,
        categories: _kPackCategories,
      );
      sw.stop();

      final File output = File(outputPath);
      expect(await output.exists(), isTrue, reason: '导出未落盘：$outputPath');
      final int bytes = await output.length();

      debugPrint(
        'PACK_EXPORT_OK path=$outputPath '
        'bytes=$bytes '
        'schemaVersion=${meta.schemaVersion} '
        'formatVersion=${meta.formatVersion} '
        'excluded=${meta.excludedCategories.toList()..sort()} '
        'elapsed=${sw.elapsed}',
      );

      // 包不该带上个人内容：这两个计数必须是 0，否则说明类别集合选错了。
      expect(meta.bookCount, 0, reason: '分发包不应携带书/视频记录');
      expect(meta.statsCount, 0, reason: '分发包不应携带统计记录');
      // 备份格式 2（第 3 批 D2-backup）：库里是逻辑路径，清单不记源设备根。
      expect(meta.formatVersion, kBackupFormatVersion);
    },
    // 打包 10GB 级素材，默认 30s 超时远远不够。
    timeout: const Timeout(Duration(hours: 4)),
    skip: dbCopyDir == null ? '未设 $_kDbCopyDirEnv：这是发布杂务入口，不在常规测试里跑' : null,
  );
}

String _requireEnv(String name) {
  final String? value = Platform.environment[name];
  if (value == null || value.isEmpty) {
    throw StateError('缺少环境变量 $name');
  }
  return value;
}
