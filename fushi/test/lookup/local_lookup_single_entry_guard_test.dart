// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/lib/**
// 本机查词只有一条管线、查词 service 只有一个入口——再写第二条就红。
//
// 架构重构 J2 之前：app 与无头服务端各有一套「清洗 → 对齐 → 引擎请求 → 结果」，
// 查词 service 每多一个请求维度就多一个探测式可选接口（popup / 语言 / ruby /
// 请求方词典选择 / 计时），分派函数按 `service is X` 逐层判。收成一处之后由本守卫
// 盯住三件事：
//
// 1. 引擎请求（`FushiLookupRequest(` / `FushiDicts.lookup(`）只在管线文件
//    `packages/fushi_dictionary/lib/src/lookup/local_lookup.dart` 里拼、里发；
// 2. 查询串清洗 / 对齐 / 单汉字判定没有第二份（旧名字不得复活）；
// 3. 查词 service 不再有探测式可选接口与按类型分派。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_mask.dart';

void main() {
  final String root = _repoRoot();

  /// 各包 `lib/`（加服务端 / CLI 的 `bin/`）下的全部 Dart 源码，相对仓库根的 posix 路径。
  Map<String, String> sources() {
    final Map<String, String> out = <String, String>{};
    final List<String> binRoots = <String>[
      for (final FileSystemEntity e in Directory('../packages').listSync())
        if (e is Directory && Directory('${e.path}/bin').existsSync())
          '${e.path.replaceAll(r'\', '/')}/bin',
    ];
    for (final SourceFile f in <SourceFile>[
      ...productDartSources(),
      ...<SourceFile>[
        for (final String corpusRoot in binRoots)
          ...dartSourcesUnder(corpusRoot),
      ],
    ]) {
      out[_repoRel(f.path)] = f.text;
    }
    return out;
  }

  /// 掩掉注释后的源码（守卫只看代码，不看说明文字；等长掩码，下标不漂）。
  String codeOf(String source) => maskComments(source.replaceAll('\r\n', '\n'));

  test('扫描面非空（路径没写错）', () {
    final Map<String, String> all = sources();
    expect(all.length, greaterThan(500));
    expect(
      all.keys,
      contains('packages/fushi_dictionary/lib/src/lookup/local_lookup.dart'),
    );
  });

  test('引擎请求只在本机查词管线里拼、里发', () {
    const Set<String> allowed = <String>{
      // 管线本身。
      'packages/fushi_dictionary/lib/src/lookup/local_lookup.dart',
      // 请求类型与后台执行的定义处。
      'packages/fushi_dictionary/lib/src/engine/background_lookup.dart',
      'packages/fushi_dictionary/lib/src/engine/fushidicts.dart',
    };
    final List<String> offenders = <String>[];
    sources().forEach((String path, String source) {
      if (allowed.contains(path)) return;
      final String code = codeOf(source);
      if (code.contains('FushiLookupRequest(') ||
          RegExp(r'FushiDicts\s*\.\s*lookup\(').hasMatch(code)) {
        offenders.add(path);
      }
    });
    expect(
      offenders,
      isEmpty,
      reason:
          '本机查词一律走 prepareLookupText → runLocalLookup（local_lookup.dart）；'
          '自己拼 FushiLookupRequest 就是第二条管线：清洗、单汉字判定、词典选择的'
          '执行点都会跟着分叉',
    );
  });

  test('查询串清洗 / 对齐 / 单汉字判定没有第二份', () {
    final RegExp revived = RegExp(
      r'\b(normalizeSearchTerm|normalizeServerSearchTerm|'
      r'alignRubySpansToSearchTerm|alignServerRubySpans|isSingleKanjiTerm|'
      r'resolveServerDictionarySelection|DictionaryLookupFilters|'
      r'kServerMaxLookupInputChars)\b',
    );
    final List<String> offenders = <String>[];
    sources().forEach((String path, String source) {
      if (revived.hasMatch(codeOf(source))) offenders.add(path);
    });
    expect(
      offenders,
      isEmpty,
      reason:
          '清洗与对齐用 fushi_dictionary 的 normalizeLookupTerm / '
          'alignLookupRubySpans / isSingleKanji（lookup_text.dart），词典选择用 '
          'DictionarySelection（dictionary_selection.dart）',
    );
    // 各自只有一个定义处。
    final Map<String, String> defs = <String, String>{
      'String normalizeLookupTerm(':
          'packages/fushi_dictionary/lib/src/lookup/lookup_text.dart',
      'bool isSingleKanji(':
          'packages/fushi_dictionary/lib/src/lookup/lookup_text.dart',
      'class DictionarySelection {':
          'packages/fushi_dictionary/lib/src/lookup/dictionary_selection.dart',
      'const int kMaxLookupInputChars =':
          'packages/fushi_dictionary/lib/src/lookup/lookup_text.dart',
    };
    final Map<String, String> all = sources();
    defs.forEach((String needle, String home) {
      expect(
        <String>[
          for (final MapEntry<String, String> e in all.entries)
            if (codeOf(e.value).contains(needle)) e.key,
        ],
        <String>[home],
        reason: '`$needle` 只能定义在 $home',
      );
    });
  });

  test('查词 service 没有探测式可选接口，也没有按类型分派', () {
    final RegExp probe = RegExp(
      r'\bFushiRemote(Popup|TimedPopup|Language|Ruby|Filtered)LookupService\b|'
      r'\b(searchRemoteDictionaryForRequest|'
      r'searchRemoteDictionaryPopupForRequest|hasPopupFastPath|'
      r'usesRemoteFilteredLookup)\b',
    );
    final List<String> offenders = <String>[];
    sources().forEach((String path, String source) {
      if (probe.hasMatch(codeOf(source))) offenders.add(path);
    });
    expect(
      offenders,
      isEmpty,
      reason:
          '查词请求的新维度加成 LookupQuery 的字段（lookup_query.dart），实现方在 '
          'LookupOutcome 里报告做没做；不再加「service is X」式的可选接口',
    );
    final String service = File(
      p.join(
        root,
        'packages',
        'fushi_engine',
        'lib',
        'sync',
        'fushi_remote_lookup_service.dart',
      ),
    ).readAsStringSync();
    expect(
      service,
      contains('Future<LookupOutcome> lookup(LookupQuery query);'),
      reason: '查词 service 的唯一入口',
    );
  });

  // 架构重构 J3：原生句柄归引擎 isolate 独占，宿主只发命令。
  test('宿主拿不到词典引擎的同步句柄（类型约束，不靠自觉）', () {
    const String engineDir = 'packages/fushi_dictionary/lib/src/engine/';
    const String testing = 'packages/fushi_dictionary/lib/engine_testing.dart';
    final Map<String, String> all = sources();

    // ① 句柄封装类不从任何一个 barrel 导出；只有测试入口 engine_testing.dart 给。
    for (final String barrel in <String>[
      'packages/fushi_dictionary/lib/fushi_dictionary.dart',
      'packages/fushi_dictionary/lib/fushi_dictionary_core.dart',
    ]) {
      expect(
        all[barrel],
        contains("export 'src/engine/fushidicts.dart' hide FushiDictsEngine;"),
        reason: barrel,
      );
    }
    // ② 任何包的 lib/ / bin/ 都不碰句柄封装类、测试入口，也不绕过 barrel 直接 import
    //    引擎源文件。（barrel 里那句 `hide FushiDictsEngine` 正是不导出它，不算。）
    const String hideClause =
        "export 'src/engine/fushidicts.dart' hide FushiDictsEngine;";
    final RegExp reach = RegExp(
      r'\bFushiDictsEngine\b|\bEngineUnderTest\b|engine_testing\.dart|'
      r'fushi_dictionary/src/engine/fushidicts\.dart',
    );
    expect(
      <String>[
        for (final MapEntry<String, String> e in all.entries)
          if (!e.key.startsWith(engineDir) &&
              e.key != testing &&
              reach.hasMatch(codeOf(e.value).replaceAll(hideClause, '')))
            e.key,
      ],
      isEmpty,
      reason: '宿主代码经 FushiDicts 的命令用引擎',
    );

    // ③ 门面上没有同步装载 / 同步取实例的入口：这些名字不得复活。
    final String facade = codeOf(all['${engineDir}fushidicts.dart']!);
    const Set<String> forbidden = <String>{
      'instance',
      'isInitialized',
      'hasPendingDicts',
      'initialize',
      'initializeTyped',
      'scheduleTyped',
      'rebuild',
      'withPaths',
      'borrowForBackground',
      'lookupInBackground',
      'tokenizeWithReadingsInBackground',
      'loadPendingNow',
    };
    final CompilationUnit unit = DartSource(facade).unit;
    expect(<String>[
      for (final MethodDeclaration method in nodesOf<MethodDeclaration>(unit))
        if (method.isStatic && forbidden.contains(method.name.lexeme))
          method.name.lexeme,
      for (final FieldDeclaration field in nodesOf<FieldDeclaration>(unit))
        if (field.isStatic)
          for (final VariableDeclaration variable in field.fields.variables)
            if (forbidden.contains(variable.name.lexeme)) variable.name.lexeme,
    ], isEmpty);
    expect(facade, isNot(contains('_applyPendingIfAny')));
    final RegExp anySyncUse = RegExp(
      r'FushiDicts\s*\.\s*(instance|isInitialized|hasPendingDicts|initialize|'
      r'initializeTyped|scheduleTyped|rebuild|withPaths)\b',
    );
    expect(<String>[
      for (final MapEntry<String, String> e in all.entries)
        if (anySyncUse.hasMatch(codeOf(e.value))) e.key,
    ], isEmpty);
  });

  test('「引擎跟上最新排期」是内容命令的类型保证', () {
    final String isolate = File(
      p.join(
        root,
        'packages',
        'fushi_dictionary',
        'lib',
        'src',
        'engine',
        'engine_isolate.dart',
      ),
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final String facade = File(
      p.join(
        root,
        'packages',
        'fushi_dictionary',
        'lib',
        'src',
        'engine',
        'fushidicts.dart',
      ),
    ).readAsStringSync().replaceAll('\r\n', '\n');

    // 读引擎内容的命令全是 _ContentCmd。
    for (final String name in <String>[
      'Settle',
      'Lookup',
      'Tokenize',
      'MatchLengths',
      'Frequencies',
      'Media',
      'BorrowedJob',
    ]) {
      expect(
        isolate,
        contains('class _Cmd$name extends _ContentCmd {'),
        reason: name,
      );
    }
    // 引擎侧：装载只有一个触发点——见到内容命令先结算；各 case 里不再各自调。
    expect(
      '_settle();'.allMatches(isolate).length,
      1,
      reason: '_settle 的调用点只有 _run 开头那一处',
    );
    expect(isolate, contains('if (command is _ContentCmd) _settle();'));
    // 宿主侧：往引擎发消息的底层方法只被「控制」「内容」两个入口调；内容入口先等
    // 宿主的 spec 派生落定。去掉这一等（F4 的变异）这里就红。
    expect('_send<T>(command)'.allMatches(isolate).length, 3);
    expect(isolate, contains('Future<T> request<T>(_ControlCmd command) =>'));
    // 按语法树取（BUG-5876）：引擎库 = fushidicts.dart 主壳 + engine_isolate.dart 等 part。
    final String body = DartSource.library(
      p.join(
        root,
        'packages',
        'fushi_dictionary',
        'lib',
        'src',
        'engine',
        'fushidicts.dart',
      ),
    ).declarationCode('content', owner: '_EngineClient');
    expect(body, startsWith('Future<T> content<T>(_ContentCmd command) {'));
    expect(body, contains('FushiDicts._specDerivation == null'));
    expect(body, contains('FushiDicts._derivationSettled().then('));
    // 门面上的内容命令一律经 _content（参数类型是 _ContentCmd，传控制命令编不过）。
    expect(
      facade,
      contains('static Future<T> _content<T>(_ContentCmd command) =>'),
    );
    expect(
      RegExp(r'_EngineClient\.instance\s*\.\s*_send').hasMatch(facade),
      isFalse,
    );
  });

  test('app 的元数据写入不同步盘点磁盘，装载 spec 只在一处派生', () {
    // 装载排期在查词服务里；AppModel 只是装配（两份一起算「app 里只在一处派生」）。
    final String app =
        <String>['app_model.dart', 'dictionary_lookup_service.dart']
            .map(
              (String name) => File(
                p.join(root, 'fushi', 'lib', 'src', 'models', name),
              ).readAsStringSync(),
            )
            .join('\n');
    final String code = codeOf(app);
    // 元数据写入的回调体里不许出现任何同步盘点（`*Sync(`）：它只登记一次异步派生。
    // 两个入口都按语法树在查词服务里取（BUG-5876）。
    final DartSource service = DartSource.library(
      p.join(
        root,
        'fushi',
        'lib',
        'src',
        'models',
        'dictionary_lookup_service.dart',
      ),
    );
    final String rebuildBody = service.declarationCode(
      'requestEngineReschedule',
      owner: 'DictionaryLookupService',
    );
    expect(
      <String>[
        for (final MethodInvocation call in nodesOf<MethodInvocation>(
          service.body(
            'requestEngineReschedule',
            owner: 'DictionaryLookupService',
          ),
        ))
          if (call.methodName.name.endsWith('Sync')) call.toSource(),
      ],
      isEmpty,
      reason: 'requestEngineReschedule 在元数据写入那一帧里跑，不得读盘',
    );
    expect(rebuildBody, contains('scheduleEngine()'));
    // 派生有界（F7）：盘点套预算，且无论超时 / 抛异常都让登记给引擎的那份落定——
    // 否则之后的每一次查词都跟着挂起。
    final String deriveBody = service.declarationCode(
      'scheduleEngine',
      owner: 'DictionaryLookupService',
    );
    expect(
      deriveBody,
      contains('FushiDicts.noteSpecDerivation(settled.future);'),
    );
    expect(
      RegExp(
        r'\.timeout\(\s*kEngineSpecDerivationBudget,',
      ).hasMatch(deriveBody),
      isTrue,
    );
    expect(
      RegExp(r'finally \{\s*settled\.complete\(\);').hasMatch(deriveBody),
      isTrue,
    );
    expect('FushiDicts.schedule('.allMatches(code).length, 1);
    expect(code, isNot(contains('engineContentStampOfSync')));
    expect(code, isNot(contains('_recheckDictionaryFileHealthSync')));
    expect(
      code,
      contains('FushiDicts.noteSpecDerivation('),
      reason: '盘点在飞期间的查词要等它落定',
    );
  });

  group('本机用户查词只有 DictionaryLookupService.lookup(LookupQuery) 一个入口', () {
    test('查词入口只在查词服务上：本机用户一个、替对端一个，都只收 LookupQuery', () {
      // 按语法树取方法声明：返回类型是 `Future<DictionarySearchResult>`（可空也算）的就是
      // 查词入口。
      List<MethodDeclaration> entriesOf(String path, String owner) =>
          <MethodDeclaration>[
            for (final MethodDeclaration m in nodesOf<MethodDeclaration>(
              DartSource.file(path).unit,
            ))
              if (ownerOf(m) == owner &&
                  !m.isGetter &&
                  !m.isSetter &&
                  _isLookupResultFuture(m.returnType))
                m,
          ];
      expect(
        entriesOf('lib/src/models/app_model.dart', 'AppModel'),
        isEmpty,
        reason: '查词入口归查词服务（F7），AppModel 上不再有查词方法',
      );
      final List<MethodDeclaration> entries = entriesOf(
        'lib/src/models/dictionary_lookup_service.dart',
        'DictionaryLookupService',
      );
      expect(
        <String>[
          for (final MethodDeclaration m in entries)
            if (!m.name.lexeme.startsWith('_')) m.name.lexeme,
        ],
        <String>['lookup', 'lookupForRequester'],
        reason:
            '多一个维度就给 LookupQuery 加字段，不加第三个查词入口'
            '（此前是 searchDictionary / searchDictionaryWithRuby / '
            'searchDictionaryForUser 三个，各带一截参数）。lookup = 本机用户，'
            'lookupForRequester = 替对端 / 浏览器扩展（只查本机词典、不叠作品配置）',
      );
      for (final String name in <String>['lookup', 'lookupForRequester']) {
        final MethodDeclaration entry = entries.singleWhere(
          (MethodDeclaration m) => m.name.lexeme == name,
        );
        final TypeArgumentList? resultType =
            (entry.returnType! as NamedType).typeArguments;
        expect(
          (resultType!.arguments.single as NamedType).question,
          isNull,
          reason: '$name 的结果不可空',
        );
        final FormalParameter first = entry.parameters!.parameters.first;
        expect(first.isPositional, isTrue, reason: name);
        expect(first.name?.lexeme, 'query', reason: name);
        expect(
          nodesOf<NamedType>(first).map((NamedType t) => t.name.lexeme),
          contains('LookupQuery'),
          reason: name,
        );
      }
    });

    test('lookupForRequester 只由互联域装配的远端查词服务调', () {
      final List<String> callers = <String>[
        for (final SourceFile e in dartSourcesUnder('lib'))
          if (codeOf(e.text).contains('.lookupForRequester(')) e.path,
      ];
      expect(callers, <String>[
        'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
      ]);
    });

    test('lib 里没有按旧入口名发起的本机查词', () {
      final List<String> offenders = <String>[];
      for (final SourceFile e in dartSourcesUnder('lib')) {
        final String raw = e.text;
        if (!raw.contains('searchDictionary')) continue;
        final String source = codeOf(raw);
        if (RegExp(
          r'\bsearchDictionary(WithRuby|ForUser)\b|'
          r'\bsearchDictionary\(\s*searchTerm:',
        ).hasMatch(source)) {
          offenders.add(e.path);
        }
      }
      expect(offenders, isEmpty);
    });
  });
}

/// 语料路径（相对 `fushi/`）→ 仓库相对 posix 路径。
String _repoRel(String corpusPath) => corpusPath.startsWith('../')
    ? corpusPath.substring(3)
    : 'fushi/$corpusPath';

String _repoRoot() {
  Directory dir = Directory.current;
  while (!File(
    p.join(dir.path, 'native', 'fushidicts', 'CMakeLists.txt'),
  ).existsSync()) {
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      fail('could not locate repo root from ${Directory.current.path}');
    }
    dir = parent;
  }
  return dir.path;
}

/// [type] 是 `Future<DictionarySearchResult>` 或 `Future<DictionarySearchResult?>`。
bool _isLookupResultFuture(TypeAnnotation? type) =>
    type is NamedType &&
    type.name.lexeme == 'Future' &&
    type.typeArguments?.arguments.length == 1 &&
    switch (type.typeArguments!.arguments.single) {
      final NamedType n => n.name.lexeme == 'DictionarySearchResult',
      _ => false,
    };
