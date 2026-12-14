// tests-for-changes: fushi/lib/**, packages/fushi_anki/lib/**, packages/fushi_engine/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 反馈 u1ikGj0ams：点已有卡是「覆写」还是「追加语境」按笔记类型记在设置里
/// （`AnkiSettings.appendsContextFor`），由**每个**能改已有卡的后端在 `updateMinedNote`
/// 里执行——查词弹窗直接点 ✓、覆写对话框、各宿主页的覆写入口都落到那里。
///
/// 这里钉住「后端一个都不漏」：凡是读「覆写哪些字段」（`overwriteFieldsFor`）来改
/// 已有卡的实现，都必须同时读追加语境开关，并且用同一个 `planAppendContext` 找槽
/// （不各写一份槽判定）。新加一个后端只接了覆写、没接追加语境，这里就红——否则用户
/// 选了「追加语境」，在那个后端上点 ✓ 仍会把原卡覆盖掉。
void main() {
  /// 定义 / 展示这两个设置的文件：不是「改已有卡」的实现。
  const Set<String> notBackends = <String>{
    'packages/fushi_anki/lib/src/anki_models.dart',
    'fushi/lib/src/anki/anki_overwrite_fields_selector.dart',
  };

  final Directory repo = Directory.current.parent;

  List<File> dartFilesUnder(String relative) {
    final Directory dir = Directory('${repo.path}/$relative');
    if (!dir.existsSync()) return <File>[];
    return <File>[
      for (final FileSystemEntity e in dir.listSync(recursive: true))
        if (e is File &&
            e.path.endsWith('.dart') &&
            !e.path.endsWith('.g.dart'))
          e,
    ];
  }

  String relativeOf(File file) =>
      file.path.substring(repo.path.length + 1).replaceAll(r'\', '/');

  test('读「覆写哪些字段」改已有卡的后端都接了追加语境，且共用 planAppendContext', () {
    final List<File> sources = <File>[
      ...dartFilesUnder('fushi/lib'),
      for (final FileSystemEntity pkg in Directory(
        '${repo.path}/packages',
      ).listSync())
        if (pkg is Directory)
          ...dartFilesUnder('${relativeOf(File(pkg.path))}/lib'),
    ];
    final RegExp readsSelection = RegExp(r'\.overwriteFieldsFor\(');
    final List<String> backends = <String>[];
    final List<String> missing = <String>[];
    for (final File file in sources) {
      final String path = relativeOf(file);
      if (notBackends.contains(path)) continue;
      final String text = file.readAsStringSync();
      if (!readsSelection.hasMatch(text)) continue;
      backends.add(path);
      if (!text.contains('.appendsContextFor(') ||
          !text.contains('planAppendContext(')) {
        missing.add(path);
      }
    }
    expect(
      backends,
      hasLength(greaterThanOrEqualTo(3)),
      reason: 'AnkiConnect / AnkiDroid / Fushi 复习三个后端都该被扫到；扫不到说明守卫失效',
    );
    expect(
      missing,
      isEmpty,
      reason:
          '这些后端按「覆写哪些字段」改已有卡，却没读 appendsContextFor / 没用 '
          'planAppendContext：用户选了「追加语境」在它上面仍会覆盖原卡',
    );
  });

  test('追加语境的每个错误码都有本地化文案', () {
    final String models = File(
      '${repo.path}/packages/fushi_anki/lib/src/anki_models.dart',
    ).readAsStringSync();
    final String mapper = File(
      '${repo.path}/fushi/lib/src/utils/misc/error_log_service.dart',
    ).readAsStringSync();
    final List<String> codes = <String>[
      for (final RegExpMatch m in RegExp(
        r'static const String (appendContext\w+)\s*=',
      ).allMatches(models))
        m.group(1)!,
    ];
    expect(codes, hasLength(greaterThanOrEqualTo(3)));
    for (final String code in codes) {
      expect(
        mapper.contains('case AnkiErrorCode.$code:'),
        isTrue,
        reason: 'AnkiErrorCode.$code 没有接进 error_log_service 的文案映射',
      );
    }
  });
}
