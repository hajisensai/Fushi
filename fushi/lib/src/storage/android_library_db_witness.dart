import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show
        ExternalPath,
        PathPrefixAlias,
        RootedPath,
        StorageRootId,
        StoredPath,
        runIsolateWithRoots;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// Android 书库两个候选根（内部 / 外部）**都有书库文件**时，用数据库里的存量路径作证
/// 判断书库到底在哪个根（拍板台 review-library-anchor-both-roots，承接 BUG-5375）。
///
/// 场景：锚点曾被冲到错的根，那段时间里用户又往错的根导入了书——两边都有文件，单看
/// 磁盘「哪边有文件」已经分不出真假。数据库才是书库的账本：读出它记的全部书库路径，取
/// 数据根内的相对尾段（`fushi_books/<key>` 等），看这条尾段**只在哪个根**里存在。
///
/// 只认「只在一边存在」的样本：中断的跨盘迁移会让同一尾段两边都在（复制阶段不删源），
/// 那不说明书库在哪；两边都不在的是早已删掉的书。按尾段而非整条绝对路径比较，所以与
/// 库里记的是哪个根无关（重复启动不会来回翻）。尾段直接取逻辑路径的 rel（[libraryRelativeTail]），
/// 不在绝对路径里倒推。
///
/// 时序：这一步在 [AppPaths.resolve] 里跑，早于 app 打开主库，所以这里只读、轻量地
/// 另开一条 SQLite 只读连接（[readStoredLibraryPaths]），读完即关，不跑迁移、不建表；
/// 打不开 / 表不存在都当「没有证据」，由调用方沿用锚点。
class AndroidLibraryDbWitness {
  const AndroidLibraryDbWitness({
    required this.sampled,
    required this.onlyInAnchored,
    required this.onlyInOther,
  });

  /// 带数据根内尾段、参与比较的样本数。
  final int sampled;

  /// 尾段只在锚定的根里存在的样本数。
  final int onlyInAnchored;

  /// 尾段只在另一个根里存在的样本数。
  final int onlyInOther;

  /// 证据是否指向另一个根：严格多数才算（平局 = 迁移中断的完整副本，沿用锚点）。
  bool get favorsOther => onlyInOther > onlyInAnchored;

  /// 读主库用的查询：都是指向数据根内书库内容的列。表 / 列不存在（老 schema）就跳过。
  ///
  /// **全表读、不抽样**：两边都有书的成因正是「锚点错指期间往错的根导入了书」，错根里的
  /// 恰恰是最新的那批行。只取最新 N 行（曾经是 `ORDER BY rowid DESC LIMIT 1000`）在书多于
  /// N 本时会让错根里的新书占满样本、反把真书库判成落选根，随后整库往错根搬。只读几列
  /// 路径字符串、在后台 isolate 里逐条 stat，几千本也是亚秒级，且只在两边都有书这一罕见
  /// 情形才跑。
  static const List<String> _queries = <String>[
    'SELECT extract_dir AS p FROM epub_books',
    'SELECT audio_root AS p FROM audiobooks WHERE audio_root IS NOT NULL',
    'SELECT srt_path AS p FROM srt_books',
    'SELECT video_path AS p FROM video_books',
    'SELECT cover_path AS p FROM video_books WHERE cover_path IS NOT NULL',
  ];

  /// 只读地从 [supportRoot] 下的主库（兼看旧名）读出书库路径；主库不存在、打不开
  /// 或超时返回 null（没有证据）。SQLite 读放后台 isolate，不卡启动的 UI 线程。
  static Future<List<String>?> readStoredLibraryPaths(
    Directory supportRoot, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final String? path = await databasePathIn(supportRoot);
    if (path == null) return null;
    try {
      return await runIsolateWithRoots<List<String>?>(
        () => readStoredLibraryPathsSync(path),
      ).timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    }
  }

  /// [supportRoot] 下现存的主库文件（兼看旧名）；都不存在返回 null。书库内容对账
  /// （`LibraryContentAudit`）也用它找主库。
  static Future<String?> databasePathIn(Directory supportRoot) async {
    for (final String candidate
        in AppStorageArea.mainDatabase.topLevelPathsUnder(supportRoot.path)) {
      if (await File(candidate).exists()) return candidate;
    }
    return null;
  }

  /// [readStoredLibraryPaths] 的同步内核：只读打开 [dbPath]、按 [_queries] 取样后关闭。
  /// 打不开返回 null；单条查询失败（表 / 列不存在）只跳过那一条。
  static List<String>? readStoredLibraryPathsSync(String dbPath) {
    final sqlite.Database db;
    try {
      db = sqlite.sqlite3.open(dbPath, mode: sqlite.OpenMode.readOnly);
    } catch (_) {
      return null;
    }
    try {
      final List<String> paths = <String>[];
      for (final String sql in _queries) {
        try {
          for (final sqlite.Row row in db.select(sql)) {
            final Object? value = row['p'];
            if (value is String && value.isNotEmpty) paths.add(value);
          }
        } on sqlite.SqliteException {
          continue;
        }
      }
      return paths;
    } catch (_) {
      return null;
    } finally {
      db.dispose();
    }
  }

  /// 库里一条路径值在书库根内的相对尾段（`fushi_books/<key>/...`，`/` 分隔）；不是书库
  /// 内容（外部媒体库、用户来源、URI、不计证据的运行目录、只有顶层目录本身）返回 null。
  ///
  /// [storedPath] 是裸 SQL 读出的**库内文本**。这一步跑在 [AppPaths.resolve] 里、早于开库
  /// 跑迁移，所以两种形态都可能读到，都**按根取 rel，不倒推**：
  ///  - v183 起的逻辑路径（第 3 批 D2）：归 documents / 落选书库根（`androidAltDocuments`）的
  ///    `fushi-root://<根>/<rel>` 直接取 rel（[managedRelativeTail]）；
  ///  - v182 的裸绝对路径与 `fushi-ext:`：只认落在某个候选根 [roots] 之下的，取它相对那个根
  ///    （最长前缀）的 rel。不在任何候选根下的不是书库证据。同一处的别名写法按 [aliases]
  ///    归一（缺省是本宿主的 [AppDatabaseHostContexts.pathAliases]，与开库根表同一份）。
  static String? libraryRelativeTail(
    String storedPath,
    List<String> roots, {
    List<PathPrefixAlias>? aliases,
  }) {
    if (storedPath.isEmpty) return null;
    final String? absolute;
    if (StoredPath.isFushiForm(storedPath)) {
      final StoredPath parsed;
      try {
        parsed = StoredPath.parse(storedPath);
      } on FormatException {
        return null;
      }
      if (parsed is! ExternalPath) {
        return _rootedTail(parsed, includeStrayRoot: true);
      }
      absolute = parsed.absolute;
    } else {
      absolute = storedPath;
    }
    String? best;
    String? bestRel;
    final List<PathPrefixAlias> sameDirectory =
        aliases ?? AppDatabaseHostContexts.pathAliases;
    final String target = _canon(absolute, sameDirectory);
    for (final String root in roots) {
      final String base = _canon(root, sameDirectory);
      if (base.isEmpty || !target.startsWith('$base/')) continue;
      if (best != null && best.length >= base.length) continue;
      best = base;
      bestRel = target.substring(base.length + 1);
    }
    return bestRel == null ? null : _evidenceTail(bestRel);
  }

  /// v183 库内文本里归书库根（documents）的逻辑路径的尾段；别的形态（外部路径、来源、URI、
  /// v182 裸路径、别的根——包括散书合并放弃时还留在落选根的行）返回 null。开库后（库已是
  /// v183）的对账（`LibraryContentAudit`）只认这一种。
  static String? managedRelativeTail(String storedPath) {
    if (!StoredPath.isFushiForm(storedPath)) return null;
    try {
      return _rootedTail(StoredPath.parse(storedPath), includeStrayRoot: false);
    } on FormatException {
      return null;
    }
  }

  static String? _rootedTail(
    StoredPath stored, {
    required bool includeStrayRoot,
  }) => switch (stored) {
    RootedPath(root: StorageRootId.documents, :final String rel) =>
      _evidenceTail(rel),
    RootedPath(root: StorageRootId.androidAltDocuments, :final String rel)
        when includeStrayRoot =>
      _evidenceTail(rel),
    _ => null,
  };

  /// 书库根下的 rel 作为证据的尾段：首段必须是自有顶层项（规范大小写）、不是不计证据的运行
  /// 目录，且不只是顶层目录本身（它不指向任何一本书）。
  static String? _evidenceTail(String rel) {
    final List<String> segments = rel
        .split('/')
        .where((String s) => s.isNotEmpty)
        .toList();
    if (segments.length < 2) return null;
    final String first = segments.first.toLowerCase();
    String? owned;
    for (final String name in AppPaths.fushiOwnedDocumentsEntries) {
      if (name.toLowerCase() == first) {
        owned = name;
        break;
      }
    }
    if (owned == null) return null;
    if (AppPaths.libraryEvidenceIgnoredEntries.contains(owned)) return null;
    return <String>[owned, ...segments.sublist(1)].join('/');
  }

  /// 比较用的规范形：`/` 分隔、去尾 `/`；同一处的别名写法（Android 内部存储
  /// `/data/data/<包名>` 与 `/data/user/0/<包名>`）按 [aliases] 换成规范前缀——别名知识只在
  /// 宿主根表那一份（[AppDatabaseHostContexts.pathAliases]）。
  static String _canon(String path, List<PathPrefixAlias> aliases) {
    String text = path.replaceAll(r'\', '/');
    while (text.length > 1 && text.endsWith('/')) {
      text = text.substring(0, text.length - 1);
    }
    for (final PathPrefixAlias alias in aliases) {
      if (text == alias.alias || text.startsWith('${alias.alias}/')) {
        text = '${alias.canonical}${text.substring(alias.alias.length)}';
        break;
      }
    }
    return text;
  }

  /// 纯计票（[exists] 注入以便单测）：每条样本取尾段，看它在 [anchoredRoot] /
  /// [otherRoot] 下是否存在。
  static AndroidLibraryDbWitness tally({
    required Iterable<String> storedPaths,
    required String anchoredRoot,
    required String otherRoot,
    required bool Function(String path) exists,
  }) {
    final ({int sampled, List<int> onlyIn}) votes = tallyRoots(
      storedPaths: storedPaths,
      roots: <String>[anchoredRoot, otherRoot],
      exists: exists,
    );
    return AndroidLibraryDbWitness(
      sampled: votes.sampled,
      onlyInAnchored: votes.onlyIn[0],
      onlyInOther: votes.onlyIn[1],
    );
  }

  /// [tally] 的多根版本（BUG-5450：书库可能散在外部与几种内部布局里，不止两个根）：
  /// 每条尾段只在**恰好一个**根里存在时给那个根记一票，返回与 [roots] 同序的票数。
  static ({int sampled, List<int> onlyIn}) tallyRoots({
    required Iterable<String> storedPaths,
    required List<String> roots,
    required bool Function(String path) exists,
    List<PathPrefixAlias>? aliases,
  }) {
    int sampled = 0;
    final List<int> onlyIn = List<int>.filled(roots.length, 0);
    final Set<String> seen = <String>{};
    for (final String stored in storedPaths) {
      final String? tail = libraryRelativeTail(stored, roots, aliases: aliases);
      if (tail == null || !seen.add(tail)) continue;
      sampled++;
      final List<String> parts = tail.split('/');
      int? only;
      int hits = 0;
      for (int i = 0; i < roots.length; i++) {
        if (exists(p.joinAll(<String>[roots[i], ...parts]))) {
          hits++;
          only = i;
        }
      }
      if (hits == 1) onlyIn[only!]++;
    }
    return (sampled: sampled, onlyIn: onlyIn);
  }

  /// 读主库、对 [roots] 计票（[tallyRoots]），返回与 [roots] 同序的「只在该根存在」票数；
  /// 没有证据（主库不存在 / 打不开 / 超时）返回 null。读库与 stat 同 [probe] 放后台 isolate。
  static Future<List<int>?> probeRoots({
    required Directory supportRoot,
    required List<Directory> roots,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final String? path = await databasePathIn(supportRoot);
    if (path == null) return null;
    final List<String> rootPaths = <String>[
      for (final Directory d in roots) d.path,
    ];
    try {
      return await runIsolateWithRoots<List<int>?>(() {
        final List<String>? paths = readStoredLibraryPathsSync(path);
        if (paths == null) return null;
        return tallyRoots(
          storedPaths: paths,
          roots: rootPaths,
          exists: pathExists,
        ).onlyIn;
      }).timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    }
  }

  /// 真实磁盘上的存在判据（文件或目录）。
  static bool pathExists(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.notFound;

  /// 读主库并计票；没有证据（主库不存在 / 打不开 / 超时）返回 null。
  ///
  /// 读库与计票（每条尾段两次 stat）整段放在后台 isolate：全表读时 stat 次数随书量
  /// 线性增长，不能落在启动期的 UI isolate 上。
  static Future<AndroidLibraryDbWitness?> probe({
    required Directory supportRoot,
    required Directory anchoredRoot,
    required Directory otherRoot,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final String? path = await databasePathIn(supportRoot);
    if (path == null) return null;
    final String anchored = anchoredRoot.path;
    final String other = otherRoot.path;
    try {
      return await runIsolateWithRoots<AndroidLibraryDbWitness?>(() {
        final List<String>? paths = readStoredLibraryPathsSync(path);
        if (paths == null) return null;
        return tally(
          storedPaths: paths,
          anchoredRoot: anchored,
          otherRoot: other,
          exists: pathExists,
        );
      }).timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    }
  }

  @override
  String toString() =>
      'sampled=$sampled onlyInAnchored=$onlyInAnchored onlyInOther=$onlyInOther';
}
