import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart' show kMinSupportedSchemaVersion;

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// TODO-2587 守卫：`tables.dart` 里 doc 声明的 schema 版本号，必须等于该表/列
/// **真正落地**的那条迁移的版本号。
///
/// 事故背景（PR#689 一次修了 4 处错标）：
///   - `ReadingHourlyLogs.format` doc 写 v65，实际是 v67 迁移；
///   - `VideoScrapeMeta.episodeNumber` 与 `collection_relations` doc 写 v65，
///     实际落 v66。
/// 根因就写在 `database.dart` 的 `if (from < 66)` 块自己的注释里：「原写作 v65，
/// 与 develop 已落地的 Mihon v65 撞号，顺延到 v66」。也就是说 **schema 号在开发
/// 中被顺延/改号时，只改了迁移侧**；表定义侧的 doc 是另一处独立维护的副本，此前
/// 没有任何东西保证两者一致。schema 注释是后人查「这列什么时候加的」的唯一去处，
/// 写错会把人送去看错的迁移阶梯。
///
/// ## 判据（窄而准，宁可漏报不可误报）
///
/// **声明侧**：只认 doc 里**明确写了版本号**的那些。doc 没写版本号的表/列**不**
/// 强制它写——那是另一件事，扩成「所有列都必须标版本」会立刻制造几百条误报，
/// 然后守卫就会被 allowlist 掏空。识别的两类形态见 [_declaredVersion]：
///   - **前缀形**：`schema vNN` / `onUpgrade vNN`（这两个前缀本身就把「NN 是迁移
///     号」说死了，后面跟什么都算声明）；
///   - **标点形**：`vNN` 后面（跳空格）紧跟子句标点，例如 `v67：…` /
///     `（schema v61，BUG-1211）` / `（v66 / TODO-2491）` / `（漫画 OCR，v52）` /
///     `v49（首页活动时间轴）：`。
///
/// 明确**不算**声明（这些是叙事，不是「本列在此落地」）：
///   - `vNN 前` / `vNN 起` / `vNN 迁移统一为` / `自 vNN 起` —— 版本号后跟的是汉字，
///     标点形不命中；
///   - `v54~v64 的自动刮削` —— 区间号两侧被 [_kRangeNeighbours] 显式排除；
///   - `'v12345'`（vndb 条目 id）—— 版本号只收 1~2 位数字，且必须落在
///     `[1, 迁移阶梯最大号]` 区间内。
///
/// 每个 doc 块只取**第一个**够格的版本号：约定是「引入版本写在最前」，后面的多半
/// 是历史叙述。取全部会把叙述也拉进来。
///
/// **落地侧**：不靠注释，按语法树只读 `database.dart` `onUpgrade` 阶梯里的**代码**
/// （注释不是 AST 节点，不可能把「原写作 v65」这类注释喂进索引）：
///   - `m.createTable(x)` → 表 `x` 落地于本块的 vN；
///   - `m.addColumn(x, x.y)` / `TableMigration(x, newColumns: [x.y])` → 列
///     `x.y` 落地于 vN；
///   - 裸 SQL `ALTER TABLE t ADD COLUMN c` / `CREATE TABLE t`（早期几处历史列名
///     只有裸 SQL 形态）→ 按 snake_case 反查回 Dart 标识符。
/// 列的落地版本 = `addColumn` 版本 ?? 建表版本（随表一起生的列没有单独的 addColumn）。
/// 刻意**不**收 `columnTransformer:` —— 那是**改名**（v57 removed_at→deleted_at），
/// 不是列的诞生地；收了会把一堆老列错标成 v57。
///
/// **重建换列惯用形**（v82 起）：`CREATE TABLE <表>_vNN (…) … RENAME TO <表>` 的
/// create-copy-drop-rename 重建会在 vNN **诞生新列**（如 v82 把 bookmarks 的
/// book_key 换成 book_uid）。解析器把 `<表>_vNN` 记进 `tableRebuiltAt[<表>]`；
/// 比对时列声明命中其宿主表的某次重建版本也算说实话（不逐列解析重建 DDL 的列清
/// 单——「宁可漏报不可误报」，重建版本集合已足够把真话放行、把凭空编造的版本号
/// 拦下）。
///
/// ## 为什么守在 `fushi/test/` 而不是 `packages/fushi_core/test/`
///
/// 两个原因，都不是随手放的：
///   1. 共享词法掩码 `test/helpers/source_guard.dart` 属于 `fushi` 包的 test 根，
///      `fushi_core` 跨包 import 不到（也不能反向依赖 `fushi`）。本仓明文禁止
///      手写注释剥离（`test/tools/source_guard_adoption_test.dart`），在 core 包
///      内复制一份掩码实现正是它要防的事。
///   2. `packages/*/test` 只由 CI 的 `Run package tests` 覆盖，本地全量门
///      （`fushi/` 下的 `flutter_test_failures.dart`）根本跑不到它——这正是
///      BUG-1352 的成因，那条守卫（`package_schema_version_literal_guard_test.dart`）
///      的结论就是「schema 版本号的守卫留在 `fushi/test/database/`」。本条同理。
///
/// 只校验 `tables.dart`（源），不校验 `database.g.dart`：生成文件里的 doc 是
/// codegen 从 `tables.dart` 逐字复制的**派生副本**，源头改对了它必然跟着对，
/// 单独再断言一遍只会在同一个缺陷上报两次，还把守卫绑死在 codegen 输出格式上。
///
/// flutter test 的 cwd 是 `fushi` 包根。
void main() {
  const String tablesPath =
      '../packages/fushi_core/lib/src/database/tables.dart';
  const String databasePath =
      '../packages/fushi_core/lib/src/database/database.dart';

  late final _TableModel model;
  late final _MigrationIndex index;
  late final List<_DocDeclaration> declarations;

  setUpAll(() {
    model = _TableModel.parse(File(tablesPath).readAsStringSync());
    index = _MigrationIndex.parse(File(databasePath).readAsStringSync(), model);
    declarations = model.declarations(maxVersion: index.maxVersion);
  });

  test('tables.dart 结构解析可信（扫不到表/列必须红，不能静默变空集）', () {
    expect(
      model.tables.length,
      greaterThan(50),
      reason: '只解析出 ${model.tables.length} 张表定义',
    );
    expect(
      model.columnCount,
      greaterThan(200),
      reason: '只解析出 ${model.columnCount} 个列 getter',
    );
    // 访问器命名（类名首字母小写）是落地侧索引的连接键，错了整条守卫就对不上。
    expect(_TableModel.accessorOf('ReadingHourlyLogs'), 'readingHourlyLogs');
  });

  test('迁移阶梯解析出的落地索引本身可信（扫描失效必须红）', () {
    // 阶梯从 v2 一路排到当前 schemaVersion。任何一项塌成 0 都说明解析器坏了，
    // 而不是「仓库真的没有迁移」——那种情况下后面的比对会全绿，是最典型的假绿。
    expect(
      index.maxVersion,
      greaterThanOrEqualTo(67),
      reason: '没解析到 v67 及以后的迁移块，onUpgrade 阶梯的形状变了',
    );
    expect(
      index.tableCreatedAt.length,
      greaterThan(30),
      reason: 'createTable 只扫到 ${index.tableCreatedAt.length} 张表',
    );
    expect(
      index.columnAddedAt.length,
      greaterThan(15),
      reason: 'addColumn/newColumns 只扫到 ${index.columnAddedAt.length} 列',
    );

    // 三条已知锚点，覆盖三种落地形态；解析器一旦漂移，这里先红并指明是哪一种。
    // 锚点都取最低 schema 门槛（kMinSupportedSchemaVersion）以上仍在阶梯里的步：
    // 门槛以下的台阶已整体删除，那里的表/列在索引里本就查不到。
    expect(
      index.tableCreatedAt['mediaOpenHistory'],
      80,
      reason: 'createTable 形态',
    );
    // （原锚点 v85 的 videoBooks.lastPlayedAt 已随 v183 H1 从表定义删掉，v85 台阶改写死
    // DDL，不再是 addColumn 形态。）
    expect(
      index.columnAddedAt['videoBooks.language'],
      88,
      reason: 'addColumn 形态',
    );
    expect(
      index.columnAddedAt['galgameSessions.gameTitle'],
      113,
      reason: 'TableMigration(newColumns:) 形态',
    );
    expect(
      index.tableCreatedAt.keys,
      isNot(contains('collectionRelations')),
      reason:
          'v66 台阶已随最低 schema 门槛删除；还能扫到说明门槛以下的阶梯'
          '没删干净（或解析器把注释当成了代码）',
    );

    // columnTransformer 是**改名**不是诞生：v57 把 removed_at 改叫 deleted_at，
    // 该列真正的诞生地是建表的 v40。收错会让一堆老列被错标成 v57。
    expect(
      index.columnAddedAt.containsKey('collectionMemberTombstones.deletedAt'),
      isFalse,
      reason: 'columnTransformer（改名）不得被当成列的落地点',
    );

    // 重建换列惯用形锚点：v82 `CREATE TABLE bookmarks_v82` / v83
    // `CREATE TABLE shelf_entries_v83` 必须被认成对应表的重建版本；解析器漂移
    // 这里先红（否则 bookmarks.bookUid 这类「重建时诞生的列」的 doc 会被误报）。
    expect(
      index.tableRebuiltAt['bookmarks'],
      contains(82),
      reason: 'v82 重建（book_key→book_uid 换列）形态',
    );
    expect(
      index.tableRebuiltAt['shelfEntries'],
      contains(83),
      reason: 'v83 重建（epub entryKey 换 uid）形态',
    );
    expect(
      index.tableRebuiltAt['mediaCollectionItems'],
      contains(83),
      reason: 'v83 重建形态',
    );
  });

  test('迁移台阶一律写成 due(N)：阶梯测试能停在被测那一版（BUG-5790）', () {
    // 裸 `if (from < N)` 不看本次目标版 `to`：测试用 migrateToVersion 把阶梯停在旧版时
    // 它照跑，阶梯测试就又会一路走进只认真实 v182 形状的 v183。
    expect(
      _MigrationIndex.rawFromHeads(File(databasePath).readAsStringSync()),
      isEmpty,
      reason: 'onUpgrade 里的台阶头要写 `if (due(N))`，不要写 `if (from < N)`',
    );
    // 自检：锁包装层与阶梯同在时，判据认得出阶梯里的裸台阶头、不被包装层带偏。
    expect(
      _MigrationIndex.rawFromHeads('''
class FushiDatabase {
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (m, from, to) => lock(() => _upgradeLadderMigration.onUpgrade(m, from, to)),
  );
  MigrationStrategy get _upgradeLadderMigration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      bool due(int version) => from < version && version <= to;
      if (due(7)) {}
      if (from < 9) {}
    },
  );
}
'''),
      <String>['from < 9'],
    );
  });

  test('tables.dart 里确实有一批 doc 声明了版本号（判据塌成空集必须红）', () {
    expect(
      declarations.length,
      greaterThanOrEqualTo(15),
      reason:
          '只识别出 ${declarations.length} 条版本声明，声明识别器塌了；'
          '守卫会退化成永远绿的摆设',
    );

    final Map<String, _DocDeclaration> bySymbol = <String, _DocDeclaration>{
      for (final _DocDeclaration d in declarations) d.symbol: d,
    };

    // 三种书写形态各留一个锚点：前缀形 / 句首标点形 / 括号内标点形。
    expect(
      bySymbol['mediaCollections.coverPath']?.version,
      61,
      reason: '前缀形 `（schema v61，BUG-1211）`',
    );
    expect(
      bySymbol['readingHourlyLogs.format']?.version,
      67,
      reason: '句首标点形 `v67：…`',
    );
    expect(
      bySymbol['videoScrapeMeta.episodeNumber']?.version,
      66,
      reason: '括号内标点形 `（v66 / TODO-2491）`',
    );

    // 反向锚点：叙述性提法不得被误收，否则守卫会去误伤本来正确的注释。
    // `VideoBookTagMappings.bookUid` 的 doc 只写「v57 起与被引列同名」——那是
    // 改名叙述，该列真正诞生于建表的 v22，误收就会当场误报。
    expect(
      bySymbol.containsKey('videoBookTagMappings.bookUid'),
      isFalse,
      reason: '`vNN 起…` 是叙述不是声明，不得被识别成版本声明',
    );
    expect(
      bySymbol.containsKey('epubBooks.importedAt'),
      isFalse,
      reason: '`vNN 前是…` / `vNN 迁移统一为…` 是叙述不是声明',
    );
  });

  test('doc 声明的 schema 版本号 == 该表/列真正落地的迁移版本', () {
    final List<String> offenders = <String>[];
    int checked = 0;

    for (final _DocDeclaration d in declarations) {
      // 门槛以下的台阶已整体删除（库低于 kMinSupportedSchemaVersion 直接拒绝打开），
      // 这些 doc 版本号是历史事实、已无落地点可比对；只比对门槛及以上的声明。
      if (d.version < kMinSupportedSchemaVersion) continue;
      final int? actual = index.landedVersionOf(d.symbol);
      final int dot = d.symbol.indexOf('.');
      final String table = dot < 0 ? d.symbol : d.symbol.substring(0, dot);
      // 重建换列：列在宿主表的 create-copy-drop-rename 重建里诞生（如 v82 的
      // bookmarks.bookUid）。doc 声明命中该表的某次重建版本 = 说实话，放行。宿主表
      // 的建表台阶在门槛以下已删除时 [actual] 为 null，重建版本仍是唯一落地点。
      final bool landedByRebuild =
          dot >= 0 &&
          (index.tableRebuiltAt[table]?.contains(d.version) ?? false);
      if (actual == null && landedByRebuild) {
        checked++;
        continue;
      }
      if (actual == null) {
        offenders.add(
          '$tablesPath:${d.line}  ${d.symbol} '
          'doc 声明 v${d.version}，但迁移阶梯里根本找不到它的落地点'
          '（createTable / addColumn / newColumns / 裸 SQL 都没有）\n'
          '      doc: ${d.evidence}',
        );
        continue;
      }
      checked++;
      if (actual != d.version) {
        if (landedByRebuild) continue;
        offenders.add(
          '$tablesPath:${d.line}  ${d.symbol} '
          'doc 声明 v${d.version}，实际落地于 v$actual\n'
          '      doc: ${d.evidence}',
        );
      }
    }

    expect(
      checked,
      greaterThanOrEqualTo(15),
      reason: '只真正比对了 $checked 条声明，判据塌了',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'doc 版本号与迁移阶梯不一致。schema 注释是后人查「这列什么时候加的」'
          '的唯一去处，写错会把人送去看错的迁移块。\n'
          '**改 doc 让它说实话，不要改迁移代码**——迁移号已经发出去了，改它会让'
          '线上库的 user_version 对不上。\n违规位置：\n${offenders.join('\n')}',
    );
  });
}

// ---------------------------------------------------------------------------
// 声明侧：tables.dart 的结构 + doc 版本声明
// ---------------------------------------------------------------------------

/// 一处 doc 版本声明。
class _DocDeclaration {
  const _DocDeclaration({
    required this.symbol,
    required this.version,
    required this.line,
    required this.evidence,
  });

  /// `mediaCollections`（表）或 `mediaCollections.coverPath`（列）。
  final String symbol;
  final int version;

  /// 版本号所在的 1-based 行号。
  final int line;

  /// 出证用的原文片段。
  final String evidence;
}

/// 一段紧贴声明上方的注释块（原文 + 每行的 1-based 行号）。
class _DocBlock {
  const _DocBlock(this.lines, this.firstLine);

  /// 已剥掉 `///` / `//` 前缀的注释正文，自上而下。
  final List<String> lines;

  /// [lines] 第一行在文件里的 1-based 行号。
  final int firstLine;
}

/// drift 列类型名（排除 `uniqueKeys` / `primaryKey` / `tableName`）。
const Set<String> _kColumnTypes = <String>{
  'IntColumn',
  'TextColumn',
  'BoolColumn',
  'RealColumn',
  'DateTimeColumn',
  'BlobColumn',
};

/// 剥掉已确认注释行的前导空白、连续 `/` 与紧跟的一个空格。
String _stripCommentMarker(String line) {
  int i = 0;
  while (i < line.length &&
      (line.codeUnitAt(i) == 0x20 || line.codeUnitAt(i) == 0x09)) {
    i++;
  }
  final int slashStart = i;
  while (i < line.length && line.codeUnitAt(i) == 0x2F) {
    i++;
  }
  if (i == slashStart) return line;
  if (i < line.length && line.codeUnitAt(i) == 0x20) i++;
  return line.substring(i);
}

/// `tables.dart` 的结构模型：表类 → 访问器 / 列 getter / 各自的 doc 块。
class _TableModel {
  _TableModel._(this.tables, this._tableDocs, this._columnDocs);

  /// 表类名，按出现顺序。
  final List<String> tables;
  final Map<String, _DocBlock> _tableDocs;

  /// 表类名 → (列 getter 名 → doc 块)。
  final Map<String, Map<String, _DocBlock>> _columnDocs;

  int get columnCount => _columnDocs.values.fold(
    0,
    (int a, Map<String, _DocBlock> m) => a + m.length,
  );

  /// drift 生成的表访问器名：类名首字母小写。
  static String accessorOf(String className) =>
      className[0].toLowerCase() + className.substring(1);

  /// `ReaderPositions` → `reader_positions`；`ttuCharOffset` → `ttu_char_offset`。
  static String snakeOf(String camel) {
    final StringBuffer buf = StringBuffer();
    for (int i = 0; i < camel.length; i++) {
      final int code = camel.codeUnitAt(i);
      final bool isUpper = code >= 0x41 && code <= 0x5A;
      if (isUpper && i > 0) {
        final int prev = camel.codeUnitAt(i - 1);
        final bool prevLowerOrDigit =
            (prev >= 0x61 && prev <= 0x7A) || (prev >= 0x30 && prev <= 0x39);
        if (prevLowerOrDigit) buf.write('_');
      }
      buf.writeCharCode(isUpper ? code + 0x20 : code);
    }
    return buf.toString();
  }

  /// snake 表名 → 表类名。裸 SQL 反查用。
  Map<String, String> get snakeTables => <String, String>{
    for (final String t in tables) snakeOf(t): t,
  };

  /// 表类名 → (snake 列名 → 列 getter 名)。裸 SQL 反查用。
  Map<String, Map<String, String>> get snakeColumns =>
      <String, Map<String, String>>{
        for (final MapEntry<String, Map<String, _DocBlock>> e
            in _columnDocs.entries)
          e.key: <String, String>{
            for (final String g in e.value.keys) snakeOf(g): g,
          },
      };

  static _TableModel parse(String src) {
    final String text = src.replaceAll('\r\n', '\n');
    final List<String> raw = text.split('\n');
    // 谁是「纯注释行」由共享词法掩码判定：掩码后只剩空白、原文却非空 ⇒ 整行是
    // 注释。手写「trimLeft 后以斜杠开头」剥不掉 `/* */` 与行尾注释，本仓明令禁用。
    final List<String> masked = maskComments(text).split('\n');
    final List<bool> isComment = <bool>[
      for (int i = 0; i < raw.length; i++)
        masked[i].trim().isEmpty && raw[i].trim().isNotEmpty,
    ];

    /// 从 [at]（0-based）上方收集紧贴的注释块；[skipAnnotations] 为真时先跳过
    /// `@DataClassName(...)` 这类注解行。
    _DocBlock docAbove(int at, {required bool skipAnnotations}) {
      int j = at - 1;
      if (skipAnnotations) {
        while (j >= 0 &&
            !isComment[j] &&
            masked[j].trimLeft().startsWith('@') &&
            masked[j].trim().isNotEmpty) {
          j--;
        }
      }
      final List<String> collected = <String>[];
      while (j >= 0 && isComment[j]) {
        collected.add(_stripCommentMarker(raw[j]));
        j--;
      }
      return _DocBlock(collected.reversed.toList(), j + 2);
    }

    final CompilationUnit unit = parseString(
      content: text,
      throwIfDiagnostics: false,
    ).unit;

    final List<String> tables = <String>[];
    final Map<String, _DocBlock> tableDocs = <String, _DocBlock>{};
    final Map<String, Map<String, _DocBlock>> columnDocs =
        <String, Map<String, _DocBlock>>{};

    for (final CompilationUnitMember decl in unit.declarations) {
      if (decl is! ClassDeclaration) continue;
      if (decl.extendsClause?.superclass.name.lexeme != 'Table') continue;
      final String clsName = decl.namePart.typeName.lexeme;
      final int clsLine =
          unit.lineInfo
              .getLocation(decl.firstTokenAfterCommentAndMetadata.offset)
              .lineNumber -
          1;
      tables.add(clsName);
      tableDocs[clsName] = docAbove(clsLine, skipAnnotations: true);
      final Map<String, _DocBlock> cols = <String, _DocBlock>{};
      columnDocs[clsName] = cols;
      for (final ClassMember member in decl.body.members) {
        if (member is! MethodDeclaration) continue;
        if (!member.isGetter || member.body is! ExpressionFunctionBody) {
          continue;
        }
        final TypeAnnotation? ret = member.returnType;
        if (ret is! NamedType || !_kColumnTypes.contains(ret.name.lexeme)) {
          continue;
        }
        final int colLine =
            unit.lineInfo
                .getLocation(member.firstTokenAfterCommentAndMetadata.offset)
                .lineNumber -
            1;
        cols[member.name.lexeme] = docAbove(colLine, skipAnnotations: false);
      }
    }

    return _TableModel._(tables, tableDocs, columnDocs);
  }

  /// 全部够格的 doc 版本声明。
  List<_DocDeclaration> declarations({required int maxVersion}) {
    final List<_DocDeclaration> out = <_DocDeclaration>[];

    void scan(String symbol, _DocBlock block) {
      for (int i = 0; i < block.lines.length; i++) {
        final int? v = _declaredVersion(block.lines[i], maxVersion: maxVersion);
        if (v == null) continue;
        out.add(
          _DocDeclaration(
            symbol: symbol,
            version: v,
            line: block.firstLine + i,
            evidence: block.lines[i].trim(),
          ),
        );
        return; // 每块只取第一个够格的版本号。
      }
    }

    for (final String cls in tables) {
      final String accessor = accessorOf(cls);
      scan(accessor, _tableDocs[cls]!);
      for (final MapEntry<String, _DocBlock> e in _columnDocs[cls]!.entries) {
        scan('$accessor.${e.key}', e.value);
      }
    }
    return out;
  }
}

/// 版本号后面（跳空格）出现这些标点，才算「本处落地」的声明。
const String _kDeclarationFollowers = '：:，,、；;）)】]/（(';

/// 区间号的邻居：`v54~v64` 两端都不是声明。
const String _kRangeNeighbours = '~～-–—';

bool _isAsciiDigit(int code) => code >= 0x30 && code <= 0x39;

bool _isIdentChar(int code) =>
    (code >= 0x41 && code <= 0x5A) ||
    (code >= 0x61 && code <= 0x7A) ||
    _isAsciiDigit(code) ||
    code == 0x5F ||
    code == 0x24;

/// [text] 里第一个够格的 schema 版本声明；没有返回 null。
int? _declaredVersion(String text, {required int maxVersion}) {
  for (int i = 0; i < text.length; i++) {
    // `(?<![A-Za-z0-9_$])v(\d{1,2})(?![0-9])`
    if (text.codeUnitAt(i) != 0x76) continue;
    if (i > 0 && _isIdentChar(text.codeUnitAt(i - 1))) continue;
    int end = i + 1;
    int version = 0;
    while (end < text.length && _isAsciiDigit(text.codeUnitAt(end))) {
      version = version * 10 + (text.codeUnitAt(end) - 0x30);
      end++;
    }
    final int digits = end - (i + 1);
    if (digits < 1 || digits > 2) continue;
    if (version < 1 || version > maxVersion) continue;

    // 前一个非空白字符：区间号的右端（`v54~v64` 里的 v64）一律不算。
    int p = i - 1;
    while (p >= 0 && text[p] == ' ') {
      p--;
    }
    if (p >= 0 && _kRangeNeighbours.contains(text[p])) continue;

    // 后一个非空白字符：区间号的左端（`v54~v64` 里的 v54）一律不算。
    int q = end;
    while (q < text.length && text[q] == ' ') {
      q++;
    }
    final String follower = q < text.length ? text[q] : '';
    if (_kRangeNeighbours.contains(follower)) continue;

    // 前缀形：`schema vNN` / `onUpgrade vNN` 把「NN 是迁移号」说死了。
    final String before = text.substring(0, i).trimRight();
    if (before.endsWith('schema') || before.endsWith('onUpgrade')) {
      return version;
    }
    // 标点形：版本号后面紧跟子句标点。跟汉字（`v57 前` / `v39 起` /
    // `v57 迁移统一为`）一律是叙述，不算声明。
    if (follower.isNotEmpty && _kDeclarationFollowers.contains(follower)) {
      return version;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// 落地侧：onUpgrade 阶梯索引
// ---------------------------------------------------------------------------

class _MigrationIndex {
  _MigrationIndex._(
    this.tableCreatedAt,
    this.columnAddedAt,
    this.tableRebuiltAt,
    this.maxVersion,
  );

  /// drift 表访问器（`mediaCollections`）→ createTable 所在的迁移版本。
  final Map<String, int> tableCreatedAt;

  /// `表访问器.列 getter`（`mediaCollections.coverPath`）→ addColumn 所在版本。
  final Map<String, int> columnAddedAt;

  /// 表访问器 → create-copy-drop-rename 重建（`CREATE TABLE <表>_vNN`）发生的
  /// 版本集合。重建时可整体换列（v82 bookmarks book_key→book_uid），列 doc 声明
  /// 命中重建版本视为落地属实。
  final Map<String, Set<int>> tableRebuiltAt;

  final int maxVersion;

  /// `符号`（`mediaCollections` 或 `mediaCollections.coverPath`）真正落地的版本。
  ///
  /// 列优先取 addColumn；随表一起生的列没有自己的 addColumn，落地版本即建表版本。
  int? landedVersionOf(String symbol) {
    final int? added = columnAddedAt[symbol];
    if (added != null) return added;
    final int dot = symbol.indexOf('.');
    return tableCreatedAt[dot < 0 ? symbol : symbol.substring(0, dot)];
  }

  /// 阶梯里还写成裸 `from < N`（N 为整数字面量）的台阶判据（应为空）：这种台阶不看
  /// 本次目标版 `to`，测试把阶梯停在旧版时它照跑，阶梯测试就测不准（BUG-5790）。
  /// 按语法树取阶梯（`_upgradeLadderMigration` 里那个 `onUpgrade:` 闭包）里的比较表达式：
  /// `due(N)` 自身的 `from < version`（右侧是形参）与 `kMinSupportedSchemaVersion` 门槛
  /// 不是字面量，不算；注释里的 `from < 87` 不是 AST 节点，不算。`migration` getter 里
  /// 还有一个 `onUpgrade:`（把整条阶梯包进跨进程升级锁，d249ec8），它不含台阶，不看。
  static List<String> rawFromHeads(String databaseSrc) => <String>[
    for (final BinaryExpression e in nodesOf<BinaryExpression>(
      _ladderOnUpgrade(DartSource(databaseSrc)),
    ))
      if (e.operator.lexeme == '<' &&
          e.leftOperand is SimpleIdentifier &&
          (e.leftOperand as SimpleIdentifier).name == 'from' &&
          e.rightOperand is IntegerLiteral)
        e.toSource(),
  ];

  /// `_upgradeLadderMigration` 里唯一的 `onUpgrade:` 实参（阶梯闭包）。
  static Expression _ladderOnUpgrade(DartSource source) {
    final List<NamedArgument> found = <NamedArgument>[
      for (final NamedArgument a in nodesOf<NamedArgument>(
        source.body('_upgradeLadderMigration'),
      ))
        if (a.name.lexeme == 'onUpgrade') a,
    ];
    expect(found, hasLength(1), reason: '阶梯 getter 里应恰有一个 onUpgrade:');
    return found.single.argumentExpression;
  }

  /// 识别 `due(N)` 以及 `due(N) && ...` 形式的台阶头，返回版本号 `N`。
  static int? _dueVersion(Expression expr) {
    switch (expr) {
      case ParenthesizedExpression():
        return _dueVersion(expr.expression);
      case BinaryExpression() when expr.operator.lexeme == '&&':
        return _dueVersion(expr.leftOperand);
      case MethodInvocation()
          when isBareCall(expr) && expr.methodName.name == 'due':
        final NodeList<Argument> args = expr.argumentList.arguments;
        if (args.length != 1 || args.first is NamedArgument) return null;
        final Expression arg = args.first.argumentExpression;
        return arg is IntegerLiteral ? arg.value : null;
      default:
        return null;
    }
  }

  /// 私有 `Future<void> _xxx(Migrator m) async` 辅助迁移方法。
  static bool _isMigratorHelper(MethodDeclaration m) {
    if (!m.name.lexeme.startsWith('_') || !m.body.isAsynchronous) return false;
    final NodeList<FormalParameter>? params = m.parameters?.parameters;
    if (params == null || params.length != 1) return false;
    final FormalParameter p = params.single;
    return p.name?.lexeme == 'm' &&
        nodesOf<NamedType>(p).any((NamedType t) => t.name.lexeme == 'Migrator');
  }

  /// `table.column` 形式的列访问。
  static (String, String)? _qualifiedColumn(Expression expr) {
    if (expr is PrefixedIdentifier) {
      return (expr.prefix.name, expr.identifier.name);
    }
    if (expr is PropertyAccess) {
      final Expression? recv = receiverOf(expr);
      if (recv is SimpleIdentifier) {
        return (recv.name, expr.propertyName.name);
      }
    }
    return null;
  }

  static bool _isMaximalSqlExpression(Expression expr) {
    final bool candidate =
        expr is StringLiteral ||
        (expr is BinaryExpression && expr.operator.lexeme == '+');
    if (!candidate) return false;
    final AstNode? parent = expr.parent;
    if (parent is AdjacentStrings) return false;
    if (parent is BinaryExpression && parent.operator.lexeme == '+') {
      return false;
    }
    return true;
  }

  /// 提取字符串字面量 / 相邻字符串 / `+` 拼接表达式里的静态 SQL 文本（插值占位为空格）。
  static String? _extractSqlText(Expression expr) {
    switch (expr) {
      case SimpleStringLiteral():
        return expr.value;
      case AdjacentStrings():
        final StringBuffer buf = StringBuffer();
        for (final StringLiteral part in expr.strings) {
          final String? text = _extractSqlText(part);
          if (text != null) buf.write(text);
        }
        return buf.toString();
      case StringInterpolation():
        final StringBuffer buf = StringBuffer();
        for (final InterpolationElement elem in expr.elements) {
          if (elem is InterpolationString) {
            buf.write(elem.value);
          } else {
            buf.write(' ');
          }
        }
        return buf.toString();
      case BinaryExpression() when expr.operator.lexeme == '+':
        final String? left = _extractSqlText(expr.leftOperand);
        final String? right = _extractSqlText(expr.rightOperand);
        if (left == null && right == null) return null;
        return '${left ?? ' '}${right ?? ' '}';
      default:
        return null;
    }
  }

  /// 按 `[A-Za-z0-9_]` 切出小写 SQL 词元。
  static List<String> _sqlTokens(String sql) {
    final List<String> out = <String>[];
    int start = -1;
    for (int i = 0; i <= sql.length; i++) {
      final bool isWord = i < sql.length && _isSqlWordChar(sql.codeUnitAt(i));
      if (isWord) {
        if (start < 0) start = i;
      } else if (start >= 0) {
        out.add(sql.substring(start, i).toLowerCase());
        start = -1;
      }
    }
    return out;
  }

  static bool _isSqlWordChar(int code) =>
      (code >= 0x41 && code <= 0x5A) ||
      (code >= 0x61 && code <= 0x7A) ||
      _isAsciiDigit(code) ||
      code == 0x5F;

  /// 重建换列惯用形的表名后缀：`bookmarks_v82` → 基表 `bookmarks`。
  static String? _stripRebuildSuffix(String raw) {
    int i = raw.length - 1;
    int digits = 0;
    while (i >= 0 && _isAsciiDigit(raw.codeUnitAt(i))) {
      digits++;
      i--;
    }
    if (digits == 0 || i < 2) return null;
    if (raw.codeUnitAt(i) != 0x76 || raw.codeUnitAt(i - 1) != 0x5F) {
      return null;
    }
    return raw.substring(0, i - 1);
  }

  static _MigrationIndex parse(String databaseSrc, _TableModel model) {
    final DartSource source = DartSource(databaseSrc);
    final CompilationUnit unit = source.unit;
    final Expression onUpgrade = _ladderOnUpgrade(source);

    // 收集私有辅助迁移方法（`Future<void> _ensureXxx(Migrator m) async`），
    // 台阶里调 `await _ensureXxx(m);` 时就地展开一层扫描其方法体。
    final Map<String, FunctionBody> migratorHelpers = <String, FunctionBody>{
      for (final MethodDeclaration m in nodesOf<MethodDeclaration>(unit))
        if (_isMigratorHelper(m)) m.name.lexeme: m.body,
    };

    final Map<String, String> snakeTables = model.snakeTables;
    final Map<String, Map<String, String>> snakeColumns = model.snakeColumns;

    final Map<String, int> tableCreatedAt = <String, int>{};
    final Map<String, int> columnAddedAt = <String, int>{};
    final Map<String, Set<int>> tableRebuiltAt = <String, Set<int>>{};

    void scanScope(AstNode scope, int version, {required bool inlineHelpers}) {
      void noteTable(String accessor) {
        final int? old = tableCreatedAt[accessor];
        if (old == null || version < old) tableCreatedAt[accessor] = version;
      }

      void noteColumn(String accessor, String getter) {
        final String key = '$accessor.$getter';
        final int? old = columnAddedAt[key];
        if (old == null || version < old) columnAddedAt[key] = version;
      }

      for (final MethodInvocation call in nodesOf<MethodInvocation>(scope)) {
        final Expression? recv = receiverOf(call);
        final NodeList<Argument> args = call.argumentList.arguments;
        if (recv is SimpleIdentifier && recv.name == 'm') {
          if (call.methodName.name == 'createTable' &&
              args.length == 1 &&
              args.first is! NamedArgument) {
            final Expression arg = args.first.argumentExpression;
            if (arg is SimpleIdentifier) noteTable(arg.name);
          } else if (call.methodName.name == 'addColumn' &&
              args.length == 2 &&
              args[0] is! NamedArgument &&
              args[1] is! NamedArgument) {
            final (String, String)? col = _qualifiedColumn(
              args[1].argumentExpression,
            );
            if (col != null) noteColumn(col.$1, col.$2);
          }
          continue;
        }
        if (inlineHelpers &&
            (isBareCall(call) || recv is ThisExpression) &&
            args.length == 1 &&
            args.first is! NamedArgument) {
          final Expression arg = args.first.argumentExpression;
          final FunctionBody? helperBody =
              migratorHelpers[call.methodName.name];
          if (helperBody != null &&
              arg is SimpleIdentifier &&
              arg.name == 'm') {
            scanScope(helperBody, version, inlineHelpers: false);
          }
        }
      }

      for (final NamedArgument arg in nodesOf<NamedArgument>(scope)) {
        if (arg.name.lexeme != 'newColumns') continue;
        final Expression expr = arg.argumentExpression;
        if (expr is! ListLiteral) continue;
        for (final CollectionElement elem in expr.elements) {
          if (elem is! Expression) continue;
          final (String, String)? col = _qualifiedColumn(elem);
          if (col != null) noteColumn(col.$1, col.$2);
        }
      }

      for (final Expression expr in nodesOf<Expression>(scope)) {
        if (!_isMaximalSqlExpression(expr)) continue;
        final String? sql = _extractSqlText(expr);
        if (sql == null) continue;
        final List<String> tokens = _sqlTokens(sql);
        for (int i = 0; i < tokens.length; i++) {
          if (tokens[i] == 'create' &&
              i + 2 < tokens.length &&
              tokens[i + 1] == 'table') {
            int nameIdx = i + 2;
            if (nameIdx + 3 < tokens.length &&
                tokens[nameIdx] == 'if' &&
                tokens[nameIdx + 1] == 'not' &&
                tokens[nameIdx + 2] == 'exists') {
              nameIdx += 3;
            }
            final String raw = tokens[nameIdx];
            final String? cls = snakeTables[raw];
            if (cls != null) {
              noteTable(_TableModel.accessorOf(cls));
              continue;
            }
            // 重建换列惯用形：`CREATE TABLE <表>_vNN`（随后 RENAME TO <表>）。
            // 按去掉 `_vNN` 后缀的基表名反查，命中则记该表在本块被重建。
            final String? baseName = _stripRebuildSuffix(raw);
            if (baseName != null) {
              final String? base = snakeTables[baseName];
              if (base != null) {
                (tableRebuiltAt[_TableModel.accessorOf(base)] ??= <int>{}).add(
                  version,
                );
              }
            }
          } else if (tokens[i] == 'alter' &&
              i + 5 < tokens.length &&
              tokens[i + 1] == 'table' &&
              tokens[i + 3] == 'add' &&
              tokens[i + 4] == 'column') {
            final String? cls = snakeTables[tokens[i + 2]];
            if (cls == null) continue;
            final String? getter = snakeColumns[cls]?[tokens[i + 5]];
            if (getter != null) {
              noteColumn(_TableModel.accessorOf(cls), getter);
            }
          }
        }
      }
    }

    int maxVersion = 0;
    for (final IfStatement stmt in nodesOf<IfStatement>(onUpgrade)) {
      final int? version = _dueVersion(stmt.expression);
      if (version == null) continue;
      if (version > maxVersion) maxVersion = version;
      scanScope(stmt.thenStatement, version, inlineHelpers: true);
    }

    return _MigrationIndex._(
      tableCreatedAt,
      columnAddedAt,
      tableRebuiltAt,
      maxVersion,
    );
  }
}
