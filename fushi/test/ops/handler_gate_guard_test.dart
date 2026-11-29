import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_mask.dart';

/// 控制通道路由处理器里的横切门（架构重构 C5），按**判据**查，不按拒绝文案查。
///
/// **只读门**在存储写入层（`StorageWriteGate`，绑在主库上）：写语句发出去之前统一
/// 拒绝，路由的唯一入口把它翻译成 409 `readonly`（`translateStorageFailure`）。处理器里
/// 不许再读只读状态——下面第一条用例是「不许出现」，不是棘轮。唯一例外是「打开媒体」
/// （它不是一条写语句，却以写进度 / 历史为前提）：直接问同一道门
/// `writeGate.ensureWritable`，调用点按文件钉死。
///
/// **模块门**的唯一声明是操作 / 路由的 `availability`（`kit.whenModule(...)`），由路由的
/// 唯一入口 `CtlRoute.invoke` 执行。处理器里读模块开关的存量还没迁完：按「模块开关的
/// 读取 + 名字以 Enabled / Visible 结尾的判据的使用」逐文件记数（基线
/// `goldens/handler_gate_reads.json`），只许减不许增——新写一处手写门，不管拒绝文案
/// 怎么措辞、复用哪个注入闭包，这个数都会变大。迁走一处后用
/// `FUSHI_HANDLER_GATES_WRITE=1` 重录基线。
const String _baselinePath = 'test/ops/goldens/handler_gate_reads.json';

/// 「打开媒体」直接问存储层只读门的调用点。
const Map<String, int> _openMediaGate = <String, int>{
  'ctl_disc_routes.dart': 1,
  'ctl_library_routes.dart': 1,
};

final RegExp _readonlyRead = RegExp(
  r'\bisMigrationReadonly\b|\b_?[iI]sReadonly\b|\b_?requireWritable\b|\bmigrationReadonly\b',
);
final RegExp _writeGate = RegExp(r'\bwriteGate\b');
final RegExp _moduleRead = RegExp(
  r'\bmoduleVisibility\b|\bmoduleEnabled\b|\b\w*(?:Enabled|Visible)\b',
);

/// lib/src/ops 下的路由实现文件（`ctl_*.dart`）：文件名 → 掩掉注释与字符串后的源码。
Map<String, String> _handlerSources() => <String, String>{
  for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
    if (f is File &&
        f.uri.pathSegments.last.startsWith('ctl_') &&
        f.path.endsWith('.dart'))
      f.uri.pathSegments.last: maskCommentsAndStrings(f.readAsStringSync()),
};

Map<String, int> _count(RegExp pattern) {
  final Map<String, int> found = <String, int>{};
  _handlerSources().forEach((String name, String src) {
    final int n = pattern.allMatches(src).length;
    if (n > 0) found[name] = n;
  });
  return Map<String, int>.fromEntries(
    found.entries.toList()..sort(
      (MapEntry<String, int> a, MapEntry<String, int> b) =>
          a.key.compareTo(b.key),
    ),
  );
}

void main() {
  test('处理器不读只读状态：只读门在存储写入层', () {
    expect(_handlerSources(), isNotEmpty);
    expect(
      _count(_readonlyRead),
      isEmpty,
      reason:
          '路由处理器里又读了只读状态。只读由存储写入层统一拒绝（StorageWriteGate），'
          '处理器不用判、也不许判。',
    );
    expect(
      _count(_writeGate),
      _openMediaGate,
      reason: '只有「打开媒体」直接问存储层的只读门；别的写入口不用问（写到库时自然被拒）。',
    );
    // 拒绝文案也不该再出现在处理器里（只在 translateStorageFailure 一处）。
    final List<String> texts = <String>[
      for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
        if (f is File &&
            f.path.endsWith('.dart') &&
            maskComments(f.readAsStringSync()).contains('旧版处于只读状态'))
          f.uri.pathSegments.last,
    ];
    expect(texts, <String>['op_routes.dart']);
  });

  test('处理器里读模块开关的地方只许减不许增（按判据记数）', () {
    final Map<String, int> found = _count(_moduleRead);
    final File baselineFile = File(_baselinePath);
    if (Platform.environment['FUSHI_HANDLER_GATES_WRITE'] == '1') {
      baselineFile.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(found)}\n',
      );
    }
    final Map<String, int> baseline = <String, int>{
      for (final MapEntry<String, Object?> e
          in (jsonDecode(baselineFile.readAsStringSync())
                  as Map<String, Object?>)
              .entries)
        e.key: e.value! as int,
    };
    final List<String> grown = <String>[
      for (final MapEntry<String, int> e in found.entries)
        if (e.value > (baseline[e.key] ?? 0))
          '${e.key}：${e.value}（基线 ${baseline[e.key] ?? 0}）',
    ];
    expect(
      grown,
      isEmpty,
      reason:
          '处理器里新读了模块开关 / 新用了一处 …Enabled / …Visible 判据。模块门只声明'
          '一次：写在操作的 availability 上（kit.whenModule），由 CtlRoute.invoke 执行。\n'
          '${grown.join('\n')}',
    );
    final List<String> stale = <String>[
      for (final MapEntry<String, int> e in baseline.entries)
        if ((found[e.key] ?? 0) < e.value)
          '${e.key}：${found[e.key] ?? 0}（基线 ${e.value}）',
    ];
    expect(
      stale,
      isEmpty,
      reason:
          '迁走了手写的模块门：FUSHI_HANDLER_GATES_WRITE=1 重录基线。\n'
          '${stale.join('\n')}',
    );
  });
}
