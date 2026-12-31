import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/commands/settings_ops_commands.dart'
    show ankiSyncClientCommands;
import 'package:fushi_cli/src/ops/specs/anki_card_ops.dart';
import 'package:fushi_cli/src/ops/specs/dictionary_ops.dart';

/// dictionary 域命令（app 侧路由见 `fushi/lib/src/ops/ctl_dictionary_routes.dart`）。
///
/// - `fushi_cli dict …`：词典仓库（列出 / 开关 / 排序 / 删除 / 导入 / 在线更新）、结构化查词，
///   以及按键表检索词头（`headwords`）/ 按词头取整条词条（`article`，声明在
///   `ops/specs/dictionary_ops.dart`）。
/// - `fushi_cli anki …`：Anki 状态、牌组 / 笔记类型、制卡、查找 / 修改 / 删除已有的卡（声明在
///   `ops/specs/anki_card_ops.dart`）、查重、同步。
const List<CtlCommandGroup> dictionaryCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'dict',
    summary: '词典管理与查词',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出已安装词典（按类型、顺序）',
        configure: _configureDictLs,
        build: _buildDictLs,
        render: _renderDictLs,
      ),
      CtlCommandSpec(
        name: 'enable',
        summary: '启用词典（查词结果里显示）',
        usage: '<name>',
        build: _buildDictEnable,
        render: _renderDictOne,
      ),
      CtlCommandSpec(
        name: 'disable',
        summary: '停用词典（查词结果里隐藏）',
        usage: '<name>',
        build: _buildDictDisable,
        render: _renderDictOne,
      ),
      CtlCommandSpec(
        name: 'order',
        summary: '把词典移到同类型分区里的第 N 位（1 起算）',
        usage: '<name> <position>',
        build: _buildDictOrder,
        render: _renderDictOne,
      ),
      CtlCommandSpec(
        name: 'kanji-enable',
        summary: '启用混合词典的汉字部分（「汉字」分区里的开关，不影响术语部分）',
        usage: '<name>',
        build: _buildDictKanjiEnable,
        render: _renderDictOne,
      ),
      CtlCommandSpec(
        name: 'kanji-disable',
        summary: '停用混合词典的汉字部分（不再出汉字卡，术语部分照常）',
        usage: '<name>',
        build: _buildDictKanjiDisable,
        render: _renderDictOne,
      ),
      CtlCommandSpec(
        name: 'kanji-order',
        summary: '把词典（或混合词典的汉字部分）移到「汉字」分区的第 N 位（1 起算）',
        usage: '<name> <position>',
        build: _buildDictKanjiOrder,
        render: _renderDictOne,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '删除词典（需 --yes）',
        usage: '<name>',
        configure: _configureYes,
        build: _buildDictRm,
        render: _renderDictRm,
      ),
      CtlCommandSpec(
        name: 'import',
        summary: '导入词典文件或目录（zip / mdx / dsl / ifo …；.css 作为样式附件）',
        usage: '<file...>',
        build: _buildDictImport,
        render: _renderDictImport,
      ),
      CtlCommandSpec(
        name: 'update',
        summary: '在线检查并更新词典（缺省全部可更新词典；后台任务，--wait 等完）',
        usage: '[name...]',
        configure: _configureDictUpdate,
        build: _buildDictUpdate,
        render: _renderDictUpdate,
      ),
      CtlCommandSpec(
        name: 'recommended',
        summary: '列出推荐词典目录（key 用于 install；* 为默认勾选）',
        configure: _configureRecommendedCatalog,
        build: _buildDictRecommended,
        render: _renderDictRecommended,
      ),
      CtlCommandSpec(
        name: 'install',
        summary: '在线下载并导入推荐词典（后台任务，--wait 等完；dict job 查进度、dict cancel 取消）',
        usage: '[key...]',
        configure: _configureDictInstall,
        build: _buildDictInstall,
        render: _renderDictInstall,
      ),
      CtlCommandSpec(
        name: 'rename',
        summary: '修改词典显示名（--reset 恢复包内名称）',
        usage: '<name>',
        configure: _configureDictRename,
        build: _buildDictRename,
        render: _renderDictOne,
      ),
      CtlCommandSpec(
        name: 'lang',
        summary: '设置词典内容语言覆盖（BCP-47，如 ja / en；auto 恢复自动）',
        usage: '<name> <language|auto>',
        build: _buildDictLang,
        render: _renderDictOne,
      ),
      CtlCommandSpec(
        name: 'job',
        summary: '查看词典下载 / 导入任务进度与最近一次更新结果',
        build: _buildDictJob,
        render: _renderDictJob,
      ),
      CtlCommandSpec(
        name: 'cancel',
        summary: '取消正在下载的词典任务（导入阶段不可取消）',
        build: _buildDictCancel,
        render: _renderDictCancel,
      ),
      CtlCommandSpec(
        name: 'search',
        summary: '查词，返回结构化结果（不弹窗；弹窗用 fushi_cli lookup）',
        usage: '<词...>',
        configure: _configureDictSearch,
        build: _buildDictSearch,
        render: _renderDictSearch,
      ),
      CtlCommandSpec(
        name: 'headwords',
        summary: '按词典的词头表检索（与翻阅同一份键表；不变形还原），每本列出命中的词头',
        usage: '<词头...>',
        configure: _configureDictHeadwords,
        op: DictionaryOps.headwordsSearch,
        call: _callDictHeadwords,
        render: _renderDictHeadwords,
      ),
      CtlCommandSpec(
        name: 'article',
        summary: '取某本词典里某个词头的整条词条（全部记录，去标签的纯文本）',
        usage: '<词典> <词头...>',
        configure: _configureDictArticle,
        op: DictionaryOps.articleGet,
        call: _callDictArticle,
        render: _renderDictArticle,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'anki',
    summary: 'Anki 状态与制卡',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'status',
        summary: '当前 Anki 后端、牌组、笔记类型与是否可用',
        configure: _configureAnkiStatus,
        build: _buildAnkiStatus,
        render: _renderAnkiStatus,
      ),
      CtlCommandSpec(
        name: 'decks',
        summary: '列出 Anki 牌组（* 为当前制卡牌组）',
        build: _buildAnkiDecks,
        render: _renderAnkiDecks,
      ),
      CtlCommandSpec(
        name: 'models',
        summary: '列出 Anki 笔记类型（* 为当前制卡笔记类型）',
        build: _buildAnkiModels,
        render: _renderAnkiModels,
      ),
      CtlCommandSpec(
        name: 'set',
        summary: '设置制卡用的牌组 / 笔记类型',
        configure: _configureAnkiSet,
        build: _buildAnkiSet,
        render: _renderAnkiSet,
      ),
      CtlCommandSpec(
        name: 'mine',
        summary: '制卡（缺读音 / 释义时从词典补；--update-existing 已有就更新那张）',
        configure: _configureAnkiMine,
        op: AnkiCardOps.mine,
        call: _callAnkiMine,
        render: _renderAnkiMine,
      ),
      CtlCommandSpec(
        name: 'find',
        summary: '查这个词已有的卡：编号、牌组、标签、字段内容',
        usage: '<词>',
        configure: _configureAnkiFind,
        op: AnkiCardOps.find,
        call: _callAnkiFind,
        render: _renderAnkiFind,
      ),
      CtlCommandSpec(
        name: 'edit',
        summary: '改一张已有卡片的字段（其余字段、标签、复习进度不动）',
        usage: '<note-id> --collection <收藏> --field 字段=值',
        configure: _configureAnkiEdit,
        op: AnkiCardOps.update,
        call: _callAnkiEdit,
        render: _renderAnkiEdit,
      ),
      CtlCommandSpec(
        name: 'delete',
        summary: '删除一张已有的卡片，连同复习进度（不能撤销，需 --yes）',
        usage: '<note-id> --collection <收藏>',
        configure: _configureAnkiDelete,
        op: AnkiCardOps.delete,
        call: _callAnkiDelete,
        render: _renderAnkiDelete,
      ),
      CtlCommandSpec(
        name: 'duplicate',
        summary: '查 Anki 里是否已有这个词的卡',
        usage: '<词>',
        configure: _configureReading,
        build: _buildAnkiDuplicate,
        render: _renderAnkiDuplicate,
      ),
      CtlCommandSpec(
        name: 'pending',
        summary: '列出待发卡片队列（Anki 暂不可达 / 批量制卡时入队的卡）',
        configure: _configureAnkiPending,
        build: _buildAnkiPending,
        render: _renderAnkiPending,
      ),
      CtlCommandSpec(
        name: 'send',
        summary: '补发待发卡片（缺省全部；给 id 只发那一张）',
        usage: '[id]',
        build: _buildAnkiSend,
        render: _renderAnkiSend,
      ),
      CtlCommandSpec(
        name: 'retry',
        summary: '重试一张失败的待发卡片（重置为待发并立即补发）',
        usage: '<id>',
        build: _buildAnkiRetry,
        render: _renderAnkiRetry,
      ),
      CtlCommandSpec(
        name: 'discard',
        summary: '丢弃待发卡片（需 --yes；--failed 丢弃全部失败的）',
        usage: '[id]',
        configure: _configureAnkiDiscard,
        build: _buildAnkiDiscard,
        deletion: CtlDeletion.irreversible,
        render: _renderAnkiDiscard,
      ),
      CtlCommandSpec(
        name: 'sync',
        summary: '触发 Anki 同步（仅「Anki 同步客户端」后端）',
        build: _buildAnkiSync,
        render: _renderAnkiSync,
      ),
      ...ankiSyncClientCommands,
    ],
  ),
];

const String _dictionaries = '/api/admin/dictionaries';
const String _anki = '/api/admin/anki';

String _dictPath(String name) => '$_dictionaries/${Uri.encodeComponent(name)}';

// ── 选项 ──────────────────────────────────────────────────────────────────

void _configureYes(ArgParser parser) =>
    parser.addFlag('yes', abbr: 'y', negatable: false, help: '确认执行破坏性操作');

void _configureDictLs(ArgParser parser) => parser.addOption(
  'type',
  allowed: <String>['term', 'frequency', 'pitch', 'kanji'],
  help: '只列某一类型',
);

void _configureDictUpdate(ArgParser parser) =>
    parser.addFlag('wait', negatable: false, help: '等更新跑完再返回逐本结果');

// ── 词头检索 / 取词条（spec 2026-12-10-mdx-browse-mode §8）──────────────

void _configureDictHeadwords(ArgParser parser) {
  parser
    ..addOption(
      'match',
      abbr: 'm',
      allowed: <String>['prefix', 'exact', 'suffix', 'contains', 'pattern'],
      help: '匹配方式（缺省 prefix；pattern 认 * 任意多个字、? 一个字）',
    )
    ..addOption(
      'scope',
      allowed: DictionaryOps.searchScope.enumValues,
      help: '在哪里找（缺省 headword 词头；idiom 惯用语、example 例句等要词典自带这一栏）',
    )
    ..addMultiOption(
      'dict',
      abbr: 'd',
      splitCommas: false,
      help: '只查这几本词典（可重复，按给出顺序；缺省 = 全部启用的释义词典）',
    )
    ..addOption(
      'limit',
      abbr: 'n',
      help:
          '每本词典最多列多少个词头（缺省 ${DictionaryOps.defaultLimit}，最多 ${DictionaryOps.maxLimit}）',
    );
}

CtlOpCall _callDictHeadwords(CtlCommandContext c) {
  final String query = c.joinedRest(0, '词头');
  final List<String> dicts = <String>[
    for (final String d in c.multiOption('dict'))
      if (d.trim().isNotEmpty) d.trim(),
  ];
  return CtlOpCall(
    args: <String, Object?>{
      DictionaryOps.searchQuery.name: query,
      DictionaryOps.searchScope.name: c.option('scope'),
      DictionaryOps.searchMatch.name: c.option('match'),
      // GET 只能带一个字符串：多个名字用换行连起来（见 dictionariesSeparator）。
      if (dicts.isNotEmpty)
        DictionaryOps.searchDictionaries.name: dicts.join(
          DictionaryOps.dictionariesSeparator,
        ),
      DictionaryOps.searchLimit.name: c.intOptionFor(
        'limit',
        DictionaryOps.searchLimit,
      ),
    },
  );
}

String _renderDictHeadwords(Object? data) {
  if (data is! Map) return '$data';
  final List<Object?> groups =
      data['dictionaries'] as List<Object?>? ?? <Object?>[];
  final List<Object?> notReady =
      data['notReady'] as List<Object?>? ?? <Object?>[];
  final StringBuffer out = StringBuffer();
  if (groups.isEmpty) out.writeln('没有命中的词头');
  for (final Object? g in groups) {
    if (g is! Map) continue;
    final Object? total = g['total'];
    final String count = g['totalCapped'] == true ? '$total+' : '$total';
    out.writeln('${g['displayName'] ?? g['name']}（$count）');
    for (final Object? h in g['headwords'] as List<Object?>? ?? <Object?>[]) {
      if (h is! Map) continue;
      final Object? records = h['records'];
      final String via = h['via'] is String ? '  ← ${h['via']}' : '';
      final String multi = records is int && records > 1 ? '  ×$records' : '';
      // 按例句 / 惯用语等分栏检索时，命中的是那一句，词头只是它的出处。
      final String text = h['text'] is String ? '${h['text']}  — ' : '';
      // 显示词头与键不同时两个都给：`dict article` 要的是键。
      final String title = h['title'] is String ? '${h['title']}  = ' : '';
      out.writeln('  $text$title${h['headword']}$multi$via');
    }
  }
  if (notReady.isNotEmpty) {
    out.writeln('（词头表未就绪，未检索：${notReady.join('、')}）');
  }
  if (data['notBrowsable'] case final List<Object?> names
      when names.isNotEmpty) {
    out.writeln('（不支持翻阅，未检索：${names.join('、')}）');
  }
  return out.toString().trimRight();
}

void _configureDictArticle(ArgParser parser) {
  parser
    ..addOption(
      'max-chars',
      help:
          '纯文本最多多少字（全部记录合计；缺省 ${DictionaryOps.defaultMaxChars}，最多 ${DictionaryOps.maxMaxChars}）',
    )
    ..addFlag('html', negatable: false, help: '同时给出每条记录的原始内容（不截断）');
}

CtlOpCall _callDictArticle(CtlCommandContext c) {
  final String dictionary = c.positional(0, '词典').trim();
  final String headword = c.joinedRest(1, '词头');
  return CtlOpCall(
    args: <String, Object?>{
      DictionaryOps.articleDictionary.name: dictionary,
      DictionaryOps.articleHeadword.name: headword,
      DictionaryOps.articleMaxChars.name: c.intOptionFor(
        'max-chars',
        DictionaryOps.articleMaxChars,
      ),
      if (c.flag('html')) DictionaryOps.articleHtml.name: true,
    },
  );
}

String _renderDictArticle(Object? data) {
  if (data is! Map) return '$data';
  final List<Object?> records =
      data['records'] as List<Object?>? ?? <Object?>[];
  final StringBuffer out = StringBuffer()
    ..writeln(
      '${data['displayName'] ?? data['dictionary']} › ${data['headword']}',
    );
  for (int i = 0; i < records.length; i++) {
    final Object? r = records[i];
    if (r is! Map) continue;
    if (records.length > 1) out.writeln('── ${i + 1}/${records.length} ──');
    out.writeln(r['text']);
    if (r['html'] is String) {
      out
        ..writeln('── HTML ──')
        ..writeln(r['html']);
    }
  }
  if (data['truncated'] == true) out.writeln('…（已截断；--max-chars 取更多）');
  return out.toString().trimRight();
}

void _configureDictSearch(ArgParser parser) {
  parser
    ..addOption('limit', abbr: 'n', help: '最多返回多少个词头（缺省 10）')
    ..addOption('max-meaning', help: '单条释义最多多少字（缺省不截断）')
    ..addOption('lang', help: '查词语言（BCP-47，如 zh-CN；中文会补查繁体变体；缺省按 app 当前查词语言）')
    ..addFlag('wildcards', negatable: false, help: '启用通配符（* ?）');
}

void _configureRecommendedCatalog(ArgParser parser) {
  parser
    ..addOption('learning', help: '学习语言（缺省 ja）')
    ..addOption('gloss', help: '释义语言（缺省取 app 界面语言，不支持则 en）');
}

void _configureDictInstall(ArgParser parser) {
  _configureRecommendedCatalog(parser);
  parser
    ..addFlag('defaults', negatable: false, help: '安装默认勾选的那几本（跳过已装的）')
    ..addFlag('wait', negatable: false, help: '等安装跑完再返回逐本结果');
}

void _configureDictRename(ArgParser parser) {
  parser
    ..addOption('to', help: '新的显示名')
    ..addFlag('reset', negatable: false, help: '清掉自定义显示名');
}

void _configureAnkiPending(ArgParser parser) => parser.addOption(
  'status',
  allowed: <String>['pending', 'sending', 'failed'],
  help: '只列某一状态',
);

void _configureAnkiDiscard(ArgParser parser) {
  _configureYes(parser);
  parser.addFlag('failed', negatable: false, help: '丢弃全部失败的待发卡片');
}

void _configureAnkiStatus(ArgParser parser) => parser.addFlag(
  'probe',
  defaultsTo: true,
  help: '实际连一次 Anki 判断是否可用（--no-probe 只读本地设置）',
);

void _configureAnkiSet(ArgParser parser) {
  parser
    ..addOption('deck', help: '牌组名')
    ..addOption('model', help: '笔记类型名');
}

void _configureReading(ArgParser parser) =>
    parser.addOption('reading', help: '读音（区分同形异音词）');

void _configureAnkiFind(ArgParser parser) {
  _configureReading(parser);
  parser.addFlag('full', negatable: false, help: '字段给全文（缺省每个字段最多 2000 字符）');
}

void _configureAnkiCollection(ArgParser parser) =>
    parser.addOption('collection', help: '卡片所在的收藏（anki find 结果里的「收藏」，必填）');

void _configureAnkiDelete(ArgParser parser) {
  _configureAnkiCollection(parser);
  parser.addFlag('yes', abbr: 'y', negatable: false, help: '确认删除（必需）');
}

void _configureAnkiEdit(ArgParser parser) {
  _configureAnkiCollection(parser);
  parser.addMultiOption('field', help: '要改的字段 字段=值（HTML，可重复）');
}

void _configureAnkiMine(ArgParser parser) {
  parser
    ..addOption('word', abbr: 'w', help: '要制卡的词（必填）')
    ..addOption('reading', help: '读音（缺省取词典第一条）')
    ..addOption('sentence', abbr: 's', help: '例句')
    ..addOption('glossary', help: '释义（HTML；缺省从词典拼）')
    ..addOption('source', help: '来源（URL / 标题，写进卡片的文档标题）')
    ..addOption('lang', help: '查词语言（BCP-47，如 zh-CN；中文会补查繁体变体；缺省按 app 当前查词语言）')
    ..addMultiOption('field', help: '额外制卡字段 key=value（可重复）')
    ..addFlag('allow-duplicate', negatable: false, help: '已有同词卡片时仍新增')
    ..addFlag(
      'update-existing',
      negatable: false,
      help: '已有一张同词卡片时更新那张，不新增（有好几张时拒绝）',
    )
    ..addFlag(
      'lookup',
      defaultsTo: true,
      help: '缺读音 / 释义时查词典补（--no-lookup 关闭）',
    );
}

// ── dict ─────────────────────────────────────────────────────────────────

CtlRequestSpec _buildDictLs(CtlCommandContext c) {
  final String? type = c.option('type');
  return CtlRequestSpec.get(
    _dictionaries,
    query: type == null ? null : <String, String>{'type': type},
  );
}

CtlRequestSpec _buildDictEnable(CtlCommandContext c) => CtlRequestSpec.put(
  _dictPath(c.joinedRest(0, 'name')),
  body: const <String, Object?>{'enabled': true},
);

CtlRequestSpec _buildDictDisable(CtlCommandContext c) => CtlRequestSpec.put(
  _dictPath(c.joinedRest(0, 'name')),
  body: const <String, Object?>{'enabled': false},
);

CtlRequestSpec _buildDictKanjiEnable(CtlCommandContext c) => CtlRequestSpec.put(
  _dictPath(c.joinedRest(0, 'name')),
  body: const <String, Object?>{'kanjiEnabled': true},
);

CtlRequestSpec _buildDictKanjiDisable(CtlCommandContext c) =>
    CtlRequestSpec.put(
      _dictPath(c.joinedRest(0, 'name')),
      body: const <String, Object?>{'kanjiEnabled': false},
    );

CtlRequestSpec _buildDictOrder(CtlCommandContext c) =>
    _buildDictPositionPut(c, 'position');

CtlRequestSpec _buildDictKanjiOrder(CtlCommandContext c) =>
    _buildDictPositionPut(c, 'kanjiPosition');

/// `<name> <position>` 两参的移动命令：[field] 是写进请求体的位置字段
/// （`position` = 本类型分区，`kanjiPosition` = 「汉字」分区）。
CtlRequestSpec _buildDictPositionPut(CtlCommandContext c, String field) {
  if (c.rest.length < 2) throw const CtlUsageError('需要 <name> 和 <position>');
  final String rawPosition = c.rest.last.trim();
  final int? position = int.tryParse(rawPosition);
  if (position == null || position < 1) {
    throw CtlUsageError('<position> 必须是 ≥ 1 的整数：$rawPosition');
  }
  // 名字可能带空格：除最后一个参数外都算名字。
  final String name = c.rest.sublist(0, c.rest.length - 1).join(' ').trim();
  if (name.isEmpty) throw const CtlUsageError('缺少参数 <name>');
  return CtlRequestSpec.put(
    _dictPath(name),
    body: <String, Object?>{field: position},
  );
}

CtlRequestSpec _buildDictRm(CtlCommandContext c) {
  final String name = c.joinedRest(0, 'name');
  return CtlRequestSpec.delete(
    _dictPath(name),
    query: const <String, String>{'confirm': 'true'},
  );
}

CtlRequestSpec _buildDictImport(CtlCommandContext c) {
  if (c.rest.isEmpty) throw const CtlUsageError('缺少参数 <file...>');
  return CtlRequestSpec.post(
    '$_dictionaries/import',
    body: <String, Object?>{
      'paths': <String>[for (final String raw in c.rest) ctlAbsolutePath(raw)],
    },
  );
}

CtlRequestSpec _buildDictUpdate(CtlCommandContext c) => CtlRequestSpec.post(
  '$_dictionaries/update',
  body: <String, Object?>{
    'names': <String>[
      for (final String n in c.rest)
        if (n.trim().isNotEmpty) n,
    ],
    if (c.flag('wait')) 'wait': true,
  },
);

CtlRequestSpec _buildDictJob(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_dictionaries/job');

CtlRequestSpec _buildDictCancel(CtlCommandContext c) =>
    const CtlRequestSpec.post('$_dictionaries/job/cancel');

CtlRequestSpec _buildDictRecommended(CtlCommandContext c) =>
    CtlRequestSpec.get('$_dictionaries/recommended', query: _catalogQuery(c));

Map<String, String>? _catalogQuery(CtlCommandContext c) {
  final String? learning = c.option('learning');
  final String? gloss = c.option('gloss');
  if (learning == null && gloss == null) return null;
  return <String, String>{
    if (learning != null) 'learning': learning,
    if (gloss != null) 'gloss': gloss,
  };
}

CtlRequestSpec _buildDictInstall(CtlCommandContext c) {
  final List<String> keys = <String>[
    for (final String k in c.rest)
      if (k.trim().isNotEmpty) k,
  ];
  if (keys.isEmpty && !c.flag('defaults')) {
    throw const CtlUsageError(
      '至少给一个 key（fushi_cli dict recommended 查看），或加 --defaults',
    );
  }
  final String? learning = c.option('learning');
  final String? gloss = c.option('gloss');
  return CtlRequestSpec.post(
    '$_dictionaries/install',
    body: <String, Object?>{
      'names': keys,
      if (c.flag('defaults')) 'defaults': true,
      if (learning != null) 'learning': learning,
      if (gloss != null) 'gloss': gloss,
      if (c.flag('wait')) 'wait': true,
    },
  );
}

CtlRequestSpec _buildDictRename(CtlCommandContext c) {
  final String name = c.joinedRest(0, 'name');
  final String? to = c.option('to');
  if (to == null && !c.flag('reset')) {
    throw const CtlUsageError('需要 --to <新显示名> 或 --reset');
  }
  if (to != null && c.flag('reset')) {
    throw const CtlUsageError('--to 与 --reset 不能同时给');
  }
  return CtlRequestSpec.put(
    _dictPath(name),
    body: <String, Object?>{
      if (to != null) 'displayName': to,
      if (c.flag('reset')) 'resetDisplayName': true,
    },
  );
}

CtlRequestSpec _buildDictLang(CtlCommandContext c) {
  if (c.rest.length < 2) {
    throw const CtlUsageError('需要 <name> 和 <language|auto>');
  }
  final String language = c.rest.last.trim();
  // 名字可能带空格：除最后一个参数外都算名字。
  final String name = c.rest.sublist(0, c.rest.length - 1).join(' ').trim();
  if (name.isEmpty) throw const CtlUsageError('缺少参数 <name>');
  if (language.isEmpty) throw const CtlUsageError('缺少参数 <language|auto>');
  return CtlRequestSpec.put(
    _dictPath(name),
    body: <String, Object?>{'language': language},
  );
}

CtlRequestSpec _buildDictSearch(CtlCommandContext c) {
  final String term = c.joinedRest(0, '词');
  final int? limit = c.intOption('limit');
  if (limit != null && limit < 1) throw const CtlUsageError('--limit 必须 ≥ 1');
  final int? maxMeaning = c.intOption('max-meaning');
  final String? lang = c.option('lang');
  return CtlRequestSpec.get(
    '$_dictionaries/search',
    query: <String, String>{
      'term': term,
      if (lang != null) 'language': lang,
      if (limit != null) 'limit': '$limit',
      if (maxMeaning != null) 'maxMeaningChars': '$maxMeaning',
      if (c.flag('wildcards')) 'wildcards': 'true',
    },
  );
}

String _renderDictLs(Object? data) => renderCtlTable(
  data,
  const <(String, String)>[
    ('类型', 'type'),
    ('序', 'order'),
    ('启用', 'enabled'),
    ('版本', 'revision'),
    ('可更新', 'updatable'),
    ('名称', 'displayName'),
  ],
  listKey: 'dictionaries',
  empty: '（没有词典，用 fushi_cli dict import <文件> 导入）',
);

String _renderDictOne(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final String base =
      '${data['displayName']}：${data['enabled'] == true ? '启用' : '停用'}，'
      '${data['type']} 分区第 ${(data['order'] as num? ?? 0).toInt() + 1} 位';
  if (!data.containsKey('kanjiEnabled')) return base;
  // 混合词典：汉字部分的开关独立；kanjiOrder 是排序键（不是名次），只报开关。
  return '$base；汉字部分${data['kanjiEnabled'] == true ? '启用' : '停用'}';
}

String _renderDictRm(Object? data) =>
    data is Map ? '已删除词典：${data['deleted']}' : renderCtlJson(data);

String _renderDictImport(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final List<String> lines = <String>[];
  for (final Object? r in (data['results'] as List?) ?? const <Object?>[]) {
    if (r is! Map) continue;
    if (r['ok'] == true) {
      final List<Object?> added = (r['added'] as List?) ?? const <Object?>[];
      lines.add(
        added.isEmpty
            ? '·  ${r['path']}：未新增（${r['message'] ?? '可能已是最新'}）'
            : '✓  ${r['path']} → ${added.join('、')}',
      );
    } else {
      lines.add('✗  ${r['path']}：${r['error']}');
    }
  }
  if (data['memoryError'] == true) lines.add('注意：导入期间内存不足');
  return lines.isEmpty ? renderCtlJson(data) : lines.join('\n');
}

String _renderDictUpdate(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  if (data['started'] == false) return '${data['message']}';
  final String head = data['finished'] == true
      ? '更新任务 ${data['id']} 已完成'
      : '更新任务 ${data['id']} 已在后台开始（fushi_cli dict job 查看进度）';
  final List<Object?> results = (data['results'] as List?) ?? const <Object?>[];
  if (results.isEmpty) {
    return '$head：${((data['targets'] as List?) ?? const <Object?>[]).join('、')}';
  }
  return <String>[head, ..._updateResultLines(results)].join('\n');
}

Iterable<String> _updateResultLines(List<Object?> results) sync* {
  const Map<String, String> label = <String, String>{
    'updated': '已更新',
    'latest': '已是最新',
    'checkFailed': '检查失败（拿不到远端 index）',
    'failed': '失败',
    'cancelled': '已取消',
  };
  for (final Object? r in results) {
    if (r is! Map) continue;
    final String status = '${r['status']}';
    final String extra = r['to'] != null
        ? '（${r['from']} → ${r['to']}）'
        : r['error'] != null
        ? '：${r['error']}'
        : '';
    yield '  ${r['name']}：${label[status] ?? status}$extra';
  }
}

String _renderDictJob(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final List<String> lines = <String>[
    data['busy'] == true
        ? '进行中（${data['phase']}）：${data['message']}'
              '  ${((data['progress'] as num? ?? 0) * 100).round()}%'
        : '没有正在进行的词典任务',
  ];
  final Object? last = data['last'];
  if (last is Map) {
    final bool install = last['kind'] == 'install';
    lines.add(
      '最近一次${install ? '安装' : '更新'} ${last['id']}：'
      '${last['finished'] == true ? '已完成' : '进行中'}',
    );
    final List<Object?> lastResults =
        (last['results'] as List?) ?? const <Object?>[];
    lines.addAll(
      install
          ? _installResultLines(lastResults)
          : _updateResultLines(lastResults),
    );
  }
  return lines.join('\n');
}

String _renderDictCancel(Object? data) => '已请求取消词典任务';

String _renderDictRecommended(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final List<Object?> rows =
      (data['recommended'] as List?) ?? const <Object?>[];
  final Object table = <String, Object?>{
    'recommended': <Object?>[
      for (final Object? r in rows)
        r is Map
            ? <String, Object?>{
                ...r.cast<String, Object?>(),
                'mark': r['default'] == true ? '*' : '',
                'state': r['installed'] == true ? '已装' : '',
              }
            : r,
    ],
  };
  return '学习语言 ${data['learning']}，释义语言 ${data['gloss']}\n'
      '${renderCtlTable(table, const <(String, String)>[('', 'mark'), ('已装', 'state'), ('key', 'key'), ('大小', 'size'), ('名称', 'name')], listKey: 'recommended')}';
}

String _renderDictInstall(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final String head = data['finished'] == true
      ? '安装任务 ${data['id']} 已完成'
      : '安装任务 ${data['id']} 已在后台开始（fushi_cli dict job 查看进度，dict cancel 取消）';
  final List<Object?> results = (data['results'] as List?) ?? const <Object?>[];
  if (results.isEmpty) {
    return '$head：${((data['targets'] as List?) ?? const <Object?>[]).join('、')}';
  }
  return <String>[head, ..._installResultLines(results)].join('\n');
}

Iterable<String> _installResultLines(List<Object?> results) sync* {
  const Map<String, String> label = <String, String>{
    'installed': '已安装',
    'alreadyInstalled': '已装过，跳过',
    'failed': '失败',
    'cancelled': '已取消',
  };
  for (final Object? r in results) {
    if (r is! Map) continue;
    final String status = '${r['status']}';
    final String extra = r['error'] != null
        ? '（${r['stage'] == 'import' ? '导入' : '下载'}阶段）：${r['error']}'
        : '';
    yield '  ${r['key']}：${label[status] ?? status}$extra';
  }
}

String _renderDictSearch(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final List<Object?> entries = (data['entries'] as List?) ?? const <Object?>[];
  if (entries.isEmpty) return '没有查到「${data['term']}」';
  final StringBuffer out = StringBuffer();
  for (final Object? e in entries) {
    if (e is! Map) continue;
    final String reading = '${e['reading'] ?? ''}';
    out.writeln(
      '${e['word']}${reading.isEmpty || reading == e['word'] ? '' : '【$reading】'}'
      '  〔${e['dictionary']}〕',
    );
    final List<String> meaning = '${e['meaning'] ?? ''}'
        .split('\n')
        .map((String l) => l.trim())
        .where((String l) => l.isNotEmpty)
        .toList();
    for (final String line in meaning.take(3)) {
      out.writeln('    $line');
    }
    if (meaning.length > 3) {
      out.writeln('    …（共 ${meaning.length} 行，--json 看全文）');
    }
  }
  if (data['truncated'] == true) out.writeln('（结果已截断，可加大 --limit）');
  return out.toString().trimRight();
}

// ── anki ─────────────────────────────────────────────────────────────────

CtlRequestSpec _buildAnkiStatus(CtlCommandContext c) => CtlRequestSpec.get(
  _anki,
  query: c.flag('probe') ? null : const <String, String>{'probe': 'false'},
);

CtlRequestSpec _buildAnkiDecks(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_anki/decks');

CtlRequestSpec _buildAnkiModels(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_anki/models');

CtlRequestSpec _buildAnkiSet(CtlCommandContext c) {
  final String? deck = c.option('deck');
  final String? model = c.option('model');
  if (deck == null && model == null) {
    throw const CtlUsageError('至少给 --deck 或 --model 之一');
  }
  return CtlRequestSpec.put(
    '$_anki/settings',
    body: <String, Object?>{
      if (deck != null) 'deck': deck,
      if (model != null) 'model': model,
    },
  );
}

/// `--field 名=值`（可重复）。
Map<String, String> _fieldOptions(CtlCommandContext c) {
  final Map<String, String> fields = <String, String>{};
  for (final String pair in c.multiOption('field')) {
    final int eq = pair.indexOf('=');
    if (eq <= 0) throw CtlUsageError('--field 必须是 key=value：$pair');
    fields[pair.substring(0, eq).trim()] = pair.substring(eq + 1);
  }
  return fields;
}

CtlOpCall _callAnkiMine(CtlCommandContext c) {
  final String? word = c.option('word') ?? c.optionalPositional(0);
  if (word == null) throw const CtlUsageError('缺少 --word <词>');
  final Map<String, String> fields = _fieldOptions(c);
  return CtlOpCall(
    args: <String, Object?>{
      AnkiCardOps.word.name: word,
      AnkiCardOps.language.name: ?c.option('lang'),
      AnkiCardOps.mineReading.name: ?c.option('reading'),
      AnkiCardOps.sentence.name: ?c.option('sentence'),
      AnkiCardOps.glossary.name: ?c.option('glossary'),
      AnkiCardOps.source.name: ?c.option('source'),
      if (fields.isNotEmpty) AnkiCardOps.extraFields.name: fields,
      if (c.flag('allow-duplicate')) AnkiCardOps.allowDuplicate.name: true,
      if (c.flag('update-existing')) AnkiCardOps.updateExisting.name: true,
      if (!c.flag('lookup')) AnkiCardOps.lookup.name: false,
    },
  );
}

CtlOpCall _callAnkiFind(CtlCommandContext c) => CtlOpCall(
  args: <String, Object?>{
    AnkiCardOps.expression.name: c.joinedRest(0, '词'),
    AnkiCardOps.reading.name: ?c.option('reading'),
    if (c.flag('full')) AnkiCardOps.maxFieldChars.name: 0,
  },
);

String _ankiCollection(CtlCommandContext c) =>
    c.option('collection') ??
    (throw const CtlUsageError('缺少 --collection（anki find 结果里的「收藏」）'));

CtlOpCall _callAnkiEdit(CtlCommandContext c) {
  final Map<String, String> fields = _fieldOptions(c);
  if (fields.isEmpty) throw const CtlUsageError('至少给一个 --field 字段=值');
  return CtlOpCall(
    pathArgs: <String, String>{
      AnkiCardOps.noteId.name: c.positional(0, 'note-id'),
    },
    args: <String, Object?>{
      AnkiCardOps.noteCollection.name: _ankiCollection(c),
      AnkiCardOps.fields.name: fields,
    },
  );
}

CtlOpCall _callAnkiDelete(CtlCommandContext c) => CtlOpCall(
  pathArgs: <String, String>{
    AnkiCardOps.noteId.name: c.positional(0, 'note-id'),
  },
  args: <String, Object?>{AnkiCardOps.noteCollection.name: _ankiCollection(c)},
);

CtlRequestSpec _buildAnkiDuplicate(CtlCommandContext c) {
  final String expression = c.joinedRest(0, '词');
  final String? reading = c.option('reading');
  return CtlRequestSpec.get(
    '$_anki/duplicate',
    query: <String, String>{
      'expression': expression,
      if (reading != null) 'reading': reading,
    },
  );
}

CtlRequestSpec _buildAnkiPending(CtlCommandContext c) {
  final String? status = c.option('status');
  return CtlRequestSpec.get(
    '$_anki/pending',
    query: status == null ? null : <String, String>{'status': status},
  );
}

CtlRequestSpec _buildAnkiSend(CtlCommandContext c) {
  final String? id = c.optionalPositional(0);
  return CtlRequestSpec.post(
    '$_anki/pending/send',
    body: <String, Object?>{if (id != null) 'id': id},
  );
}

CtlRequestSpec _buildAnkiRetry(CtlCommandContext c) => CtlRequestSpec.post(
  '$_anki/pending/${Uri.encodeComponent(c.positional(0, 'id'))}/retry',
);

CtlRequestSpec _buildAnkiDiscard(CtlCommandContext c) {
  final String? id = c.optionalPositional(0);
  if (c.flag('failed')) {
    if (id != null) throw const CtlUsageError('--failed 与 <id> 不能同时给');
    return const CtlRequestSpec.post(
      '$_anki/pending/discard-failed',
      body: <String, Object?>{'confirm': true},
    );
  }
  if (id == null) throw const CtlUsageError('需要 <id> 或 --failed');
  return CtlRequestSpec.delete(
    '$_anki/pending/${Uri.encodeComponent(id)}',
    query: const <String, String>{'confirm': 'true'},
  );
}

CtlRequestSpec _buildAnkiSync(CtlCommandContext c) =>
    const CtlRequestSpec.post('$_anki/sync');

String _renderAnkiStatus(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  // `mineToServer` 是生效值；开关开着却不转发（本机不是已配对的互联客户端）单独说明。
  final String forwarding = data['mineToServer'] == true
      ? '（制卡转发到互联主机）'
      : data['mineToServerSwitch'] == true
      ? '（「制卡到互联服务端」开着，但本机不是已配对的互联客户端，制卡留在本机）'
      : '';
  final List<String> lines = <String>[
    '后端：${data['backend']}$forwarding',
    '牌组：${data['deck'] ?? '（未选）'}',
    '笔记类型：${data['model'] ?? '（未选）'}',
  ];
  final Object? connect = data['ankiConnect'];
  if (connect is Map) {
    lines.add(
      'AnkiConnect：${connect['https'] == true ? 'https' : 'http'}://'
      '${connect['host']}:${connect['port']}'
      '${connect['apiKeySet'] == true ? '（已设 API key）' : ''}',
    );
  }
  final Object? sync = data['sync'];
  if (sync is Map) {
    lines.add('同步：${sync['phase']}，未同步 ${sync['unsynced']} 张');
  }
  if (data['probed'] == true) {
    lines.add(
      data['available'] == true
          ? '可用：是（${data['deckCount']} 个牌组，${data['modelCount']} 个笔记类型）'
          : '可用：否 —— ${data['error']}',
    );
  }
  if (data['configured'] != true) lines.add('尚未配置牌组 / 笔记类型：fushi_cli anki set');
  return lines.join('\n');
}

String _renderAnkiDecks(Object? data) => renderCtlTable(
  _markSelected(data, 'decks'),
  const <(String, String)>[('', 'mark'), ('ID', 'id'), ('牌组', 'name')],
  listKey: 'decks',
);

String _renderAnkiModels(Object? data) =>
    renderCtlTable(_markSelected(data, 'models'), const <(String, String)>[
      ('', 'mark'),
      ('ID', 'id'),
      ('笔记类型', 'name'),
      ('字段', 'fields'),
    ], listKey: 'models');

Object? _markSelected(Object? data, String key) {
  if (data is! Map || data[key] is! List) return data;
  return <String, Object?>{
    key: <Object?>[
      for (final Object? row in data[key] as List)
        row is Map
            ? <String, Object?>{
                ...row.cast<String, Object?>(),
                'mark': row['selected'] == true ? '*' : '',
              }
            : row,
    ],
  };
}

String _renderAnkiSet(Object? data) => data is Map
    ? '制卡牌组：${data['deck'] ?? '（未选）'}；笔记类型：${data['model'] ?? '（未选）'}'
    : renderCtlJson(data);

String _renderAnkiMine(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final String word = '${data['expression']}';
  final String head = switch ('${data['result']}') {
    'success' =>
      '${data['updatedExisting'] == true ? '已更新已有的卡' : '已制卡'}：$word'
          '${data['noteId'] != null ? '（note ${data['noteId']}）' : ''}'
          '${data['deckName'] != null ? ' → ${data['deckName']}' : ''}',
    'duplicate' => '未制卡：Anki 里已有「$word」（--allow-duplicate 强制新增）',
    'notConfigured' => '未制卡：还没配置 Anki 牌组 / 笔记类型（fushi_cli anki set）',
    'queued' => '已放进待发队列：$word（Anki 暂不可达，稍后自动补发）',
    _ => '制卡失败：$word',
  };
  final List<String> lines = <String>[head];
  if (data['message'] != null) lines.add('  ${data['message']}');
  if (data['result'] == 'success' && data['glossaryFilled'] != true) {
    lines.add('  注意：释义为空（词典没查到，可用 --glossary 指定）');
  }
  return lines.join('\n');
}

String _renderAnkiFind(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? notes = data['notes'];
  if (notes is! List || notes.isEmpty) {
    return 'Anki 里没有「${data['expression']}」的卡';
  }
  String joined(Object? list) => list is List ? list.join('、') : '';
  final StringBuffer out = StringBuffer(
    '「${data['expression']}」共 ${data['count']} 张',
  );
  for (final Object? note in notes) {
    if (note is! Map) continue;
    out.write('\n\nnote ${note['noteId']}  收藏 ${note['noteCollection']}');
    if (note['noteType'] != null) out.write('\n  笔记类型：${note['noteType']}');
    if (note['decks'] != null) out.write('\n  牌组：${joined(note['decks'])}');
    if (joined(note['tags']).isNotEmpty) {
      out.write('\n  标签：${joined(note['tags'])}');
    }
    final Object? fields = note['fields'];
    if (fields is Map) {
      for (final MapEntry<Object?, Object?> e in fields.entries) {
        if ('${e.value}'.isNotEmpty) out.write('\n  ${e.key}：${e.value}');
      }
    } else {
      out.write('\n  ${note['preview']}');
    }
    if (note['truncatedFields'] != null) {
      out.write('\n  （没显示完：${joined(note['truncatedFields'])}，加 --full 看全文）');
    }
  }
  return out.toString();
}

String _renderAnkiEdit(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? changed = data['changedFields'];
  return changed is List && changed.isNotEmpty
      ? '已修改 note ${data['noteId']}：${changed.join('、')}'
      : 'note ${data['noteId']} 的内容本来就是这样，没有改动';
}

String _renderAnkiDelete(Object? data) =>
    data is Map ? '已删除 note ${data['noteId']}' : renderCtlJson(data);

String _renderAnkiDuplicate(Object? data) => data is Map
    ? (data['duplicate'] == true
          ? 'Anki 里已有「${data['expression']}」'
          : 'Anki 里还没有「${data['expression']}」')
    : renderCtlJson(data);

String _renderAnkiSync(Object? data) => data is Map
    ? '同步结果：${data['phase']}，未同步 ${data['unsynced']} 张'
          '${data['message'] != null ? '（${data['message']}）' : ''}'
    : renderCtlJson(data);

String _renderAnkiPending(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return renderCtlTable(
    data,
    const <(String, String)>[
      ('ID', 'id'),
      ('状态', 'status'),
      ('次数', 'attempts'),
      ('词', 'expression'),
      ('读音', 'reading'),
      ('最近错误', 'lastError'),
    ],
    listKey: 'pending',
    empty: '（待发队列是空的）',
  );
}

String _flushSummary(Map<Object?, Object?> data) {
  if (data['skipped'] == true) {
    return '没有发送（卡已不在队列、已交给落地设备，或需要在 AnkiMobile 上手动确认）';
  }
  if (data['awaitingConfirmation'] == true) {
    return '已拉起 AnkiMobile，等它加完卡回跳确认';
  }
  final String head = data['unreachable'] == true ? 'Anki 暂不可达，已停下' : '补发完成';
  return '$head：送达 ${data['delivered']}，失败 ${data['failed']}，'
      '队列剩余 ${data['remaining']}';
}

String _renderAnkiSend(Object? data) =>
    data is Map ? _flushSummary(data) : renderCtlJson(data);

String _renderAnkiRetry(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final List<String> lines = <String>[_flushSummary(data)];
  final Object? row = data['row'];
  if (row is Map) {
    lines.add(
      '  ${row['expression']} 仍在队列：${row['status']}'
      '${row['lastError'] != null ? ' —— ${row['lastError']}' : ''}',
    );
  }
  return lines.join('\n');
}

String _renderAnkiDiscard(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return data['discarded'] is int
      ? '已丢弃 ${data['discarded']} 张失败的待发卡片'
      : '已丢弃待发卡片：${data['expression']}（${data['discarded']}）';
}
