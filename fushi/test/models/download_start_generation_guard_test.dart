// 结构守卫：下载中心的启动流程与下载流水线运行时只认「开始时拿到的那一代」（架构重构 F6）。
//
// 两类逃逸路径，各用一条规则卡住：
//
// 1. **流程跑到下一代的库上**。替某一代跑的多步异步流程（启动下载中心、迁移旧任务、刷新
//    保留集合、恢复内置引擎会话、起流水线运行时）中途卡在某个 await 上，这一代关闭、下一代
//    打开之后它才醒来——如果它读的是「当前的库 / 当前的偏好仓库」，后半段就跑在了下一代上
//    （重复的旧任务迁移、盖掉下一代刚写的进程级字段）。规则：[_sessionBoundFlows] 里的每个
//    函数体内不读 `database` / `prefsRepo` / `_session`（只用参数给的那一代），并且每个
//    `await` 都经 `session.whileOpen(`——这一代一开始关闭，流程就停在那个 await 上。
//
// 2. **握连接的对象建在登记之外**。流水线运行时的那几样（流水线 / 订阅 / 保活 / 刮削协调 /
//    补字幕 / 后端）只许在 `_videoDownloadPipelineRuntimeSlot.obtain` 的工厂里构造，不许再
//    有裸的可空字段缓存它们。
//
// 行为断言在 video_download_pipeline_runtime_generation_test.dart 与
// test/startup/database_session_test.dart（whileOpen / SessionLane）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 替某一代跑的流程（签名到参数表左括号为止）。
const List<String> _sessionBoundFlows = <String>[
  'Future<void> startAnimeDownloadService()',
  'Future<void> _launchVideoDownloadPipeline(',
  'Future<void> _importLegacyVideoDownloads(',
  'Future<Set<String>> _refreshAnimeDownloadPlanIds(',
  'Future<void> _restoreEmbeddedTorrentSession(',
  'Future<void> _checkpointEmbeddedVideoDownload(',
  'Future<void> _saveEmbeddedTorrentResume(',
  'Future<void> _startVideoDownloadPipelineRuntime(',
  'VideoDownloadPipelineRuntime _buildVideoDownloadPipelineRuntime(',
  'VideoDownloadPipelineRuntime _assembleVideoDownloadPipelineRuntime(',
];

/// 流程开头「取这一代」的那两行：只有流程的入口可以读当前的一代与它的偏好仓库。
const Map<String, List<String>> _entryCaptures = <String, List<String>>{
  'Future<void> startAnimeDownloadService()': <String>[
    'final DatabaseSession session = _requireSession();',
    'final PreferencesRepository prefs = prefsRepo;',
  ],
};

/// 读「当前是哪一代 / 当前的库 / 当前的偏好仓库」：裸的 `database`（不是 `x.database`、
/// 不是命名实参 `database:`）、`prefsRepo`、`_prefsRepo`、`_database`、`_session`、
/// `_requireSession(`、`_ownerScope`。
final RegExp _readsCurrentGeneration = RegExp(
  r'(?<![\w.])database\b(?!\s*:)'
  r'|(?<![\w.])(?:prefsRepo|_prefsRepo|_database|_session|_ownerScope)\b'
  r'|\b_requireSession\(',
);

/// 没经 `session.whileOpen(` 的 await。
final RegExp _unguardedAwait = RegExp(r'\bawait\b(?!\s+session\.whileOpen\()');

/// 握着某一代连接的运行时对象的类型：不许再有这些类型的裸可空字段。
final RegExp _bareRuntimeField = RegExp(
  r'^  (?:static )?(?:late )?(?:VideoDownloadPipelineService'
  r'|VideoDownloadSubscriptionService|VideoDownloadJobsKeepAliveBinding'
  r'|VideoSubtitleBackfillService|VideoSourceScrapeCoordinator'
  r'|VideoDownloadPipelineRuntime|VideoDownloadBackendCache|TorrentBackend'
  r'|VideoResourceRegistry|VideoSubtitleRegistry)\?? (_\w+)(?:;| =)',
  multiLine: true,
);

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
    'lib/src/models/app_model.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  for (final String signature in _sessionBoundFlows) {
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

  test('下载中心启动流程里调用的每个带 session 的步骤都在守卫清单里', () {
    final Set<String> listed = <String>{
      for (final String signature in _sessionBoundFlows)
        RegExp(
          r'(\w+)\($',
        ).firstMatch(signature.replaceAll('()', '('))!.group(1)!,
    };
    final Set<String> called = <String>{};
    for (final String signature in _sessionBoundFlows) {
      final String body = maskCommentsAndStrings(methodBody(source, signature));
      // 把这一代传下去的私有方法调用：`_name(…, session, …)`（直接实参，不含嵌套调用）。
      for (final RegExpMatch m in RegExp(
        r'\b(_[a-z]\w*)\(\s*(?:[^;{}()]*,\s*)?session\b(?!\.)',
      ).allMatches(body)) {
        called.add(m.group(1)!);
      }
    }
    expect(
      called.difference(listed),
      isEmpty,
      reason: '新加的「替这一代跑」的步骤：把它的签名加进 _sessionBoundFlows',
    );
  });

  test('流水线运行时握连接的对象只在登记槽位的工厂里构造，没有裸字段缓存它们', () {
    final String code = maskCommentsAndStrings(source);
    expect(
      <String>[
        for (final RegExpMatch m in _bareRuntimeField.allMatches(code))
          m.group(1)!,
      ],
      // 交互式查字幕按需建的那一套：只握 http client，不握连接，收尾在 dispose 基线里。
      <String>['_onDemandSubtitleRegistry'],
      reason:
          '握着某一代连接的运行时对象不许用裸的可空字段缓存：放进 '
          'VideoDownloadPipelineRuntime，由 _videoDownloadPipelineRuntimeSlot 持有',
    );

    for (final String constructor in <String>[
      'VideoDownloadPipelineService(',
      'VideoDownloadSubscriptionService(',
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
    expect(
      _bareRuntimeField.hasMatch(
        '  VideoDownloadPipelineService? _videoDownloadPipelineService;',
      ),
      isTrue,
    );
    expect(
      _bareRuntimeField.hasMatch('  TorrentBackend? _videoDownloadBackend;'),
      isTrue,
    );
    expect(
      _bareRuntimeField.hasMatch(
        '  VideoDownloadPipelineService? get videoDownloadPipelineService =>',
      ),
      isFalse,
    );
  });
}
