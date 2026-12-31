/// 无头服务端的单词发音（拍板 k4qVa1M4J4）：浏览器扩展 / 对端查词的 ♪、「选择音频源」
/// 菜单、经服务端制卡的单词音频都从这里取。
///
/// - 来源与 app「管理音频来源」同一份配置：偏好 `audio_source_configs`（顺序即优先级）加上
///   已登记的本地音频库（`local_audio_dbs`，客户端推上来的那些）。逐源的顺序、失败冷却、
///   菜单候选的身份都用引擎的 [WordAudioSourceResolver]，与 app 是同一份实现。
/// - 在线来源的地址是管理员填的，音频地址是第三方站点给的，两种都**只连公网**：每次建连
///   （含重定向的每一跳）由 `public_net_guard.dart` 解析并核对目标，本机 / 局域网一律连不上。
/// - 服务端替所有连上来的设备出网，所以有限流（[WordAudioOutboundLimiter]）和短时缓存
///   （[kServerWordAudioCacheTtl]）：反复点同一个词不会反复打站点。
/// - 字节只在内存里过，不落盘。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart'
    show LocalAudioReferenceKeys, runIsolateWithRoots;
import 'package:fushi_engine/dictionary/local_audio_db.dart';
import 'package:fushi_engine/dictionary/word_audio_mime.dart';
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi_engine/dictionary/word_audio_resolver.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/models/audio_source_config.dart';
import 'package:fushi_engine/models/local_audio_db_entry.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/public_word_audio_fetch.dart';
import 'package:fushi_engine/sync/remote_audio_lookup_bytes.dart';
import 'package:fushi_engine/utils/net/public_net_guard.dart';

/// 「选择音频源」菜单一次最多取回几条（与 app 当主机时同一个上限）。
const int kServerWordAudioMaxChoices = 12;

/// 在线来源的响应缓存多久。
const Duration kServerWordAudioCacheTtl = Duration(minutes: 10);

/// 在线来源的响应缓存最多占多少内存。
const int kServerWordAudioCacheMaxBytes = 16 * 1024 * 1024;

/// 取一个公网地址（生产 = [fetchPublicWordAudioResponse]；测试注入）。
typedef PublicWordAudioFetcher =
    Future<PublicWordAudioResponse> Function(Uri url);

/// 对某个站点发得太密，这次不发。
class WordAudioRateLimitedException implements Exception {
  const WordAudioRateLimitedException(this.host);

  final String host;

  @override
  String toString() => 'WordAudioRateLimitedException: $host';
}

/// 在线发音请求的限流：同时在跑的不超过 [maxConcurrent] 个（多的排队），每个站点
/// [window] 内不超过 [maxPerHost] 次（超了直接拒，不排队）。
class WordAudioOutboundLimiter {
  WordAudioOutboundLimiter({
    this.maxConcurrent = 6,
    this.maxPerHost = 120,
    this.window = const Duration(minutes: 1),
    DateTime Function() now = DateTime.now,
  }) : _now = now;

  final int maxConcurrent;
  final int maxPerHost;
  final Duration window;
  final DateTime Function() _now;

  int _running = 0;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();
  final Map<String, Queue<DateTime>> _sent = <String, Queue<DateTime>>{};

  Future<T> run<T>(String host, Future<T> Function() body) async {
    _admit(host);
    if (_running >= maxConcurrent) {
      final Completer<void> turn = Completer<void>();
      _waiting.add(turn);
      await turn.future; // 让位的那个把名额直接交过来，[_running] 不变。
    } else {
      _running++;
    }
    try {
      return await body();
    } finally {
      if (_waiting.isEmpty) {
        _running--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  void _admit(String host) {
    final DateTime now = _now();
    final DateTime cutoff = now.subtract(window);
    _sent.removeWhere((String _, Queue<DateTime> times) {
      while (times.isNotEmpty && !times.first.isAfter(cutoff)) {
        times.removeFirst();
      }
      return times.isEmpty;
    });
    final Queue<DateTime> times = _sent.putIfAbsent(host, Queue<DateTime>.new);
    if (times.length >= maxPerHost) throw WordAudioRateLimitedException(host);
    times.add(now);
  }
}

/// 服务端能不能用这条在线来源：地址合法、带占位符、且不指向本机 / 局域网。域名解析后的
/// 地址在每次建连时另外核对。
bool isUsableServerAudioUrl(String url) {
  if (!isValidRemoteAudioUrl(url)) return false;
  final Uri? probe = Uri.tryParse(
    WordAudioSourceResolver.expandTemplate(
      template: url,
      expression: 'x',
      reading: 'x',
    ),
  );
  return probe != null && isPublicNetUrl(probe);
}

/// 见库注释。
class ServerWordAudio {
  ServerWordAudio({
    required PrefStore prefs,
    required List<LocalAudioDbEntry> Function() libraries,
    PublicWordAudioFetcher fetch = fetchPublicWordAudioResponse,
    WordAudioOutboundLimiter? limiter,
    DateTime Function() now = DateTime.now,
  }) : _prefs = prefs,
       _libraries = libraries,
       _fetch = fetch,
       _limiter = limiter ?? WordAudioOutboundLimiter(now: now),
       _now = now;

  final PrefStore _prefs;
  final List<LocalAudioDbEntry> Function() _libraries;
  final PublicWordAudioFetcher _fetch;
  final WordAudioOutboundLimiter _limiter;
  final DateTime Function() _now;

  /// URL → 取回结果；插入序 = 新旧（命中不续期，过期即弃）。
  final Map<String, ({DateTime at, PublicWordAudioResponse response})> _cache =
      <String, ({DateTime at, PublicWordAudioResponse response})>{};
  final Map<String, Future<PublicWordAudioResponse>> _inFlight =
      <String, Future<PublicWordAudioResponse>>{};

  /// 本进程里已经补过查询索引的库文件。
  final Set<String> _indexed = <String>{};

  /// 偏好里存的那份（不含没列进去的本地库）。
  List<AudioSourceConfig> get savedSources {
    final Object? raw = _prefs.getPref(LocalAudioReferenceKeys.sources);
    if (raw is! List) return const <AudioSourceConfig>[];
    return <AudioSourceConfig>[
      for (final Object? item in raw)
        if (item is Map)
          AudioSourceConfig.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  /// 全部来源，按优先级。下标就是 [WordAudioChoiceRef.sourceIndex]。
  List<AudioSourceConfig> get sources =>
      mergeAudioSourceConfigs(savedSources, _libraries());

  /// [sources] 里服务端真能用的（其余当关着，下标不变）：互联源指向「别的主机」，服务端自己
  /// 就是主机；指向本机 / 局域网的在线来源一律不连。
  List<AudioSourceConfig> get _usableSources => <AudioSourceConfig>[
    for (final AudioSourceConfig s in sources)
      switch (s.kind) {
        AudioSourceKind.localAudio => s,
        AudioSourceKind.fushiRemote => s.copyWith(enabled: false),
        AudioSourceKind.remoteAudio =>
          isUsableServerAudioUrl(s.url ?? '') ? s : s.copyWith(enabled: false),
      },
  ];

  /// 查词响应的 `audioSources`（见 [FushiRemoteAudioAvailability]）。
  List<String> get enabledEntries => <String>[
    for (final AudioSourceConfig s in _usableSources)
      if (s.enabled) '${s.kind.wireName}:${displayNameOf(s)}',
  ];

  /// 菜单里的来源名：用户起的名字优先，没起名的在线来源用主机名。
  static String displayNameOf(AudioSourceConfig source) {
    if (source.label?.isNotEmpty ?? false) return source.label!;
    if (source.kind == AudioSourceKind.remoteAudio) {
      final String host = Uri.tryParse(source.url ?? '')?.host ?? '';
      if (host.isNotEmpty) return host;
    }
    return source.displayLabel;
  }

  /// 给启用的本地库补查询索引（大库头一次可达数秒，在后台 isolate 里跑）。启动时先跑，免得
  /// 第一次查词等它；之后新推上来的库在第一次被查时补。
  Future<void> prepareLibraries() => Future.wait(<Future<void>>[
    for (final LocalAudioDbEntry db in _libraries())
      if (db.enabled) _ensureIndexed(db.path),
  ]);

  Future<void> _ensureIndexed(String path) async {
    if (_indexed.add(path)) await LocalAudioDb.ensureIndexes(path);
    await LocalAudioDb.waitForPendingIndexing(path);
  }

  /// ♪ / 制卡的单词音频：按优先级取首个命中；[WordAudioRequest.choice] 点名时只给那一条，
  /// 给不出就是 null（退到哪里由调用方定）。
  Future<RemoteAudioLookup?> lookup(WordAudioRequest request) async {
    if (request.isEmpty) return null;
    final _LookupSession session = _LookupSession(this, _usableSources);
    final WordAudioChoiceRef? choice = request.choice;
    final String? ref = choice == null
        ? await session.resolver.resolveConfigured(
            expression: request.expression,
            reading: request.reading,
            sources: session.sources,
          )
        : (await session.resolver.resolveChoice(
            expression: request.expression,
            reading: request.reading,
            sources: session.sources,
            choice: choice,
          ))?.ref;
    return session.materialize(ref);
  }

  /// 「选择音频源」菜单：每个启用来源各自的全部候选，取不回字节的略过。
  Future<List<RemoteAudioChoice>> list(WordAudioRequest request) async {
    if (request.isEmpty) return const <RemoteAudioChoice>[];
    final _LookupSession session = _LookupSession(this, _usableSources);
    final List<WordAudioCandidate> candidates =
        (await session.resolver.listConfigured(
          expression: request.expression,
          reading: request.reading,
          sources: session.sources,
        )).take(kServerWordAudioMaxChoices).toList(growable: false);
    final List<RemoteAudioLookup?> audios = await Future.wait(
      candidates.map((WordAudioCandidate c) => session.materialize(c.ref)),
    );
    return <RemoteAudioChoice>[
      for (int i = 0; i < candidates.length; i++)
        if (audios[i] case final RemoteAudioLookup audio)
          RemoteAudioChoice(
            name: displayNameOf(candidates[i].source),
            variant: candidates[i].variant,
            audio: audio,
            choice: candidates[i].choiceRef,
          ),
    ];
  }

  /// 取一个在线地址：命中缓存或并到同一个在途请求上，否则过限流再发。连不上 / 被拒 / 超限
  /// 时记日志并抛出。
  Future<PublicWordAudioResponse> _get(Uri url) {
    final String key = url.toString();
    final DateTime now = _now();
    _cache.removeWhere(
      (String _, ({DateTime at, PublicWordAudioResponse response}) e) =>
          now.difference(e.at) >= kServerWordAudioCacheTtl,
    );
    final PublicWordAudioResponse? cached = _cache[key]?.response;
    if (cached != null) return Future<PublicWordAudioResponse>.value(cached);
    return _inFlight[key] ??= _fetchAndCache(
      key,
      url,
    ).whenComplete(() {
      // 块函数体：`=> remove(key)` 会把登记的这个 Future 自己交回去等，永远不完成。
      _inFlight.remove(key);
    });
  }

  Future<PublicWordAudioResponse> _fetchAndCache(String key, Uri url) async {
    final PublicWordAudioResponse response;
    try {
      response = await _limiter.run(url.host, () => _fetch(url));
    } catch (e, st) {
      // 只记主机：完整地址可能带管理员的密钥。
      engineLog.log('ServerWordAudio.fetch(${url.host})', _redacted(e), st);
      rethrow;
    }
    // 5xx / 429 是站点一时的状态，不记成「这个词没有发音」。
    if (response.statusCode < 500 &&
        response.statusCode != HttpStatus.tooManyRequests) {
      _cache[key] = (at: _now(), response: response);
      int total = _cache.values.fold(
        0,
        (int sum, ({DateTime at, PublicWordAudioResponse response}) e) =>
            sum + e.response.bytes.length,
      );
      while (total > kServerWordAudioCacheMaxBytes && _cache.isNotEmpty) {
        total -= _cache.remove(_cache.keys.first)!.response.bytes.length;
      }
    }
    return response;
  }

  static Object _redacted(Object e) => switch (e) {
    HttpException(:final String message) => HttpException(message),
    _ => e,
  };
}

/// 一次请求的解析：解析核心用字符串引用传「哪一段音频」，本地库与直接回音频的在线来源的字节
/// 记在 [_bytes] 里，其余引用是还没下载的在线地址。
class _LookupSession {
  _LookupSession(this._host, this.sources)
    : _libraries = <LocalAudioDbEntry>[
        for (final AudioSourceConfig s in sources)
          if (s.enabled && s.kind == AudioSourceKind.localAudio)
            _host._libraries().firstWhere(
              (LocalAudioDbEntry db) => db.path == s.path,
              orElse: () =>
                  LocalAudioDbEntry(path: s.path ?? '', displayName: ''),
            ),
      ];

  final ServerWordAudio _host;
  final List<AudioSourceConfig> sources;

  /// 启用的本地库，下标 = 解析核心的 dbIndex。
  final List<LocalAudioDbEntry> _libraries;
  final Map<String, RemoteAudioLookup> _bytes = <String, RemoteAudioLookup>{};

  late final WordAudioSourceResolver resolver = WordAudioSourceResolver(
    queryLocalAudio: (String expression, String reading) =>
        _queryFirst(expression, reading, 0),
    queryLocalAudioByDbIndex: _queryFirst,
    queryLocalAudioListByDbIndex: _queryAll,
    extractLocalAudio: _extract,
    fetchAudioSourceEntries: _fetchEntries,
  );

  Future<RemoteAudioLookup?> materialize(String? ref) =>
      remoteAudioLookupFromResolvedUrl(
        _bytes.containsKey(ref) ? null : ref,
        downloadRemote: _download,
        // 引用要么是在线地址，要么已在 [_bytes] 里：绝不按路径读服务器上的文件。
        loadLocalFile: (String _) async => null,
      ).then((RemoteAudioLookup? found) => found ?? _bytes[ref]);

  Future<Map<String, dynamic>?> _queryFirst(
    String expression,
    String reading,
    int dbIndex,
  ) async {
    final List<Map<String, dynamic>> rows = await _query(
      expression,
      reading,
      dbIndex,
      all: false,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<List<Map<String, dynamic>>> _queryAll(
    String expression,
    String reading,
    int dbIndex,
  ) => _query(expression, reading, dbIndex, all: true);

  Future<List<Map<String, dynamic>>> _query(
    String expression,
    String reading,
    int dbIndex, {
    required bool all,
  }) async {
    if (dbIndex < 0 || dbIndex >= _libraries.length) {
      return const <Map<String, dynamic>>[];
    }
    final LocalAudioDbEntry db = _libraries[dbIndex];
    final String path = db.path;
    final List<String> order = <String>[
      for (final LocalAudioSourcePref s in db.sources)
        if (s.enabled) s.name,
    ];
    await _host._ensureIndexed(path);
    final List<({String file, String source})> metas =
        await runIsolateWithRoots(() {
          if (all) {
            return LocalAudioDb.queryMetaAll(
              path,
              expression,
              reading,
              order: order,
            );
          }
          final ({String file, String source})? first = LocalAudioDb.queryMeta(
            path,
            expression,
            reading,
            order: order,
          );
          return <({String file, String source})>[if (first != null) first];
        });
    return <Map<String, dynamic>>[
      for (final ({String file, String source}) m in metas)
        <String, dynamic>{
          'file': m.file,
          'source': m.source,
          'dbIndex': dbIndex,
        },
    ];
  }

  Future<String?> _extract(
    String file,
    String source, {
    int dbIndex = 0,
  }) async {
    if (dbIndex < 0 || dbIndex >= _libraries.length) return null;
    final String path = _libraries[dbIndex].path;
    final Uint8List? data = await runIsolateWithRoots(
      () => LocalAudioDb.readBlob(dbPath: path, file: file, source: source),
    );
    if (data == null) return null;
    return _hold(
      RemoteAudioLookup(
        bytes: data,
        contentType: audioMimeForPathWithFallback(file, fallback: 'audio/mpeg'),
      ),
    );
  }

  String _hold(RemoteAudioLookup audio) {
    final String ref = 'memory:${_bytes.length}';
    _bytes[ref] = audio;
    return ref;
  }

  Future<List<AudioSourceListEntry>> _fetchEntries(String url) async {
    final PublicWordAudioResponse response = await _host._get(Uri.parse(url));
    // 可达但非 200（最典型是 404）= 这个来源没有这个词，不当死源冷却（与 app 同一口径）。
    if (response.statusCode != HttpStatus.ok) {
      return const <AudioSourceListEntry>[];
    }
    switch (WordAudioResponse.interpret(
      response.bytes,
      contentType: response.contentType?.mimeType,
    )) {
      case WordAudioResponseAudio(:final Uint8List bytes, :final extension):
        final String ref = _hold(
          RemoteAudioLookup(
            bytes: bytes,
            contentType: kAudioMimeByExtension[extension] ?? 'audio/mpeg',
          ),
        );
        return <AudioSourceListEntry>[(name: '', url: ref)];
      case WordAudioResponseList(:final List<AudioSourceListEntry> entries):
        // 只认完整的 http(s) 地址：列表是第三方给的，别的形状没有合法用途。
        return <AudioSourceListEntry>[
          for (final AudioSourceListEntry e in entries)
            if (e.url.startsWith('http://') || e.url.startsWith('https://')) e,
        ];
      case WordAudioResponseUnrecognized(
        :final UnrecognizedRemoteAudioResponse error,
      ):
        engineLog.log(
          'ServerWordAudio.unrecognized(${Uri.parse(url).host})',
          error,
          StackTrace.current,
        );
        return const <AudioSourceListEntry>[];
    }
  }

  Future<RemoteAudioLookup?> _download(Uri url) async {
    final PublicWordAudioResponse response;
    try {
      response = await _host._get(url);
    } catch (_) {
      return null; // [ServerWordAudio._get] 已记过日志。
    }
    if (response.statusCode != HttpStatus.ok || response.bytes.isEmpty) {
      return null;
    }
    return RemoteAudioLookup(
      bytes: response.bytes,
      contentType: remoteAudioContentTypeFromResponse(
        url,
        response.contentType?.mimeType,
      ),
    );
  }
}
