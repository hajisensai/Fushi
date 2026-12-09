// tests-for-changes: fushi/integration_test/**
// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**
// tests-for-changes: packages/fushi_srs/lib/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/*
// 复习会话的库（SrsCollection）在作用域里怎么装、怎么过线的守卫。
//
// 远程复习时，复习页及它能打开的页面跑在主机的库上（SrsRemoteStore，srs_remote_store_client.dart）。「远程这边
// 支持什么」由类型回答：这些页面拿的是窄接口 SrsCollection，用了接口之外的成员编译不过；过线的操作在目录
// SrsCollectionOp 里登记，主机分派表对它穷举（packages/fushi_engine/test/srs/srs_collection_ops_test.dart）。
// 这里守类型管不到的几件事：
// 1. 没有人再用「implements 具体类 + noSuchMethod」冒充复习库；
// 2. 客户端发调用只经操作目录，不手写操作名；
// 3. 子作用域换库只经 srsCollectionScopeOverrides（会话的库与本机库一起换，不会一半落回根作用域）；
// 4. 复习模块里压页面一律经 srsPushPage（沿用调用方的 provider 作用域）。
// 5. 视图只有一条来路（内核读命令算好的 SrsKernelView），产品代码不把原料读出来再物化一遍；
// 6. 没有「写完记得通知」的回调：宿主订阅库自己的变更流。
// 7. 测试里的远程复习线格式只有一处构造：本代请求体经产品的 srsRemoteCallBody（客户端同一份），旧线格式只经测试夹具
//    SrsLegacyRemoteWire（packages/fushi_engine/test/srs/support/srs_remote_wire.dart）。PR #4671 换到第 5 代时，
//    三条手写 `'g': 4` 的用例就这样悄悄落在旧代上、拿到 426。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

const String _engine = '../packages/fushi_engine/lib';

String _read(String path) => File(path).readAsStringSync();

List<String> _dartFiles(String dir) => <String>[
  for (final FileSystemEntity e in Directory(dir).listSync(recursive: true))
    if (e is File && e.path.endsWith('.dart')) e.path.replaceAll(r'\', '/'),
];

void main() {
  test('复习库没有冒充的实现：不 implements 具体类 SrsDbStore、远程库没有 noSuchMethod', () {
    final List<SourceFile> files = <SourceFile>[
      for (final String corpusRoot in <String>[
        'lib',
        _engine,
        '../packages/fushi_server/lib',
      ])
        ...dartSourcesUnder(corpusRoot),
    ];
    expect(<String>[
      for (final SourceFile f in files) f.path,
    ], contains('lib/src/srs/srs_remote_store_client.dart'));
    final RegExp impersonates = RegExp(
      r'\b(?:implements|extends)\b[^{;]*\bSrsDbStore\b',
    );
    final List<String> offenders = <String>[
      for (final SourceFile f in files)
        if (impersonates.hasMatch(f.masked)) f.path,
    ];
    expect(offenders, isEmpty, reason: '远程能力加进 SrsCollection 与操作目录，不冒充本机库');

    final String client = maskComments(
      _read('lib/src/srs/srs_remote_store_client.dart'),
    );
    expect(client, contains('class SrsRemoteStore implements SrsCollection {'));
    expect(client, isNot(contains('noSuchMethod')));
    expect(client, isNot(contains('UnsupportedError')));
  });

  test('客户端发调用只经操作目录：不手写操作名', () {
    final String client = maskComments(
      _read('lib/src/srs/srs_remote_store_client.dart'),
    );
    // 发调用的入口只收目录里的操作。
    expect(client, contains('SrsCollectionOp<Object?, Object?> op, {'));
    expect(
      RegExp(r'''\.call\(\s*['"]''').hasMatch(client),
      isFalse,
      reason: '用 SrsCollectionOp.xxx',
    );
    expect(RegExp(r'''_(?:invoke|send)\(\s*['"]''').hasMatch(client), isFalse);
    // 主机那边也没有按字符串建的操作表。
    final String host = maskComments(
      _read('$_engine/srs/srs_remote_store.dart'),
    );
    expect(host, contains('switch (op) {'));
    expect(
      RegExp(r"^\s+'\w+': _\w+\(", multiLine: true).hasMatch(host),
      isFalse,
    );
  });

  test('子作用域换库只经 srsCollectionScopeOverrides', () {
    final RegExp raw = RegExp(
      r'\b(?:srsStoreProvider|srsCollectionProvider)\s*\.\s*overrideWith',
    );
    final List<String> offenders = <String>[
      for (final SourceFile f in dartSourcesUnder('lib'))
        if (f.path != 'lib/src/srs/srs_providers.dart' &&
            raw.hasMatch(f.masked))
          f.path,
    ];
    expect(
      offenders,
      isEmpty,
      reason: '两个 provider 必须一起换：用 srsCollectionScopeOverrides',
    );
    final String providers = maskComments(
      _read('lib/src/srs/srs_providers.dart'),
    );
    expect(raw.allMatches(providers), hasLength(2));
    final String remote = maskComments(
      _read('lib/src/pages/implementations/srs/srs_remote_review_page.dart'),
    );
    expect(remote, contains('...srsCollectionScopeOverrides(store)'));
  });

  // 复习页面可能跑在子作用域里（远程复习 / 浏览器扩展选的别的配置）：路由建在导航器 overlay 里、不在调用方
  // 子树下，裸压页面会落回根作用域、读写本机激活配置的库（PR #2767 审查的阻断项）。复习模块里压页面只经
  // srs_navigation.dart 的 srsPushPage / srsPageRoute。srs_app_host.dart 是 Riverpod 图外的宿主入口（查词窗
  // 桥 / API 服务器），用根导航器并显式带 overrides，不算。
  test('复习模块里压页面一律经 srsPushPage（沿用调用方的 provider 作用域）', () {
    const Set<String> exempt = <String>{
      'lib/src/srs/srs_navigation.dart',
      'lib/src/srs/srs_app_host.dart',
    };
    final RegExp raw = RegExp(
      r'adaptivePageRoute\s*[<(]|\b(Material|Cupertino)PageRoute\s*[<(]|'
      r'PageRouteBuilder\s*[<(]|Navigator\s*\.\s*push\w*\s*[<(]|'
      r'Navigator\s*\.\s*(?:of|maybeOf)\s*\(\s*context\s*,?\s*\)\s*[.!?]*\s*push\w*\s*[<(]',
    );
    final List<String> files = <String>[
      for (final String dir in <String>[
        'lib/src/pages/implementations/srs',
        'lib/src/srs',
      ])
        for (final FileSystemEntity e in Directory(dir).listSync())
          if (e is File && e.path.endsWith('.dart'))
            e.path.replaceAll(r'\', '/'),
    ];
    expect(
      files,
      contains('lib/src/pages/implementations/srs/srs_review_page.dart'),
    );
    final List<String> offenders = <String>[];
    for (final String path in files) {
      if (exempt.contains(path)) continue;
      final List<String> lines = _read(path).split('\n');
      final List<String> codeLines = maskComments(_read(path)).split('\n');
      for (int i = 0; i < lines.length; i++) {
        final String code = codeLines[i];
        if (raw.hasMatch(code)) {
          offenders.add('$path:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    // 跨行写法（`Navigator.of(\n context,\n ).push`）：整文件去注释后再扫一遍。
    for (final String path in files) {
      if (exempt.contains(path)) continue;
      final String src = maskComments(_read(path));
      if (RegExp(
        r'Navigator\s*\.\s*(?:of|maybeOf)\s*\([^;]*?\)\s*\.\s*push\w*\s*[<(]',
      ).hasMatch(src)) {
        offenders.add('$path: Navigator.of(...).push');
      }
    }
    expect(offenders, isEmpty, reason: '改用 srsPushPage(context, builder)');
  });

  test('实体视图只有一条来路：产品代码不调物化函数、不搬物化输入', () {
    // srsMaterialize*（把修改记录送回内核物化）只留给寄存器向量测试；本机库与远程复习两端的视图都来自内核读
    // 命令（SrsKernelView），线格式第 5 代起客户端不再物化。
    final RegExp materialize = RegExp(
      r'\bsrsMaterialize(?:Notes|NoteTypes|Decks)\s*\(|\bsrsEntitySources?OfViews?\b',
    );
    final List<String> offenders = <String>[
      for (final SourceFile f in <SourceFile>[
        for (final String corpusRoot in <String>[
          'lib',
          _engine,
          '../packages/fushi_server/lib',
          '../packages/fushi_srs/lib',
        ])
          ...dartSourcesUnder(corpusRoot),
      ])
        if (!f.path.endsWith('fushi_srs/lib/src/register_kernel.dart') &&
            materialize.hasMatch(f.masked))
          f.path,
    ];
    expect(offenders, isEmpty);
    // 定义处标着只给测试。
    final String kernel = _read(
      '../packages/fushi_srs/lib/src/register_kernel.dart',
    );
    expect(
      RegExp(
        r'@visibleForTesting\s+List<\w+> srsMaterialize',
      ).allMatches(kernel).length,
      3,
    );
  });

  test('没有写后回调：宿主订阅库自己的变更流', () {
    // 原来的三个手动钩子（ServerSrs.notifyWrite / SrsRemoteStoreService 的 onWrite / SrsCtlHost.changed）靠
    // 写入方「记得调」，漏一处那条写入路径就不推送。现在写库的命令做成后库自己发事件（SrsDbStore.changes）。
    final RegExp hook = RegExp(
      r'\bnotifyWrite\b|\bonWrite\s*:|\b_onWrite\b|\bhost\.changed\s*\(|\bchanged\s*:\s*\(SrsCtlTarget',
    );
    final List<String> offenders = <String>[
      for (final SourceFile f in <SourceFile>[
        for (final String corpusRoot in <String>[
          'lib/src/srs',
          'lib/src/ops',
          '$_engine/srs',
          '../packages/fushi_server/lib',
        ])
          ...dartSourcesUnder(corpusRoot),
      ])
        if (hook.hasMatch(f.masked)) f.path,
    ];
    expect(offenders, isEmpty);
    expect(
      maskComments(_read('../packages/fushi_server/lib/src/server_srs.dart')),
      contains('.changes'),
      reason: '服务端的 profile 订阅库的变更流',
    );
  });

  test('测试里的远程复习线格式只有一处构造：本代经 srsRemoteCallBody，旧格式只经 SrsLegacyRemoteWire', () {
    const String fixture =
        '../packages/fushi_engine/test/srs/support/srs_remote_wire.dart';
    // 钉线格式常量字面值的用例（V1 / V2 端点前缀本身就是要钉的契约）。
    const String constantPins =
        '../packages/fushi_engine/test/srs/srs_remote_generation_test.dart';
    final List<String> files = <String>[
      ..._dartFiles('test'),
      if (Directory('integration_test').existsSync())
        ..._dartFiles('integration_test'),
      for (final FileSystemEntity pkg in Directory('../packages').listSync())
        if (pkg is Directory && Directory('${pkg.path}/test').existsSync())
          ..._dartFiles('${pkg.path}/test'),
    ];
    expect(files, contains(fixture));
    expect(
      files,
      contains('../packages/fushi_engine/test/srs/srs_remote_store_test.dart'),
    );
    // 碰远程复习线格式的文件（走主机路由 / 端点、用远程复习的类型）。这些文件里手写的代号键
    // （`kSrsRemoteGenerationKey:` 或字面 `'g':`）都算。
    final RegExp touchesWire = RegExp(
      r'\bhandleSrsRemoteStoreRequest\b|\bkSrsRemoteCallPath\b|\bkSrsRemoteStoreV2PathPrefix\b|remote2/|\bSrsRemote\w*',
    );
    final RegExp generationKey = RegExp(
      r'''\bkSrsRemoteGenerationKey\s*:|['"]g['"]\s*:''',
    );
    // 手拼的 V2 调用端点（用 kSrsRemoteCallPath）与 V1 端点（用 SrsLegacyRemoteWire.v1CallPath / v1ClientMedia）。
    final RegExp handBuiltPath = RegExp(
      r'\$\{kSrsRemoteStoreV2PathPrefix\}call|remote2/call|\bkSrsRemoteStorePathPrefix\b|/api/srs/remote/(?:call|media)',
    );
    // 旧主机的握手（去掉操作集合）：按常量去掉的到处都算，按字面 `'ops'` 去掉的只在碰线格式的文件里算（别处的
    // `ops` 是别的东西，如批量操作统计）。
    final RegExp strippedHello = RegExp(
      r'''\.remove\(\s*kSrsRemoteOpsKey\s*\)''',
    );
    final RegExp strippedHelloLiteral = RegExp(
      r'''\.remove\(\s*['"]ops['"]\s*\)''',
    );
    final List<String> offenders = <String>[];
    for (final String path in files) {
      // 夹具是唯一构造处；本守卫自己的正则里有这些字面量。
      if (path == fixture ||
          path == 'test/srs/srs_collection_scope_guard_test.dart') {
        continue;
      }
      final String src = maskComments(_read(path));
      final bool wire = touchesWire.hasMatch(src);
      // 钉常量的那份用例要钉「调用方自带代号被拒」与端点字面值，豁免前两条。
      if (path != constantPins && wire && generationKey.hasMatch(src)) {
        offenders.add('$path：手写线格式代号（本代经 srsRemoteCallBody / srsRemoteRoute）');
      }
      if (path != constantPins && handBuiltPath.hasMatch(src)) {
        offenders.add('$path：手拼端点（kSrsRemoteCallPath / SrsLegacyRemoteWire）');
      }
      if (strippedHello.hasMatch(src) ||
          (wire && strippedHelloLiteral.hasMatch(src))) {
        offenders.add('$path：手造旧主机握手（SrsLegacyRemoteWire.oldHostHello）');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
    // 客户端与夹具共用产品的那一个构造。
    expect(
      maskComments(_read('lib/src/srs/srs_remote_store_client.dart')),
      contains('body: srsRemoteCallBody('),
    );
    expect(maskComments(_read(fixture)), contains('srsRemoteCallBody(fields)'));
  });
}
