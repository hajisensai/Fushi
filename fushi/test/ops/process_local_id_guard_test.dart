import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 操作层不许自己写计数器拼 id。
///
/// 进程内对象（任务、搜索结果、候选、待确认项、回执）对外发的 id 一律走
/// `newProcessLocalId`（`packages/fushi_cli/lib/src/process_local_id.dart`，带进程
/// 纪元）。各处自己从 1 数起的计数器（`'r${++_next}'`、`final int id = _nextId++`）
/// 在 app 重启后会把旧 id 发给另一个对象，存档对话 / CLI 用户按旧 id 取到的就是
/// 别人的结果——这类 bug 已经在任务登记表、结果暂存、待确认项上各出过一轮。
///
/// 判据是写法而不是名字，两条都按源码扫：
/// 1. 私有标识符（`_x`，按 lint 只能是字段 / 顶层变量）的自增：`++_x`、`_x++`、
///    `_x += 1`；
/// 2. 任何自增的值被拿去用（赋值、传参、拼进字符串），而不是单独一条语句。
/// 命中的必须在 [_allowed] 里逐个登记「它不是对外的 id」的理由；局部统计计数
/// （`done++;`、`for (…; i++)`）不在判据内。超过 [_maxCodeLine] 列的行是内嵌资源
/// （`dart format` 排出的代码行不超过 80 列），不当代码扫。
///
/// 登记表本身也是棘轮：登记了却不再命中的条目会红，改掉计数器时顺手删登记。
const Map<String, String> _allowed = <String, String>{
  // 搜索代次：只在进程内比较「这次回调是不是过期的」，不进任何回包。
  'lib/src/ops/ctl_ai_download_session.dart#_generation':
      'stale-callback guard, never leaves the process',
  // 会话状态的版本号：同一个会话对象的「变没变」，不是给某个对象发的身份；
  // 会话随进程结束而关闭。
  'lib/src/ops/ctl_ai_download_session.dart#_revision':
      'state revision of one live session object, not an identity',
  // 词典更新 / 安装任务的 `id`（线上是整数，CLI 显示成「任务 #N」）。同一类问题，
  // 但改成带纪元的 id 要把回包里的整数换成字符串，是外部契约变化，待拍板
  // （PR 正文「待拍板」）；拍板后改用 newProcessLocalId 并删掉这一条。
  'lib/src/ops/ctl_dictionary_routes.dart#_nextId':
      'wire field is an int; switching needs an owner decision',
};

/// 被扫的目录（相对 `fushi/`）：app 的操作层与服务端的管理操作层。
const List<String> _roots = <String>[
  'lib/src/ops',
  '../packages/fushi_server/lib/src/admin',
];

final RegExp _lineComment = RegExp(r'(^|\s)//.*$');
final RegExp _increment = RegExp(
  r'\+\+\s*((?:\w+\.)*\w+)|((?:\w+\.)*\w+)\s*\+\+|((?:\w+\.)*\w+)\s*\+=\s*1\b',
);
const int _maxCodeLine = 200;

class _Hit {
  const _Hit(this.file, this.line, this.identifier, this.rule, this.text);

  final String file;
  final int line;
  final String identifier;
  final String rule;
  final String text;

  String get key => '$file#$identifier';

  @override
  String toString() => '$file:$line [$rule] $text';
}

/// 自增是不是「单独一条语句」（值没被用）：前面是语句边界 / 三目分支，后面是
/// 语句结束、for 头的右括号或三目的冒号。
bool _isStatement(String code, RegExpMatch match) {
  final String before = code.substring(0, match.start).trimRight();
  final String after = code.substring(match.end).trimLeft();
  final bool ternary = code.contains('?');
  final bool startsStatement =
      before.isEmpty ||
      before.endsWith(';') ||
      before.endsWith('{') ||
      before.endsWith('}') ||
      before.endsWith(')') ||
      before.endsWith('else') ||
      (ternary && (before.endsWith('?') || before.endsWith(':')));
  final bool endsStatement =
      after.startsWith(';') ||
      // 折行的 for 头：更新子句独占一行。
      (before.isEmpty && after.isEmpty) ||
      (after.startsWith(')') && before.contains('for (')) ||
      (ternary && after.startsWith(':'));
  return startsStatement && endsStatement;
}

List<_Hit> _scan(String file, String source) {
  final List<_Hit> hits = <_Hit>[];
  final List<String> lines = source.split('\n');
  for (int i = 0; i < lines.length; i++) {
    final String code = lines[i].replaceFirst(_lineComment, '');
    if (code.length > _maxCodeLine) continue;
    if (!code.contains('++') && !code.contains('+=')) continue;
    for (final RegExpMatch match in _increment.allMatches(code)) {
      final String path = (match[1] ?? match[2] ?? match[3])!;
      final String identifier = path.split('.').last;
      final String? rule = identifier.startsWith('_')
          ? 'private counter'
          : match[3] == null && !_isStatement(code, match)
          ? 'increment used as a value'
          : null;
      if (rule != null) {
        hits.add(_Hit(file, i + 1, identifier, rule, code.trim()));
      }
    }
  }
  return hits;
}

void main() {
  test('判据自检：拼 id 的写法都命中，局部统计计数不命中', () {
    List<String> rules(String code) => <String>[
      for (final _Hit hit in _scan('x.dart', code)) hit.rule,
    ];
    expect(rules(r"final String id = 'r${++_next}';"), isNotEmpty);
    expect(rules(r"final String id = 'r${next++}';"), isNotEmpty);
    expect(rules('final int id = _nextId++;'), isNotEmpty);
    expect(rules('_next++;'), isNotEmpty, reason: '拆成两句再拼也算');
    expect(rules('_next += 1;'), isNotEmpty);
    expect(rules('final int n = ++next;'), isNotEmpty);
    expect(rules('register(id: counter++);'), isNotEmpty);
    expect(rules('return _stash(seq++, undo);'), isNotEmpty);
    expect(rules('this._seq++;'), isNotEmpty);

    expect(rules('done++;'), isEmpty);
    expect(rules('if (line.owned) ownedPairs++;'), isEmpty);
    expect(rules('for (int i = 0; i < n; i++) {'), isEmpty);
    expect(rules('hit ? reverted++ : superseded++;'), isEmpty);
    expect(rules('total += row.bytes;'), isEmpty);
    expect(rules('task.done++; // _next++'), isEmpty);
    expect(
      rules(r"'${<String>[for (int i = 0; i < n; i++) '${i + 1}'].join()}'"),
      isEmpty,
    );
  });

  test('操作层没有自己数的 id 计数器（登记过理由的除外，登记不许过期）', () {
    final List<_Hit> hits = <_Hit>[];
    int scanned = 0;
    for (final String root in _roots) {
      final Directory dir = Directory(root);
      expect(dir.existsSync(), isTrue, reason: '$root 不存在：守卫要在 fushi/ 下跑');
      for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.endsWith('.g.dart')) continue;
        scanned++;
        hits.addAll(
          _scan(entity.path.replaceAll(r'\', '/'), entity.readAsStringSync()),
        );
      }
    }
    expect(scanned, greaterThan(50), reason: '没扫到操作层源码');

    final List<_Hit> offenders = <_Hit>[
      for (final _Hit hit in hits)
        if (!_allowed.containsKey(hit.key)) hit,
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '操作层出现了自己数的计数器。对外发的进程内 id 用 newProcessLocalId（带进程'
          '纪元）；确实不是对外 id 的，在本文件 _allowed 里登记理由：\n'
          '${offenders.join('\n')}',
    );

    final Set<String> seen = <String>{for (final _Hit hit in hits) hit.key};
    expect(
      _allowed.keys.where((String key) => !seen.contains(key)),
      isEmpty,
      reason: '_allowed 里登记的计数器已经不存在了，删掉对应条目',
    );
  });
}
