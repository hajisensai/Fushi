// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/tool/**
// tests-for-changes: native/fushi_fsrs/src/**
// tests-for-changes: packages/fushi_engine/lib/srs/**
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/tool/**
// tests-for-changes: tool/**
// tests-for-changes: packages/*/*
// SRS 事件库归 Rust 的 srs.db（docs/specs/2026-10-23-srs-rust-store.md §1 / §6）：
//
// 1. srs_* 表名（代码，不算注释）只许出现在老形态兼容代码里：主库迁移阶梯、一次性搬迁、老形态备份——它们碰的
//    是 fushi.db 里的旧表。srs.db 的表结构与 SQL 只在内核里（native/fushi_fsrs/src/store/schema.rs、reads.rs）：
//    Dart 读 srs.db 只发读命令（packages/fushi_engine/lib/srs/srs_reads.dart），写只发内核命令。
// 2. Dart 侧没有 srs.db 的 SQL 句柄：srs.db 上的 Drift 视图（SrsDatabase / srsIdType / 执行器）与 Rust 只读会话
//    （SrsCore.beginRead / SrsReadSession）已删，不许回来；只读调试查询 SrsCore.debugQuery 只许测试用。
// 3. 主库的 Drift 声明（tables.dart / @DriftDatabase 清单）不得再声明 Srs* 表。
// 4. Rust 源码（代码，不算注释）不得出现 `fushi.db`：Rust 绝不打开主库。
//
// 新增白名单条目要说明它为什么必须直接碰表名。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';
import '../helpers/source_guard.dart';

/// srs.db 的 SRS 表：9 张老表（与 fushi_core `kLegacySrsTableDdl` 的键相同）+ srs.db 自己的有效复习投影。
const List<String> _kSrsTables = <String>[
  'srs_entities',
  'srs_field_edits',
  'srs_review_logs',
  'srs_unknown_events',
  'srs_event_local',
  'srs_local_state',
  'srs_sent_batches',
  'srs_notes_cache',
  'srs_cards_cache',
  'srs_stat_reviews',
];

final Set<String> _kSrsTableSet = _kSrsTables.toSet();

bool _isWordChar(int u) =>
    (u >= 0x61 && u <= 0x7A) ||
    (u >= 0x41 && u <= 0x5A) ||
    (u >= 0x30 && u <= 0x39) ||
    u == 0x5F;

/// [text] 里是否以整词（`\b...\b`）出现任一 SRS 表名。
bool _containsSrsTableWord(String text) {
  int i = 0;
  final int n = text.length;
  while (i < n) {
    if (!_isWordChar(text.codeUnitAt(i))) {
      i++;
      continue;
    }
    final int start = i;
    while (i < n && _isWordChar(text.codeUnitAt(i))) {
      i++;
    }
    if (_kSrsTableSet.contains(text.substring(start, i))) return true;
  }
  return false;
}

/// 按语法树找 [unit] 中首次在代码或字符串字面量里出现 SRS 表名的行号（1 起；注释不算）。
int? _firstSrsTableLine(CompilationUnit unit) {
  int? minOffset;
  void note(int offset) {
    if (minOffset == null || offset < minOffset!) minOffset = offset;
  }

  for (final SimpleStringLiteral s in nodesOf<SimpleStringLiteral>(unit)) {
    if (_containsSrsTableWord(s.value)) note(s.offset);
  }
  for (final InterpolationString s in nodesOf<InterpolationString>(unit)) {
    if (_containsSrsTableWord(s.value)) note(s.offset);
  }
  for (final AdjacentStrings s in nodesOf<AdjacentStrings>(unit)) {
    final String? value = s.stringValue;
    if (value != null && _containsSrsTableWord(value)) note(s.offset);
  }
  // 标识符按 token 认：声明名、形参名、类型名都是 Token，不是 SimpleIdentifier 节点。
  for (Token t = unit.beginToken; !t.isEof; t = t.next!) {
    if (_kSrsTableSet.contains(t.lexeme)) note(t.offset);
  }
  if (minOffset == null) return null;
  return unit.lineInfo.getLocation(minOffset!).lineNumber;
}

/// 允许在代码里写 SRS 表名的文件（相对仓库根，`/` 分隔）→ 理由。都只碰 fushi.db 里老形态的旧表。
const Map<String, String> _kAllowed = <String, String>{
  // 主库迁移阶梯：老库仍按当年的形状建出旧表（kLegacySrsTableDdl），供一次性搬迁。
  'packages/fushi_core/lib/src/database/database.dart': '迁移阶梯',
  'packages/fushi_core/lib/src/database/database_srs.part.dart': '老表 DDL / 索引',
  // 主库残留协议 1 表的检测（只查 sqlite_master 有没有 srs_entities）：有就拒绝打开（SrsLegacyMainDatabasePending）。
  'packages/fushi_engine/lib/srs/srs_storage.dart': '老形态检测与导入',
  // 备份合并的老形态来源（SRS 表在备份主库里，ATTACH 进来读）。
  'packages/fushi_engine/lib/srs/srs_backup_merge.dart': '老形态备份来源',
  // 通用备份里老形态（SRS 表还在主库 / 老备份主库条目里）的唯一处置点。
  'fushi/lib/src/sync/backup_srs_tables.dart': '老形态备份兼容',
};

/// srs.db 的 Drift 视图、Dart 侧 SQL 执行器与 Rust 只读会话的名字（已删；出现即回退）。
final RegExp _kSrsDbSqlHandle = RegExp(
  r'\b(?:SrsDatabase|srsIdType|SrsIdType|srsInlineExecutor|srsDatabaseConnection|'
  r'SrsInlineExecutor|SrsReadOnlyExecutor|kSrsReadOnlyExecutor|'
  r'kSrsNotSnapshotQuery|execQuery|snapshotQuery|'
  r'beginRead|SrsReadSession|readQuery)\b|srs_database_executor\.dart',
);

/// [SrsCore.debugQuery] 的调用（定义处 `debugQuery(` 前面没有 `.`，不算）。
final RegExp _kDebugQueryCall = RegExp(r'\.debugQuery\(');

/// 仓库根（测试在 fushi/ 下跑）。
final Directory _repo = Directory.current.parent;

String _rel(File f) =>
    p.relative(f.path, from: _repo.path).replaceAll(r'\', '/');

/// 语料路径（相对 `fushi/`）→ 相对仓库根的路径。
String _corpusRel(SourceFile f) => f.path.startsWith('../')
    ? f.path.substring('../'.length)
    : 'fushi/${f.path}';

Iterable<File> _dartFiles(Directory root) => root
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart'));

/// 掩掉 Rust 的注释（`//`、`///`、`//!`、`/* */` 与 Dart 同形，共用 [maskComments]）。
String _maskRustComments(String src) => maskComments(src);

void main() {
  test('srs_* 表名只出现在老形态兼容代码里（srs.db 的 SQL 只在内核）', () {
    final List<String> offenders = <String>[];
    final Set<String> seenAllowed = <String>{};
    int scanned = 0;
    for (final SourceFile f in productDartSources()) {
      scanned++;
      if (!mentionsAny(f.text, _kSrsTables)) continue;
      final int? line = _firstSrsTableLine(f.unit);
      if (line == null) continue;
      final String rel = _corpusRel(f);
      if (_kAllowed.containsKey(rel)) {
        seenAllowed.add(rel);
        continue;
      }
      offenders.add('$rel:$line');
    }
    expect(scanned, greaterThan(1000), reason: '扫描面不对（cwd 应是 fushi/）');
    expect(offenders, isEmpty, reason: '这些文件直接写了 SRS 表名：$offenders');
    // 白名单不留死条目：文件删了 / 不再碰表名时一并删掉，免得把后来者的绕行合法化。
    expect(
      _kAllowed.keys.toSet().difference(seenAllowed),
      isEmpty,
      reason: '白名单里有已不碰 SRS 表名的文件',
    );
  });

  test('Dart 侧没有 srs.db 的 SQL 句柄（Drift 视图 / 执行器已删）', () {
    final List<String> offenders = <String>[
      for (final SourceFile f in productDartSources())
        if (_kSrsDbSqlHandle.hasMatch(f.masked)) _corpusRel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          'srs.db 的读走内核读命令（srs_reads.dart），写走内核命令；'
          '不许在 Dart 侧再接 SQL：$offenders',
    );
    expect(
      File(
        p.join(
          _repo.path,
          'packages',
          'fushi_engine',
          'lib',
          'srs',
          'srs_reads.dart',
        ),
      ).existsSync(),
      isTrue,
    );
  });

  test('SRS 子系统不用 Dart 的 sqlite3 开库（srs.db 只由 Rust 打开）', () {
    // apkg/ 打开的是 Anki 的 .anki2 / collection 文件（不是 srs.db），照常用 Dart 的 sqlite3。
    final Directory srs = Directory(
      p.join(_repo.path, 'packages', 'fushi_engine', 'lib', 'srs'),
    );
    final List<String> offenders = <String>[
      for (final File f in _dartFiles(srs))
        if (!_rel(f).contains('/srs/apkg/') &&
            maskComments(
              f.readAsStringSync(),
            ).contains("import 'package:sqlite3/"))
          _rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '要读 srs.db 就加内核读命令（native/fushi_fsrs/src/store/reads.rs，Dart 侧 srs_reads.dart）：'
          '两份 SQLite 同开一个文件会在 POSIX 上互相清掉文件锁。$offenders',
    );
  });

  test('SrsCore.debugQuery（srs.db 上的只读 SQL）只出现在测试文件里', () {
    // 产品代码、工具、服务端读 srs.db 一律走内核读命令；debugQuery 只给测试断言库里的行。
    // app 与各包的 lib 走共享语料；仓库 tool/、各处 tool/ 与 bin/ 不在语料的根里，照旧自己列。
    final List<Directory> roots = <Directory>[
      Directory(p.join(_repo.path, 'tool')),
      for (final String sub in <String>['tool', 'bin'])
        Directory(p.join(_repo.path, 'fushi', sub)),
      for (final FileSystemEntity e in Directory(
        p.join(_repo.path, 'packages'),
      ).listSync())
        if (e is Directory)
          for (final String sub in <String>['tool', 'bin'])
            Directory(p.join(e.path, sub)),
    ];
    int scanned = 0;
    final List<String> offenders = <String>[];
    for (final SourceFile f in productDartSources()) {
      scanned++;
      if (_kDebugQueryCall.hasMatch(f.masked)) offenders.add(_corpusRel(f));
    }
    for (final Directory root in roots) {
      if (!root.existsSync()) continue;
      for (final File f in _dartFiles(root)) {
        scanned++;
        if (_kDebugQueryCall.hasMatch(maskComments(f.readAsStringSync()))) {
          offenders.add(_rel(f));
        }
      }
    }
    expect(scanned, greaterThan(1000), reason: '扫描面不对（cwd 应是 fushi/）');
    expect(
      offenders,
      isEmpty,
      reason: 'debugQuery 只许测试用；要读 srs.db 就加内核读命令（store/reads.rs）：$offenders',
    );
  });

  test('主库的 Drift 声明里没有 Srs* 表', () {
    final String tables = File(
      p.join(
        _repo.path,
        'packages',
        'fushi_core',
        'lib',
        'src',
        'database',
        'tables.dart',
      ),
    ).readAsStringSync();
    expect(
      RegExp(r'class\s+Srs\w*\s+extends\s+Table').hasMatch(tables),
      isFalse,
      reason: 'SRS 表归 srs.db（表结构只在内核 store/schema.rs），不进主库 schema',
    );
    // 按语法树取 `@DriftDatabase(tables: [...])` 的元素（注释掉的表名不是 AST 节点）。
    final DartSource database = DartSource.file(
      p.join(
        _repo.path,
        'packages',
        'fushi_core',
        'lib',
        'src',
        'database',
        'database.dart',
      ),
    );
    final List<Expression> tableLists = <Expression>[
      for (final Annotation a in nodesOf<Annotation>(database.unit))
        if (a.name.name == 'DriftDatabase')
          for (final Argument arg
              in a.arguments?.arguments ?? const <Argument>[])
            if (arg is NamedArgument && arg.name.lexeme == 'tables')
              arg.argumentExpression,
    ];
    expect(
      tableLists,
      hasLength(1),
      reason: '找不到 FushiDatabase 的 @DriftDatabase 清单',
    );
    final List<String> srsTables = <String>[
      for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(
        tableLists.single,
      ))
        if (id.thisOrAncestorOfType<Comment>() == null &&
            id.name.startsWith('Srs'))
          id.name,
    ];
    expect(
      srsTables,
      isEmpty,
      reason: 'FushiDatabase 的 @DriftDatabase 清单不得包含 Srs* 表',
    );
  });

  test('Rust 的 fushi_fsrs 源码（不算注释）不出现 fushi.db', () {
    final Directory src = Directory(
      p.join(_repo.path, 'native', 'fushi_fsrs', 'src'),
    );
    final List<File> rust = src
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.rs'))
        .toList();
    expect(rust, isNotEmpty);
    final List<String> offenders = <String>[
      for (final File f in rust)
        if (_maskRustComments(f.readAsStringSync()).contains('fushi.db'))
          _rel(f),
    ];
    expect(offenders, isEmpty, reason: 'Rust 绝不打开主库：$offenders');
  });

  test('变异自检：守卫的匹配器确实认得出违规写法', () {
    expect(
      _firstSrsTableLine(
        DartSource(
          "void f() { customSelect('SELECT * FROM srs_entities'); }",
        ).unit,
      ),
      1,
    );
    expect(
      _firstSrsTableLine(
        DartSource("const String idx = 'srs_entities_profile_kind';").unit,
      ),
      isNull,
      reason: '索引名不是表名',
    );
    expect(
      _firstSrsTableLine(
        DartSource('/// reads srs_entities\nfinal int x = 1;').unit,
      ),
      isNull,
      reason: '注释里提到表名不算',
    );
    expect(_kSrsDbSqlHandle.hasMatch('final SrsDatabase db;'), isTrue);
    expect(
      _kSrsDbSqlHandle.hasMatch("import 'srs_database_executor.dart';"),
      isTrue,
    );
    expect(_kSrsDbSqlHandle.hasMatch('SrsDatabaseFileName'), isFalse);
    expect(_kSrsDbSqlHandle.hasMatch('final s = core.beginRead();'), isTrue);
    expect(_kSrsDbSqlHandle.hasMatch('SrsReadSession session'), isTrue);
    expect(_kSrsDbSqlHandle.hasMatch('_b.readQuery,'), isTrue);
    expect(_kSrsDbSqlHandle.hasMatch('readQueryCount'), isFalse);
    expect(_kDebugQueryCall.hasMatch("core.debugQuery('SELECT 1')"), isTrue);
    expect(
      _kDebugQueryCall.hasMatch('List<Map<String, Object?>> debugQuery('),
      isFalse,
      reason: '定义处不算调用',
    );
    expect(
      _maskRustComments(
        '/// opens fushi.db\nlet p = "fushi.db";',
      ).contains('fushi.db'),
      isTrue,
    );
    expect(
      _maskRustComments(
        '//! never fushi.db\n/* fushi.db */ let x = 1;',
      ).contains('fushi.db'),
      isFalse,
    );
  });
}
