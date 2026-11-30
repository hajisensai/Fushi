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
/// 不进包：`tmp/`、`logs/`、`backups/`（备份自己）、数据目录锁文件、主库与新代复习库的
/// `-wal` / `-shm` / `-journal`（快照已含）、旧复习库的 `-shm` / `-journal`、换代迁移的过程文件（临时库、补完副本）。
/// 复习库正在换代迁移时 admin API 不开始备份（`ServerSrs.holdForBackup`，G10-4）。
///
/// **格式第 2 版**（G11-4）：复习库换成新代 `srs4.db`。旧版本（只认 v1）见到 v2 在动任何东西之前拒绝、提示升级；
/// 这一版照样还原 v1 的包（包里只有协议 3 的 `srs.db`，下次启动按迁移处理）。`documents/`（书 / 封面 / 有声书 / 下载）
/// 体积大，可用 `includeDocuments: false` 跳过——只剩设置与状态，还原后库里的条目会
/// 指向缺失的文件，需要重新扫描 / 下载。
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
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsCore;
import 'package:path/path.dart' as p;
import 'package:fushi_server/src/server_language.dart';

/// manifest 里的格式标记。
const String kServerBackupFormat = 'fushi_server_backup';

/// 当前包格式版本（读侧只认 ≤ 它的）。
const int kServerBackupFormatVersion = 2;

const String _manifestEntry = 'manifest.json';
const String _configEntry = 'config/fushi_server.yaml';
const String _dataPrefix = 'data/';

/// 数据目录里不进备份的顶层项。
const Set<String> _excludedTopLevel = <String>{
  'tmp',
  'logs',
  kServerBackupDirName,
  kServerLockFileName,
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
    Isolate.run<void>(() async {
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
  });

  final int formatVersion;
  final DateTime createdAt;
  final int schemaVersion;
  final bool includesDocuments;
  final bool hasConfig;

  Map<String, Object?> toJson() => <String, Object?>{
    'format': kServerBackupFormat,
    'formatVersion': formatVersion,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'schemaVersion': schemaVersion,
    'includesDocuments': includesDocuments,
    'hasConfig': hasConfig,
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
    if (version is! int || schema is! int || created == null) {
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
    );
  }
}

/// 本构建的数据库 schema 版本。
int currentServerSchemaVersion() {
  final FushiDatabase probe = FushiDatabase.forTesting(NativeDatabase.memory());
  final int v = probe.schemaVersion;
  // 没跑过查询的库不会真打开连接；close 只是放掉执行器。
  probe.close();
  return v;
}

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
  final Directory data = Directory(dataDir);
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
      for (final MapEntry<String, String> e in _dataFiles(
        data,
        includeDocuments: includeDocuments,
      ).entries)
        e.key: e.value,
    };
    final bool hasConfig = configFile != null && configFile.existsSync();
    if (hasConfig) entries[_configEntry] = configFile.path;
    final ServerBackupManifest manifest = ServerBackupManifest(
      formatVersion: kServerBackupFormatVersion,
      createdAt: now ?? DateTime.now(),
      schemaVersion: db.schemaVersion,
      includesDocuments: includeDocuments,
      hasConfig: hasConfig,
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
  ..._dataFiles(Directory(dataDir), includeDocuments: includeDocuments).values,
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
  final ({int databases, int total}) size = await Isolate.run(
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

/// 设备备份收件箱（`<data_dir>/interconnect/sync-data/fushi-data/__backups__`）。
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

/// 数据目录里要进包的文件：zip 条目名 → 源路径。
Map<String, String> _dataFiles(
  Directory data, {
  required bool includeDocuments,
}) {
  final Map<String, String> out = <String, String>{};
  if (!data.existsSync()) return out;
  // 已配对设备复制来的自动备份（`DeviceBackupInbox`）：那是各设备自己的备份，设备自己按保留
  // 策略修剪、可以取回；每天的整机备份再打一遍会让包随设备数翻倍，还原整机也用不到它们。
  final List<String> deviceInbox = p.split(_deviceInboxRelative(data.path));
  for (final FileSystemEntity top in data.listSync(followLinks: false)) {
    final String name = p.basename(top.path);
    if (_excludedTopLevel.any((String x) => _samePart(x, name))) continue;
    if (!includeDocuments && _samePart(name, 'documents')) continue;
    final List<File> files = top is Directory
        ? serverBackupWalkFiles(top)
        : top is File
        ? <File>[top]
        : const <File>[];
    for (final File f in files) {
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
}) => Isolate.run(() {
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
Future<ServerRestoreResult> restoreServerBackup({
  required File backup,
  required String dataDir,
  required File? configFile,
  DateTime? now,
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
    // 包里没有 documents/（自动 / 更新前备份默认不带）：现有的书 / 封面 / 有声书 / 下载原地留着，
    // 不然还原一份「设置 + 数据」的备份会把整个文档库挪进 pre-restore 目录。包里说不带却带了
    // （手造的包）就按包来，免得两份 documents/ 撞在一起。
    final bool keepDocuments =
        !manifest.includesDocuments &&
        !Directory(p.join(staging.path, 'documents')).existsSync();
    // 设备备份收件箱不在包里（各设备自己修剪、可以取回），也不是这台服务端「旧数据」的一部分：先搬进
    // 暂存数据的同一相对位置，随新数据一起换进来。老包（收件箱还进包的那几版）里带的那份比现场旧，丢掉。
    final String inboxRel = _deviceInboxRelative(dataDir);
    final String liveInbox = _deviceInboxPath(dataDir);
    final String stagedInbox = p.join(staging.path, inboxRel);
    bool inboxCarried = false;
    final List<String> moved = <String>[];
    final List<String> placed = <String>[];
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
            _samePart(name, kServerBackupDirName) ||
            (keepDocuments && _samePart(name, 'documents'))) {
          continue;
        }
        await previous.create(recursive: true);
        await e.rename(p.join(previous.path, name));
        moved.add(name);
      }
      for (final FileSystemEntity e in staging.listSync(followLinks: false)) {
        await e.rename(p.join(dataDir, p.basename(e.path)));
        placed.add(p.basename(e.path));
      }
    } catch (e) {
      // 收件箱已随新数据换进来：先收回暂存，删换进来的新数据时别把它一起删了。
      if (inboxCarried &&
          !Directory(stagedInbox).existsSync() &&
          Directory(liveInbox).existsSync()) {
        await _relocate(liveInbox, stagedInbox);
      }
      for (final String name in placed.reversed) {
        await _entity(p.join(dataDir, name)).delete(recursive: true);
      }
      for (final String name in moved.reversed) {
        await _entity(
          p.join(previous.path, name),
        ).rename(p.join(dataDir, name));
      }
      if (inboxCarried && Directory(stagedInbox).existsSync()) {
        await _relocate(stagedInbox, liveInbox);
      }
      if (previous.existsSync() && previous.listSync().isEmpty) {
        await previous.delete();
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
      keptDocuments:
          keepDocuments && ServerPaths(dataDir).documents.existsSync(),
      keptDeviceBackups: inboxCarried,
    );
  } finally {
    // 回滚中途又失败、收件箱还压在暂存目录里：暂存目录留着不删（里面是各设备的备份），让用户自己搬回去。
    if (staging.existsSync() &&
        !Directory(
          p.join(staging.path, _deviceInboxRelative(dataDir)),
        ).existsSync()) {
      await staging.delete(recursive: true);
    }
  }
}

/// 把目录 [from] 挪到 [to]（同一卷上的改名），先建好 [to] 的上级目录。
Future<void> _relocate(String from, String to) async {
  await Directory(p.dirname(to)).create(recursive: true);
  await Directory(from).rename(to);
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
) => Isolate.run(() => _extractBackup(backupPath, stagingPath));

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

String _stamp(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}-'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}';
}
