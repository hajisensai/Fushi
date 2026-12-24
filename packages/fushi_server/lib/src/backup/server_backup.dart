/// 服务端整机备份 / 还原（`fushi_server backup`、admin API `/api/admin/backups`）。
///
/// 备份的是**这台服务端自己**：换机器 / 重装 / 回滚时原样恢复，而不是 app 的
/// 「备份 → 在另一台设备上合并」那套（那套与 app 的模块、SRS、本地音频强耦合，见
/// `fushi/lib/src/sync/backup_service.dart`）。包是一个 zip：
///
/// ```
/// manifest.json                 格式标记、创建时间、数据库 schema、是否含 documents/
/// config/fushi_server.yaml      配置文件（含 admin_token / 凭据——备份文件要当密钥保管）
/// data/support/fushi.db         数据库：`VACUUM INTO` 出的一致快照（serve 在跑也安全）
/// data/support/srs4.db          复习库（新代，有才带）：内核 `VACUUM INTO` 的一致快照（`ffsrs_store_snapshot`），
///                               设备本地状态与签名密钥照留（整机还原是同一台设备，身份要原样回来）
/// data/support/srs.db           协议 3 的旧复习库（有才带）：迁移之后是原位封存的回退副本，没人打开它，原样拷
/// data/<其余数据目录文件>        互联身份 / TLS / 配对、词典、任务、寄存的配置方案……
/// ```
///
/// 不进包：`tmp/`、`cache/`、`logs/`、`backups/`（备份自己）、数据目录锁文件、主库与新代复习库的
/// `-wal` / `-shm` / `-journal`（快照已含）、旧复习库的 `-shm` / `-journal`、换代迁移的过程文件（临时库、补完副本）。
/// 复习库正在换代迁移时 admin API 不开始备份（`ServerSrs.holdForBackup`，G10-4）。
///
/// **格式第 2 版**（G11-4）：复习库换成新代 `srs4.db`。旧版本（只认 v1）见到 v2 在动任何东西之前拒绝、提示升级；
/// 这一版照样还原 v1 的包（包里只有协议 3 的 `srs.db`，下次启动按迁移处理）。`documents/`（书 / 封面 / 有声书 / 下载）
/// 体积大，可用 `includeDocuments: false` 跳过——只剩设置与状态（documents 根下的词典、手动添加的
/// .torrent、续传目录与租约照样带上：它们 v182 时在 support 根里，一直随包），还原后库里的条目会
/// 指向缺失的文件，需要重新扫描 / 下载。
///
/// **格式第 3 版**（第 3 批 D2-server）：库里的路径是逻辑路径（`fushi-root://<根>/…` 等），库里
/// 的文件引用恢复到另一个 `data_dir` / 换挂载点不用改写；数据目录是与 app 相同的布局；manifest
/// 记下备份那台机器解析后的绝对 `data_dir`（`sourceDataDir`）。读 v2：解包后先把包内库按**源
/// `data_dir`** 上的 v182 布局升到当前 schema（[serverBackupBlobHostContext]），旧布局的目录在
/// 下次启动由宿主步骤 `d2/layout_server` 搬。v2 的 manifest 没记源 `data_dir`：取包内配置里的
/// **绝对** `data_dir`；配置缺失或 `data_dir` 是相对路径（相对的是备份那台机器上配置文件所在的
/// 目录，本机无从得知）时拒绝还原，由管理员用 `sourceDataDir`（CLI `--source-data-dir`）给出，
/// 不按本机路径去猜（[_resolveSourceDataDir]）。
///
/// 源 `data_dir` 与本机不同时，两版都还要改两类存绝对路径的东西：落在源 `data_dir` 里的本地来源根
/// （`media_sources.root_path`，服务端自己的下载来源就是；根的**定义**、存绝对路径，
/// [_rebaseSourceRoots]），以及内置引擎 resume 文件里的 `save_path`（libtorrent 原样读回的
/// 绝对路径，BUG-3541，[_rebaseStagedFastResume]）。
///
/// 还原只在离线时做（拿数据目录锁，serve 在跑就拒绝）：新数据先解到旁边的暂存目录，
/// 再把现有数据目录的内容整体挪到 `<data_dir>.pre-restore-<时间>/`，最后把暂存内容
/// 挪进来；任何一步失败都挪回去。旧数据不删，确认无误后由用户自己删。不在包里、却不属于「旧数据」的几样
/// 留在现场：`backups/` 与锁文件留在原处（还原之后自动 / 手动 / 更新前备份照样都在）；包不含 `documents/`
/// （自动 / 更新前备份默认如此）时现有 `documents/` 原地不动（书 / 封面 / 有声书 / 下载不跟着挪走）；已配对设备
/// 复制来的备份（设备备份收件箱，`interconnect/…/__backups__/`）在换之前先搬进暂存数据的同一相对位置，随新数据
/// 一起换进来（失败就搬回原处）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/server_database_host_context.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsCore;
import 'package:path/path.dart' as p;
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:yaml/yaml.dart';

/// manifest 里的格式标记。
const String kServerBackupFormat = 'fushi_server_backup';

/// 当前包格式版本（读侧只认 ≤ 它的）。3 = 库里存逻辑路径、数据目录是与 app 相同的布局、manifest
/// 记源 `data_dir`。
const int kServerBackupFormatVersion = 3;

/// 库里已是逻辑路径的第一个包格式版本：更早的包解包后要先按源 `data_dir` 迁移（见库文档）。
const int kServerBackupStoredPathFormatVersion = 3;

const String _manifestEntry = 'manifest.json';
const String _configEntry = 'config/fushi_server.yaml';
const String _dataPrefix = 'data/';

/// 数据目录里不进备份的顶层项。
const Set<String> _excludedTopLevel = <String>{
  'tmp',
  'cache',
  'logs',
  kServerBackupDirName,
  kServerLockFileName,
  kServerLockHolderName,
};

/// 主库、新代复习库及其伴生文件（快照替代它们），以及旧复习库的 `-shm` / `-journal`（旧库本体与 `-wal` 原样拷：
/// 它不开着，两样合起来就是一致的）。
final Set<String> _liveDbFiles = <String>{
  for (final String db in <String>[
    fushiDatabaseFileName,
    kSrsGen4DatabaseFileName,
  ])
    for (final String suffix in <String>['', '-wal', '-shm', '-journal'])
      '$db$suffix',
  '$kSrsDatabaseFileName-shm',
  '$kSrsDatabaseFileName-journal',
  // 开库 / 换库锁（fushi_core `database_swap.dart`）：本机进程间的协调文件，不是数据。
  kDatabaseOpenLockFileName,
  // 换代迁移的过程文件（native/fushi_fsrs/src/store/gen4/files.rs `GEN4_TEMP` / `GEN4_CREATING` / `PREPARE_COPY`）：
  // 只在迁移进行中或被杀之后存在，下次迁移取锁后先清掉；拷进包里还原回来也只是要清的垃圾（G10-4）。
  for (final String temp in <String>[
    'srs4.db-migrating',
    'srs4.db-creating',
    'srs.db-gen4-prepare',
  ])
    for (final String suffix in <String>['', '-wal', '-shm', '-journal'])
      '$temp$suffix',
};

/// 把复习库一致地快照到 [path]（必须不存在）。serve 在跑时由 `ServerSrs.snapshotInto` 走它那份打开的连接。
typedef ServerSrsSnapshot = Future<void> Function(String path);

/// 没有在跑的复习库连接时（离线 `backup create`）：临时打开库目录 [supportDir] 的新代库快照完就关。
Future<void> _snapshotSrsOffline(String supportDir, String path) =>
    runIsolateWithRoots<void>(() async {
      final SrsCore core = SrsCore.open(supportDir);
      try {
        core.snapshotInto(path, stripDeviceLocal: false);
      } finally {
        await core.close();
      }
    });

class ServerBackupException implements Exception {
  const ServerBackupException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 备份包的 manifest。
class ServerBackupManifest {
  const ServerBackupManifest({
    required this.formatVersion,
    required this.createdAt,
    required this.schemaVersion,
    required this.includesDocuments,
    required this.hasConfig,
    required this.sourceDataDir,
  });

  final int formatVersion;
  final DateTime createdAt;
  final int schemaVersion;
  final bool includesDocuments;
  final bool hasConfig;

  /// 备份那台机器解析后的绝对 `data_dir`（格式 3 起必有；更早的包为 null）。
  final String? sourceDataDir;

  Map<String, Object?> toJson() => <String, Object?>{
    'format': kServerBackupFormat,
    'formatVersion': formatVersion,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'schemaVersion': schemaVersion,
    'includesDocuments': includesDocuments,
    'hasConfig': hasConfig,
    'sourceDataDir': ?sourceDataDir,
  };

  static ServerBackupManifest parse(String raw) {
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      throw ServerBackupException(
        tr('manifest.json 不是 JSON', 'manifest.json is not JSON'),
      );
    }
    if (json is! Map || json['format'] != kServerBackupFormat) {
      throw ServerBackupException(
        tr('不是 fushi_server 备份包', 'Not a fushi_server backup archive'),
      );
    }
    final Object? version = json['formatVersion'];
    final Object? schema = json['schemaVersion'];
    final DateTime? created = DateTime.tryParse('${json['createdAt']}');
    final Object? source = json['sourceDataDir'];
    if (version is! int ||
        schema is! int ||
        created == null ||
        (version >= kServerBackupStoredPathFormatVersion &&
            (source is! String || !_isAbsoluteDataDir(source)))) {
      throw ServerBackupException(
        tr('manifest.json 字段不全', 'manifest.json is missing fields'),
      );
    }
    return ServerBackupManifest(
      formatVersion: version,
      createdAt: created,
      schemaVersion: schema,
      includesDocuments: json['includesDocuments'] == true,
      hasConfig: json['hasConfig'] == true,
      sourceDataDir: source is String ? source : null,
    );
  }
}

/// [path] 在它自己的路径形态（[dataDirPathContext]）下是不是绝对路径。
bool _isAbsoluteDataDir(String path) =>
    dataDirPathContext(path).isAbsolute(path);

/// 本构建的数据库 schema 版本（`FushiDatabase.schemaVersion` 的唯一来源，不必开一个
/// 探针库去问）。
int currentServerSchemaVersion() => kFushiDbSchemaVersion;

/// 生成一份备份到 [output]（先写 `.partial`，成功后改名）。返回写出的文件。
///
/// [db] 是正在用的库（serve 在跑时就是它那份连接）：`VACUUM INTO` 在它上面跑，
/// 得到一致快照，不用停服。复习库同理：[snapshotSrs] 给了（serve 在跑、复习库开着）就走那份连接，
/// 否则 `support/srs4.db` 存在时临时打开库目录出快照。
Future<File> createServerBackup({
  required FushiDatabase db,
  required String dataDir,
  required File? configFile,
  required File output,
  bool includeDocuments = true,
  ServerSrsSnapshot? snapshotSrs,
  DateTime? now,
}) async {
  final ServerPaths paths = ServerPaths(dataDir);
  final Directory scratch = paths.temp;
  await scratch.create(recursive: true);
  final File snapshot = File(
    p.join(scratch.path, 'backup-${DateTime.now().microsecondsSinceEpoch}.db'),
  );
  final File srsSnapshot = File('${snapshot.path}.srs');
  final File liveSrs = File(paths.area(EngineStorageArea.srsDatabase).path);
  final File partial = File('${output.path}.partial');
  try {
    await db.customStatement(
      "VACUUM INTO '${snapshot.path.replaceAll("'", "''")}'",
    );
    bool hasSrs = false;
    if (snapshotSrs != null) {
      await snapshotSrs(srsSnapshot.path);
      hasSrs = true;
    } else if (liveSrs.existsSync()) {
      await _snapshotSrsOffline(liveSrs.parent.path, srsSnapshot.path);
      hasSrs = true;
    }
    final Map<String, String> entries = <String, String>{
      '${_dataPrefix}support/$fushiDatabaseFileName': snapshot.path,
      if (hasSrs)
        '${_dataPrefix}support/$kSrsGen4DatabaseFileName': srsSnapshot.path,
      ...await _dataFilesInBackground(
        dataDir,
        includeDocuments: includeDocuments,
      ),
    };
    final bool hasConfig = configFile != null && configFile.existsSync();
    if (hasConfig) entries[_configEntry] = configFile.path;
    final ServerBackupManifest manifest = ServerBackupManifest(
      formatVersion: kServerBackupFormatVersion,
      createdAt: now ?? DateTime.now(),
      schemaVersion: db.schemaVersion,
      includesDocuments: includeDocuments,
      hasConfig: hasConfig,
      sourceDataDir: p.normalize(p.absolute(dataDir)),
    );
    await output.parent.create(recursive: true);
    // 包里有 admin_token、TLS 私钥、配对令牌、排行榜恢复码：先建空文件收紧到属主
    // 读写再写内容（打开已存在文件写入不改权限，rename 也保留），不留可读窗口。
    await partial.writeAsBytes(const <int>[], flush: true);
    await restrictServerBackupPath(partial.path, '600');
    await _writeZip(
      outputPath: partial.path,
      manifestJson: jsonEncode(manifest.toJson()),
      entries: entries,
    );
    if (output.existsSync()) await output.delete();
    return await partial.rename(output.path);
  } finally {
    if (snapshot.existsSync()) await snapshot.delete();
    if (srsSnapshot.existsSync()) await srsSnapshot.delete();
    if (partial.existsSync()) await partial.delete();
  }
}

/// 一份备份读的全部源文件（数据目录里进包的文件 + 主库 / 新代复习库及其 `-wal`），给自动备份的
/// 「没变化就跳过」算指纹用（`server_backup_service.dart`）。快照替代的 `-shm` / `-journal` 不算：读库也会动它们。
List<String> serverBackupSourceFiles(
  String dataDir, {
  required bool includeDocuments,
}) => <String>[
  ..._serverDatabaseFiles(dataDir),
  ..._dataFiles(
    ServerPaths(dataDir),
    includeDocuments: includeDocuments,
  ).values,
];

/// 主库、新代复习库与各自的 `-wal`（备份读的数据库文件）：主库经 fushi_core
/// [fushiDatabasePathIn]，复习库经 [EngineStorageArea.srsDatabase]。
List<String> _serverDatabaseFiles(String dataDir) {
  final ServerPaths paths = ServerPaths(dataDir);
  return <String>[
    for (final String db in <String>[
      fushiDatabasePathIn(paths.support.path),
      paths.area(EngineStorageArea.srsDatabase).path,
    ])
      for (final String suffix in <String>['', '-wal']) '$db$suffix',
  ];
}

/// 一份备份要写多少的上界（第五期空间检查）：[serverBackupSourceFiles] 的大小之和 + 配置文件，按不压缩算
/// （zip 只会更小；documents/ 里的书 / 封面 / 音频本来就压不动）；`databases` 是主库与复习库（含 `-wal`）——
/// `VACUUM INTO` 的快照先落在 `<data>/tmp/`，那个卷另要放下它们。只 stat，不读内容。
({int databases, int total}) serverBackupSizeEstimate(
  String dataDir, {
  String? configPath,
  required bool includeDocuments,
}) {
  int databases = 0;
  for (final String f in _serverDatabaseFiles(dataDir)) {
    databases += fileBytesOrZero(f);
  }
  int total = configPath == null ? 0 : fileBytesOrZero(configPath);
  for (final String f in serverBackupSourceFiles(
    dataDir,
    includeDocuments: includeDocuments,
  )) {
    total += fileBytesOrZero(f);
  }
  return (databases: databases, total: total);
}

/// 写备份之前查空间：备份目录（[outputDir]）所在的卷要放下整份（[serverBackupSizeEstimate] 的 `total`），
/// `<data>/tmp/` 所在的卷另要放下两个库的快照；同一个卷时加在一起算（fushi_core [ensureFreeSpace]），外加
/// [kBackupSpaceMarginBytes] 余量。不够抛 [NotEnoughSpaceException]（`toString` = `not_enough_space`）；不知道
/// 可用空间（没登记探针、平台取不到）照常写。估算在后台 isolate 里数（documents/ 可能很大）。
Future<void> ensureServerBackupSpace({
  required String dataDir,
  required String outputDir,
  required bool includeDocuments,
  String? configPath,
  VolumeFreeBytes? probe,
  VolumeIdProbe? volumeId,
}) async {
  final ({int databases, int total}) size = await runIsolateWithRoots(
    () => serverBackupSizeEstimate(
      dataDir,
      configPath: configPath,
      includeDocuments: includeDocuments,
    ),
  );
  ensureFreeSpace(
    <SpaceNeed>[
      SpaceNeed(outputDir, size.total),
      SpaceNeed(ServerPaths(dataDir).temp.path, size.databases),
    ],
    probe: probe ?? _overrideProbe(),
    volumeId: volumeId,
  );
}

/// **只给测试 / 手工验证用**的环境变量：设成整数字节时，所有卷的可用空间都报成这个数（没有卷身份，按保守
/// 规则合计），用来在真进程上看「空间不够」的状态与 WebUI，不用真把盘写满。生效时启动打一条警告
/// （`cli.dart`），每次备份查空间也在日志里写明（`server_backup_service.dart`）。
const String kServerFreeBytesOverrideEnv = 'FUSHI_SERVER_FREE_BYTES_OVERRIDE';

/// [kServerFreeBytesOverrideEnv] 的值；没设 / 不是整数为 null。
int? serverFreeBytesOverride() =>
    int.tryParse(Platform.environment[kServerFreeBytesOverrideEnv] ?? '');

VolumeFreeBytes? _overrideProbe() {
  final int? forced = serverFreeBytesOverride();
  return forced == null ? null : (String _) => forced;
}

/// 路径段相等：Windows / macOS 的默认文件系统不分大小写，同一个目录可能以别的大小写出现。
bool _samePart(String a, String b) => (Platform.isWindows || Platform.isMacOS)
    ? a.toLowerCase() == b.toLowerCase()
    : a == b;

bool _startsWith(List<String> parts, List<String> prefix) {
  for (int i = 0; i < prefix.length; i++) {
    if (!_samePart(parts[i], prefix[i])) return false;
  }
  return true;
}

/// 设备备份收件箱（`<data_dir>/support/sync-data/fushi-data/__backups__`）。
String _deviceInboxPath(String dataDir) =>
    p.join(ServerPaths(dataDir).interconnectSyncRoot, kDeviceBackupsNamespace);

/// [_deviceInboxPath] 相对数据目录的路径。
String _deviceInboxRelative(String dataDir) =>
    p.relative(_deviceInboxPath(dataDir), from: dataDir);

/// 列出 [dir] 下的全部文件（递归、不跟链接）。遍历途中消失的子目录（serve 在跑时的临时目录、
/// 刚被清理的缓存）跳过；还在却读不了（权限）照样抛，由调用方记失败。
List<File> serverBackupWalkFiles(Directory dir) {
  final List<File> out = <File>[];
  final List<Directory> pending = <Directory>[dir];
  while (pending.isNotEmpty) {
    final Directory d = pending.removeLast();
    final List<FileSystemEntity> children;
    try {
      children = d.listSync(followLinks: false);
    } on FileSystemException {
      if (!d.existsSync()) continue;
      rethrow;
    }
    for (final FileSystemEntity e in children) {
      if (e is File) {
        out.add(e);
      } else if (e is Directory) {
        pending.add(e);
      }
    }
  }
  return out;
}

/// documents 根下即便 `includeDocuments: false` 也随包的状态目录（v182 时它们在 support 根里，
/// 一直随包；搬到与 app 相同的布局后不能因此掉出「只留设置与状态」的备份）：词典、手动添加的
/// .torrent、下载数据根（续传目录与远程任务租约；其中的下载落盘根 [ServerPaths.downloads]
/// 照旧不带）。
List<Directory> _documentsStateDirectories(ServerPaths paths) => <Directory>[
  paths.dictionaryResources,
  paths.area(EngineStorageArea.manualTorrents),
  paths.torrentResume.parent,
];

/// [_dataFiles] 放进后台 isolate：serve 在跑时自动备份也走这里，整棵数据目录的遍历随文件数
/// 增长，不能占着应答请求的 isolate（空间估算与指纹同理，各自已在后台数）。
Future<Map<String, String>> _dataFilesInBackground(
  String dataDir, {
  required bool includeDocuments,
}) => runIsolateWithRoots(
  () => _dataFiles(ServerPaths(dataDir), includeDocuments: includeDocuments),
);

/// 数据目录里要进包的文件：zip 条目名 → 源路径。
Map<String, String> _dataFiles(
  ServerPaths paths, {
  required bool includeDocuments,
}) {
  final Map<String, String> out = <String, String>{};
  final Directory data = Directory(paths.dataDir);
  if (!data.existsSync()) return out;
  // 已配对设备复制来的自动备份（`DeviceBackupInbox`）：那是各设备自己的备份，设备自己按保留
  // 策略修剪、可以取回；每天的整机备份再打一遍会让包随设备数翻倍，还原整机也用不到它们。
  final List<String> deviceInbox = p.split(_deviceInboxRelative(data.path));
  final List<Directory> documentsState = _documentsStateDirectories(paths);
  bool documentsEntryIncluded(String path) =>
      includeDocuments ||
      (!p.isWithin(paths.downloads.path, path) &&
          documentsState.any((Directory d) => p.isWithin(d.path, path)));
  for (final FileSystemEntity top in data.listSync(followLinks: false)) {
    final String name = p.basename(top.path);
    if (_excludedTopLevel.any((String x) => _samePart(x, name))) continue;
    final bool isDocuments = p.equals(top.path, paths.documents.path);
    final List<File> files = top is Directory
        ? serverBackupWalkFiles(top)
        : top is File
        ? <File>[top]
        : const <File>[];
    for (final File f in files) {
      if (isDocuments && !documentsEntryIncluded(f.path)) continue;
      final String rel = p.relative(f.path, from: data.path);
      final List<String> parts = p.split(rel);
      if (parts.length == 2 &&
          parts.first == 'support' &&
          _liveDbFiles.contains(parts.last)) {
        continue;
      }
      if (parts.length > deviceInbox.length &&
          _startsWith(parts, deviceInbox)) {
        continue;
      }
      // 更新前还原点（fushi_core `restore_points.dart`）是本机库的整份副本，最多每库几份：
      // 进包会让备份翻几倍，还原到别处也毫无用处。
      if (parts.length > 2 &&
          parts.first == 'support' &&
          parts[1] == kRestorePointsDirName) {
        continue;
      }
      out['$_dataPrefix${parts.join('/')}'] = f.path;
    }
  }
  return out;
}

/// 在后台 isolate 写 zip（大文件 STORE 流式、CRC 走原生；manifest 原生 deflate）。
/// 参数全是可跨 isolate 的值，别在这里引用外层对象。
Future<void> _writeZip({
  required String outputPath,
  required String manifestJson,
  required Map<String, String> entries,
}) => runIsolateWithRoots(() {
  final ZipFileEncoder encoder = ZipFileEncoder()..create(outputPath);
  try {
    encoder.addArchiveFile(
      nativeDeflatedArchiveFile(_manifestEntry, utf8.encode(manifestJson)),
    );
    for (final MapEntry<String, String> e in entries.entries) {
      final File f = File(e.value);
      // 备份期间被删掉的文件（serve 在跑时的临时产物）直接跳过。
      if (!f.existsSync()) continue;
      addFileStored(encoder, f, e.key);
    }
  } finally {
    encoder.closeSync();
  }
});

/// 读备份包的 manifest（不解包）。
ServerBackupManifest readServerBackupManifest(File backup) {
  final InputFileStream input = InputFileStream(backup.path);
  try {
    final Archive archive = ZipDecoder().decodeBuffer(input);
    final ArchiveFile? entry = archive.findFile(_manifestEntry);
    if (entry == null) {
      throw ServerBackupException(
        tr('包里没有 manifest.json', 'The archive has no manifest.json'),
      );
    }
    return ServerBackupManifest.parse(utf8.decode(entry.content as List<int>));
  } on FormatException {
    throw ServerBackupException(tr('不是有效的 zip', 'Not a valid zip'));
  } finally {
    input.closeSync();
  }
}

/// 还原结果。
class ServerRestoreResult {
  const ServerRestoreResult({
    required this.manifest,
    required this.previousData,
    required this.previousConfig,
    this.keptDocuments = false,
    this.keptDeviceBackups = false,
  });

  final ServerBackupManifest manifest;

  /// 还原前的数据目录内容挪到了这里（没有旧数据时为 null）。
  final Directory? previousData;

  /// 包里没有 `documents/`，现有的 `documents/` 原地留着（没挪进 [previousData]）。
  final bool keptDocuments;

  /// 已配对设备复制来的备份（设备备份收件箱）随新数据留在数据目录里。
  final bool keptDeviceBackups;

  /// 还原前的配置文件副本（没还原配置时为 null）。
  final File? previousConfig;
}

/// 把 [backup] 还原到 [dataDir]（调用方已持有数据目录锁，且库没打开）。
///
/// [configFile] 非 null 且包里带配置时，配置也还原：旧配置先存成
/// `<config>.pre-restore-<时间>`，新配置的 `data_dir` 改成本机这份（包里那份是
/// 备份机器上的绝对路径）。
///
/// [sourceDataDir]：备份那台机器上的绝对 `data_dir`，只给 manifest 没记它的旧包（格式 < 3）用，
/// 且只在包内配置认不出它（缺配置 / `data_dir` 是相对路径）时必填；格式 3 起以 manifest 为准、
/// 忽略它。见 [_resolveSourceDataDir]。
///
/// [backupBlobHostContext] 仅测试：迁移格式 2 的包内库用的开库上下文（参数是源 `data_dir`），
/// 缺省 [serverBackupBlobHostContext]。第 3 批各段落齐前生产上下文拒绝升级真实旧库，测试借
/// 它走通迁移成功的分支。
Future<ServerRestoreResult> restoreServerBackup({
  required File backup,
  required String dataDir,
  required File? configFile,
  String? sourceDataDir,
  DateTime? now,
  DatabaseHostContext Function(String sourceDataDir)? backupBlobHostContext,
}) async {
  final ServerBackupManifest manifest = readServerBackupManifest(backup);
  if (manifest.formatVersion > kServerBackupFormatVersion) {
    throw ServerBackupException(
      tr(
        '备份包格式 v${manifest.formatVersion} 比本版本新，先升级 fushi_server',
        'Backup format v${manifest.formatVersion} is newer than this version; upgrade fushi_server first',
      ),
    );
  }
  final int schema = currentServerSchemaVersion();
  if (manifest.schemaVersion > schema) {
    throw ServerBackupException(
      tr(
        '备份里的数据库 schema v${manifest.schemaVersion} 比本版本（v$schema）新，'
            '先升级 fushi_server 再还原',
        'The database schema v${manifest.schemaVersion} in the backup is newer than this version (v$schema); '
            'upgrade fushi_server before restoring',
      ),
    );
  }
  final String stamp = _stamp(now ?? DateTime.now());
  final Directory data = Directory(dataDir);
  final Directory staging = Directory('$dataDir.restore-$stamp');
  final Directory previous = Directory('$dataDir.pre-restore-$stamp');
  if (staging.existsSync() || previous.existsSync()) {
    throw ServerBackupException(
      tr(
        '目标已存在：${staging.path} / ${previous.path}',
        'Target already exists: ${staging.path} / ${previous.path}',
      ),
    );
  }
  try {
    // 暂存目录先建好并收紧：解出来的凭据文件在恢复权限前不对其他用户可见。
    await staging.create(recursive: true);
    await restrictServerBackupPath(staging.path, '700');
    final _ExtractedBackup extracted = await _extractInIsolate(
      backup.path,
      staging.path,
    );
    await _restoreOwnerOnlyModes(extracted.ownerOnlyModes);
    // 配置在动数据目录之前解析：包里配置坏了要在「什么都没改」时就拒绝，
    // 不能换完数据才发现配置写不回去。
    final String? configText = extracted.config;
    ServerConfig? restored;
    if (configFile != null && configText != null) {
      try {
        restored = ServerConfig.parse(
          configText,
          configDir: configFile.parent.path,
        ).copyWith(dataDir: dataDir);
      } on FormatException catch (e) {
        throw ServerBackupException(
          tr(
            '包里的配置文件无效：${e.message}',
            'Invalid config file in the archive: ${e.message}',
          ),
        );
      }
    }
    // 包内库与 resume 在换进数据目录之前处理好（失败时什么都没动）：格式 2 的库按源 `data_dir`
    // 的 v182 布局迁到当前 schema；落在源 `data_dir` 里的来源根与 resume 的 save_path 换到本机。
    final String source = _resolveSourceDataDir(
      manifest: manifest,
      configText: configText,
      given: sourceDataDir,
    );
    await _prepareStagedDatabase(
      stagedSupport: ServerPaths(staging.path).support.path,
      manifest: manifest,
      sourceDataDir: source,
      dataDir: dataDir,
      hostContext: (backupBlobHostContext ?? serverBackupBlobHostContext)(
        source,
      ),
    );
    if (!_samePath(source, dataDir)) {
      await _rebaseStagedFastResume(
        staging: staging.path,
        from: source,
        to: dataDir,
      );
    }
    // 包里不带文档库（自动 / 更新前备份默认不带）：现有的书 / 封面 / 有声书 / 下载原地留着，
    // 不然还原一份「设置 + 数据」的备份会把整个文档库挪进 pre-restore 目录。这种包的 documents/
    // 里只有随包的状态目录（[_documentsStateDirectories]：词典、手动 .torrent、续传与租约），
    // 只把它们逐项换掉；包里别的 documents/ 内容（手造的包）不认，以 manifest 为准。
    final bool keepDocuments = !manifest.includesDocuments;
    final ServerPaths paths = ServerPaths(dataDir);
    final String documentsName = p.basename(paths.documents.path);
    final List<_StateUnit> documentsStateUnits = keepDocuments
        ? _documentsStateUnits(paths, staging)
        : const <_StateUnit>[];
    // 设备备份收件箱不在包里（各设备自己修剪、可以取回），也不是这台服务端「旧数据」的一部分：先搬进
    // 暂存数据的同一相对位置，随新数据一起换进来。老包（收件箱还进包的那几版）里带的那份比现场旧，丢掉。
    final String liveInbox = _deviceInboxPath(dataDir);
    final String stagedInbox = _deviceInboxPath(staging.path);
    bool inboxCarried = false;
    // 顶层项和 documents 下的状态项共用同一份搬移记录。只记改名成功的实体，
    // 回滚按记录原路搬回，不再根据包内相对路径推导现场路径。
    final List<({String original, FileSystemEntity saved})> moved =
        <({String original, FileSystemEntity saved})>[];
    final List<FileSystemEntity> placed = <FileSystemEntity>[];

    Future<void> savePrevious(FileSystemEntity entry) async {
      final String relative = p.relative(entry.path, from: dataDir);
      final String target = p.join(previous.path, relative);
      await Directory(p.dirname(target)).create(recursive: true);
      final FileSystemEntity saved = await entry.rename(target);
      moved.add((original: entry.path, saved: saved));
    }

    await data.create(recursive: true);
    try {
      if (Directory(liveInbox).existsSync()) {
        if (FileSystemEntity.typeSync(stagedInbox) !=
            FileSystemEntityType.notFound) {
          await _entity(stagedInbox).delete(recursive: true);
        }
        await _relocate(liveInbox, stagedInbox);
        inboxCarried = true;
      }
      for (final FileSystemEntity e in data.listSync(followLinks: false)) {
        final String name = p.basename(e.path);
        // 锁文件与备份目录留在原处：备份目录不在包里，挪走它 = 还原之后这台服务端的备份全看不见了
        // （还原的那份包往往就在里面）。
        if (_samePart(name, kServerLockFileName) ||
            _samePart(name, kServerLockHolderName) ||
            _samePart(name, kServerBackupDirName) ||
            (keepDocuments && _samePart(name, documentsName))) {
          continue;
        }
        await savePrevious(e);
      }
      for (final _StateUnit unit in documentsStateUnits) {
        if (FileSystemEntity.typeSync(unit.live, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await savePrevious(_entity(unit.live));
        }
        if (FileSystemEntity.typeSync(unit.staged, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await Directory(p.dirname(unit.live)).create(recursive: true);
          placed.add(await _entity(unit.staged).rename(unit.live));
        }
      }
      for (final FileSystemEntity e in staging.listSync(followLinks: false)) {
        final String name = p.basename(e.path);
        // 不带文档库的包：documents/ 里该换的状态项上面已逐项换过，剩下的留在暂存里随它删掉。
        if (keepDocuments && _samePart(name, documentsName)) continue;
        placed.add(await e.rename(p.join(dataDir, name)));
      }
    } catch (e) {
      // 收件箱已随新数据换进来：先收回暂存，删换进来的新数据时别把它一起删了。
      if (inboxCarried &&
          !Directory(stagedInbox).existsSync() &&
          Directory(liveInbox).existsSync()) {
        await _relocate(liveInbox, stagedInbox);
      }
      for (final FileSystemEntity entry in placed.reversed) {
        await entry.delete(recursive: true);
      }
      for (final (:original, :saved) in moved.reversed) {
        await saved.rename(original);
      }
      if (inboxCarried && Directory(stagedInbox).existsSync()) {
        await _relocate(stagedInbox, liveInbox);
      }
      // 逐项换的状态目录挪回去后，previous 里可能只剩它们的空上级目录。
      if (previous.existsSync() &&
          !listTreeSync(
            previous.path,
          ).any((FileSystemEntity e) => e is! Directory)) {
        await previous.delete(recursive: true);
      }
      throw ServerBackupException(
        tr('还原失败，已恢复原数据：$e', 'Restore failed, original data recovered: $e'),
      );
    }
    File? previousConfig;
    if (configFile != null && restored != null) {
      if (configFile.existsSync()) {
        previousConfig = await configFile.copy(
          '${configFile.path}.pre-restore-$stamp',
        );
      }
      await restored.save(configFile);
    }
    return ServerRestoreResult(
      manifest: manifest,
      previousData: moved.isEmpty ? null : previous,
      previousConfig: previousConfig,
      keptDocuments: keepDocuments && paths.documents.existsSync(),
      keptDeviceBackups: inboxCarried,
    );
  } finally {
    // 回滚中途又失败、收件箱还压在暂存目录里：暂存目录留着不删（里面是各设备的备份），让用户自己搬回去。
    if (staging.existsSync() &&
        !Directory(_deviceInboxPath(staging.path)).existsSync()) {
      await staging.delete(recursive: true);
    }
  }
}

typedef _StateUnit = ({String live, String staged});

/// 不带文档库的包还原时，documents/ 下要逐项换掉的状态项。现场路径从登记表取，
/// 暂存目录按相同的相对布局取对应项：
/// [_documentsStateDirectories] 的每个目录整块换；含下载落盘根 [ServerPaths.downloads] 的那个
/// （下载数据根）拆开，只换它（现场或包里）的其他子项，落盘根那一支原地不动——包里本来就没有它。
List<_StateUnit> _documentsStateUnits(ServerPaths paths, Directory staging) {
  final String downloads = paths.downloads.path;
  final List<_StateUnit> units = <_StateUnit>[];
  Set<String> children(String dir) {
    final Directory d = Directory(dir);
    if (!d.existsSync()) return const <String>{};
    return <String>{
      for (final FileSystemEntity e in d.listSync(followLinks: false))
        p.basename(e.path),
    };
  }

  void add(String live, String staged) {
    if (p.equals(live, downloads)) return;
    if (!p.isWithin(live, downloads)) {
      units.add((live: live, staged: staged));
      return;
    }
    for (final String name in <String>{
      ...children(live),
      ...children(staged),
    }) {
      add(p.join(live, name), p.join(staged, name));
    }
  }

  for (final Directory d in _documentsStateDirectories(paths)) {
    final String relative = p.relative(d.path, from: paths.dataDir);
    add(d.path, p.join(staging.path, relative));
  }
  return units;
}

/// 把目录 [from] 挪到 [to]（同一卷上的改名），先建好 [to] 的上级目录。
Future<void> _relocate(String from, String to) async {
  await Directory(p.dirname(to)).create(recursive: true);
  await Directory(from).rename(to);
}

/// 备份那台机器上的绝对 `data_dir`：格式 3 起取 manifest 记的；更早的包取包内配置里的**绝对**
/// `data_dir`，认不出（缺配置、配置坏了、`data_dir` 缺省或是相对路径）时取调用方给的 [given]，
/// 都没有就拒绝还原。
///
/// 相对 `data_dir` 相对的是备份那台机器上配置文件所在的目录，本机无从得知；按本机配置目录去解析
/// 会在另一台机器上被误判成「原地还原」，包里的绝对路径一条都换不过来，所以不猜。
String _resolveSourceDataDir({
  required ServerBackupManifest manifest,
  required String? configText,
  required String? given,
}) {
  final String? recorded = manifest.sourceDataDir;
  if (recorded != null) return recorded;
  final String? fromConfig = _absoluteConfigDataDir(configText);
  if (fromConfig != null) return fromConfig;
  if (given != null && _isAbsoluteDataDir(given)) return given;
  throw ServerBackupException(
    tr(
      '格式 v${manifest.formatVersion} 的备份包没有记下源 data_dir（包里没有配置，或配置里的 '
          'data_dir 是相对路径），认不出包里的绝对路径该从哪里换过来。用 --source-data-dir '
          '<备份那台机器上 data_dir 的绝对路径> 指定（原地还原就填本机的 data_dir）。',
      'This format v${manifest.formatVersion} backup does not record its source data_dir '
          '(the archive has no config, or its data_dir is relative), so the absolute paths '
          'inside cannot be mapped. Pass --source-data-dir <absolute data_dir on the machine '
          'that made the backup> (for an in-place restore, the local data_dir).',
    ),
  );
}

/// 包内配置里写的 `data_dir`，是绝对路径时返回规范化后的它；没有配置、配置坏了、缺省或相对路径
/// 返回 null。
String? _absoluteConfigDataDir(String? configText) {
  if (configText == null) return null;
  final Object? doc;
  try {
    doc = loadYaml(configText);
  } on FormatException {
    return null;
  }
  if (doc is! Map) return null;
  final Object? raw = doc['data_dir'];
  if (raw is! String || !_isAbsoluteDataDir(raw)) return null;
  return dataDirPathContext(raw).normalize(raw);
}

/// 打开解在 [stagedSupport] 的包内库：格式早于 [kServerBackupStoredPathFormatVersion] 的由 v183
/// 按 [hostContext]（源 `data_dir` 的 v182 布局）迁到当前 schema；再把落在 [sourceDataDir] 里的
/// 本地来源根换到 [dataDir]（[_rebaseSourceRoots]）。
Future<void> _prepareStagedDatabase({
  required String stagedSupport,
  required ServerBackupManifest manifest,
  required String sourceDataDir,
  required String dataDir,
  required DatabaseHostContext hostContext,
}) async {
  final bool needsMigration =
      manifest.formatVersion < kServerBackupStoredPathFormatVersion;
  if (!needsMigration && _samePath(sourceDataDir, dataDir)) return;
  // 还原只在离线时做（拿着数据目录锁），暂存库不归存储只读门（`fushi_storage_write_access` 账本登记）。
  final FushiDatabase db = FushiDatabase.open(
    stagedSupport,
    access: const StorageWriteAccess.exempt('服务端离线还原的暂存库'),
    hostContext: hostContext,
  );
  try {
    // 第一条语句触发开库迁移（格式 2 的库在这里升到当前 schema）。
    await db.customStatement('PRAGMA user_version');
    if (!_samePath(sourceDataDir, dataDir)) {
      await _rebaseSourceRoots(db, from: sourceDataDir, to: dataDir);
    }
  } finally {
    await db.close();
  }
}

bool _samePath(String a, String b) =>
    dataDirPathContext(a).normalize(a) == dataDirPathContext(b).normalize(b);

/// [path]（源机器上的绝对路径）落在源 `data_dir` [from] 里时，按相对位置换到本机 [to] 下；否则原样
/// 返回。[from] 可能来自另一种系统，按它自己的路径形态比较、拆分。
String _rebaseIntoDataDir(
  String path, {
  required String from,
  required String to,
}) {
  final p.Context source = dataDirPathContext(from);
  if (!source.isWithin(from, path) && !source.equals(from, path)) return path;
  final String relative = source.relative(path, from: from);
  return p.normalize(p.joinAll(<String>[to, ...source.split(relative)]));
}

/// 本地来源根（`media_sources.root_path`，根的定义、存绝对路径）落在 [from] 里的，按相对位置换到
/// [to] 下。来源里的文件存相对来源根的逻辑路径，不用动。
Future<void> _rebaseSourceRoots(
  FushiDatabase db, {
  required String from,
  required String to,
}) async {
  for (final MediaSourceRow row in await db.getAllMediaSources()) {
    if (row.transport != 'local' || row.rootPath.isEmpty) continue;
    final String rebased = _rebaseIntoDataDir(row.rootPath, from: from, to: to);
    if (rebased == row.rootPath) continue;
    await db.relocateMediaSourceRoot(row.id, rebased);
  }
}

/// 暂存目录 [staging] 里内置引擎 resume 文件的 `save_path` 落在源 `data_dir` [from] 里的，换到本机
/// [to] 下（与 app 数据根迁移同一个 [rebaseFastResumeDirectory]）。两种布局的 resume 目录都看：
/// 格式 3 在 `<documents>/anime_downloads/resume`；格式 2 还在 v182 的 `<support>/torrent/resume`，
/// 换到本机 `data_dir` 后由下次启动的 `d2/layout_server` 连目录带 save_path 搬到新布局。失败时
/// 暂存目录整个删掉，不用回滚。
Future<void> _rebaseStagedFastResume({
  required String staging,
  required String from,
  required String to,
}) async {
  final ServerPaths staged = ServerPaths(staging);
  for (final String dir in <String>[
    staged.torrentResume.path,
    p.join(
      staged.area(ServerV182Area.torrent).path,
      kEmbeddedTorrentFastResumeDirName,
    ),
  ]) {
    await rebaseFastResumeDirectory(
      dir,
      (String savePath) => _rebaseIntoDataDir(savePath, from: from, to: to),
    );
  }
}

FileSystemEntity _entity(String path) =>
    FileSystemEntity.isDirectorySync(path) ? Directory(path) : File(path);

/// 解包结果：包里的配置文本（没有为 null）+ 备份时只给属主读写的文件（解出路径 →
/// 权限位）。
class _ExtractedBackup {
  const _ExtractedBackup(this.config, this.ownerOnlyModes);

  final String? config;
  final Map<String, int> ownerOnlyModes;
}

/// 后台 isolate 解包。只传字符串：闭包别捕获调用方的局部变量（同 app 的 BUG-1929）。
Future<_ExtractedBackup> _extractInIsolate(
  String backupPath,
  String stagingPath,
) => runIsolateWithRoots(() => _extractBackup(backupPath, stagingPath));

/// 把包里 `data/` 下的条目解到 [stagingPath]。越界条目（zip-slip）直接判坏包。
///
/// 条目带着备份时的 unix 权限位（[addFileStored] 写进 zip）。解出的文件一律按 umask
/// 落盘，所以把「组 / 其他用户无任何权限」的那批（TLS 私钥、配对令牌、排行榜账户、
/// 媒体服务器凭据……都按 0600 落盘）记下来，由调用方恢复——否则还原一次凭据就变成
/// 其他用户可读。
_ExtractedBackup _extractBackup(String backupPath, String stagingPath) {
  Directory(stagingPath).createSync(recursive: true);
  final InputFileStream input = InputFileStream(backupPath);
  try {
    final Archive archive = ZipDecoder().decodeBuffer(input);
    String? config;
    bool sawDb = false;
    final Map<String, int> ownerOnly = <String, int>{};
    for (final ArchiveFile f in archive.files) {
      if (f.name == _configEntry) {
        config = utf8.decode(f.content as List<int>);
        continue;
      }
      if (!f.isFile || f.isSymbolicLink || !f.name.startsWith(_dataPrefix)) {
        continue;
      }
      final String rel = f.name.substring(_dataPrefix.length);
      final String? target = zipEntryOutputPath(stagingPath, rel);
      if (target == null) {
        throw ServerBackupException(
          tr(
            '包里有越界路径：${f.name}',
            'The archive contains an out-of-bounds path: ${f.name}',
          ),
        );
      }
      final bool isDb = rel == 'support/$fushiDatabaseFileName';
      Directory(p.dirname(target)).createSync(recursive: true);
      extractZipEntryToFile(f, target);
      if (isDb) {
        _checkSqliteHeader(target);
        sawDb = true;
      }
      final int perm = f.mode & 0x1FF;
      if (perm != 0 && (perm & 0x3F) == 0) ownerOnly[target] = perm;
    }
    if (!sawDb) {
      throw ServerBackupException(tr('包里没有数据库', 'The archive has no database'));
    }
    return _ExtractedBackup(config, ownerOnly);
  } finally {
    input.closeSync();
  }
}

/// SQLite 3 数据库文件头（16 字节，含结尾的 NUL）。
const String _sqliteHeader = 'SQLite format 3\u0000';

/// 包里的数据库不是 SQLite 文件就判坏包：换进数据目录之前拒绝，而不是换完才在
/// 下次启动时打不开库。
void _checkSqliteHeader(String path) {
  final RandomAccessFile raf = File(path).openSync();
  try {
    final List<int> head = raf.readSync(_sqliteHeader.length);
    if (String.fromCharCodes(head) != _sqliteHeader) {
      throw ServerBackupException(
        tr(
          '包里的数据库不是有效的 SQLite 文件',
          'The database in the archive is not a valid SQLite file',
        ),
      );
    }
  } finally {
    raf.closeSync();
  }
}

/// POSIX 上把 [path] 设成 [mode]（八进制串，如 `600` / `700`）。备份包与暂存目录装着
/// 全部凭据，chmod 失败就报错，不留一份其他用户可读的副本（与 `sync_commands.dart`
/// 落 token 同一条纪律）。Windows 没有 chmod，靠用户目录 ACL。
Future<void> restrictServerBackupPath(String path, String mode) async {
  if (Platform.isWindows) return;
  final ProcessResult r = await Process.run('chmod', <String>[mode, path]);
  if (r.exitCode != 0) {
    throw ServerBackupException(
      tr(
        'chmod $mode 失败（${r.stderr}）：$path',
        'chmod $mode failed (${r.stderr}): $path',
      ),
    );
  }
}

/// 按 [modes]（路径 → 权限位）恢复属主专用文件的权限，同一权限位合成一次 chmod。
Future<void> _restoreOwnerOnlyModes(Map<String, int> modes) async {
  if (Platform.isWindows || modes.isEmpty) return;
  final Map<int, List<String>> byMode = <int, List<String>>{};
  for (final MapEntry<String, int> e in modes.entries) {
    (byMode[e.value] ??= <String>[]).add(e.key);
  }
  for (final MapEntry<int, List<String>> e in byMode.entries) {
    final String mode = e.key.toRadixString(8);
    final ProcessResult r = await Process.run('chmod', <String>[
      mode,
      ...e.value,
    ]);
    if (r.exitCode != 0) {
      throw ServerBackupException(
        tr('chmod $mode 失败（${r.stderr}）', 'chmod $mode failed (${r.stderr})'),
      );
    }
  }
}

/// 数据目录 [dataDir] 最近一次被整机还原替换的时刻：旁边还留着的
/// `<data_dir>.pre-restore-<时间>` 里最新的一份；没有、或早于 [within] 时为 null。
/// 不带文档库的包还原后，原来的有声书 / 封面留在原处而新库不认识它们，受管文件回收器据此先留着。
Future<DateTime?> serverLibraryReplacedAt(
  String dataDir, {
  Duration within = const Duration(days: 30),
  DateTime? now,
}) async {
  final Directory parent = Directory(p.dirname(p.absolute(dataDir)));
  if (!await parent.exists()) return null;
  final RegExp name = RegExp(
    '^${RegExp.escape(p.basename(dataDir))}'
    r'\.pre-restore-(\d{4})(\d\d)(\d\d)-(\d\d)(\d\d)(\d\d)$',
  );
  DateTime? newest;
  await for (final FileSystemEntity e in parent.list(followLinks: false)) {
    if (e is! Directory) continue;
    final RegExpMatch? m = name.firstMatch(p.basename(e.path));
    if (m == null) continue;
    int part(int i) => int.parse(m[i]!);
    final DateTime at = DateTime(
      part(1),
      part(2),
      part(3),
      part(4),
      part(5),
      part(6),
    );
    if (newest == null || at.isAfter(newest)) newest = at;
  }
  if (newest == null) return null;
  return newest.isBefore((now ?? DateTime.now()).subtract(within))
      ? null
      : newest;
}

String _stamp(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}-'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}';
}
