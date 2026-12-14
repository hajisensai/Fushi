import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

/// 架构重构 A3 / A4（审计 capability-from-type-test、host-lifecycle-runtime-fork）：装配期依赖只有
/// 「给了」与「明说没给」两种，宿主周围那一圈只有引擎一份。装配类的形状（参数全 required、不可空、
/// 无缺省值）由 fushi_lints 规则 `fushi_host_assembly_shape` 按 `@hostAssembly` 标记守；这里守另外几条
/// 「同类问题再写就红」：
///
/// 1. 库服务及其各域模块里没有请求期的 `UnsupportedError`——依赖不齐的模块根本构造不出来，没有
///    「到调用时才发现没接」的兜底，也没有按报错文案放行的白名单；
/// 2. 库服务不再是一个 implements 全部可选接口的大类：各域是各自持有依赖的模块类；
/// 3. 配对落库、凭据加载、P2P 挂接只在引擎的 `InterconnectHostRuntime` 里：宿主不直接碰配对表的
///    写口，也不自己调 server 的 P2P 监听口；
/// 4. app 的互联装配不把「装配那一刻的数据库连接」绑进钩子（`repo.xxx` 方法 tear-off）：库换代后
///    服务不重启，绑死的那条连接此后是旧库；
/// 5. 库服务里「宿主可以不给」的只有 [LibraryHostDependencies] 那几样：模块表里没接的行与它没接的行
///    逐条相同（宿主把它交给钩子表，表里看得到的就是库服务真正缺的）。
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

Iterable<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

void main() {
  test('库服务及各域模块里没有请求期的 UnsupportedError', () {
    final List<String> offenders = <String>[];
    for (final File f in <File>[
      File('lib/sync/local_library_host_service.dart'),
      ..._dartFiles('lib/sync/local_library_host_service'),
    ]) {
      final List<String> lines = _read(f.path).split('\n');
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        if (!line.contains('UnsupportedError')) continue;
        offenders.add('${f.path}:${i + 1}: ${line.trim()}');
      }
    }
    expect(offenders, isEmpty, reason: '装配期依赖不齐就不该构造得出来；不要到请求时才抛');
  });

  test('库服务按域拆成模块类：没有 implements 全部可选接口的大类，PDF 模块不是空的标记接口', () {
    final String service = _read('lib/sync/local_library_host_service.dart');
    expect(service.contains('_LocalLibraryHostBase'), isFalse);
    expect(
      RegExp(r'^mixin _LocalLibraryHost(?!Shared)', multiLine: true).hasMatch(
        <String>[
          service,
          for (final File f in _dartFiles(
            'lib/sync/local_library_host_service',
          ))
            _read(f.path),
        ].join('\n'),
      ),
      isFalse,
      reason: '各域实现是持有自己依赖的类，不是拼进同一个对象的 mixin',
    );
    // 装配类本身只实现主契约（转给各域模块），可选能力都在模块表的槽位里。
    expect(
      service.contains(
        'final class LocalLibraryHostService implements FushiLibraryHostService {',
      ),
      isTrue,
    );
    final String contracts = _read('lib/sync/fushi_library_host_service.dart');
    expect(
      RegExp(r'abstract interface class \w+ \{\}').allMatches(contracts),
      isEmpty,
      reason: '空的标记接口表达不了「依赖齐不齐」：模块契约要有方法，实现类持有依赖',
    );
    expect(contracts.contains('Future<void> importPdfBook('), isTrue);
  });

  test('配对落库 / 凭据 / P2P 挂接只在 InterconnectHostRuntime 里', () {
    const String runtime = 'lib/sync/interconnect_host_runtime.dart';
    expect(File(runtime).existsSync(), isTrue);
    final RegExp hostOnly = RegExp(
      r'\.upsertPairedPeer\(|\.revokePairedPeer\(|\.startP2pListener\(|'
      r'\.stopP2pListener\(|\.invalidatePeerTokenCache\(|\.recordPairing\(|'
      r'FushiTlsIdentityStore\([^)]*\)\s*\.loadOrCreate\(|'
      r'\bpruneDeadInterconnectFileBox\(',
    );
    final List<String> offenders = <String>[];
    for (final String dir in <String>[
      '../fushi_server/lib',
      '../../fushi/lib',
    ]) {
      for (final File f in _dartFiles(dir)) {
        final List<String> lines = _read(f.path).split('\n');
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i];
          if (line.trimLeft().startsWith('//')) continue;
          if (hostOnly.hasMatch(line)) {
            offenders.add(
              '${f.path.replaceAll('\\', '/')}:${i + 1}: ${line.trim()}',
            );
          }
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些是互联 host 运行时的事（app 与无头服务端共用一份）：宿主经 '
          'InterconnectHostRuntime 的 persistPairedPeer / revokePeer / reconcileP2p / '
          'start / InterconnectHostTls.load 办，不各写一份',
    );
  });

  test('app 的互联装配不把装配那一刻的连接绑进钩子（repo.xxx 方法 tear-off）', () {
    final String controller = _read(
      '../../fushi/lib/src/sync/fushi_server_controller.dart',
    );
    final Iterable<RegExpMatch> tearOffs = RegExp(
      r'Host(?:Provided|Slot)<[^(]*>\(\s*_?repo\.\w+\s*,?\s*\)',
    ).allMatches(controller);
    expect(
      <String>[for (final RegExpMatch m in tearOffs) m.group(0)!],
      isEmpty,
      reason: '`repo.getXxx` 是装配那一刻那条连接上的方法引用；写成 `() => _repo.getXxx()` 每次现取',
    );
    expect(controller.contains('() => _repo.getLanRequiresPin()'), isTrue);
    expect(
      controller.contains('() => _repo.getInterconnectPublicUrls()'),
      isTrue,
    );
  });

  test('库服务模块表里没接的行 = LibraryHostDependencies 里没接的行（宿主交给钩子表的就是全部缺口）', () async {
    final Directory root = Directory.systemTemp.createTempSync('lib_deps_rows');
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      root.deleteSync(recursive: true);
    });
    final LocalLibraryHostService svc = partialLibraryHost(
      database: () => db,
      dictionaryResourceRoot: root,
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
    );
    Map<String, String> gaps(Iterable<HostSlotEntry> rows) => <String, String>{
      for (final HostSlotEntry e in rows)
        // 比原因不比类型参数：`library.pdfBooks` 在依赖那边是导入器、在模块表是 PDF 模块，
        // 没接的原因原样带过去。
        if (!e.slot.isProvided)
          e.name: switch (e.slot) {
            HostNotApplicable<Object>(:final String reason) => '不适用：$reason',
            HostNotYetWired<Object>(:final String tracking) => '未接：$tracking',
            HostProvided<Object>() => '接了',
          },
    };
    final Map<String, String> fromDeps = gaps(svc.hostDependencies.slots);
    expect(fromDeps, isNotEmpty, reason: '夹具里四样依赖都没给：自测这条守卫看得见缺口');
    expect(gaps(svc.modules.slots), fromDeps);
  });

  test('库换代是 runtime 看得见的事件：app 在新一代连接就位时通知', () {
    final String model = _read('../../fushi/lib/src/models/app_model.dart');
    final int begin = model.indexOf('DatabaseSession _beginDatabaseSession(');
    expect(begin, isNonNegative);
    final String body = model.substring(begin, model.indexOf('\n  }\n', begin));
    expect(
      body.contains('syncServerController.databaseGenerationChanged()'),
      isTrue,
      reason:
          '互联服务不随库换代重启；从库派生的状态按连接身份自己跟上（library_generation.dart），'
          '通知只为让宿主重拉已配对设备列表',
    );
  });
}
