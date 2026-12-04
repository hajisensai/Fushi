import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// F6 棘轮：`AppModel` 里还没迁到 `DatabaseSession` / `ProcessLifetime` 的手写生命周期代码
/// 只减不增（`lib/src/startup/database_session.dart`）。五道：
///
/// 1. `dispose()` 方法体与 [_disposeBaseline] 逐行相同（按出现次数比，重复行也计数；注释与
///    空行除外，括号收尾行照样算）。里面剩下的是迁移前的进程级存量；新的常驻服务在创建处
///    用 `OwnedSlot.obtain(_processLifetime, …)` 登记，绑库的登记在当前这一代上，都不再往
///    dispose 里加行。迁走一行就把它从基线删掉。
/// 2. 每条关库路径（[_closePaths]）的方法体里不出现任何手写收尾，只调
///    `_closeDatabaseSession`：绑库资源的收尾全在各自的登记处。
/// 3. `app_model.dart` 里的 `??=` 懒建缓存与 [_lazyCacheBaseline] 相同：新的懒建缓存一律用
///    `OwnedSlot`（写槽位与登记是同一步），不再新写 `_x ??= X(database: database)` 这种
///    「建了却没人收、换库后还握着旧连接」的裸字段。
/// 4. `app_model.dart` 里可变的缓存字段（可空 / `late` 非 final）与
///    [_mutableFieldBaseline] 相同：第 3 道只认 `??=` 一种写法，这一道按字段声明卡，
///    `if (_x == null) _x = …`、initialise 里直接赋值都挡得住。按声明解析（不按行）：
///    `dart format` 折成两行的字段、摊成多行的记录类型同样认得。
/// 5. `late final` 字段的初始化式里读「当前的库 / 偏好仓库 / 一代」的次数与
///    [_lateFinalGenerationReadBaseline] 相同：`late final X _x = X(database)` 在首次访问
///    时绑住当时那一代的连接，前四道都看不见它。
const List<String> _disposeBaseline = <String>[
  'unawaited(_session?.detach());',
  'unawaited(_processLifetime.close());',
  'if (_isInitialised) {',
  'unawaited(syncServerController.stop());',
  'syncServerController.dispose();',
  'unawaited(videoRemoteHost.dispose());',
  '}',
  'unawaited(TexthookerWsClientManager.instance.stop());',
  'unawaited(stopFushiApiServer());',
  '_disposeOnDemandSubtitleRegistry();',
  'unawaited(_musicPluginManager?.dispose());',
  '_musicPluginManager = null;',
  '_musicPluginRelay?.dispose();',
  '_musicPluginRelay = null;',
  '_trackingPluginManager?.changes.removeListener(_applyTrackingProviders);',
  'unawaited(_trackingPluginManager?.dispose());',
  '_trackingPluginManager = null;',
  '_trackingPluginProviders = null;',
  'final ExitFlushCallback? mihonExitShutdown = _mihonRuntimeExitShutdown;',
  '_mihonRuntimeExitShutdown = null;',
  'if (mihonExitShutdown != null) {',
  'ExitFlushRegistry.instance.unregister(mihonExitShutdown);',
  '}',
  'unawaited(_shutdownMihonRuntime());',
  '_mihonRuntime = null;',
  'if (_themeListenerAdded) {',
  'themeNotifier.dispose();',
  '}',
  'dictionaryDownloadController.dispose();',
  'recommendedPackDownloadController.dispose();',
  'dictionaryEntriesNotifier.dispose();',
  'dictionarySearchAgainNotifier.dispose();',
  'dictionaryMenuNotifier.dispose();',
  'incognitoNotifier.dispose();',
  'databaseCloseNotifier.dispose();',
  'homeDictionaryTabRequest.dispose();',
  'mediaOpenNotifier.dispose();',
  'audiobookSession.dispose();',
  'audioCtrl.dispose();',
  'gamepadService.dispose();',
  '_prefsRepo?.dispose();',
  'if (_isInitialised) {',
  'mediaHistoryRepo.dispose();',
  '}',
  '_remoteDictionaryReachability.dispose();',
  '_remoteDictionaryCatalogLifecycle?.dispose();',
  '_remoteDictionaryCatalogLifecycle = null;',
  '_remoteLookupHttpClient?.close();',
  '_remoteLookupHttpClient = null;',
  '_stopTorrentNetworkMonitor();',
  '_unregisterEmbeddedTorrentExitFlush();',
  'final Set<String>? keepIds = _embeddedTorrentKeepIds;',
  'unawaited(',
  '_embeddedTorrentHostSlot.take().then(',
  '(EmbeddedTorrentHostClient? host) => host?.dispose(keepIds: keepIds),',
  '),',
  ');',
  'torrentNetworkIssue.dispose();',
  'super.dispose();',
];

/// 关库路径 → 方法体里允许出现的「看起来像收尾」的语句（逐字）。
const Map<String, List<String>> _closePaths = <String, List<String>>{
  'Future<void> _closeDatabaseSession(': <String>[
    'await _session?.close(drainTimeout: drainTimeout);',
  ],
  'Future<void> closeDatabase(': <String>[],
  'Future<void> closeForSrsWriteHost(': <String>[],
  // 词典引擎实例是进程级的（不绑这一代连接）：弹窗进程随后结束，在这里一并释放。
  'Future<void> closeForPopup(': <String>['FushiDicts.disposeInstance();'],
  'Future<void> retryInitialise(': <String>[],
};

/// 手写收尾的形状：对某个对象调 dispose / close / stop / cancel / detach / 撤订阅 / quiesce，
/// 调模块级的 uninstall，或把排空上界写死。
final RegExp _handWrittenTeardown = RegExp(
  r'\.(dispose|disposeInstance|close|stop|stopAll|cancel|detach|removeListener'
  r'|quiesce\w*)\('
  r'|\buninstall\w*\('
  r'|stopDrainTimeout',
);

/// `app_model.dart` 里现存的 `??=`（赋值目标 → 出现次数）。都不握某一代连接：要么与库无关，
/// 要么经闭包现取（`() => database`）。
const Map<String, int> _lazyCacheBaseline = <String, int>{
  '_relaySrsNoteWriter': 1,
  '_systemNotifier': 1,
  'musicRemoteMediaResolver': 1,
  'musicServerBindingLoader': 1,
  'InterconnectMusicHosts.instance': 1,
  'musicFushiHostTrackOpener': 1,
  'musicServerLoudnessResolver': 1,
  '_appleMusicRatingsClient': 1,
  'musicServerDownloadLyricsSaver': 1,
  'musicServerDownloadHostLyricsSaver': 1,
  '_musicPluginManager': 1,
  '_cacheManager': 1,
  '_emojiRegexInstance': 1,
  '_mihonRuntimeShutdown': 1,
  '_trackerSubscriptionService': 1,
  '_embeddedTorrentExitFlush': 1,
  '_audiobookMaterialService': 1,
  '_remoteDictionaryCatalogLifecycle': 1,
  'segmentedText': 1,
  'all[noteTypeId]': 1,
  '_remoteLookupHttpClient': 1,
  '_extensionApiCore': 1,
};

/// `app_model.dart` 里现存的「可变的缓存字段」：可空类型的（`T? _x;` / `T? _x = …;`）
/// 与 `late` 非 final 的（`late T _x;`）。`??=` 棘轮只认得一种写法——
/// `if (_x == null) _x = X(database)`、在 initialise 里直接给 late 字段赋值的绑库对象它
/// 都看不见；这一道按**字段声明**卡，怎么赋值都一样。握着某一代连接（或它的仓库）的新
/// 缓存一律用 `OwnedSlot`，进程级的用 `OwnedSlot.obtain(_processLifetime, …)`；确实只是
/// 一个普通状态位时才往这里加。
const List<String> _mutableFieldBaseline = <String>[
  '_session',
  '_relaySrsNoteWriter',
  '_prefsRepo',
  '_systemNotifier',
  '_updateCheckScheduler',
  '_usageHeartbeat',
  '_trackingPluginManager',
  '_trackingPluginProviders',
  '_appleMusicRatingsClient',
  '_musicLyricsLive',
  '_musicFavorites',
  '_musicStudy',
  '_musicPluginManager',
  '_musicPluginRelay',
  '_dictImportManager',
  '_fileExportManager',
  '_localAudioManagerOrNull',
  '_packageInfo',
  '_initInFlight',
  '_initError',
  '_downgradeError',
  '_unrecoverableDbError',
  '_legacySchemaError',
  '_dataRootUnavailable',
  '_cacheManager',
  '_emojiRegexInstance',
  '_dataRootMigrationFailure',
  '_dataRootMigrationFailureHint',
  '_backupImportPhase',
  '_backupImportMessage',
  '_appPaths',
  '_temporaryDirectory',
  '_appDirectory',
  '_databaseDirectory',
  '_libraryContentAudit',
  '_dictionaryResourceDirectory',
  '_browserDirectory',
  '_thumbnailsDirectory',
  '_exportDirectory',
  '_webArchiveDirectory',
  '_alternateExportDirectory',
  '_dictionaryImportWorkingDirectory',
  '_dictFormatUpgradeRunning',
  '_currentMediaSource',
  '_currentMediaItem',
  '_cachedFontChainLocale',
  '_cachedFontChainSource',
  '_subtitleFontFamily',
  '_overrideDictionaryColor',
  '_overrideDictionaryTheme',
  '_browserExtensionPopupCss',
  '_mihonRuntime',
  '_mihonRuntimeExitShutdown',
  '_mihonRuntimeShutdown',
  '_onDemandSubtitleRegistry',
  '_embeddedTorrentExitFlush',
  '_trackerSubscriptionService',
  '_embeddedTorrentSaveRoots',
  '_downloadDefaultSaveRoot',
  '_embeddedTorrentResumeDir',
  '_embeddedTorrentKeepIds',
  '_peerTorrentLeases',
  '_downloadSaveRootIssue',
  '_downloadSaveRootRejectedPath',
  '_torrentNetworkTimer',
  '_torrentDhtRunningSince',
  '_downloadSaveRootProbed',
  '_downloadCenterStarting',
  '_downloadCenterStartingSession',
  '_audiobookMaterialService',
  '_remoteDictionaryLookupClient',
  '_remoteDictionaryLookupDatabase',
  '_remoteDictionaryLookupHttpClient',
  '_remoteDictionaryCatalogLifecycle',
  '_publishedWorkSession',
  '_mirroredWorkSession',
  '_remoteLookupHttpClient',
  '_yomitanServerManager',
  '_browserVideoStudyBridge',
  '_srsAnkiConnectEndpoint',
  '_extensionApiCore',
  '_browserExtensionBuild',
  '_browserExtensionLastSeenAt',
  '_browserExtensionReportedAt',
  '_whatsNew',
  'videoScrapeRuntime',
  'themeNotifier',
  'mediaHistoryRepo',
  'currentLookupLanguage',
  'languages',
  'locales',
  'dictionaryFormats',
  'mediaTypes',
  'fields',
  'enhancements',
  'quickActions',
  'mediaSources',
  'browserExtensionProfileApi',
  'srsProfileStoresReader',
  'srsProfileNoteOpener',
  'ankiRepositoryReader',
  'hostMiningRepositoryReader',
  // 以下 6 个是按行匹配时认不出的存量（类型被 dart format 折行 / 记录类型），按声明解析
  // 之后才进基线；都不握连接。
  'videoScrapeControllerResolver',
  '_dataRootMigrationProgress',
  '_lastScheduledDictBuckets',
  '_dictStyleRulesMemo',
  '_effectiveGlobalDictCssMemo',
  '_effectiveCustomDictCssMemo',
];

/// `late final` 字段的初始化式里现存的「读当前一代」次数（字段名 → 次数）。存量都是进程级
/// 服务的初始化式里的闭包（每次调用现读当前的库 / 偏好仓库，不绑定某一代）；新的一律
/// 不许加，握连接的缓存用 `OwnedSlot`。
///
/// F7：`AppModel` 的偏好纯转发 getter 删掉后，闭包从 `() => showFloatingLyric` 改写成
/// `() => prefsRepo.showFloatingLyric`——读取本来就发生（经转发 getter 现读当前仓库），
/// 只是现在字面可见，`audiobookSession` / `gamepadService` / `einkFullRefresh` 与
/// `syncServerController` 的 +2 是这样来的（`audiobookSession` 的 `studyIdleTimeout` 由
/// `readingIdleTimeout` 改成 `prefsRepo.readingIdleTimeout` 同理），不是新绑的一代。
const Map<String, int> _lateFinalGenerationReadBaseline = <String, int>{
  'videoRemoteHost': 3,
  'syncServerController': 26,
  'audiobookSession': 7,
  'gamepadService': 1,
  'einkFullRefresh': 2,
  'musicLyrics': 2,
  'musicScrape': 2,
  'musicVideoAutoMatch': 1,
  'musicLoudness': 1,
  'alignDownloadedSubtitle': 1,
  'appDownloadHost': 1,
};

/// 成员缩进（两格）上的每个声明，各折成一行（注释与字符串内容已掩成空白）。
///
/// 按声明而不是按行：`dart format` 会把类型太长的字段折成两行（`late final OwnedSlot<X>`
/// 换行 `_slot = …`）、把记录类型摊成多行——按行匹配的正则认不出这些声明。一个声明到
/// 「括号配平且以 `;` 或 `}` 结尾」的那一行为止；前面的注解行并进同一个声明。
List<String> _memberDeclarations(String source) {
  final List<String> out = <String>[];
  final StringBuffer current = StringBuffer();
  final RegExp memberStart = RegExp(r'^  \S');
  bool open = false;
  int depth = 0;
  for (final String raw in maskCommentsAndStrings(source).split('\n')) {
    final String line = raw.trimRight();
    if (!open) {
      if (!memberStart.hasMatch(line)) continue;
      open = true;
      depth = 0;
      current
        ..clear()
        ..write(line.trim());
    } else if (line.trim().isNotEmpty) {
      current
        ..write(' ')
        ..write(line.trim());
    }
    for (final int c in line.codeUnits) {
      // ( [ {
      if (c == 0x28 || c == 0x5B || c == 0x7B) depth++;
      // ) ] }
      if (c == 0x29 || c == 0x5D || c == 0x7D) depth--;
    }
    if (depth <= 0 && (line.endsWith(';') || line.endsWith('}'))) {
      out.add(current.toString());
      open = false;
    }
  }
  return out;
}

/// 一个字段声明：修饰符、类型、名字、初始化式（没有则为空串）。
typedef _Field = ({
  bool isFinal,
  bool isLate,
  String type,
  String name,
  String initializer,
});

final RegExp _leadingAnnotations = RegExp(r'^(?:@\w+(?:\([^)]*\))?\s+)+');
final RegExp _fieldHeader = RegExp(
  r'^(static )?(late )?(final |const |var )?(.*?)\s*\b(\w+)$',
);

/// [declaration]（[_memberDeclarations] 的一项）是字段声明就拆开，否则 null（方法、
/// getter / setter、构造函数、语句）。
_Field? _fieldOf(String declaration) {
  final String text = declaration.replaceFirst(_leadingAnnotations, '');
  // 声明头 = 第一个括号外的 `=`（不是 `==` / `=>` / `<=` 这些）或 `;` 之前。
  int depth = 0;
  int headerEnd = -1;
  bool hasInitializer = false;
  for (int i = 0; i < text.length; i++) {
    final String c = text[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') depth--;
    if (depth != 0) continue;
    if (c == ';') {
      headerEnd = i;
      break;
    }
    if (c == '=') {
      final String next = i + 1 < text.length ? text[i + 1] : '';
      final String previous = i > 0 ? text[i - 1] : '';
      if (next == '>' ||
          next == '=' ||
          (previous.isNotEmpty && '=!<>'.contains(previous))) {
        return null;
      }
      headerEnd = i;
      hasInitializer = true;
      break;
    }
  }
  if (headerEnd < 0) return null;
  final String header = text.substring(0, headerEnd).trim();
  // 方法 / 构造函数 / 调用以 `)` 收尾；getter / setter / operator 带关键字。
  if (header.endsWith(')') ||
      RegExp(r'\b(?:get|set|operator|return|await|throw)\b').hasMatch(header)) {
    return null;
  }
  final RegExpMatch? m = _fieldHeader.firstMatch(header);
  if (m == null) return null;
  final String type = m.group(4)!.trim();
  final String modifier = (m.group(3) ?? '').trim();
  // 没有类型也没有 final / var 的是赋值语句（`x = y;`），不是声明。
  if (type.isEmpty && modifier.isEmpty) return null;
  return (
    isFinal: modifier == 'final' || modifier == 'const',
    isLate: m.group(2) != null,
    type: type,
    name: m.group(5)!,
    initializer: hasInitializer
        ? text.substring(headerEnd + 1, text.length - 1).trim()
        : '',
  );
}

/// 可变的缓存字段：可空类型的非 final 字段，与 `late` 非 final 的字段。
List<String> _mutableFields(String source) => <String>[
  for (final String declaration in _memberDeclarations(source))
    if (_fieldOf(declaration) case final _Field field)
      if (!field.isFinal && (field.isLate || field.type.endsWith('?')))
        field.name,
];

/// 读「当前是哪一代 / 当前的库 / 当前的偏好仓库」：裸的 `database`（不是 `x.database`、
/// 不是命名实参 `database:`）、`prefsRepo`、`_prefsRepo`、`_database`、`_session`、
/// `_requireSession(`。
final RegExp _readsCurrentGeneration = RegExp(
  r'(?<![\w.])database\b(?!\s*:)'
  r'|(?<![\w.])(?:prefsRepo|_prefsRepo|_database|_session)\b'
  r'|\b_requireSession\(',
);

/// 每个 `late final` 字段的初始化式里读了几次「当前的库 / 偏好仓库 / 一代」。
Map<String, int> _lateFinalGenerationReads(String source) => <String, int>{
  for (final String declaration in _memberDeclarations(source))
    if (_fieldOf(declaration) case final _Field field)
      if (field.isFinal &&
          field.isLate &&
          _readsCurrentGeneration.hasMatch(field.initializer))
        field.name: _readsCurrentGeneration
            .allMatches(field.initializer)
            .length,
};

String _appModelSource() => File(
  'lib/src/models/app_model.dart',
).readAsStringSync().replaceAll('\r\n', '\n');

/// 方法体的语句行：注释经共享词法掩码掩掉（行注释、行尾注释、块注释都算，字符串里的
/// 斜杠不会被当成注释起点），再去首尾空白、去空行；其余（含括号收尾行）一行不漏。
List<String> _bodyLines(String body) => <String>[
  for (final String raw in maskComments(body).split('\n'))
    if (raw.trim().isNotEmpty) raw.trim(),
];

/// [signature]（到参数表的左括号为止）对应方法的方法体：块体取花括号内，箭头体取到分号。
String _methodBody(String source, String signature) {
  final int start = source.indexOf('  $signature');
  expect(start, greaterThanOrEqualTo(0), reason: '$signature not found');
  expect(
    source.indexOf('  $signature', start + 1),
    -1,
    reason: '$signature is ambiguous',
  );
  int i = source.indexOf('(', start);
  int depth = 0;
  // 跳过参数表。
  for (; i < source.length; i++) {
    final String c = source[i];
    if (c == '(' || c == '{' || c == '[') depth++;
    if (c == ')' || c == '}' || c == ']') depth--;
    if (depth == 0) break;
  }
  final int brace = source.indexOf('{', i);
  final int arrow = source.indexOf('=>', i);
  if (arrow >= 0 && (brace < 0 || arrow < brace)) {
    return source.substring(arrow + 2, source.indexOf(';', arrow) + 1);
  }
  depth = 0;
  for (int j = brace; j < source.length; j++) {
    final String c = source[j];
    if (c == '{') depth++;
    if (c == '}') depth--;
    if (depth == 0) return source.substring(brace + 1, j);
  }
  fail('unterminated body: $signature');
}

Map<String, int> _counts(Iterable<String> items) {
  final Map<String, int> out = <String, int>{};
  for (final String item in items) {
    out[item] = (out[item] ?? 0) + 1;
  }
  return out;
}

/// [actual] 比 [baseline] 多出来的（带多出的次数）。
List<String> _surplus(Map<String, int> actual, Map<String, int> baseline) =>
    <String>[
      for (final MapEntry<String, int> e in actual.entries)
        if (e.value > (baseline[e.key] ?? 0))
          '${e.key}  ×${e.value - (baseline[e.key] ?? 0)}',
    ];

void main() {
  final String source = _appModelSource();

  test('AppModel.dispose 的手写收尾清单只减不增（按行、按次数）', () {
    final Map<String, int> actual = _counts(
      _bodyLines(_methodBody(source, 'void dispose(')),
    );
    final Map<String, int> baseline = _counts(_disposeBaseline);
    expect(
      _surplus(actual, baseline),
      isEmpty,
      reason:
          'dispose 里新增了手写收尾：绑库资源登记在当前这一代 DatabaseSession 上，'
          '进程级常驻服务用 OwnedSlot.obtain(_processLifetime, …)',
    );
    expect(
      _surplus(baseline, actual),
      isEmpty,
      reason: '这些行已从 dispose 迁走：把它们从 _disposeBaseline 删掉，让棘轮收紧',
    );
  });

  test('每条关库路径里没有手写收尾，只调 _closeDatabaseSession', () {
    for (final MapEntry<String, List<String>> path in _closePaths.entries) {
      final String body = _methodBody(source, path.key);
      final List<String> offending = <String>[
        for (final String line in _bodyLines(body))
          if (_handWrittenTeardown.hasMatch(line) && !path.value.contains(line))
            line,
      ];
      expect(
        offending,
        isEmpty,
        reason:
            '${path.key}…) 里出现了手写收尾：绑库资源的收尾写在它的登记处'
            '（DatabaseSession.own / OwnedSlot），关库路径只有一个动作',
      );
      if (!path.key.contains('_closeDatabaseSession')) {
        expect(
          body,
          contains('_closeDatabaseSession('),
          reason: '${path.key}…) 必须经 _closeDatabaseSession 关掉这一代',
        );
      }
    }
  });

  test('棘轮自检：它认得出折行的 unawaited、重复的块、关库路径里的手写清理', () {
    const String body = '''
    unawaited(_session?.detach());
    unawaited(
      _newService.close(),
    );
    if (_isInitialised) {
      _another.dispose();
    }
''';
    final Map<String, int> baseline = _counts(<String>[
      'unawaited(_session?.detach());',
      'unawaited(',
      ');',
      'if (_isInitialised) {',
      '}',
    ]);
    expect(_surplus(_counts(_bodyLines(body)), baseline), <String>[
      '_newService.close(),  ×1',
      '_another.dispose();  ×1',
    ]);
    expect(
      _surplus(
        _counts(_bodyLines('if (_isInitialised) {\n}\nif (_isInitialised) {')),
        _counts(<String>['if (_isInitialised) {', '}']),
      ),
      <String>['if (_isInitialised) {  ×1'],
    );
    for (final String line in <String>[
      '_prefsRepo?.removeListener(notifyListeners);',
      'uninstallCollectionsSyncWatcher();',
      'await _database.close();',
      '_embeddedTorrentHost?.stop();',
      'await _browserVideoStudyBridge?.stopAll();',
      'await database.quiesceBackgroundWork();',
      'drainTimeout: VideoDownloadPipelineService.stopDrainTimeout,',
    ]) {
      expect(_handWrittenTeardown.hasMatch(line), isTrue, reason: line);
    }
  });

  test('AppModel 的可变缓存字段只减不增：不管怎么赋值，新的绑库缓存都得用 OwnedSlot', () {
    final Map<String, int> actual = _counts(_mutableFields(source));
    final Map<String, int> baseline = _counts(_mutableFieldBaseline);
    expect(
      _surplus(actual, baseline),
      isEmpty,
      reason:
          '新的可空 / late 字段：握着某一代连接（或它的仓库、它的服务）就用 '
          'OwnedSlot（写槽位与登记是同一步，随那一代清空），进程级的用 '
          'OwnedSlot.obtain(_processLifetime, …)',
    );
    expect(
      _surplus(baseline, actual),
      isEmpty,
      reason: '这些字段已经迁走：把它们从 _mutableFieldBaseline 删掉，让棘轮收紧',
    );
  });

  test('字段棘轮自检：认得出各种写法的可变缓存字段，不把 getter / final / 局部变量算进去', () {
    const String sample = '''
  VideoDownloadPipelineService? _pipeline;
  TorrentBackend? _backend = null;
  late DictionaryImportManager _dictImportManager;
  static Map<String, List<int>>? _cache;
  void Function()? _callback;
  late final OwnedSlot<Foo> _fooSlot = OwnedSlot<Foo>('foo', (Foo _) {});
  final Foo? _fixed = null;
  late final Foo? _lazyFixed = null;
  Foo? get _viaSlot => _fooSlot.valueOrNull;
  bool _running = false;
    final Foo? _local = bar();
''';
    expect(_mutableFields(sample), <String>[
      '_pipeline',
      '_backend',
      '_dictImportManager',
      '_cache',
      '_callback',
    ]);
    // dart format 折行的声明、摊成多行的记录类型、带注解的字段、late 带初始化式的字段
    // 照样认得；带可空命名参数默认值的方法 / 构造函数、getter、赋值语句不算。
    const String wrapped = '''
  Future<VideoSourceScrapeTaskController?> Function()?
  videoScrapeControllerResolver;
  ({
    List<int> buckets,
    String key,
  })?
  _lastBuckets;
  @visibleForTesting
  Foo? annotated;
  late Foo _lateWithInitializer = Foo();
  late final OwnedSlot<VideoDownloadPipelineRuntime>
  _runtimeSlot = OwnedSlot<VideoDownloadPipelineRuntime>(
    'runtime',
    (VideoDownloadPipelineRuntime runtime) => runtime.dispose(),
  );
  void configure({int? retries = 3, Foo? foo}) {
    _lastBuckets = null;
  }
  AppModel(this.services, {Foo? foo = null});
  @override
  Foo? get viaGetter => annotated;
  Future<void> start() async {}
''';
    expect(_mutableFields(wrapped), <String>[
      'videoScrapeControllerResolver',
      '_lastBuckets',
      'annotated',
      '_lateWithInitializer',
    ]);
  });

  test('late final 字段的初始化式里读当前一代的次数只减不增：首次访问时绑住某一代连接的缓存'
      '用 OwnedSlot', () {
    final Map<String, int> actual = _lateFinalGenerationReads(source);
    expect(
      _surplus(actual, _lateFinalGenerationReadBaseline),
      isEmpty,
      reason:
          '`late final X _x = X(database)` 在第一次访问时绑住当时那一代的连接，换库后'
          '还握着旧的：改用 OwnedSlot.obtain(_requireSession(), …)。初始化式里的闭包'
          '每次调用现读当前一代的，也照样计数——新写的闭包从它所属的那一代拿连接',
    );
    expect(
      _surplus(_lateFinalGenerationReadBaseline, actual),
      isEmpty,
      reason: '这些读取已经迁走：把 _lateFinalGenerationReadBaseline 里的数字改小',
    );
  });

  test('late final 棘轮自检：认得出折行声明里绑库的初始化式，不把命名实参 / 别人的 '
      '.database 算进去', () {
    const String sample = '''
  late final FooRepository _fooRepo = FooRepository(database);
  late final BarService
  _barService = BarService(
    database: database,
    prefs: () => prefsRepo,
  );
  late final Baz _baz = Baz(database: session.database, name: 'database');
  late final OwnedSlot<Foo> _fooSlot = OwnedSlot<Foo>('foo', (Foo _) {});
  final Qux _qux = Qux(_requireSession());
  Qux? _mutable = Qux(database);
''';
    expect(_lateFinalGenerationReads(sample), <String, int>{
      '_fooRepo': 1,
      '_barService': 2,
    });
  });

  test('AppModel 的 ??= 懒建缓存只减不增：新的缓存字段用 OwnedSlot', () {
    final Map<String, int> actual = _counts(<String>[
      for (final String raw in maskComments(source).split('\n'))
        for (final RegExpMatch m in RegExp(
          r'([\w.\[\]]+)\s*\?\?=',
        ).allMatches(raw))
          m.group(1)!,
    ]);
    expect(
      _surplus(actual, _lazyCacheBaseline),
      isEmpty,
      reason:
          '新的懒建缓存：握着某一代连接（或它的仓库）就用 '
          'OwnedSlot.obtain(_requireSession(), …)，进程级的用 '
          'OwnedSlot.obtain(_processLifetime, …)——写槽位与登记是同一步',
    );
    expect(
      _surplus(_lazyCacheBaseline, actual),
      isEmpty,
      reason: '这些 ??= 已经迁走：把它们从 _lazyCacheBaseline 删掉，让棘轮收紧',
    );
  });
}
