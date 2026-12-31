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
/// 不进包：`tmp/`、`cache/`、`logs/`、`backups/`（备份自己）、历次还原换下来的 `pre-restore/`、数据目录锁文件、主库与新代复习库的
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
/// 记下备份那台机器解析后的绝对 `data_dir`（`sourceDataDir`）。读 v2：换到另一个 `data_dir` 时，
/// 解包后先把包内库按**源 `data_dir`** 上的 v182 布局升到当前 schema
/// （[serverBackupBlobHostContext]）；旧布局的目录在下次启动由宿主步骤 `d2/layout_server` 搬。
/// 原地还原（源 `data_dir` 就是本机这份）不管哪一版都不开包内库，schema 原样留着，下次启动照常
/// 升级——所以还原完不启动、直接装回旧版也打得开。v2 的 manifest 没记源 `data_dir`：取包内配置里的
/// **绝对** `data_dir`；配置缺失或 `data_dir` 是相对路径（相对的是备份那台机器上配置文件所在的
/// 目录，本机无从得知）时拒绝还原，由管理员用 `sourceDataDir`（CLI `--source-data-dir`）给出，
/// 不按本机路径去猜（[_resolveSourceDataDir]）。
///
/// 源 `data_dir` 与本机不同时，两版都还要改两类存绝对路径的东西：落在源 `data_dir` 里的本地来源根
/// （`media_sources.root_path`，服务端自己的下载来源就是；根的**定义**、存绝对路径，
/// [_rebaseSourceRoots]），以及内置引擎 resume 文件里的 `save_path`（libtorrent 原样读回的
/// 绝对路径，BUG-3541，[_rebaseStagedFastResume]）。
///
/// 还原只在离线时做（拿数据目录锁，serve 在跑就拒绝）：新数据先解到 `<data_dir>/restore-staging/`，
/// 再把现有数据目录的内容整体挪到 `<data_dir>/pre-restore/<时间>/`，最后把暂存内容挪进来；任何一步
/// 失败都挪回去，中途被杀的由下次启动 / 下次还原挪回去（`server_restore_swap.dart`）。两个目录都在
/// `data_dir` 里面：它本身是挂载点、或上级目录不可写时也还原得了；它们都不进备份、还原时不搬。
/// （更早的版本建在旁边：`<data_dir>.pre-restore-<时间>/`，留着的由用户自己删。）
/// 旧数据不删，确认无误后由用户自己删。不在包里、却不属于「旧数据」的几样
/// 留在现场：`backups/` 与锁文件留在原处（还原之后自动 / 手动 / 更新前备份照样都在）；包不含 `documents/`
/// （自动 / 更新前备份默认如此）时现有 `documents/` 原地不动（书 / 封面 / 有声书 / 下载不跟着挪走）；已配对设备
/// 复制来的备份（设备备份收件箱，`interconnect/…/__backups__/`）与能重新下载的模型在换之前先搬进暂存数据的
/// 同一相对位置，随新数据一起换进来（失败就搬回原处）。
///
/// **链接**：受管区域（`documents/`、`support/` 与其中登记过的目录）是目录链接时，备份跟进去打包；
/// 还原总是落成数据目录里的真实目录，原来的链接随旧数据挪走，它指向的东西不动
/// （[ServerRestoreResult.replacedLinks]）。备份时没跟进去的链接（盘没挂上……，
/// [ServerBackupManifest.skippedLinks]）包里没有内容，还原时现场那份原样留着。
///
/// **动手之前先查**：整包解开放不放得下（[_restoreSpaceNeeds]）、要挪动的目录里有没有挂载点（挪不动，
/// [_mountPointToMove]）。有一条不过就拒绝，数据目录保持原样。
///
/// **模型**：下载器写下来的模型不进任何一种备份（`redownloadable_models.dart`），manifest 记下是哪些；
/// 用户自己放的模型照常进包。登记成缓存的区域同样不进。`asr_jobs/`、`host_jobs/` 这类算出来的产物仍然
/// 进包：重算要几个小时，有的连输入都只有这一份。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart';
import 'package:fushi_engine/storage/storage_usage.dart'
    show formatStorageBytes;
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_server/src/backup/redownloadable_models.dart';
import 'package:fushi_server/src/backup/server_restore_swap.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/config/server_config_file.dart';
import 'package:fushi_server/src/server_database_host_context.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsCore;
import 'package:path/path.dart' as p;
import 'package:fushi_cli/cli_output.dart';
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

/// 卷根目录里归操作系统的顶层项：`data_dir` 或受管区域是一块盘的根时会出现，普通用户读不了也挪不动，
/// 与数据无关。
const Set<String> _volumeRootEntries = <String>{
  'lost+found',
  '.Trashes',
  '.fseventsd',
  '.Spotlight-V100',
  'System Volume Information',
  r'$RECYCLE.BIN',
};

/// 数据目录里不进备份的顶层项。
const Set<String> _excludedTopLevel = <String>{
  ..._volumeRootEntries,
  'tmp',
  'cache',
  'logs',
  kServerBackupDirName,
  kServerLockFileName,
  kServerLockHolderName,
  kServerRestoreStagingDirName,
  kServerPreRestoreDirName,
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
    this.omittedModels = const <String>[],
    this.skippedLinks = const <String>[],
  });

  final int formatVersion;
  final DateTime createdAt;
  final int schemaVersion;
  final bool includesDocuments;
  final bool hasConfig;

  /// 备份那台机器解析后的绝对 `data_dir`（格式 3 起必有；更早的包为 null）。
  final String? sourceDataDir;

  /// 备份时在、但没进包的模型（能重新下载，[RedownloadableModels]），相对数据目录、`/` 分隔。
  /// 更早的包里模型是进包的，没有这一项。
  final List<String> omittedModels;

  /// 没跟进去的链接（指向的东西不在了、指回自己、或不在受管区域里），格式同上：它们指向的内容不在包里。
  final List<String> skippedLinks;

  Map<String, Object?> toJson() => <String, Object?>{
    'format': kServerBackupFormat,
    'formatVersion': formatVersion,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'schemaVersion': schemaVersion,
    'includesDocuments': includesDocuments,
    'hasConfig': hasConfig,
    'sourceDataDir': ?sourceDataDir,
    if (omittedModels.isNotEmpty) 'omittedModels': omittedModels,
    if (skippedLinks.isNotEmpty) 'skippedLinks': skippedLinks,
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
      omittedModels: _stringList(json['omittedModels']),
      skippedLinks: _stringList(json['skippedLinks']),
    );
  }

  static List<String> _stringList(Object? raw) => <String>[
    if (raw is List) ...raw.whereType<String>(),
  ];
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
///
/// [list] 仅测试：代替数据目录遍历里的列目录（在后台 isolate 里跑，要给顶层函数）。
Future<File> createServerBackup({
  required FushiDatabase db,
  required String dataDir,
  required File? configFile,
  required File output,
  bool includeDocuments = true,
  ServerSrsSnapshot? snapshotSrs,
  DateTime? now,
  ServerBackupDirectoryLister list = _listDirectory,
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
    final _DataFiles files = await _dataFilesInBackground(
      dataDir,
      includeDocuments: includeDocuments,
      list: list,
    );
    if (files.skippedLinks.isNotEmpty) {
      engineLog.logDiagnostic(
        'ServerBackup',
        'links not followed, their content is not in this backup: '
            '${files.skippedLinks.join(', ')}',
      );
    }
    final Map<String, String> entries = <String, String>{
      '${_dataPrefix}support/$fushiDatabaseFileName': snapshot.path,
      if (hasSrs)
        '${_dataPrefix}support/$kSrsGen4DatabaseFileName': srsSnapshot.path,
      ...files.entries,
    };
    final bool hasConfig = configFile != null && configFile.existsSync();
    if (hasConfig) entries[_configEntry] = configFile.path;
    final ServerBackupManifest manifest = ServerBackupManifest(
      formatVersion: kServerBackupFormatVersion,
      createdAt: now ?? DateTime.now(),
      schemaVersion: db.schemaVersion,
      // documents 是断了的链接时包里没有它：照实写，还原时才会留着现场那份。
      includesDocuments:
          includeDocuments &&
          !files.skippedLinks.contains(p.basename(paths.documents.path)),
      hasConfig: hasConfig,
      sourceDataDir: p.normalize(p.absolute(dataDir)),
      omittedModels: files.omittedModels,
      skippedLinks: files.skippedLinks,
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

/// [path] 落在备份会读的地方：数据目录里，或受管区域链接指向的位置里。备份写到那里，下一份就会把它
/// 也打进去。
bool isInsideServerBackupSource(String dataDir, String path) {
  final ServerPaths paths = ServerPaths(dataDir);
  // 输出目录可能还没建：从最近的已有上级解开链接。
  Directory existing = Directory(p.dirname(path));
  while (!existing.existsSync() && existing.path != existing.parent.path) {
    existing = existing.parent;
  }
  final String real = p.join(
    _realPath(existing),
    p.relative(path, from: existing.path),
  );
  return <String>[
    dataDir,
    _realPath(Directory(dataDir)),
    ..._managedLinks(paths, includeDocuments: true).values,
  ].any((String root) => p.isWithin(root, path) || p.isWithin(root, real));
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
  ).entries.values,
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

bool _isVolumeRootEntry(String path) =>
    _volumeRootEntries.any((String x) => _samePart(x, p.basename(path)));

/// 列出一层目录（不跟链接）。测试换成按权限位拒绝的那份：root 不受权限位约束，`chmod 000` 的目录
/// 它照样列得出来。
typedef ServerBackupDirectoryLister =
    List<FileSystemEntity> Function(Directory dir);

List<FileSystemEntity> _listDirectory(Directory dir) =>
    dir.listSync(followLinks: false);

bool _canList(String dir, ServerBackupDirectoryLister list) {
  try {
    list(Directory(dir));
    return true;
  } on FileSystemException {
    return false;
  }
}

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

/// 遍历路上的一层真实目录（链接已解开），连着它的上级：判链接有没有指回自己。
class _RealDir {
  const _RealDir(this.path, this.parent);

  final String path;
  final _RealDir? parent;

  /// 跟进 [target]（真实路径）会不会绕回正在走的某一层（指向它自己或它的上级）。
  bool loopsTo(String target) {
    for (_RealDir? d = this; d != null; d = d.parent) {
      if (p.equals(target, d.path) || p.isWithin(target, d.path)) return true;
    }
    return false;
  }
}

/// [e] 解开链接后的路径；解不开（个别网络盘 / 内存盘不支持）按原样用。
String _realPath(FileSystemEntity e) {
  try {
    return e.resolveSymbolicLinksSync();
  } on FileSystemException {
    return p.absolute(e.path);
  }
}

/// 列出 [dir] 下的全部文件（递归）。遍历途中消失的子目录（serve 在跑时的临时目录、
/// 刚被清理的缓存）跳过；还在却读不了（权限）照样抛，由调用方记失败。
///
/// [enter]（缺省全进）判一个子项要不要；[followLink] 判一个链接要不要跟进去，缺省一个都不跟；
/// 不跟的、断了的、指回上级的、指向 [barred] 的链接交给 [onSkippedLink]。[barred] 是真实路径，从链接
/// 绕进来也不进；只管它们自己，链接指向它们里面的某个目录照样跟（`backups/` 链到大盘、`documents/`
/// 链到同一块盘上它的下级目录）。
/// 文件路径一律按它在 [dir] 下的样子给，不是链接指向的位置。
List<File> serverBackupWalkFiles(
  Directory dir, {
  bool Function(String path, {required bool isDirectory})? enter,
  bool Function(String path)? followLink,
  void Function(String path)? onSkippedLink,
  Set<String> barred = const <String>{},
  ServerBackupDirectoryLister list = _listDirectory,
}) {
  final List<File> out = <File>[];
  if (!dir.existsSync()) return out;
  final List<({Directory dir, _RealDir real})> pending =
      <({Directory dir, _RealDir real})>[
        (dir: dir, real: _RealDir(_realPath(dir), null)),
      ];
  while (pending.isNotEmpty) {
    final ({Directory dir, _RealDir real}) at = pending.removeLast();
    final List<FileSystemEntity> children;
    try {
      children = list(at.dir);
    } on FileSystemException {
      if (!at.dir.existsSync()) continue;
      rethrow;
    }
    for (final FileSystemEntity e in children) {
      String real = p.join(at.real.path, p.basename(e.path));
      bool isDirectory = e is Directory;
      if (e is Link) {
        final FileSystemEntityType target = FileSystemEntity.typeSync(e.path);
        // 断了的链接按目录算：受管区域链到的盘没挂上时要报告，不能当成无关文件滤掉。
        isDirectory = target != FileSystemEntityType.file;
        if (enter != null && !enter(e.path, isDirectory: isDirectory)) continue;
        if (target == FileSystemEntityType.notFound ||
            !(followLink?.call(e.path) ?? false)) {
          onSkippedLink?.call(e.path);
          continue;
        }
        real = _realPath(e);
        if (isDirectory && at.real.loopsTo(real)) {
          onSkippedLink?.call(e.path);
          continue;
        }
      } else if (enter != null && !enter(e.path, isDirectory: isDirectory)) {
        continue;
      }
      if (isDirectory) {
        if (barred.any((String b) => p.equals(b, real))) {
          if (e is Link) onSkippedLink?.call(e.path);
          continue;
        }
        pending.add((dir: Directory(e.path), real: _RealDir(real, at.real)));
      } else {
        out.add(File(e.path));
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

/// 数据目录里进包的文件，与没进包、要在 manifest 里说明的东西。
class _DataFiles {
  const _DataFiles(this.entries, this.omittedModels, this.skippedLinks);

  /// zip 条目名 → 源路径。
  final Map<String, String> entries;

  /// 见 [ServerBackupManifest.omittedModels] / [ServerBackupManifest.skippedLinks]。
  final List<String> omittedModels;
  final List<String> skippedLinks;
}

/// [_dataFiles] 放进后台 isolate：serve 在跑时自动备份也走这里，整棵数据目录的遍历随文件数
/// 增长，不能占着应答请求的 isolate（空间估算与指纹同理，各自已在后台数）。
Future<_DataFiles> _dataFilesInBackground(
  String dataDir, {
  required bool includeDocuments,
  required ServerBackupDirectoryLister list,
}) => runIsolateWithRoots(
  () => _dataFiles(
    ServerPaths(dataDir),
    includeDocuments: includeDocuments,
    list: list,
  ),
);

/// documents / support 两个根本身，加上根下登记的全部区域（含存量旧名）的绝对路径。[lifecycle]
/// 只取这一种性质的区域（不含根）。
List<String> _managedPaths(ServerPaths paths, {StorageLifecycle? lifecycle}) =>
    <String>[
      for (final (StorageRootId root, String path) in <(StorageRootId, String)>[
        (StorageRootId.documents, paths.documents.path),
        (StorageRootId.support, paths.support.path),
      ]) ...<String>[
        if (lifecycle == null) path,
        for (final StorageArea a in kServerStorageAreas.under(root))
          if (lifecycle == null || a.lifecycle == lifecycle) ...<String>[
            a.pathUnder(path),
            ...a.legacyPathsUnder(path),
          ],
      ],
    ];

/// 数据目录里要进包的文件。
///
/// 受管区域是链接（把 `documents/` 或其中的书库链到大容量盘）时跟进去，条目名按数据目录里的
/// 位置写；不属于任何受管区域的链接（用户自己顺手建的，可能指向整个片库）不跟，记进
/// [_DataFiles.skippedLinks]。
_DataFiles _dataFiles(
  ServerPaths paths, {
  required bool includeDocuments,
  ServerBackupDirectoryLister list = _listDirectory,
}) {
  final Map<String, String> entries = <String, String>{};
  final List<String> omittedModels = <String>[];
  final List<String> skippedLinks = <String>[];
  final Directory data = Directory(paths.dataDir);
  List<String> partsOf(String path) =>
      p.split(p.relative(path, from: data.path));

  // 已配对设备复制来的自动备份（`DeviceBackupInbox`）：那是各设备自己的备份，设备自己按保留
  // 策略修剪、可以取回；每天的整机备份再打一遍会让包随设备数翻倍，还原整机也用不到它们。
  final List<String> deviceInbox = p.split(_deviceInboxRelative(data.path));
  final List<List<String>> managed = <List<String>>[
    for (final String area in _managedPaths(paths)) partsOf(area),
  ];
  final List<List<String>> caches = <List<String>>[
    for (final String area in _managedPaths(
      paths,
      lifecycle: StorageLifecycle.cache,
    ))
      partsOf(area),
  ];
  final RedownloadableModels models = RedownloadableModels(paths);
  final String documentsName = p.basename(paths.documents.path);
  final List<List<String>> documentsState = <List<String>>[
    for (final Directory d in _documentsStateDirectories(paths))
      partsOf(d.path),
  ];
  final List<String> downloads = partsOf(paths.downloads.path);

  bool inside(List<String> parts, List<String> dir) =>
      parts.length >= dir.length && _startsWith(parts, dir);

  bool enter(String path, {required bool isDirectory}) {
    final List<String> parts = partsOf(path);
    if (parts.length == 1) {
      return !_excludedTopLevel.any((String x) => _samePart(x, parts.first));
    }
    if (parts.length == 2 &&
        parts.first == 'support' &&
        _liveDbFiles.contains(parts.last)) {
      return false;
    }
    if (inside(parts, deviceInbox)) return false;
    // 受管目录与跟进去的链接一律当作可能是盘根。更深处的真实目录（某个书目录里单独挂了块盘）分不清
    // 是不是盘根，读不了才跳过：可能是用户自己起的名字。
    if (_isVolumeRootEntry(path)) {
      final String parent = p.dirname(path);
      final List<String> above = partsOf(parent);
      if (FileSystemEntity.isLinkSync(parent) ||
          managed.any((List<String> a) => inside(a, above)) ||
          (isDirectory && !_canList(path, list))) {
        return false;
      }
    }
    // 更新前还原点（fushi_core `restore_points.dart`）是本机库的整份副本，最多每库几份：
    // 进包会让备份翻几倍，还原到别处也毫无用处。
    if (parts.first == 'support' && parts[1] == kRestorePointsDirName) {
      return false;
    }
    // 登记成缓存的区域缺了会自己重建。
    if (caches.any((List<String> c) => inside(parts, c))) return false;
    if (!includeDocuments && _samePart(parts.first, documentsName)) {
      final bool state =
          !inside(parts, downloads) &&
          documentsState.any((List<String> d) => inside(parts, d));
      // 通往状态目录的上级目录要走进去，里面别的文件不带。
      if (!state &&
          !(isDirectory &&
              documentsState.any((List<String> d) => inside(d, parts)))) {
        return false;
      }
    }
    if (isDirectory
        ? models.isRuntimeDirectory(path)
        : models.isWeights(path)) {
      omittedModels.add(parts.join('/'));
      return false;
    }
    return isDirectory || !models.isByproduct(path);
  }

  bool followLink(String path) {
    final List<String> parts = partsOf(path);
    // 根（只有一段）只认它自己是链接：根下没登记的东西不归本程序管。
    return managed.any(
      (List<String> a) =>
          inside(a, parts) || (a.length > 1 && inside(parts, a)),
    );
  }

  for (final File f in serverBackupWalkFiles(
    data,
    enter: enter,
    followLink: followLink,
    onSkippedLink: (String path) => skippedLinks.add(partsOf(path).join('/')),
    list: list,
    // 经链接绕回来也不能把备份目录、历次旧数据打进包（每份备份都带上之前的全部备份）。
    barred: <String>{
      for (final Directory d in <Directory>[
        paths.temp,
        paths.appCache,
        paths.logs,
        for (final ServerStorageArea a in <ServerStorageArea>[
          ServerStorageArea.backups,
          ServerStorageArea.preRestore,
          ServerStorageArea.restoreStaging,
        ])
          paths.area(a),
      ])
        if (d.existsSync()) _realPath(d),
    },
  )) {
    entries['$_dataPrefix${partsOf(f.path).join('/')}'] = f.path;
  }
  return _DataFiles(entries, omittedModels..sort(), skippedLinks..sort());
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

/// 包里 `data/` 下各条目解开后的字节数。
Map<String, int> _packedDataSizes(File backup) {
  final InputFileStream input = InputFileStream(backup.path);
  try {
    return <String, int>{
      for (final ArchiveFile f in ZipDecoder().decodeBuffer(input).files)
        if (f.isFile && f.name.startsWith(_dataPrefix)) f.name: f.size,
    };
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
    this.deviceBackupsCopiedFrom,
    this.missingModels = const <String>[],
    this.replacedLinks = const <String, String>{},
  });

  final ServerBackupManifest manifest;

  /// 还原前的数据目录内容挪到了这里（没有旧数据时为 null）。
  final Directory? previousData;

  /// 包里没有 `documents/`，现有的 `documents/` 原地留着（没挪进 [previousData]）。
  final bool keptDocuments;

  /// 已配对设备复制来的备份（设备备份收件箱）随新数据留在数据目录里。
  final bool keptDeviceBackups;

  /// 设备备份收件箱在链接那头时是拷过来的：原件还在的真实位置。没有拷（随新数据搬 / 链过去）为 null。
  final String? deviceBackupsCopiedFrom;

  /// 还原前的配置文件副本（没还原配置时为 null）。
  final File? previousConfig;

  /// 没进包、本机现在也没有的模型（[ServerBackupManifest.omittedModels] 里的）：要用得重新下载。
  final List<String> missingModels;

  /// 原来是链接、还原后成了数据目录里真实目录的受管区域（相对数据目录）→ 链接指向的位置。那边的
  /// 东西没有动，链接本身挪进了 [previousData]。包里没有内容、什么都没落成的不算。
  final Map<String, String> replacedLinks;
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
///
/// [freeBytes] / [volumeId] 仅测试：代替登记的可用空间与卷身份探针。
Future<ServerRestoreResult> restoreServerBackup({
  required File backup,
  required String dataDir,
  required File? configFile,
  String? sourceDataDir,
  DateTime? now,
  DatabaseHostContext Function(String sourceDataDir)? backupBlobHostContext,
  VolumeFreeBytes? freeBytes,
  VolumeIdProbe? volumeId,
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
  final bool createdData = !data.existsSync();
  await data.create(recursive: true);
  final ServerRestoreSwap swap;
  try {
    await recoverInterruptedServerRestore(dataDir);
    swap = ServerRestoreSwap.begin(dataDir, stamp);
  } on FileSystemException catch (e) {
    throw ServerBackupException('${e.message}: ${e.path}');
  }
  final Directory staging = Directory(swap.stagedData);
  final ServerPaths paths = ServerPaths(dataDir);
  // 包里不带文档库（自动 / 更新前备份默认不带）：现有的书 / 封面 / 有声书 / 下载原地留着，
  // 不然还原一份「设置 + 数据」的备份会把整个文档库挪进 pre-restore 目录。这种包的 documents/
  // 里只有随包的状态目录（[_documentsStateDirectories]：词典、手动 .torrent、续传与租约），
  // 只把它们逐项换掉；包里别的 documents/ 内容（手造的包）不认，以 manifest 为准。
  final bool keepDocuments = !manifest.includesDocuments;
  final String documentsName = p.basename(paths.documents.path);
  final List<String> skipped = _skippedPaths(manifest, paths);
  bool swapped = false;
  try {
    try {
      ensureFreeSpace(
        _restoreSpaceNeeds(
          backup,
          paths,
          keepDocuments: keepDocuments,
          skipped: skipped,
          volumeId: volumeId,
        ),
        probe: freeBytes ?? _overrideProbe(),
        volumeId: volumeId,
      );
    } on NotEnoughSpaceException catch (e) {
      final String needed = formatStorageBytes(e.neededBytes);
      final String free = formatStorageBytes(e.freeBytes);
      throw ServerBackupException(
        tr(
          '空间不够，什么都没有改：${e.directory} 所在的卷要约 $needed，只剩 $free。腾出空间再还原；'
              'documents/ 放在另一块大盘上的，把配置里的 data_dir 改成那块盘上的新目录再还原',
          'Not enough free space, nothing was changed: the volume of ${e.directory} needs about $needed '
              'and has $free free. Free some space and restore again; if documents/ lives on a separate large disk, '
              'set data_dir in the config to a new folder on that disk and restore there',
        ),
      );
    }
    if (await _mountPointToMove(
          swap,
          paths,
          keepDocuments: keepDocuments,
          skipped: skipped,
        )
        case final String mount) {
      throw ServerBackupException(
        tr(
          '什么都没有改：$mount 自己是一个挂载点（单独挂上来的盘或容器卷），还原要把它挪开，挪不动。'
              '先卸载它（容器里去掉这一条挂载）再还原；或者把配置里的 data_dir 改成一个新目录，还原到那里再把书搬过去',
          'Nothing was changed: $mount is itself a mount point (a separately mounted disk or container volume), '
              'so the restore cannot move it aside. Unmount it first (remove that mount from the container) and restore again; '
              'or set data_dir in the config to a new folder, restore there and move the books over',
        ),
      );
    }
    // 暂存目录先建好并收紧：解出来的凭据文件在恢复权限前不对其他用户可见。
    await restrictServerBackupPath(swap.stagingPath, '700');
    await staging.create();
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
    final List<_StateUnit> documentsStateUnits = keepDocuments
        ? _documentsStateUnits(paths, staging, skipped)
        : const <_StateUnit>[];
    final Map<String, String> replacedLinks = _managedLinks(
      paths,
      includeDocuments: !keepDocuments,
    );
    swapped = true;
    bool inboxCarried = false;
    String? inboxOriginal;
    bool movedPrevious = false;
    try {
      Future<void> savePrevious(String path) async {
        final String relative = p.relative(path, from: dataDir);
        await swap.move(path, p.join(swap.previousPath, relative));
        movedPrevious = true;
      }

      // 备份时没跟进去的链接：包里没有那里的内容，现场那份随新数据一起换进来。
      for (final String live in skipped) {
        final String top = _pathAndParents(live, paths).last;
        // 要整个挪走的那一层；没有就是在原地不动的 documents/ 里——那里的东西搬进暂存就跟着暂存删了。
        final String? unit =
            keepDocuments && _samePart(p.basename(top), documentsName)
            ? documentsStateUnits
                  .where((_StateUnit u) => p.isWithin(u.live, live))
                  .firstOrNull
                  ?.live
            : top;
        final String staged = p.join(
          staging.path,
          p.relative(live, from: dataDir),
        );
        if (unit == null || !_exists(live) || _exists(staged)) continue;
        // 从 unit 到它之间还有一层链接：挪走的只是那层链接，它留在链接那头，新数据里链过去。
        final bool behindLink = _pathAndParents(p.dirname(live), paths)
            .where((String at) => p.equals(at, unit) || p.isWithin(unit, at))
            .any(FileSystemEntity.isLinkSync);
        if (!behindLink) {
          await swap.move(live, staged);
        } else {
          await Link(staged).create(_linkTargetFor(live), recursive: true);
        }
      }
      // 设备备份收件箱不在包里（各设备自己修剪、可以取回），也不是这台服务端「旧数据」的一部分：先搬进
      // （在链接那头就拷进）暂存数据的同一相对位置，随新数据一起换进来。老包（收件箱还进包的那
      // 几版）里带的那份比现场旧，丢掉。
      final String liveInbox = _deviceInboxPath(dataDir);
      final String stagedInbox = _deviceInboxPath(staging.path);
      // 暂存里通往它的路上有链接：上面已经把那一层原样带过来了，两边是同一份东西。
      if (_pathAndParents(
        stagedInbox,
        ServerPaths(staging.path),
      ).any(FileSystemEntity.isLinkSync)) {
        inboxCarried = Directory(stagedInbox).existsSync();
      } else if (Directory(liveInbox).existsSync()) {
        if (_exists(stagedInbox)) {
          await _entity(stagedInbox).delete(recursive: true);
        }
        if (!_behindLink(liveInbox, paths)) {
          await swap.move(liveInbox, stagedInbox);
        } else if (FileSystemEntity.isLinkSync(liveInbox)) {
          await Link(
            stagedInbox,
          ).create(_linkTargetFor(liveInbox), recursive: true);
        } else {
          // 链接那头一样不动：旧链接会随旧数据挪走，从那头搬东西，放回旧数据时就少了这一份。
          inboxOriginal = _realPath(Directory(liveInbox));
          await swap.copyIntoStaging(liveInbox, stagedInbox);
        }
        inboxCarried = true;
      }
      // 模型也不在包里（能重新下载）：本机现有的接着用，别为一次还原重下几个 GB。
      for (final ({String live, String staged}) model in _carriedModels(
        paths,
        staging.path,
      )) {
        await swap.move(model.live, model.staged);
      }
      for (final FileSystemEntity e in data.listSync(followLinks: false)) {
        final String name = p.basename(e.path);
        // 锁文件与备份目录留在原处：备份目录不在包里，挪走它 = 还原之后这台服务端的备份全看不见了
        // （还原的那份包往往就在里面）。暂存与历次旧数据是还原自己的目录。
        if (_keptOnRestore.any((String kept) => _samePart(name, kept)) ||
            (keepDocuments && _samePart(name, documentsName))) {
          continue;
        }
        await savePrevious(e.path);
      }
      for (final _StateUnit unit in documentsStateUnits) {
        if (_exists(unit.live)) await savePrevious(unit.live);
        if (_exists(unit.staged)) await swap.move(unit.staged, unit.live);
      }
      for (final FileSystemEntity e in staging.listSync(followLinks: false)) {
        final String name = p.basename(e.path);
        // 不带文档库的包：documents/ 里该换的状态项上面已逐项换过，剩下的留在暂存里随它删掉。
        // 包里带着还原自己的目录（回到旧版后旧版做的备份会带上）：不认。
        if ((keepDocuments && _samePart(name, documentsName)) ||
            <String>[
              kServerRestoreStagingDirName,
              kServerPreRestoreDirName,
              ..._volumeRootEntries,
            ].any((String own) => _samePart(name, own))) {
          continue;
        }
        await swap.move(e.path, p.join(dataDir, name));
      }
      swap.commit();
    } catch (e) {
      try {
        await swap.rollback();
      } on Object catch (again) {
        throw ServerBackupException(
          tr(
            '还原失败：$e。原数据也没能全部挪回去：$again。处理掉这个原因后再启动或再还原一次，会接着挪回去；'
                '在那之前别用别的程序打开这个数据目录',
            'Restore failed: $e. The original data could not be moved back completely either: $again. '
                'Fix that cause and start or restore again to continue moving it back; '
                'do not open this data directory with anything else until then',
          ),
        );
      }
      throw ServerBackupException(
        tr('还原失败，已恢复原数据：$e', 'Restore failed, original data recovered: $e'),
      );
    }
    await swap.cleanUp();
    // 原样带过来的链接、包里没有内容的，都不算换成了真实目录。
    replacedLinks.removeWhere(
      (String at, String _) =>
          FileSystemEntity.typeSync(at, followLinks: false) !=
          FileSystemEntityType.directory,
    );
    File? previousConfig;
    if (configFile != null && restored != null) {
      if (configFile.existsSync()) {
        previousConfig = await configFile.copy(
          '${configFile.path}.pre-restore-$stamp',
        );
        // 只留给人手动找回用，没有别的程序要读；新数据已经换上，收紧不了也不算还原失败。
        await tryRestrictToOwner(previousConfig.path);
      }
      await restored.save(configFile);
    }
    return ServerRestoreResult(
      manifest: manifest,
      previousData: movedPrevious ? Directory(swap.previousPath) : null,
      previousConfig: previousConfig,
      keptDocuments: keepDocuments && paths.documents.existsSync(),
      keptDeviceBackups: inboxCarried,
      deviceBackupsCopiedFrom: inboxOriginal,
      missingModels: manifest.omittedModels.toSet().difference(<String>{
        for (final String path in RedownloadableModels(paths).existing())
          p.split(p.relative(path, from: dataDir)).join('/'),
      }).toList(),
      replacedLinks: <String, String>{
        for (final MapEntry<String, String> e in replacedLinks.entries)
          p.split(p.relative(e.key, from: dataDir)).join('/'): e.value,
      },
    );
  } on FileSystemException catch (e) {
    if (swapped) rethrow;
    throw ServerBackupException(
      tr('数据目录保持原样：$e', 'The data directory was left as it was: $e'),
    );
  } finally {
    // 还没开始换就失败：什么都没搬，清掉暂存。开始换之后由提交 / 撤回自己清（撤回失败时记录要留着）。
    if (!swapped) {
      await swap.rollback();
      if (createdData && data.listSync().isEmpty) await data.delete();
    }
  }
}

/// 还原时原地不动的顶层项（锁文件、备份目录、还原自己的两个目录、操作系统的）。
const Set<String> _keptOnRestore = <String>{
  ..._volumeRootEntries,
  kServerLockFileName,
  kServerLockHolderName,
  kServerBackupDirName,
  kServerRestoreStagingDirName,
  kServerPreRestoreDirName,
};

/// [ServerBackupManifest.skippedLinks] 在现场的位置。包是外来的：只认数据目录里面、还原会动的。
List<String> _skippedPaths(ServerBackupManifest manifest, ServerPaths paths) =>
    <String>[
      for (final String relative in manifest.skippedLinks)
        if (zipEntryOutputPath(paths.dataDir, relative) case final String path
            when !_keptOnRestore.any(
              (String kept) => _samePart(
                p.split(p.relative(path, from: paths.dataDir)).first,
                kept,
              ),
            ))
          path,
    ];

/// 从别处链到 [path] 的那份东西要写的目标：[path] 是链接就用它的目标（相对的按它所在的真实目录换成
/// 绝对），否则就是它自己。
String _linkTargetFor(String path) {
  final String real = p.join(
    _realPath(Directory(p.dirname(path))),
    p.basename(path),
  );
  return FileSystemEntity.isLinkSync(path)
      ? p.normalize(p.join(p.dirname(real), Link(path).targetSync()))
      : real;
}

/// 还原要占的空间：整包解在数据目录所在的卷上；状态目录与设备收件箱在别的卷上时，旧的要拷过来留着、
/// 新的要拷过去，各加一份。拿不到卷身份就当在同一个卷上。收件箱在链接那头时总是拷过来（备份时没跟进去
/// 的 [skipped] 除外：那是链过去），同一个卷也要加。
List<SpaceNeed> _restoreSpaceNeeds(
  File backup,
  ServerPaths paths, {
  required bool keepDocuments,
  required List<String> skipped,
  VolumeIdProbe? volumeId,
}) {
  final Map<String, int> packed = _packedDataSizes(backup);
  int packedUnder(String prefix) => packed.entries
      .where((MapEntry<String, int> e) => e.key.startsWith(prefix))
      .fold(0, (int sum, MapEntry<String, int> e) => sum + e.value);
  final List<SpaceNeed> needs = <SpaceNeed>[
    SpaceNeed(paths.dataDir, packedUnder(_dataPrefix)),
  ];
  final int? home = volumeIdOf(paths.dataDir, probe: volumeId);
  final String inbox = _deviceInboxPath(paths.dataDir);
  final bool inboxCopied =
      _behindLink(inbox, paths) &&
      !FileSystemEntity.isLinkSync(inbox) &&
      !skipped.any((String at) => p.equals(at, inbox) || p.isWithin(at, inbox));
  for (final Directory dir in <Directory>[
    Directory(inbox),
    if (keepDocuments) ..._documentsStateDirectories(paths),
  ]) {
    if (!dir.existsSync()) continue;
    final bool copiedIn = inboxCopied && dir.path == inbox;
    if (!copiedIn &&
        (home == null ||
            (volumeIdOf(dir.path, probe: volumeId) ?? home) == home)) {
      continue;
    }
    final int live = serverBackupWalkFiles(
      dir,
      enter: (String path, {required bool isDirectory}) =>
          !p.equals(path, paths.downloads.path) &&
          !(_isVolumeRootEntry(path) && p.equals(p.dirname(path), dir.path)),
    ).fold(0, (int sum, File f) => sum + fileBytesOrZero(f.path));
    final String entry = p
        .split(p.relative(dir.path, from: paths.dataDir))
        .join('/');
    needs.add(SpaceNeed(paths.dataDir, live));
    if (!copiedIn) {
      needs.add(SpaceNeed(dir.path, packedUnder('$_dataPrefix$entry/')));
    }
  }
  return needs;
}

/// 还原要挪动的目录里第一个自己是挂载点的（单独挂上来的盘、容器卷）；没有为 null。
///
/// 看要整个挪走的顶层目录，加上其中登记过的区域：区域挂在别的盘上时，改名会把那块盘一起带进
/// `pre-restore/`。路上有链接的不看，挪的是链接本身。
Future<String?> _mountPointToMove(
  ServerRestoreSwap swap,
  ServerPaths paths, {
  required bool keepDocuments,
  required List<String> skipped,
}) async {
  final String documents = paths.documents.path;
  final Set<String> moved = <String>{
    for (final FileSystemEntity e in Directory(
      paths.dataDir,
    ).listSync(followLinks: false))
      if (!_keptOnRestore.any(
        (String kept) => _samePart(p.basename(e.path), kept),
      ))
        e.path,
    for (final String area in _managedPaths(paths))
      if (!_pathAndParents(area, paths).any(FileSystemEntity.isLinkSync)) area,
  };
  if (keepDocuments) {
    moved
      ..removeWhere(
        (String path) => _samePart(
          p.basename(documents),
          p.split(p.relative(path, from: paths.dataDir)).first,
        ),
      )
      ..addAll(<String>[
        for (final _StateUnit u in _documentsStateUnits(
          paths,
          Directory(swap.stagedData),
          skipped,
        ))
          u.live,
      ]);
  }
  for (final String path in moved) {
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
            FileSystemEntityType.directory &&
        await swap.isMountPoint(path)) {
      return path;
    }
  }
  return null;
}

/// [path] 自己（不跟链接）在不在。
bool _exists(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) !=
    FileSystemEntityType.notFound;

/// 本机现有、包里没有的可重新下载模型：现场路径 → 暂存里的同一位置。
///
/// 路上有链接（模型目录链到别的盘、可能与别的程序共用）时不从链接那头搬文件：包里没有那个位置就搬
/// 链接本身，有（用户自己的模型在包里）就不带，由 [ServerRestoreResult.missingModels] 报告。
List<({String live, String staged})> _carriedModels(
  ServerPaths paths,
  String staging,
) {
  final Map<String, String> out = <String, String>{};
  for (final String path in RedownloadableModels(paths).existing()) {
    final String live =
        _pathAndParents(
          path,
          paths,
        ).where(FileSystemEntity.isLinkSync).lastOrNull ??
        path;
    final String staged = p.join(
      staging,
      p.relative(live, from: paths.dataDir),
    );
    if (!_exists(staged)) out[live] = staged;
  }
  return <({String live, String staged})>[
    for (final MapEntry<String, String> e in out.entries)
      (live: e.key, staged: e.value),
  ];
}

/// [path] 与它到数据目录为止（不含）的各级上级，由里到外。
Iterable<String> _pathAndParents(String path, ServerPaths paths) sync* {
  for (String at = path; p.isWithin(paths.dataDir, at); at = p.dirname(at)) {
    yield at;
  }
}

/// 通往 [path] 的路上（不含它自己）有没有链接。
bool _behindLink(String path, ServerPaths paths) =>
    _pathAndParents(p.dirname(path), paths).any(FileSystemEntity.isLinkSync);

/// 数据目录里眼下是目录链接的受管区域（含根与通往区域的上级目录）→ 指向的位置。链接里面的东西
/// 没动，只报最外面那一层。
Map<String, String> _managedLinks(
  ServerPaths paths, {
  required bool includeDocuments,
}) {
  final Map<String, String> out = <String, String>{};
  for (final String area in _managedPaths(paths)) {
    if (!includeDocuments &&
        (p.equals(area, paths.documents.path) ||
            p.isWithin(paths.documents.path, area))) {
      continue;
    }
    final String? link = _pathAndParents(
      area,
      paths,
    ).where(FileSystemEntity.isLinkSync).lastOrNull;
    if (link == null) continue;
    out[link] = _realPath(Link(link));
  }
  return out;
}

typedef _StateUnit = ({String live, String staged});

/// 不带文档库的包还原时，documents/ 下要逐项换掉的状态项。现场路径从登记表取，
/// 暂存目录按相同的相对布局取对应项：
/// [_documentsStateDirectories] 的每个目录整块换；含下载落盘根 [ServerPaths.downloads] 的那个
/// （下载数据根）拆开，只换它（现场或包里）的其他子项，落盘根那一支原地不动——包里本来就没有它。
/// 备份时没跟进去的（[skipped] 里有它或它的上级）包里也没有，同样不动。
List<_StateUnit> _documentsStateUnits(
  ServerPaths paths,
  Directory staging,
  List<String> skipped,
) {
  final String downloads = paths.downloads.path;
  final List<_StateUnit> units = <_StateUnit>[];
  Set<String> children(String dir) {
    final Directory d = Directory(dir);
    if (!d.existsSync()) return const <String>{};
    return <String>{
      for (final FileSystemEntity e in d.listSync(followLinks: false))
        if (!_isVolumeRootEntry(e.path)) p.basename(e.path),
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
  units.removeWhere(
    (_StateUnit u) => skipped.any(
      (String at) => p.equals(at, u.live) || p.isWithin(at, u.live),
    ),
  );
  return units;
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

/// 源 `data_dir` 与本机不同时，打开解在 [stagedSupport] 的包内库：升到当前 schema（格式早于
/// [kServerBackupStoredPathFormatVersion] 的由 v183 按 [hostContext]——源 `data_dir` 的 v182 布局——
/// 换掉绝对路径），再把落在 [sourceDataDir] 里的本地来源根换到 [dataDir]（[_rebaseSourceRoots]）。
Future<void> _prepareStagedDatabase({
  required String stagedSupport,
  required String sourceDataDir,
  required String dataDir,
  required DatabaseHostContext hostContext,
}) async {
  // 原地还原不开库：开库就会升到本版 schema，之后装回旧版就打不开了。旧布局的库留给下次启动，走
  // 与就地升级同一条路。
  if (_samePath(sourceDataDir, dataDir)) return;
  // 还原只在离线时做（拿着数据目录锁），暂存库不归存储只读门（`fushi_storage_write_access` 账本登记）。
  final FushiDatabase db = FushiDatabase.open(
    stagedSupport,
    access: const StorageWriteAccess.exempt('服务端离线还原的暂存库'),
    hostContext: hostContext,
  );
  try {
    // 第一条语句触发开库迁移（格式 2 的库在这里升到当前 schema）。
    await db.customStatement('PRAGMA user_version');
    await _rebaseSourceRoots(db, from: sourceDataDir, to: dataDir);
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

FileSystemEntity _entity(String path) => FileSystemEntity.isLinkSync(path)
    ? Link(path)
    : FileSystemEntity.isDirectorySync(path)
    ? Directory(path)
    : File(path);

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

/// 一条 chmod 命令里路径的总字节数上限。系统限制最紧的是 macOS（连环境变量共 1 MiB），留足余量。
const int _kChmodBatchBytes = 128 * 1024;

/// 按 [modes]（路径 → 权限位）恢复属主专用文件的权限，同一权限位的合并执行，太长就分批。
Future<void> _restoreOwnerOnlyModes(Map<String, int> modes) async {
  if (Platform.isWindows || modes.isEmpty) return;
  final Map<int, List<String>> byMode = <int, List<String>>{};
  for (final MapEntry<String, int> e in modes.entries) {
    (byMode[e.value] ??= <String>[]).add(e.key);
  }
  for (final MapEntry<int, List<String>> e in byMode.entries) {
    final String mode = e.key.toRadixString(8);
    int start = 0;
    while (start < e.value.length) {
      int end = start;
      int bytes = 0;
      while (end < e.value.length &&
          (end == start || bytes < _kChmodBatchBytes)) {
        // 每个参数另占结尾的 NUL 与一个指针。
        bytes += utf8.encode(e.value[end]).length + 9;
        end++;
      }
      final ProcessResult r = await Process.run('chmod', <String>[
        mode,
        ...e.value.getRange(start, end),
      ]);
      if (r.exitCode != 0) {
        throw ServerBackupException(
          tr('chmod $mode 失败（${r.stderr}）', 'chmod $mode failed (${r.stderr})'),
        );
      }
      start = end;
    }
  }
}

/// 数据目录 [dataDir] 最近一次被整机还原替换的时刻：还留着的历次旧数据里最新的一份，没有、或早于
/// [within] 时为 null。旧数据在 `<data_dir>/pre-restore/<时间>/`（[ServerRestoreSwap.begin] 起的名，
/// 同一秒再来一次带 `-2`、`-3`……）；更早的版本留在旁边的 `<data_dir>.pre-restore-<时间>/`，一样认。
/// 不带文档库的包还原后，原来的有声书 / 封面留在原处而新库不认识它们，受管文件回收器据此先留着。
Future<DateTime?> serverLibraryReplacedAt(
  String dataDir, {
  Duration within = const Duration(days: 30),
  DateTime? now,
}) async {
  final String absolute = p.normalize(p.absolute(dataDir));
  DateTime? newest;
  for (final (String dir, RegExp name) in <(String, RegExp)>[
    (
      ServerStorageArea.preRestore.pathUnder(absolute),
      RegExp(
        '^$_stampPattern'
        r'(?:-\d+)?$',
      ),
    ),
    (
      p.dirname(absolute),
      RegExp(
        '^${RegExp.escape(p.basename(absolute))}'
        r'\.pre-restore-'
        '$_stampPattern\$',
      ),
    ),
  ]) {
    final Directory kept = Directory(dir);
    if (!await kept.exists()) continue;
    await for (final FileSystemEntity e in kept.list(followLinks: false)) {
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
  }
  if (newest == null) return null;
  return newest.isBefore((now ?? DateTime.now()).subtract(within))
      ? null
      : newest;
}

/// [_stamp] 写出来的样子，年月日时分秒各一组。
const String _stampPattern = r'(\d{4})(\d\d)(\d\d)-(\d\d)(\d\d)(\d\d)';

String _stamp(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}-'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}';
}
