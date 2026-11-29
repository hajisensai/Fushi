import 'dart:io';

import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:test/test.dart';
import '../support/host_test_assembly.dart';

/// 架构重构 A3 + A4（审计 interconnect-host）：互联 host 的装配是一个不可变对象，库服务的可选功能是
/// 一张模块表。这里守的是「同类问题再写就红」的那几条：
///
/// 1. 装配 / 模块表里每个 [HostSlot] 字段都列进了 `slots`——漏列的槽位不会出现在
///    `docs/agent/server-parity-gaps.md` 的钩子表里；
/// 2. 服务器不对库服务做类型探测（`is` / `as` 某个可选接口）——那是「接口实现了、依赖却没给」这类中间
///    态的来源，可选模块装没装只读模块表；
/// 3. 服务器上的钩子没有生产可用的写口——只有 `@visibleForTesting` 的那组。
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

Set<String> _slotFields(String source) => <String>{
  for (final RegExpMatch m in RegExp(
    r'^  final HostSlot<[^;]*?>\s+(\w+);',
    multiLine: true,
    dotAll: true,
  ).allMatches(source))
    m.group(1)!,
};

final class _Library implements FushiLibraryHostService, PdfBookImportHost {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  const String serverDir = 'lib/sync/fushi_sync_server';

  test('FushiHostAssembly 的每个 HostSlot 字段都进了槽位表', () {
    final Set<String> fields = _slotFields(
      _read('$serverDir/host_assembly.part.dart'),
    );
    final Set<String> listed = <String>{
      for (final HostSlotEntry e in partialHostAssembly().slots) e.name,
    };
    expect(fields, isNotEmpty);
    expect(listed, fields);
  });

  test('LibraryHostModules 的每个 HostSlot 字段都进了槽位表，库服务装了时并进装配的表', () {
    final Set<String> fields = _slotFields(
      _read('lib/sync/library_host_modules.dart'),
    );
    final LibraryHostModules modules = probeLibraryModules(_Library());
    final Set<String> listed = <String>{
      for (final HostSlotEntry e in modules.slots) e.name,
    };
    expect(fields, isNotEmpty);
    expect(listed, <String>{for (final String f in fields) 'library.$f'});
    // 实现了的可选接口探测成「已接」，没实现的不是。
    expect(modules.pdfBooks.isProvided, isTrue);
    expect(modules.tags.isProvided, isFalse);

    final Set<String> assembled = <String>{
      for (final HostSlotEntry e in partialHostAssembly(
        libraryService: _Library(),
      ).slots)
        e.name,
    };
    expect(assembled, containsAll(listed));
  });

  test('服务器不对库服务做类型探测：可选模块只读模块表', () {
    final List<String> moduleTypes = <String>[
      for (final RegExpMatch m in RegExp(
        r'^  final HostSlot<(\w+)>\s+\w+;',
        multiLine: true,
      ).allMatches(_read('lib/sync/library_host_modules.dart')))
        m.group(1)!,
    ];
    expect(moduleTypes.length, greaterThan(20));
    final RegExp probe = RegExp(
      '\\b(is!?|as)\\s+(${moduleTypes.join('|')})\\b',
    );
    final List<String> offenders = <String>[];
    final List<File> sources = <File>[
      File('lib/sync/fushi_sync_server.dart'),
      ...Directory(serverDir).listSync().whereType<File>().where(
        (File f) => f.path.endsWith('.dart'),
      ),
    ];
    for (final File f in sources) {
      final List<String> lines = _read(f.path).split('\n');
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        if (probe.hasMatch(line)) offenders.add('${f.path}:${i + 1}: $line');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '可选模块装没装读 LibraryHostModules 的槽位（_libraryModules?.xxx.valueOrNull），'
          '不要对库服务做 is / as 探测',
    );
  });

  test('服务器上的钩子没有生产可用的写口', () {
    final String source = _read('lib/sync/fushi_sync_server.dart');
    final Set<String> slots = _slotFields(
      _read('$serverDir/host_assembly.part.dart'),
    );
    for (final String name in slots) {
      // 可写字段：`<类型> name;` / `<类型>? name = …;`（getter 是 `get name =>`，不匹配）。只看类成员
      // 那一层缩进；名字前不许有 `=`（那是方法体里把钩子读进局部变量）。
      expect(
        RegExp(
          '^  (?! )(?!.*\\bget\\b)[^/=\\n]*[ ?>]$name( = [^;]+)?;\$',
          multiLine: true,
        ).hasMatch(source),
        isFalse,
        reason: '$name 又成了 FushiSyncServer 上的可写字段：钩子只从 FushiHostAssembly 给',
      );
    }
    // 写口只许是测试用的那一组。
    final Iterable<RegExpMatch> setters = RegExp(
      r'^(  @visibleForTesting\n)?  set (\w+)\(',
      multiLine: true,
    ).allMatches(source);
    for (final RegExpMatch m in setters) {
      if (!slots.contains(m.group(2)) &&
          m.group(2) != 'loopbackPeerIsLan' &&
          m.group(2) != 'pinApprovalIsManual') {
        continue;
      }
      expect(
        m.group(1),
        isNotNull,
        reason: '${m.group(2)} 的写口必须是 @visibleForTesting',
      );
    }
  });
}
