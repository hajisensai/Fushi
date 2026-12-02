// v183 迁移测试的公共夹具（设计 §7）：把入库冻结的发版 fixture 还原成真实磁盘库、用当前代码
// 按生产开库路径升级、读结构形状 / 整库导出。各项 PR 的回填用例、结构等价守卫、重入与并发用例
// 都从这里拿库，不各自拼开库代码。
//
// 开库只在 [openWithCurrentCode] 一处：P0 给 `FushiDatabase` 加上必填的开库上下文
// （`DatabaseHostContext`）后，只改这一处。
import 'dart:io';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;

import 'fixture_sql.dart';
import 'schema_shape.dart';

/// 入库冻结的发版 fixture。
enum ReleaseFixture {
  /// 上一个正式版 v3.4.2（schema 182）：第 3 批 v183 台阶的输入形状，带覆盖各迁移面的种子。
  v182('v182_release.sql', 182, 'v3.4.2'),

  /// v2.7.0（schema 104）：`fushi_core` 成为纯 Dart 后的第一个正式版，只有结构、没有种子。
  /// 它的起点是该版 `onCreate` 建的库，与「v94 走阶梯到 104」的库不一定同形，单独再比一次。
  v104('v104_release.sql', 104, 'v2.7.0'),

  /// **最老 fixture**：v2.2.4（schema 94），支持范围（`kMinSupportedSchemaVersion` = 75）内
  /// 最老的正式版（再早的 v2.1.1 是 68，已不支持），只有结构、没有种子：走完现有阶梯
  /// 94 → 182 再进 v183，验「最老 fixture 升级后与新装库等价」（设计 §7.2）。该版
  /// `fushi_core` 依赖 Flutter，fixture 工具用 `flutter test` 形态的 runner 新装。
  v94('v94_release.sql', 94, 'v2.2.4');

  const ReleaseFixture(this.fileName, this.schemaVersion, this.releaseTag);

  final String fileName;
  final int schemaVersion;
  final String releaseTag;

  /// fixture 文件。按 `fushi_core` 包的位置定位、不按工作目录：宿主文件步骤的重入用例在
  /// `fushi_server` / `fushi` 的测试里用同一批 fixture（`dart test` / `flutter test` 的
  /// 工作目录是各自的包根）。
  File get file => File(p.join(fushiCoreTestDirectory, 'fixtures', fileName));
}

/// `packages/fushi_core/test` 的绝对路径（由 `package:fushi_core` 的解析位置推出）。
final String fushiCoreTestDirectory = p.join(
  p.dirname(
    p.dirname(
      Isolate.resolvePackageUriSync(
        Uri.parse('package:fushi_core/fushi_core.dart'),
      )!.toFilePath(),
    ),
  ),
  'test',
);

/// v182 fixture 种子（`tool/db_fixture/seeds/v182_release_seed.sql`）里三种「设备」的根。
///
/// 种子里的路径按设备分组；各项回填用例按要验的那台设备给开库上下文（P0 的
/// `DatabaseHostContext`：根表 + legacyHints），断言该设备的行落进对应根、别的设备的行按
/// legacyHints 认旧容器或落 `fushi-ext:`。键是 `StorageRootId.name`（另有 D2 新增的
/// `downloads` / `androidAltDocuments`）；来源根不在这里，取 `media_sources.root_path`。
enum FixtureDevice {
  windows(<String, String>{
    'documents': r'C:\Users\fx\Documents\Fushi',
    'support': r'C:\Users\fx\AppData\Roaming\app.fushi.reader\Fushi',
    'appCache': r'C:\Users\fx\AppData\Local\app.fushi.reader\cache',
    'downloads': r'D:\Downloads\Fushi',
  }),
  android(<String, String>{
    'documents': '/data/user/0/app.fushi.reader/app_flutter',
    'support': '/data/user/0/app.fushi.reader/files',
    'appCache': '/data/user/0/app.fushi.reader/cache',
    'androidAltDocuments':
        '/storage/emulated/0/Android/data/app.fushi.reader/files',
  }),
  ios(<String, String>{
    'documents':
        '/var/mobile/Containers/Data/Application/'
        '2B2B2B2B-0000-4000-8000-000000000002/Documents',
    'support':
        '/var/mobile/Containers/Data/Application/'
        '2B2B2B2B-0000-4000-8000-000000000002/Library/Application Support',
    'appCache':
        '/var/mobile/Containers/Data/Application/'
        '2B2B2B2B-0000-4000-8000-000000000002/Library/Caches',
    'temp':
        '/var/mobile/Containers/Data/Application/'
        '2B2B2B2B-0000-4000-8000-000000000002/tmp',
  });

  const FixtureDevice(this.roots);

  /// 根 id → 该设备上的绝对路径。
  final Map<String, String> roots;
}

/// 把 [fixture] 还原成 `<dir>/fushi.db`（WAL 模式，与生产库一致），返回库文件路径。
String materializeFixture(ReleaseFixture fixture, Directory dir) {
  final String path = p.join(dir.path, fushiDatabaseFileName);
  final sqlite3.Database db = sqlite3.sqlite3.open(path);
  try {
    loadDump(db, fixture.file.readAsStringSync());
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    db.close();
  }
  return path;
}

/// 用**当前代码**按生产路径（按目录开库、后台 isolate 连接）打开 [dir] 里的库：新库走
/// `onCreate`，旧库走迁移；开好即关。开库上下文用测试缺省
/// （`DatabaseHostContext.forTests`）：第 3 批段陆续落地期间未实现的 v183 段按空操作跳过，
/// 夹具照样迁到当前版本；升级门本身的拒绝由 v183 框架测试按生产开关单独验。
///
/// 抛出的异常就是生产开库调用方拿到的那个，**不在这里拆包**：迁移钩子里抛的异常经后台
/// isolate 连接绕回来时被 drift 包成 `DriftRemoteException`，把开库拒绝类异常还原成原类型
/// 是生产开库拦截器（`database.dart` 的 `_TypedOpenErrorInterceptor`）的职责——`:popup`
/// 等生产调用方只经过它。测试在这里拆包会让「生产侧漏还原某个类型」的 bug 在测试里看不见，
/// 所以用例按真实类型断言（`isA<…>()` / `on …`），不按类型名或消息字符串兜底。
Future<void> openWithCurrentCode(
  Directory dir, {
  bool isMainProcess = true,
}) async {
  final FushiDatabase db = FushiDatabase.forTestingDirectory(
    dir.path,
    isMainProcess: isMainProcess,
  );
  Object? openError;
  try {
    await db.customSelect('SELECT 1').get();
  } on Object catch (e) {
    openError = e;
    rethrow;
  } finally {
    await _closeAfter(db, openError);
  }
}

/// 关掉 [db]。开库成功（[openError] 为 null）时 close 的任何失败照常抛出；只有开库已经
/// 抛了、且 close 把**同一个**异常对象再抛一次（`LazyDatabase.close` 会这样）时才不重复抛。
Future<void> _closeAfter(FushiDatabase db, Object? openError) async {
  try {
    await db.close();
  } on Object catch (e) {
    if (openError == null || !identical(e, openError)) rethrow;
  }
}

/// 在 [parent] 下新建目录、用当前代码新装一个库，返回库文件路径。
Future<String> freshInstall(Directory parent) async {
  final Directory dir = Directory(p.join(parent.path, 'fresh'))
    ..createSync(recursive: true);
  await openWithCurrentCode(dir);
  return p.join(dir.path, fushiDatabaseFileName);
}

/// 只读打开 [dbPath] 做 [body]。
T readDatabase<T>(String dbPath, T Function(sqlite3.Database db) body) {
  final sqlite3.Database db = sqlite3.sqlite3.open(
    dbPath,
    mode: sqlite3.OpenMode.readOnly,
  );
  try {
    return body(db);
  } finally {
    db.close();
  }
}

/// [dbPath] 的结构形状。
SchemaShape readShape(String dbPath) => readDatabase(dbPath, SchemaShape.read);

/// [dbPath] 的 `user_version`。
int readUserVersion(String dbPath) => readDatabase(
  dbPath,
  (sqlite3.Database db) =>
      db.select('PRAGMA user_version').first.values.first! as int,
);

/// 迁移写入「当前时刻」的诊断列（`表.列`）：整库比较前一律抹掉。只放账本这类诊断列——
/// 业务列里出现时刻，说明迁移该从上下文拿时钟而不是读墙钟（否则「两次结果相同」无从谈起）。
const Set<String> kMigrationVolatileColumns = <String>{
  'schema_migration_segments.completed_at',
  // `e5/seed` 入列的封面作业带入列时刻。
  'library_enrichment_jobs.created_at',
  'library_enrichment_jobs.updated_at',
};

/// [dbPath] 的整库导出（[dumpDatabase] 口径），用于「两次结果逐字节相同」类断言（重入、
/// 并发升级与单方升级比较）。比较前把 [volatileColumns] 抹成 NULL（NOT NULL 列抹成 0）——
/// **会改写** [dbPath]，只用于本次测试的一次性副本。整库比较只走这一个入口，不另写不抹
/// 诊断列的导出（两次升级的账本时刻必然不同）。
String dumpSettledDatabaseFile(
  String dbPath, {
  Set<String> volatileColumns = kMigrationVolatileColumns,
}) {
  final sqlite3.Database db = sqlite3.sqlite3.open(dbPath);
  try {
    for (final String tc in volatileColumns) {
      final int dot = tc.indexOf('.');
      final String table = tc.substring(0, dot);
      final String column = tc.substring(dot + 1);
      final bool exists = db.select(
        'SELECT 1 FROM pragma_table_info(?) WHERE name = ?',
        <Object?>[table, column],
      ).isNotEmpty;
      if (!exists) continue;
      // 只为比较抹掉；这些库是本次测试的一次性副本。NOT NULL 列抹成 0。
      final bool notNull =
          (db.select(
                'SELECT "notnull" FROM pragma_table_info(?) WHERE name = ?',
                <Object?>[table, column],
              ).first['notnull']
              as int) !=
          0;
      db.execute(
        'UPDATE ${quoteIdentifier(table)} SET ${quoteIdentifier(column)} = '
        '${notNull ? '0' : 'NULL'}',
      );
    }
    return dumpDatabase(db);
  } finally {
    db.close();
  }
}

/// 删除临时目录；Windows 上后台 isolate 的句柄可能晚一步释放，残留无害。
void deleteTempDir(Directory dir) {
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    // 见上。
  }
}
