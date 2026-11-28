import 'dart:io';

import 'package:test/test.dart';

/// 进程内对象对外发的 id 只有一个来源。
///
/// 任务、搜索结果、候选、待确认项、回执这些只活在进程内存里的对象，id 会被进程
/// 之外的人记下来（存档的 AI 对话、CLI 用户、MCP 客户端）。各处自己数出来的 id
/// （`'r${++_next}'`、`_next = _next + 1`、`'r${_byId.length + 1}'`……）在 app
/// 重启后会把旧 id 发给另一个对象——这类 bug 已经在任务登记表、结果暂存、待确认项、
/// 词典任务上各出过一轮。
///
/// 判据是 **id 的来源**，不是「自增」长什么样（算术有无数种等价写法，按记号认
/// 永远追不完）：
///
/// 1. **类型收口**（编译器守）：`ProcessLocalId` 是 final class、构造器库私有，
///    全仓唯一的构造点是 `newProcessLocalId`；按 id 存取的进程内表只有
///    `ProcessLocalTable` 一个实现，登记时由表发号。字符串 cast 不成这个类型。
///    本文件第一组用例守「定义文件里没有第二个构造点」。
/// 2. **来源声明**（本文件第二组用例守）：扫描面里每个 id 字段、每张按字符串 /
///    整数键存对象的进程内表，要么类型就是 `ProcessLocalId` / `ProcessLocalTable`，
///    要么在 [_idSources] / [_tableKeys] 里登记这个 id / 键从哪来（数据库主键、
///    对端给的、用户起的名字……）。新写一张 `Map<String, T> _byId` 或一个
///    `final String id;` 的任务记录，不管号是怎么算出来的，都会停在这里被问来源；
///    答案是「进程内发的」就只能换成上面的类型。
///
/// 扫描面：app 操作层、服务端管理操作层，加上全仓所有用到 `ProcessLocalId` 的文件
/// （进程内登记表有几张在操作层目录之外，由操作层路由读）。
///
/// 词法判不了的部分（如实写明）：id 只放在局部变量里、对象存进
/// `List<Map<String, Object?>>` 这类无类型容器的写法，第 2 条看不到——没有声明可
/// 问。它拦的是「登记表 / 记录」这两种承载进程内对象的固定形态。
///
/// 登记表本身是棘轮：登记了却不再命中的条目会红。
///
/// id 字段的来源（键：`<相对 fushi/ 的路径>#<类名>.<字段名>`，顶层变量没有类名）。
const Map<String, String> _idSources = <String, String>{
  // AI 下载会话的 id：引擎会话表 HostAssistantSessions 发的随机 id。
  'lib/src/ops/ctl_ai_download_session.dart#CtlAiDownloadSessionInfo.id':
      'random session id issued by HostAssistantSessions',
  // 正在补录的台词行：hook 会话里那一行台词自己的 id，不是这里发的。
  'lib/src/ops/ctl_game_routes.dart#GameCtlSessionSnapshot.recapturingLineId':
      'line id owned by the galgame hook session',
  // 条目键里的 bookKey / bookUid（数据库里的条目身份）。
  'lib/src/ops/ctl_library_entries.dart#LibraryCtlKey.id':
      'persistent library entry key (bookKey / bookUid)',
  // 演出稿里那一句的 id（落盘的稿子里的）。
  'lib/src/ops/ctl_tts_batch.dart#_ReplaceCheck.lineId':
      'line id stored in the persisted manga script',
  // 当前档案的 id：`GET /api/admin/profiles` 回包里的数据库主键。
  'lib/src/ops/op_descriptions_settings_more.dart#_ProfileList.activeId':
      'database primary key of the active profile',
  'lib/src/ops/ctl_video_support.dart#CtlVideoCollectionWorkId.collectionId':
      'database primary key',
  'lib/src/ops/ctl_video_support.dart#CtlVideoSourceTarget.sourceId':
      'database primary key',
  // 联网搜索结果 id：`r` + 48 位安全随机数，不是数出来的；进程内表、30 分钟过期，
  // 重启后旧 id 查不到，也不会撞上新结果。
  'lib/src/ops/ctl_web_search_routes.dart#WebSearchResultEntry.id':
      'secure-random 48-bit id, not counted',
  // 请求里带来的 BT 站点 id（找不到时带进异常）。
  '../packages/fushi_server/lib/src/admin/admin_api.dart#_BtSiteNotFound.id':
      'caller-supplied site id echoed in a not-found error',
  // 字幕来源的目录 id（代码里的固定清单）。
  '../packages/fushi_server/lib/src/admin/subtitle_provider_settings.dart#_Fields.id':
      'static subtitle provider catalog id',
  // 播放器报的音轨 id / AnkiConnect 回的 note id。
  'lib/src/media/video/video_playback_remote.dart#VideoPlaybackSnapshot.audioTrackId':
      'track id reported by the player',
  'lib/src/media/video/video_playback_remote.dart#VideoRemoteAudioTrack.id':
      'track id reported by the player',
  'lib/src/media/video/video_playback_remote.dart#VideoRemoteMineResult.noteId':
      'note id returned by Anki',
};

/// 进程内表的键的来源（键：`<相对 fushi/ 的路径>#<类名 / 函数名>.<变量名>`，顶层变量
/// 只有变量名）。
const Map<String, String> _tableKeys = <String, String>{
  // CLI 的 AI 助手会话：键是存档对话的 id（落盘的，`--resume` 用同一个）。
  'lib/src/ops/ctl_ai_agent_routes.dart#buildAiAgentCtlRoutes.sessions':
      'persisted agent conversation id',
  // 一场 AI 下载会话里各候选的状态 / 任务 / 提示：键是获取后端给的候选 id
  // （`<来源>:<源内 id>`）；_taskIds 的值是 ProcessLocalId。
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._status':
      'candidate id from the acquisition backend',
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._taskIds':
      'candidate id from the acquisition backend',
  'lib/src/ops/ctl_ai_download_session.dart#CtlMediaAcquisitionSession._messages':
      'candidate id from the acquisition backend',
  'lib/src/ops/ctl_ai_download_session.dart#CtlAiDownloadSessions._info':
      'random session id issued by HostAssistantSessions',
  // 最近一次 game scrape 的候选：键是 `<资料源>:<源内 id>`，对端给的。
  'lib/src/ops/ctl_game_routes.dart#_GameCtl._scrapeCandidates':
      'metadata source key + external id',
  'lib/src/ops/ctl_settings_body_custom_themes.dart#_colorRoles':
      'static catalog of colour role names',
  'lib/src/ops/ctl_settings_credential_endpoints.dart#CtlCredentialEndpoints.listFields':
      'settings list id from the settings catalog',
  'lib/src/ops/ctl_settings_credential_endpoints.dart#CtlCredentialEndpoints.actionParams':
      'settings action id from the settings catalog',
  // 标注任务结束时的演出稿指纹：键是 `<bookKey>@<startedAt>`。
  'lib/src/ops/ctl_tts_support.dart#TtsCtlDeps.annotateResults':
      'bookKey + task start time',
  'lib/src/ops/ctl_web_search_routes.dart#WebSearchResultCache._results':
      'secure-random 48-bit id, not counted',
  'lib/src/ops/ctl_web_search_routes.dart#WebSearchResultCache._pages':
      'secure-random 48-bit id, not counted',
  'lib/src/ops/settings_index.dart#settingsIndexVirtuals':
      'static catalog of virtual settings ids',
  '../packages/fushi_server/lib/src/admin/admin_context.dart#AdminContext._environment':
      'process environment variable names',
  '../packages/fushi_server/lib/src/admin/subtitle_provider_settings.dart#SubtitleProviderSettingsUpdate._writes':
      'preference keys',
  '../packages/fushi_server/lib/src/admin/web_kit.dart#_versions':
      'bundled web asset file names',
};

/// 固定扫描的目录（相对 `fushi/`）：app 的操作层与服务端的管理操作层。
const List<String> _roots = <String>[
  'lib/src/ops',
  '../packages/fushi_server/lib/src/admin',
];

/// 在这些目录里找用到 `ProcessLocalId` 的文件，一并纳入扫描面。
const List<String> _typeUserRoots = <String>[
  'lib',
  '../packages/fushi_engine/lib',
  '../packages/fushi_server/lib',
  '../packages/fushi_cli/lib',
];

const String _definingFile =
    '../packages/fushi_cli/lib/src/process_local_id.dart';

final RegExp _typeUse = RegExp(
  r'\b(ProcessLocalId|ProcessLocalTable|newProcessLocalId)\b',
);
final RegExp _lineComment = RegExp(r'(^|\s)//.*$');
final RegExp _classStart = RegExp(
  r'^(?:abstract |final |sealed |base |interface |mixin )*'
  r'(?:class|mixin|extension type|extension|enum)\s+(?:const\s+)?(\w+)',
);

/// 组路由表 / 操作表的顶层函数：它的第一层局部变量被路由闭包捕获，等同于字段。
final RegExp _builderStart = RegExp(
  r'^(?:Future<)?List<(?:CtlRoute|FushiOp|OpDescription)>>?\s+(\w+)\(',
);
final RegExp _idField = RegExp(
  r'^(?:static |late |final |external )*'
  r'(?:(?:String|int|num|Object|dynamic)\??\s+(?:get\s+)?|(?<=final )|var\s+)'
  r'(_?(?:id|\w+Id))\s*(?:=>|=|;|\{)',
);
final RegExp _table = RegExp(
  r'^(?:static |late |final )*'
  r'(?:(?:Map|LinkedHashMap|HashMap|SplayTreeMap)<(?:String|int|num|Object\??|dynamic), ([^=;{]+)>'
  r'|Expando<(?:String|int|num|Object\??|dynamic)>)\??\s+(\w+)\s*(?:=|;)',
);

/// 同一种表，但变量没写类型（`final _byId = <String, Item>{};`）。
final RegExp _untypedTable = RegExp(
  r'^(?:static |late )*(?:final|var)\s+(\w+)\s*=\s*'
  r'(?:<(?:String|int|num|Object\??|dynamic), ([^=;{]+)>\{'
  r'|(?:Map|LinkedHashMap|HashMap|SplayTreeMap)<(?:String|int|num|Object\??|dynamic), ([^=;{]+)>\('
  r'|Expando<(?:String|int|num|Object\??|dynamic)>\()',
);

enum _Kind { idField, table }

class _Hit {
  const _Hit(this.file, this.line, this.name, this.kind, this.text);

  final String file;
  final int line;
  final String name;
  final _Kind kind;
  final String text;

  String get key => '$file#$name';

  @override
  String toString() => '$file:$line [${kind.name}] $text';
}

enum _Scope { other, type, builder }

/// 扫一个文件：顶层变量、类成员、路由表构建函数的第一层局部变量里的 id 字段与
/// 按字符串 / 整数键的表。靠 `dart format` 的缩进认层级（顶层 0 列、成员 2 列）。
List<_Hit> _scan(String file, String source) {
  final List<_Hit> hits = <_Hit>[];
  final List<String> lines = source.split('\n');
  _Scope scope = _Scope.other;
  String owner = '';
  for (int i = 0; i < lines.length; i++) {
    final String raw = lines[i].replaceFirst('\r', '');
    final String code = raw.replaceFirst(_lineComment, '');
    final String text = code.trim();
    if (text.isEmpty) continue;
    final int indent = code.length - code.trimLeft().length;
    String named(String name) => indent == 0 ? name : '$owner.$name';
    if (indent == 0) {
      if (_classStart.firstMatch(text) case final RegExpMatch type) {
        scope = _Scope.type;
        owner = type[1]!;
      } else if (_builderStart.firstMatch(text) case final RegExpMatch fn) {
        scope = _Scope.builder;
        owner = fn[1]!;
      } else if (!text.startsWith('}') &&
          !text.startsWith(')') &&
          !text.startsWith('@')) {
        scope = _Scope.other;
      }
    } else if (indent != 2 || scope == _Scope.other) {
      continue;
    }
    if (text.startsWith('const ') || text.startsWith('static const ')) continue;
    if (indent == 0 || scope == _Scope.type) {
      final RegExpMatch? id = _idField.firstMatch(text);
      if (id != null) {
        hits.add(_Hit(file, i + 1, named(id[1]!), _Kind.idField, text));
      }
    }
    final RegExpMatch? typed = _table.firstMatch(text);
    final RegExpMatch? untyped = typed == null
        ? _untypedTable.firstMatch(text)
        : null;
    if (typed == null && untyped == null) continue;
    final String? valueType = typed?[1] ?? untyped?[2] ?? untyped?[3];
    final String name = typed?[2] ?? untyped![1]!;
    // JSON 载荷（`Map<String, Object?>`）不是按 id 存对象的表。
    if (valueType == 'Object?' || valueType == 'dynamic') continue;
    // 不可变的静态目录：初始化式是 const（可能折到下一行）。
    final String next = i + 1 < lines.length ? lines[i + 1].trim() : '';
    if (text.contains('= const ') ||
        (text.endsWith('=') && next.startsWith('const '))) {
      continue;
    }
    hits.add(_Hit(file, i + 1, named(name), _Kind.table, text));
  }
  return hits;
}

String _stripComments(String source) => source
    .split('\n')
    .map((String line) => line.replaceFirst(_lineComment, ''))
    .join('\n');

/// 定义文件里除唯一构造点之外的问题（空 = 类型收口成立）。
List<String> _constructionPortProblems(String source) {
  final String code = _stripComments(source);
  final List<String> problems = <String>[];
  if (!code.contains('final class ProcessLocalId {')) {
    problems.add('ProcessLocalId 必须是 final class（不能被继承 / 实现 / 混入）');
  }
  if (!code.contains('final class ProcessLocalTable<T> {')) {
    problems.add('ProcessLocalTable 必须是 final class');
  }
  // 构造器只有库私有的 `ProcessLocalId._`：声明一次 + newProcessLocalId 里调一次。
  final int private = 'ProcessLocalId._('.allMatches(code).length;
  if (private != 2) {
    problems.add(
      'ProcessLocalId._( 应恰好出现 2 次（构造器声明 + newProcessLocalId），现在 $private 次',
    );
  }
  final Iterable<RegExpMatch> others = RegExp(
    r'\bProcessLocalId(?:\.(?!_\()\w+)?\(',
  ).allMatches(code);
  if (others.isNotEmpty) {
    problems.add(
      'ProcessLocalId 出现了别的构造器 / 工厂：${others.map((RegExpMatch m) => m[0]).join(' ')}',
    );
  }
  if (RegExp(r'^\s*part\s', multiLine: true).hasMatch(code)) {
    problems.add('定义文件不许有 part（库私有构造器会被 part 文件拿到）');
  }
  // 表的写入口只有 _store（由 put / add 调，两者都先发号）。
  final int writes = RegExp(r'_byId\[[^\]]+\]\s*=[^=]').allMatches(code).length;
  if (writes != 1) {
    problems.add('ProcessLocalTable 的 _byId 写入应只有 _store 一处，现在 $writes 处');
  }
  return problems;
}

Iterable<File> _dartFiles(String root) sync* {
  final Directory dir = Directory(root);
  expect(dir.existsSync(), isTrue, reason: '$root 不存在：守卫要在 fushi/ 下跑');
  for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (entity.path.endsWith('.g.dart')) continue;
    yield entity;
  }
}

String _relative(File file) => file.path.replaceAll(r'\', '/');

void main() {
  group('类型收口：ProcessLocalId 只有一个构造点', () {
    test('定义文件现状成立', () {
      expect(
        _constructionPortProblems(File(_definingFile).readAsStringSync()),
        isEmpty,
      );
    });

    test('判据自检：多开一个构造口就红', () {
      final String source = File(_definingFile).readAsStringSync();
      expect(_constructionPortProblems(source), isEmpty);
      List<String> mutated(String from, String to) {
        expect(source, contains(from), reason: '变异锚点没了：$from');
        return _constructionPortProblems(source.replaceFirst(from, to));
      }

      // 公开构造器 / 从字符串解析的工厂 / 第二个私有调用点。
      expect(
        mutated(
          '  ProcessLocalId._(this.value);',
          '  ProcessLocalId._(this.value);\n'
              '  ProcessLocalId.parse(String wire) : value = wire;',
        ),
        isNotEmpty,
      );
      expect(
        mutated(
          '  ProcessLocalId._(this.value);',
          '  ProcessLocalId(this.value);',
        ),
        isNotEmpty,
      );
      expect(
        mutated(
          'int _sequence = 0;',
          'int _sequence = 0;\n'
              'ProcessLocalId processLocalIdOf(String wire) => ProcessLocalId._(wire);',
        ),
        isNotEmpty,
      );
      // 去掉 final：别的库就能 implements 出一个假的。
      expect(
        mutated('final class ProcessLocalId {', 'class ProcessLocalId {'),
        isNotEmpty,
      );
      // 表多一个按外来字符串写入的口。
      expect(
        mutated(
          '  T? operator [](String wire) => _byId[wire.trim()];',
          '  T? operator [](String wire) => _byId[wire.trim()];\n'
              '  void operator []=(String wire, T value) => _byId[wire] = value;',
        ),
        isNotEmpty,
      );
    });
  });

  group('来源声明：id 字段与进程内表', () {
    List<String> found(String code) => <String>[
      for (final _Hit hit in _scan('x.dart', code))
        '${hit.kind.name}:${hit.name}',
    ];

    test('判据自检：不管号怎么算出来，承载它的表 / 记录都命中', () {
      // 复审列出的六种「按记号认自增」认不出的等价写法：每一种的 id 最后都要落进
      // 一张表或一条记录，判据问的是那张表 / 那个字段。
      const String stash = '''
class ResultStash {
  int _next = 0;
  final Map<String, Item> _byId = <String, Item>{};

  String put(Item value) {
    BODY
    _byId[id] = value;
    return id;
  }
}
''';
      const List<String> bodies = <String>[
        // ① 私有计数器的自赋值。
        r"_next = _next + 1; final String id = 'r$_next';",
        // ② 先取值再回写。
        r"final int n = _next; _next = n + 1; final String id = 'r$n';",
        // ③ 按表长发号。
        r"final String id = 'r${_byId.length + 1}';",
        // ⑤ 三目里取值。
        r"final String id = 'r${value.pinned ? _next++ : _next--}';",
        // ⑥ 折行后自增独占一行。
        "final int n =\n        _next++;\n    final String id = 'r\$n';",
      ];
      for (final String body in bodies) {
        expect(
          found(stash.replaceFirst('BODY', body)),
          contains('table:ResultStash._byId'),
          reason: body,
        );
      }

      // ④ 非私有计数器单独成句再拼，id 记在任务记录上（没有表，只记最后一个）。
      expect(
        found(r'''
class DictJob {
  DictJob(this.id);

  final String id;
}

class DictJobs {
  int next = 0;
  DictJob? last;

  DictJob start() {
    next++;
    return last = DictJob('dict$next');
  }
}
'''),
        contains('idField:DictJob.id'),
      );
      // 整数 id、可空 id、getter 形态的 id、顶层的表与 id、Expando 给对象配 id。
      expect(
        found('class A {\n  final int id;\n}\n'),
        contains('idField:A.id'),
      );
      expect(
        found('class A {\n  String? taskId;\n}\n'),
        contains('idField:A.taskId'),
      );
      expect(
        found("class A {\n  String get jobId => 'j\$_n';\n}\n"),
        contains('idField:A.jobId'),
      );
      expect(found('int _nextId = 1;\n'), contains('idField:_nextId'));
      // 没写类型 / 类型写成 Object 的 id 字段，键类型写成 Object 的表。
      expect(
        found('class A {\n  final id = _mint();\n}\n'),
        contains('idField:A.id'),
      );
      expect(
        found('class A {\n  var jobId = 0;\n}\n'),
        contains('idField:A.jobId'),
      );
      expect(
        found('class A {\n  final Object? taskId;\n}\n'),
        contains('idField:A.taskId'),
      );
      expect(
        found('final Map<Object, Job> _jobs = <Object, Job>{};\n'),
        contains('table:_jobs'),
      );
      expect(
        found('final Map<int, Job> _jobs = <int, Job>{};\n'),
        contains('table:_jobs'),
      );
      expect(
        found("final Expando<String> _ids = Expando<String>('x');\n"),
        contains('table:_ids'),
      );
      expect(
        found(
          'class A {\n'
          '  final Map<String, CtlMediaCandidateStatus> _status =\n'
          '      <String, CtlMediaCandidateStatus>{};\n'
          '}\n',
        ),
        contains('table:A._status'),
      );
      // 变量没写类型的表。
      expect(
        found('class A {\n  final _byId = <String, Item>{};\n}\n'),
        contains('table:A._byId'),
      );
      expect(
        found('var _jobs = HashMap<int, Job>();\n'),
        contains('table:_jobs'),
      );
      // 路由表构建函数里被闭包捕获的表。
      expect(
        found(
          'List<CtlRoute> buildFooCtlRoutes(OpContext context) {\n'
          '  final Map<String, Session> sessions = <String, Session>{};\n'
          '  return <CtlRoute>[];\n'
          '}\n',
        ),
        contains('table:buildFooCtlRoutes.sessions'),
      );
    });

    test('判据自检：走类型的、不是进程内对象的不命中', () {
      // 进程内 id 走了类型：不用登记。
      expect(found('class A {\n  final ProcessLocalId id;\n}\n'), isEmpty);
      expect(
        found(
          "final ProcessLocalTable<Item> _items = ProcessLocalTable<Item>('r');\n",
        ),
        isEmpty,
      );
      expect(
        found(
          'final Expando<ProcessLocalId> _ids = Expando<ProcessLocalId>();\n',
        ),
        isEmpty,
      );
      // 函数里的局部变量（一次调用内的汇总）、参数、JSON 载荷、const 目录。
      expect(
        found(
          'Map<String, Object?> wire(Row row) {\n'
          '  final String id = row.key;\n'
          '  final Map<String, int> counts = <String, int>{};\n'
          '  return <String, Object?>{};\n'
          '}\n',
        ),
        isEmpty,
      );
      expect(found('class A {\n  Map<String, Object?>? result;\n}\n'), isEmpty);
      expect(
        found(
          'const Map<String, HomeTab> kNames = <String, HomeTab>{};\n'
          'final Map<String, HomeTab> _names = const <String, HomeTab>{};\n',
        ),
        isEmpty,
      );
      expect(
        found('class A {\n  final String kind;\n  int done = 0;\n}\n'),
        isEmpty,
      );
    });

    test('扫描面里每个 id 字段 / 进程内表都声明了来源（登记不许过期）', () {
      final Map<String, File> files = <String, File>{};
      for (final String root in _roots) {
        for (final File file in _dartFiles(root)) {
          files[_relative(file)] = file;
        }
      }
      expect(files.length, greaterThan(50), reason: '没扫到操作层源码');
      int typeUsers = 0;
      for (final String root in _typeUserRoots) {
        for (final File file in _dartFiles(root)) {
          final String path = _relative(file);
          if (path == _definingFile || files.containsKey(path)) continue;
          if (!_typeUse.hasMatch(file.readAsStringSync())) continue;
          files[path] = file;
          typeUsers++;
        }
      }
      expect(typeUsers, greaterThan(0), reason: '操作层之外的进程内登记表没扫到');

      final List<_Hit> hits = <_Hit>[
        for (final MapEntry<String, File> entry in files.entries)
          ..._scan(entry.key, entry.value.readAsStringSync()),
      ];
      final List<_Hit> offenders = <_Hit>[
        for (final _Hit hit in hits)
          if (!(hit.kind == _Kind.idField ? _idSources : _tableKeys)
              .containsKey(hit.key))
            hit,
      ];
      expect(
        offenders,
        isEmpty,
        reason:
            '这些 id 字段 / 进程内表没有声明 id 的来源。只活在进程内存里的对象：id 字段'
            '用 ProcessLocalId、表用 ProcessLocalTable（packages/fushi_cli/lib/src/'
            'process_local_id.dart）；id 来自数据库 / 对端 / 用户的，在本文件 '
            '_idSources / _tableKeys 里登记来源：\n${offenders.join('\n')}',
      );

      Set<String> seen(_Kind kind) => <String>{
        for (final _Hit hit in hits)
          if (hit.kind == kind) hit.key,
      };
      expect(
        _idSources.keys.where((String k) => !seen(_Kind.idField).contains(k)),
        isEmpty,
        reason: '_idSources 里登记的字段已经不存在了，删掉对应条目',
      );
      expect(
        _tableKeys.keys.where((String k) => !seen(_Kind.table).contains(k)),
        isEmpty,
        reason: '_tableKeys 里登记的表已经不存在了，删掉对应条目',
      );
    });
  });
}
