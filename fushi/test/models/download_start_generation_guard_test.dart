// 结构守卫：下载中心的启动流程与下载流水线运行时只认「开始时拿到的那一代」（架构重构 F6）。
//
// 握着某一代的调用方分两类，类型不同、规则相反，各卡各的：
//
// 1. **替这一代跑的启动 / 重建流程**（[_startupFlows]，握 `DatabaseSession session`）。
//    多步异步流程（启动下载中心、迁移旧任务、刷新保留集合、恢复内置引擎会话、起流水线
//    运行时）中途卡在某个 await 上，这一代关闭、下一代打开之后它才醒来——如果它读的是
//    「当前的库 / 当前的偏好仓库」，后半段就跑在了下一代上（重复的旧任务迁移、盖掉下一代
//    刚写的进程级字段）。规则：函数体内不读 `database` / `prefsRepo` / `_session`（只用
//    参数给的那一代），并且每个 `await` 都经 `session.whileOpen(`——这一代一开始关闭，
//    流程就停在那个 await 上。
//
// 2. **这一代的资源在存活期内发出的回调**（[_resourceCallbacks]，握 `SessionCallback
//    callback`：投递后的 checkpoint、周期 resume 保存、租约变更引发的保留集合刷新）。它们
//    不是流程：关库排空期间在飞的那一步必须完整跑完（先排空、后关连接），掐掉一半就是
//    「库里记着任务、内置引擎没有它的 resume」。规则：函数体内同样不读当前的一代，连接
//    只取 `callback.database`；**不许出现 `whileOpen`**，也不握 `DatabaseSession`；入口
//    只有 `session.runResourceCallback` / `session.postResourceCallback`
//    （`SessionCallback` 没有别的构造途径，编译器卡着），不裸 `unawaited`。
//
//    两类共用的只读一层（[_sharedReads]）不握任何一代、不写进程级字段：连接由调用方给。
//
// 3. **握连接的对象建在登记之外**。流水线运行时的那几样（流水线 / 订阅 / 保活 / 刮削协调 /
//    补字幕 / 后端）只许在 `_videoDownloadPipelineRuntimeSlot.obtain` 的工厂里构造，不许再
//    有裸的可空字段缓存它们。
//
// 行为断言在 video_download_pipeline_runtime_generation_test.dart 与
// test/startup/database_session_test.dart（whileOpen / 资源回调 / SessionLane）。
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// 替某一代跑的启动 / 重建流程（签名到参数表左括号为止）。
const List<String> _startupFlows = <String>[
  'Future<void> startDownloadCenter()',
  'Future<void> _launchVideoDownloadPipeline(',
  'Future<TorrentRetention> _refreshTorrentRetention(',
  'Future<void> _restoreEmbeddedTorrentSession(',
  'Future<void> _startVideoDownloadPipelineRuntime(',
  'VideoDownloadPipelineRuntime _buildVideoDownloadPipelineRuntime(',
  'VideoDownloadPipelineRuntime _assembleVideoDownloadPipelineRuntime(',
];

/// 这一代的资源在存活期内发出的回调：签名（到参数表左括号为止）→ 去掉空白后的完整
/// 声明头（钉住它握的是 `SessionCallback`，不是 `DatabaseSession`）。
const Map<String, String> _resourceCallbacks = <String, String>{
  'Future<void> _checkpointEmbeddedVideoDownload(':
      'Future<void>_checkpointEmbeddedVideoDownload('
      'VideoDownloadJobRowjob,SessionCallbackcallback,)async{',
  'Future<void> _reportDownloadJobRetention(':
      'Future<void>_reportDownloadJobRetention('
      'Set<String>hashes,SessionCallbackcallback,)async{',
  'Future<TorrentRetention> _refreshTorrentRetentionInCallback(':
      'Future<TorrentRetention>_refreshTorrentRetentionInCallback('
      'SessionCallbackcallback,)async{',
};

/// 两类调用方共用的只读一层：连接由调用方按自己握的那一代给。
const List<String> _sharedReads = <String>[
  'Future<Map<TorrentRetentionHolder, Set<String>>> '
      '_loadTorrentRetentionReports(',
];

/// 流程开头「取这一代」的那两行：只有流程的入口可以读当前的一代与它的偏好仓库。
const Map<String, List<String>> _entryCaptures = <String, List<String>>{
  'Future<void> startDownloadCenter()': <String>[
    'final DatabaseSession session = _context.requireDatabaseSession();',
    'final PreferencesRepository prefs = _prefs;',
  ],
};

/// 读「当前是哪一代 / 当前的库 / 当前的偏好仓库」：裸的 `database`（不是 `x.database`、
/// 不是命名实参 `database:`）、`prefsRepo`、`_prefsRepo`、`_prefs`、`_database`、`_session`、
/// `_requireSession(`、`_ownerScope`，以及经宿主接口现取的 `_context.database` /
/// `_context.prefsRepo` / `_context.currentDatabaseSession` / `requireDatabaseSession(`
/// （下载中心在 [DownloadCenterHost] 里，经 `DownloadCenterContext` 读当前的一代）。
final RegExp _readsCurrentGeneration = RegExp(
  r'(?<![\w.])database\b(?!\s*:)'
  r'|(?<![\w.])(?:prefsRepo|_prefsRepo|_prefs|_database|_session|_ownerScope)\b'
  r'|\b_context\.(?:database|prefsRepo|currentDatabaseSession)\b'
  r'|\b_requireSession\(|\brequireDatabaseSession\(',
);

/// 没经 `session.whileOpen(` 的 await。
final RegExp _unguardedAwait = RegExp(r'\bawait\b(?!\s+session\.whileOpen\()');

/// 回调体里不许出现的：`whileOpen`（那是流程的规则）与任何 `session` 标识符（回调不握
/// `DatabaseSession`）。
final RegExp _flowOnlyInCallback = RegExp(r'\bwhileOpen\b|\bsession\b');

/// 只读共用层里不许出现的：任何一代的持有者，以及对私有字段的赋值。
final RegExp _holderInSharedRead = RegExp(
  r'\bwhileOpen\b|\bsession\b|\bcallback\b',
);
final RegExp _privateFieldWrite = RegExp(
  r'(?<![\w.])_\w+\s*(?:\?\?)?=(?![=>])',
);

/// 握着某一代连接的运行时对象的类型：不许再有这些类型的裸可空字段。
const Set<String> _runtimeObjectTypes = <String>{
  'VideoDownloadPipelineService',
  'VideoDownloadSubscriptionService',
  'VideoDownloadJobsKeepAliveBinding',
  'VideoSubtitleBackfillService',
  'VideoSourceScrapeCoordinator',
  'VideoDownloadPipelineRuntime',
  'VideoDownloadBackendCache',
  'TorrentBackend',
  'VideoResourceRegistry',
  'VideoSubtitleRegistry',
};

/// 按语法树找出类里以 [_runtimeObjectTypes] 声明的私有字段名（getter / 方法不算）。
List<String> _bareRuntimeFields(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> hits = <String>[];
  for (final FieldDeclaration field in nodesOf<FieldDeclaration>(unit)) {
    final TypeAnnotation? type = field.fields.type;
    if (type is! NamedType || !_runtimeObjectTypes.contains(type.name.lexeme)) {
      continue;
    }
    for (final VariableDeclaration v in field.fields.variables) {
      if (v.name.lexeme.startsWith('_')) {
        hits.add(v.name.lexeme);
      }
    }
  }
  return hits;
}

String _withoutEntryCaptures(String signature, String body) {
  String out = body;
  for (final String line in _entryCaptures[signature] ?? const <String>[]) {
    expect(out, contains(line), reason: '$signature 的入口必须先取这一代');
    out = out.replaceFirst(line, '');
  }
  return out;
}

List<String> _offendingLines(String body, RegExp pattern) => <String>[
  for (final String line in maskCommentsAndStrings(body).split('\n'))
    if (pattern.hasMatch(line)) line.trim(),
];

void main() {
  final String source = File(
    'lib/src/models/download_center_host.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  final DartSource hostAst = DartSource(source);

  for (final String signature in _startupFlows) {
    test('$signature…：只用它那一代的连接与偏好仓库，每个 await 都经 '
        'session.whileOpen', () {
      final String body = _withoutEntryCaptures(
        signature,
        methodBody(source, signature),
      );
      expect(
        _offendingLines(body, _readsCurrentGeneration),
        isEmpty,
        reason:
            '流程中途读了「当前的」库 / 偏好仓库 / 一代：换代之后它就跑在下一代上。'
            '连接取 session.database，偏好仓库用流程开头取的那一份',
      );
      expect(
        _offendingLines(body, _unguardedAwait),
        isEmpty,
        reason:
            '这个 await 没经 session.whileOpen：这一代关闭之后流程还会醒来接着跑。'
            '写成 await session.whileOpen(<原来的 future>)',
      );
    });
  }

  for (final MapEntry<String, String> entry in _resourceCallbacks.entries) {
    final String signature = entry.key;
    test('$signature…：资源回调握 SessionCallback，只用它那一代的连接，不经 whileOpen', () {
      expect(
        compactCode(source),
        contains(entry.value),
        reason:
            '资源回调的参数是 SessionCallback（只能在 session.runResourceCallback / '
            'postResourceCallback 里拿到），不是 DatabaseSession',
      );
      final String body = methodBody(source, signature);
      expect(
        _offendingLines(body, _readsCurrentGeneration),
        isEmpty,
        reason:
            '回调读了「当前的」库 / 偏好仓库 / 一代：换代之后它就读写下一代。'
            '连接取 callback.database',
      );
      expect(
        _offendingLines(body, _flowOnlyInCallback),
        isEmpty,
        reason:
            '资源回调不是启动流程：关库排空期间在飞的那一步必须跑完，不许经 '
            'session.whileOpen（一开始关闭就掐断），也不握 DatabaseSession',
      );
    });
  }

  for (final String signature in _sharedReads) {
    test('$signature…：只读的共用层不握任何一代、不写进程级字段', () {
      final String body = methodBody(source, signature);
      expect(_offendingLines(body, _readsCurrentGeneration), isEmpty);
      expect(
        _offendingLines(body, _holderInSharedRead),
        isEmpty,
        reason: '连接由调用方给：流程给 session.database，回调给 callback.database',
      );
      expect(
        _offendingLines(body, _privateFieldWrite),
        isEmpty,
        reason: '写字段是两类调用方各自那一层的事（流程那层带 whileOpen 的丢弃语义）',
      );
    });
  }

  test('每个把 session / callback 往下传的私有步骤都在对应那一类的守卫清单里', () {
    Set<String> names(Iterable<String> signatures) => <String>{
      for (final String signature in signatures)
        RegExp(
          r'(\w+)\($',
        ).firstMatch(signature.replaceAll('()', '('))!.group(1)!,
    };
    // 把握着的那一代直接传下去的私有方法调用：`_name(…, <holder>, …)`（直接实参，不含
    // 嵌套调用，不含 `<holder>.database` 这种只传连接的）。
    Set<String> passesDown(Iterable<String> signatures, String holder) {
      final Set<String> called = <String>{};
      for (final String methodName in names(signatures)) {
        final FunctionBody body = hostAst.body(
          methodName,
          owner: 'DownloadCenterHost',
        );
        for (final MethodInvocation call in nodesOf<MethodInvocation>(body)) {
          final String callee = call.methodName.name;
          if (!callee.startsWith('_') || callee.length < 2) continue;
          final int second = callee.codeUnitAt(1);
          if (second < 0x61 || second > 0x7A) continue;
          final bool passesHolder = call.argumentList.arguments.any((
            Argument arg,
          ) {
            final Expression expr = arg.argumentExpression.unParenthesized;
            return expr is SimpleIdentifier && expr.name == holder;
          });
          if (passesHolder) called.add(callee);
        }
      }
      return called;
    }

    expect(
      passesDown(_startupFlows, 'session').difference(names(_startupFlows)),
      isEmpty,
      reason: '新加的「替这一代跑」的步骤：把它的签名加进 _startupFlows',
    );
    expect(
      passesDown(
        _resourceCallbacks.keys,
        'callback',
      ).difference(names(_resourceCallbacks.keys)),
      isEmpty,
      reason: '新加的资源回调步骤：把它的签名加进 _resourceCallbacks',
    );
    // 两类各自的提交层都读同一个只读层，连接各给各的。
    expect(
      compactCode(
        methodBody(
          source,
          'Future<TorrentRetention> _refreshTorrentRetention(',
        ),
      ),
      contains(
        '_loadTorrentRetentionReports(session.database);'
        'return_recordTorrentRetention(awaitsession.whileOpen(load));',
      ),
    );
    expect(
      compactCode(
        methodBody(
          source,
          'Future<TorrentRetention> _refreshTorrentRetentionInCallback(',
        ),
      ),
      contains('await_loadTorrentRetentionReports(callback.database);'),
    );
  });

  test('资源回调的入口是 session.runResourceCallback / postResourceCallback，'
      'SessionCallback 没有别的来路', () {
    final String leases = methodBody(
      source,
      'void _onPeerTorrentLeasesChanged(',
    );
    expect(
      compactCode(leases),
      contains(
        '_torrentRetention.report(TorrentRetentionHolder.peerLeases,hashes);',
      ),
      reason: '租约变更只重报租约这一类持有者（全量），不重读任何一代的库',
    );
    expect(
      _offendingLines(
        leases,
        RegExp(r'\bwhileOpen\b|\bcallback\b|\bdatabase\b|\bsession\b'),
      ),
      isEmpty,
      reason: '租约表是进程级的：变更处理不读库、不归任何一代',
    );
    final String startCenter = compactCode(
      methodBody(source, 'Future<void> startDownloadCenter()'),
    );
    expect(
      startCenter.contains('RetentionTick') ||
          startCenter.contains('postMaintenanceSweep'),
      isFalse,
      reason:
          '下载中心不再挂周期节拍：维护扫描与 resume 周期落盘是内置引擎宿主自己的时钟'
          '（EmbeddedTorrentHost.runMaintenance）；旧 JSON 计划在开库后的宿主步骤里一次'
          '导入，运行期没有变更、不需要周期重报',
    );
    expect(
      compactCode(
        methodBody(
          source,
          'VideoDownloadPipelineRuntime _assembleVideoDownloadPipelineRuntime(',
        ),
      ),
      contains(
        'downloadJobRetention:HostProvided<DownloadJobRetentionReport>('
        '(Set<String>hashes)=>'
        'session.runResourceCallback<void>((SessionCallbackcallback)=>'
        '_reportDownloadJobRetention(hashes,callback),',
      ),
      reason: '任务行这一类持有者的保留登记是下载运行时（这一代的资源）发出的回调',
    );
    expect(
      compactCode(
        methodBody(
          source,
          'VideoDownloadPipelineRuntime _assembleVideoDownloadPipelineRuntime(',
        ),
      ),
      contains(
        'embeddedCheckpoint:HostProvided<DownloadEmbeddedCheckpoint>('
        '(VideoDownloadJobRowjob)=>'
        'session.runResourceCallback<void>((SessionCallbackcallback)=>'
        '_checkpointEmbeddedVideoDownload(job,callback),',
      ),
      reason: '投递后的 checkpoint 是流水线（这一代的资源）发出的回调',
    );

    // SessionCallback 只有私有构造、身上没有 whileOpen：类型把两类调用方分开。
    const String sessionPath = 'lib/src/startup/database_session.dart';
    final String sessionSource = File(
      sessionPath,
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final String callbackClass = maskCommentsAndStrings(
      DartSource.library(sessionPath).typeCode('SessionCallback'),
    );
    expect(callbackClass, startsWith('final class SessionCallback {'));
    expect(callbackClass, contains('SessionCallback._(this._session);'));
    expect(
      RegExp(r'\bSessionCallback\(').hasMatch(callbackClass),
      isFalse,
      reason: 'SessionCallback 不许有公开构造：只能由 session 在跑回调时交出',
    );
    expect(
      RegExp(r'\bwhileOpen\b|\bisOpen\b').hasMatch(callbackClass),
      isFalse,
      reason: '回调不问「这一代还开着吗」：关闭途中照常跑完',
    );
    expect(
      'SessionCallback._('.allMatches(maskCommentsAndStrings(sessionSource)),
      hasLength(2),
      reason: '构造只出现在类里的声明与 runResourceCallback 里的那一处',
    );
  });

  test('流水线运行时握连接的对象只在登记槽位的工厂里构造，没有裸字段缓存它们', () {
    final String code = maskCommentsAndStrings(source);
    expect(
      _bareRuntimeFields(source),
      isEmpty,
      reason:
          '握着某一代连接的运行时对象不许用裸的可空字段缓存：放进 '
          'VideoDownloadPipelineRuntime，由 _videoDownloadPipelineRuntimeSlot 持有',
    );

    for (final String constructor in <String>[
      // 管线 + 订阅由引擎 DownloadRuntime 组装（download_runtime_assembly_guard_test）。
      'DownloadRuntime.start(',
      'VideoDownloadJobsKeepAliveBinding(',
      'VideoSourceScrapeCoordinator(',
      'VideoDownloadPipelineRuntime(',
    ]) {
      final Iterable<RegExpMatch> uses = RegExp(
        '(?<![\\w.<])${RegExp.escape(constructor)}',
      ).allMatches(code);
      expect(uses, hasLength(1), reason: '$constructor…) 只该构造一处');
      final String assemble = methodBody(
        source,
        'VideoDownloadPipelineRuntime _assembleVideoDownloadPipelineRuntime(',
      );
      expect(
        assemble,
        contains(constructor),
        reason: '$constructor…) 只在运行时的构造本体里出现',
      );
    }

    // 构造本体只经 build 调用，build 只在槽位 obtain 的工厂里调用。
    expect(
      '_assembleVideoDownloadPipelineRuntime('.allMatches(code),
      hasLength(2),
    );
    expect(
      '_buildVideoDownloadPipelineRuntime('.allMatches(code),
      hasLength(2),
    );
    final String start = compactCode(
      methodBody(source, 'Future<void> _startVideoDownloadPipelineRuntime('),
    );
    expect(
      start,
      contains(
        '_videoDownloadPipelineRuntimeSlot.obtain(session,(){'
        'finalVideoDownloadPipelineRuntimebuilt='
        '_buildVideoDownloadPipelineRuntime(session,prefs,providers);',
      ),
      reason: '握连接的整套对象在 obtain 的工厂里构造：登记被拒时工厂不执行',
    );
    expect(
      compactCode(
        methodBody(
          source,
          'VideoDownloadPipelineRuntime _buildVideoDownloadPipelineRuntime(',
        ),
      ),
      contains('return_assembleVideoDownloadPipelineRuntime('),
    );
  });

  test('守卫自检：认得出读当前一代、没经 whileOpen 的 await、裸的运行时字段', () {
    for (final String line in <String>[
      'database: database,',
      'final x = await foo(database);',
      'prefsRepo.btSites,',
      'SyncRepository(_database)',
      'final s = _requireSession();',
      '_slot.obtain(_ownerScope, build);',
      'if (identical(_session, session)) return;',
    ]) {
      expect(_readsCurrentGeneration.hasMatch(line), isTrue, reason: line);
    }
    for (final String line in <String>[
      'database: session.database,',
      'database: db,',
      'prefs.btSites,',
      'session.database.runBackgroundWork<int>(',
    ]) {
      expect(_readsCurrentGeneration.hasMatch(line), isFalse, reason: line);
    }
    expect(_unguardedAwait.hasMatch('await store.loadAll();'), isTrue);
    expect(
      _unguardedAwait.hasMatch('final x = await _refresh(store, session);'),
      isTrue,
    );
    expect(
      _unguardedAwait.hasMatch('await session.whileOpen(store.loadAll());'),
      isFalse,
    );
    for (final String line in <String>[
      'await session.whileOpen(save(keepIds));',
      'final FushiDatabase db = session.database;',
    ]) {
      expect(_flowOnlyInCallback.hasMatch(line), isTrue, reason: line);
    }
    for (final String line in <String>[
      'await save(keepIds, force: true);',
      'final Set<String> ids = await _load(store, callback.database);',
      'if (!callback.sessionClosed) _animeDownloadPlanIds = ids;',
    ]) {
      expect(_flowOnlyInCallback.hasMatch(line), isFalse, reason: line);
    }
    expect(_privateFieldWrite.hasMatch('_animeDownloadPlanIds = ids;'), isTrue);
    expect(_privateFieldWrite.hasMatch('_cache ??= ids;'), isTrue);
    expect(
      _privateFieldWrite.hasMatch(
        'final PeerTorrentLeaseStore? leases = _peerTorrentLeases;',
      ),
      isFalse,
    );
    expect(_privateFieldWrite.hasMatch('if (_a == _b) return;'), isFalse);
    expect(
      _bareRuntimeFields(
        'class _C { VideoDownloadPipelineService? _videoDownloadPipelineService; }',
      ),
      <String>['_videoDownloadPipelineService'],
    );
    expect(
      _bareRuntimeFields('class _C { TorrentBackend? _videoDownloadBackend; }'),
      <String>['_videoDownloadBackend'],
    );
    expect(
      _bareRuntimeFields(
        'class _C { VideoDownloadPipelineService? get videoDownloadPipelineService => null; }',
      ),
      isEmpty,
    );
  });
}
