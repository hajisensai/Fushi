import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_compute/fushi_compute.dart';

import '../anki_media_dedup.dart';
import '../anki_media_naming.dart';
import '../anki_local_media.dart' show writeAnkiMediaStagingFile;
import '../anki_context_slots.dart';
import '../anki_models.dart';
import '../anki_note_handle.dart';
import '../anki_remote_media_http.dart';
import '../anki_note_type_definition.dart';
import '../base_anki_repository.dart';
import '../main_definition_swap.dart';
import '../mining_request_overrides.dart';
import '../card_source_link.dart' show AnkiSourceNote;
import '../lapis_note_type.dart';
import '../lapis_styling.dart';
import 'anki_desktop_foreground.dart';
import 'ankiconnect_service.dart';

// 媒体命名搬进了零 Flutter 的 anki_media_naming.dart；转导出一份，既有 import 不变。
export '../anki_media_naming.dart';

final Expando<_MediaUploadCoordinator> _mediaUploadCoordinators =
    Expando<_MediaUploadCoordinator>('AnkiConnect media upload coordinators');

/// 失败的媒体上传留在 Anki 里清不掉：这一刻写卡不安全。运行期状态，不是程序错误。
class AnkiMediaCleanupException implements Exception {
  const AnkiMediaCleanupException(this.filename);

  final String filename;

  @override
  String toString() =>
      'Could not safely clean up failed Anki media upload: $filename';
}

class _MediaUploadLeaseState {
  final Set<_MediaUploadTransaction> participants =
      Set<_MediaUploadTransaction>.identity();
  bool committed = false;
  Future<bool>? cleanupAttempt;
}

/// Coordinates compensation for the same media filename across concurrent note
/// transactions that share one AnkiConnect connection.
///
/// An existence check can race: two notes may both observe "absent" and upload
/// the same content-addressed filename, or one may find the other's not yet
/// committed upload. A failed transaction therefore only deletes a file nobody
/// else leases; otherwise the last lease holder to fail does. Nobody waits for a
/// peer's note, so notes sharing media can never block each other. Once any peer
/// commits, the filename remains protected for the lifetime of this connector so
/// a stale negative existence result can never delete media referenced by the
/// peer's note.
class _MediaUploadCoordinator {
  _MediaUploadCoordinator(this.service);

  final AnkiConnectService service;
  final Map<String, _MediaUploadLeaseState> _states =
      <String, _MediaUploadLeaseState>{};

  Future<void> claim(
    _MediaUploadTransaction transaction,
    String filename,
  ) async {
    _MediaUploadLeaseState state = _states.putIfAbsent(
      filename,
      _MediaUploadLeaseState.new,
    );
    while (state.cleanupAttempt != null) {
      await state.cleanupAttempt;
      state = _states.putIfAbsent(filename, _MediaUploadLeaseState.new);
    }
    state.participants.add(transaction);
  }

  /// Whether [filename] is in Anki only because of a note whose outcome is still
  /// open: it may be deleted again, so it does not count as preexisting.
  bool isProvisional(String filename) => _states[filename]?.committed == false;

  void commit(_MediaUploadTransaction transaction, String filename) {
    final _MediaUploadLeaseState? state = _states[filename];
    if (state == null) return;
    state.committed = true;
    state.participants.remove(transaction);
  }

  /// Releases [transaction]'s leases on [filenames] and deletes the files no
  /// other note leases. Returns the names this transaction is done with (deleted,
  /// protected by a committed peer, or left to a peer that still leases them); a
  /// name missing from the result is still in Anki uncleaned and may be retried.
  Future<Set<String>> rollback(
    _MediaUploadTransaction transaction,
    Iterable<String> filenames,
  ) async {
    final Set<String> names = filenames.toSet();
    final Map<String, Completer<bool>> own = <String, Completer<bool>>{};
    final Map<String, Future<bool>> pending = <String, Future<bool>>{};
    for (final String filename in names) {
      final _MediaUploadLeaseState? state = _states[filename];
      if (state == null) continue;
      state.participants.remove(transaction);
      if (state.committed || state.participants.isNotEmpty) continue;
      final Future<bool>? attempt = state.cleanupAttempt;
      if (attempt != null) {
        pending[filename] = attempt;
        continue;
      }
      final Completer<bool> cleanup = Completer<bool>();
      own[filename] = cleanup;
      state.cleanupAttempt = pending[filename] = cleanup.future;
    }
    if (own.isNotEmpty) await _delete(own);
    return <String>{
      for (final String filename in names)
        if (await (pending[filename] ?? Future<bool>.value(true))) filename,
    };
  }

  /// One round trip for all of [cleanups]; settles every completer.
  Future<void> _delete(Map<String, Completer<bool>> cleanups) async {
    final List<String> filenames = cleanups.keys.toList(growable: false);
    Map<String, String> errors;
    try {
      final List<AnkiConnectBatchResult> results = await service
          .deleteMediaFiles(filenames);
      errors = <String, String>{
        for (int i = 0; i < filenames.length; i++)
          if (results[i].isError) filenames[i]: results[i].error!,
      };
    } catch (error, stack) {
      debugPrint('AnkiConnect media rollback failed: $error\n$stack');
      errors = <String, String>{
        for (final String filename in filenames) filename: '$error',
      };
    }
    cleanups.forEach((String filename, Completer<bool> cleanup) {
      final String? error = errors[filename];
      if (error == null) {
        _states.remove(filename);
      } else {
        // Keep the uncommitted state in the coordinator. The owning transaction
        // retains the filename and retries after every parallel media route has
        // settled instead of losing the candidate to a non-fatal audio warning.
        debugPrint('AnkiConnect media rollback failed for $filename: $error');
        _states[filename]?.cleanupAttempt = null;
      }
      cleanup.complete(error == null);
    });
  }
}

/// A file one note wants in Anki's media folder. [bytes] is its content when the
/// caller already read it (saves a second read for a remote AnkiConnect).
typedef _MediaFile = ({File file, String filename, List<int>? bytes});

/// Tracks content-addressed media created while rendering one note.
///
/// A batch of files costs one existence query and one store request however many
/// files it holds (AnkiConnect answers one connection per 25 ms poll, see
/// [AnkiConnectService.kMultiBatchSize]). Every filename is checked once before
/// its first write, and same-filename routes inside the transaction share one
/// upload. Failures are reported per file. A failed upload attempts compensation
/// immediately, while a retained candidate is retried by [prepareForNoteWrite]
/// after all routes settle. Cross-transaction leases prevent a failed note from
/// deleting media committed by a concurrent peer. Files that existed before this
/// attempt are never deletion candidates.
class _MediaUploadTransaction {
  _MediaUploadTransaction(this.service)
    : coordinator = _mediaUploadCoordinators[service] ??=
          _MediaUploadCoordinator(service);

  final AnkiConnectService service;
  final _MediaUploadCoordinator coordinator;
  final Map<String, Future<AsyncError?>> _uploads =
      <String, Future<AsyncError?>>{};
  final Set<String> _newFiles = <String>{};
  final Set<String> _failedFiles = <String>{};

  /// How many raw bytes of base64 payload one request carries. A bigger file
  /// travels alone, as it always did.
  static const int _kUploadChunkBytes = 4 * 1024 * 1024;

  /// Stores [files]; returns the error of every file that did not make it (empty
  /// = all stored): one file's failure is the caller's decision. The exception is
  /// a native library that cannot load: that is not about any one file, so it is
  /// thrown, and whatever was written stays registered for [rollback].
  Future<Map<String, AsyncError>> uploadAll(Iterable<_MediaFile> files) async {
    final Map<String, _MediaFile> fresh = <String, _MediaFile>{};
    final Set<String> names = <String>{};
    for (final _MediaFile media in files) {
      if (names.add(media.filename) && !_uploads.containsKey(media.filename)) {
        fresh[media.filename] = media;
      }
    }
    if (fresh.isNotEmpty) {
      final Future<Map<String, AsyncError>> batch = _uploadFresh(fresh);
      for (final String filename in fresh.keys) {
        _uploads[filename] = batch.then(
          (Map<String, AsyncError> failures) => failures[filename],
        );
      }
    }
    // Await them together: when the shared batch throws, every filename's future
    // completes with that error, and one left unawaited would be unhandled.
    final List<String> order = names.toList(growable: false);
    final List<AsyncError?> outcomes = await Future.wait(<Future<AsyncError?>>[
      for (final String name in order) _uploads[name]!,
    ]);
    return <String, AsyncError>{
      for (int i = 0; i < order.length; i++) order[i]: ?outcomes[i],
    };
  }

  Future<Map<String, AsyncError>> _uploadFresh(
    Map<String, _MediaFile> files,
  ) async {
    final Map<String, AsyncError> failures = <String, AsyncError>{};
    final Set<String> existing = <String>{};
    await _runBatch(
      files.keys.toList(growable: false),
      service.mediaFilesExist,
      failures,
      onDone: (String filename, Object? exists) {
        if (exists == true) existing.add(filename);
      },
    );
    final List<_MediaFile> writable = <_MediaFile>[
      for (final _MediaFile media in files.values)
        if (!failures.containsKey(media.filename)) media,
    ];
    for (final _MediaFile media in writable) {
      if (existing.contains(media.filename) &&
          !coordinator.isProvisional(media.filename)) {
        continue;
      }
      // Register before the write: a lost storeMediaFile response may still
      // mean Anki committed the file, so the failure path must try to remove it.
      _newFiles.add(media.filename);
      await coordinator.claim(this, media.filename);
    }
    final Map<String, AsyncError> storeFailures = <String, AsyncError>{};
    await Future.wait(<Future<void>>[
      for (final List<_MediaFile> chunk in await _chunks(writable))
        _storeChunk(chunk, storeFailures),
    ]);
    final List<String> undo = <String>[
      for (final String filename in storeFailures.keys)
        if (_newFiles.contains(filename)) filename,
    ];
    _failedFiles.addAll(undo);
    await _release(undo);
    return failures..addAll(storeFailures);
  }

  Future<void> _storeChunk(
    List<_MediaFile> chunk,
    Map<String, AsyncError> failures,
  ) async {
    final List<AnkiMediaUpload> payloads = <AnkiMediaUpload>[];
    for (final _MediaFile media in chunk) {
      try {
        payloads.add(await _payload(media));
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (error, stack) {
        failures[media.filename] = AsyncError(error, stack);
      }
    }
    await _runBatch(
      <String>[for (final AnkiMediaUpload upload in payloads) upload.filename],
      (_) => service.storeMediaFiles(payloads),
      failures,
    );
  }

  /// Runs one batch request for [filenames] and files each outcome under its own
  /// name. A transport failure means none of them is known to have worked.
  static Future<void> _runBatch(
    List<String> filenames,
    Future<List<AnkiConnectBatchResult>> Function(List<String> filenames) send,
    Map<String, AsyncError> failures, {
    void Function(String filename, Object? result)? onDone,
  }) async {
    if (filenames.isEmpty) return;
    try {
      final List<AnkiConnectBatchResult> results = await send(filenames);
      for (int i = 0; i < filenames.length; i++) {
        final AnkiConnectBatchResult result = results[i];
        if (result.isError) {
          failures[filenames[i]] = AsyncError(
            AnkiConnectException(result.error!),
            StackTrace.current,
          );
        } else {
          onDone?.call(filenames[i], result.result);
        }
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (error, stack) {
      for (final String filename in filenames) {
        failures[filename] = AsyncError(error, stack);
      }
    }
  }

  /// A local Anki reads the files itself, so everything fits one request. For a
  /// remote one the content travels inline and is split by size.
  Future<List<List<_MediaFile>>> _chunks(List<_MediaFile> files) async {
    if (files.isEmpty) return const <List<_MediaFile>>[];
    if (service.canReadLocalMediaPaths) return <List<_MediaFile>>[files];
    final List<List<_MediaFile>> chunks = <List<_MediaFile>>[];
    int room = 0;
    for (final _MediaFile media in files) {
      final int size =
          media.bytes?.length ??
          await media.file.length().catchError((Object _) => 0);
      if (chunks.isEmpty || size > room) {
        chunks.add(<_MediaFile>[]);
        room = _kUploadChunkBytes;
      }
      chunks.last.add(media);
      room -= size;
    }
    return chunks;
  }

  Future<AnkiMediaUpload> _payload(_MediaFile media) async {
    if (service.canReadLocalMediaPaths) {
      // Anki is on this machine: send a tiny JSON path instead of inflating
      // a multi-megabyte GIF by ~33% into base64 and making Anki parse it on
      // its GUI thread.
      return (
        filename: media.filename,
        data: null,
        path: media.file.absolute.path,
      );
    }
    return (
      filename: media.filename,
      data: await fushiAnkiBase64EncodeAsync(
        media.bytes ?? await media.file.readAsBytes(),
      ),
      path: null,
    );
  }

  /// Rolls [filenames] back; names that could not be cleaned stay registered.
  Future<void> _release(Iterable<String> filenames) async {
    final Set<String> settled = await coordinator.rollback(this, filenames);
    _newFiles.removeAll(settled);
    _failedFiles.removeAll(settled);
  }

  Future<void> rollback() => _release(_newFiles.toList(growable: false));

  Future<void> prepareForNoteWrite() async {
    // A non-fatal remote-audio route catches its upload error and becomes an
    // audioWarning. Retry its retained cleanup candidate only after every route
    // has settled. Keep successful media leased until addNote has a definite
    // outcome.
    if (_failedFiles.isEmpty) return;
    await _release(_failedFiles.toList(growable: false));
    if (_failedFiles.isNotEmpty) {
      throw AnkiMediaCleanupException(_failedFiles.first);
    }
  }

  void commit() {
    for (final String filename in _newFiles.toList(growable: false)) {
      coordinator.commit(this, filename);
      _newFiles.remove(filename);
    }
  }
}

class _PreparedMinedFields {
  const _PreparedMinedFields({
    required this.rendered,
    required this.mediaTransaction,
  });

  final RenderedMinedFields rendered;
  final _MediaUploadTransaction mediaTransaction;
}

/// 备好的单词音频：有 [file] 就去上传，没有就直接是 [outcome]（没有音频 / 取不到）。
typedef _WordAudio = ({_MediaFile? file, AudioFetchOutcome outcome});

/// 一条笔记的字段改写计划：[before] 是改写前的原值（journal 用来回溯），
/// [after] 是要写进 Anki 的新值。两者键集相同，只含真正会变的字段。
/// 待处理的一个多余副本 + 它要改指的保留份。组结构在批量阶段没有意义，副本
/// 自带保留份就够了。
class _DedupCandidate {
  const _DedupCandidate({required this.dupe, required this.canonical});

  final String dupe;
  final String canonical;
}

/// 一个副本过完全部安全闸后的落地计划。
class _DedupPlan {
  const _DedupPlan({
    required this.candidate,
    required this.notePlan,
    required this.deletion,
  });

  final _DedupCandidate candidate;

  /// noteId → (字段名 → **本轮去重前**的原值)，只覆盖被本副本影响的字段。
  final Map<int, Map<String, String>> notePlan;

  final MediaDedupDeletion deletion;
}

/// 把同一个 AnkiConnect 端点上**同时在等**的查重合成一次往返。
///
/// 查重由弹窗逐词条发起（一屏词条各发一次桥调用），而 AnkiConnect 逐个处理请求、
/// 每个至少占它一个 25 ms 轮询周期，N 条就是 N 个周期。这里第一条立刻发出，不为凑批
/// 而等；它在途期间到的都排着，回来后一起发——一屏 N 条变成 2 次往返。
///
/// 后到的绝不并进已经发出的那一批：制卡成功后的回问必须问到制卡之后的 Anki。
class _DuplicateProbeQueue {
  _DuplicateProbeQueue._(this._service);

  /// 只留有活在干的队列，排空即移除。
  static final Map<Object, _DuplicateProbeQueue> _active =
      <Object, _DuplicateProbeQueue>{};

  final AnkiConnectService _service;
  final List<({AnkiDuplicateProbe probe, Completer<bool?> answer})> _waiting =
      <({AnkiDuplicateProbe probe, Completer<bool?> answer})>[];

  /// `null` = 没问到（不可达冷却中 / 传输失败 / 业务错误），绝不抛：调用方是查词渲染路径。
  static Future<bool?> ask(
    AnkiConnectService service, {
    required Object endpoint,
    required AnkiDuplicateProbe probe,
  }) {
    final Completer<bool?> answer = Completer<bool?>();
    final _DuplicateProbeQueue? active = _active[endpoint];
    final _DuplicateProbeQueue queue =
        active ?? (_active[endpoint] = _DuplicateProbeQueue._(service));
    queue._waiting.add((probe: probe, answer: answer));
    if (active == null) unawaited(queue._drain(endpoint));
    return answer.future;
  }

  Future<void> _drain(Object endpoint) async {
    while (_waiting.isNotEmpty) {
      final int count = min(
        _waiting.length,
        AnkiConnectService.kMultiBatchSize,
      );
      final List<({AnkiDuplicateProbe probe, Completer<bool?> answer})> batch =
          _waiting.sublist(0, count);
      _waiting.removeRange(0, count);
      final List<bool?> answers = await _askAnki(<AnkiDuplicateProbe>[
        for (final item in batch) item.probe,
      ]);
      for (int i = 0; i < count; i++) {
        batch[i].answer.complete(answers[i]);
      }
    }
    _active.remove(endpoint);
  }

  Future<List<bool?>> _askAnki(List<AnkiDuplicateProbe> probes) async {
    final List<bool?> unanswered = List<bool?>.filled(probes.length, null);
    // 排队期间前一批证实了主机不可达：不再为这一批付一次超时。
    if (AnkiConnectRepository._duplicateCheckCoolingDown()) return unanswered;
    try {
      List<bool?> answers;
      try {
        // BUG-1915：与 addNote 物理同源的判据
        // （见 [AnkiConnectService.duplicatesForAdd]）。
        answers = await _service.duplicatesForAdd(probes);
      } on AnkiConnectException catch (e) {
        // 老版 AnkiConnect 没有 `canAddNotesWithErrorDetail`。只有这一种错误才退回
        // 按字段名查的旧判据——它在「卡组里只有一种笔记类型」时给的是对的答案，正是
        // 这些用户今天已有的行为。宁可保住旧行为，也不要让他们的 ✓ 集体消失
        // （Never break userspace）。这**不是**把两条判据并存回来：新版走的永远只有
        // 上面那一条。
        if (!isAnkiConnectUnsupportedAction(e.message)) rethrow;
        answers = await _service.duplicatesByFieldSearch(probes);
      }
      // 拿到应答即证明主机活着，立刻解除冷却（不必等窗口自然到期）。
      AnkiConnectRepository._noteAnkiConnectReachable();
      return answers;
    } catch (e, stack) {
      // 只有**传输层**失败才进冷却，与 _mineFailureFor 用同一套分类：AnkiConnect
      // 应答了业务错误（牌照不存在、字段不匹配等）说明主机可达，短路它只会让
      // 查重永久失灵。
      if (isAnkiConnectTransportError(e)) {
        AnkiConnectRepository._duplicateCheckUnreachableUntil = DateTime.now()
            .add(AnkiConnectRepository.kDuplicateCheckUnreachableCooldown);
      }
      debugPrint('AnkiConnectRepository.probeDuplicate: $e\n$stack');
      return unanswered;
    }
  }
}

class AnkiConnectRepository extends BaseAnkiRepository {
  AnkiConnectRepository({AnkiConnectService? service, super.settingsStore})
    : _fixedService = service;

  final AnkiConnectService? _fixedService;
  AnkiConnectService? _cachedService;
  String _cachedHost = '';
  int _cachedPort = 0;
  String _cachedApiKey = '';
  bool _cachedUseHttps = false;

  AnkiConnectService _serviceForSettings(AnkiSettings settings) {
    if (_fixedService != null) return _fixedService;
    if (_cachedService != null &&
        _cachedHost == settings.ankiConnectHost &&
        _cachedPort == settings.ankiConnectPort &&
        _cachedApiKey == settings.ankiConnectApiKey &&
        _cachedUseHttps == settings.ankiConnectUseHttps) {
      return _cachedService!;
    }
    _cachedHost = settings.ankiConnectHost;
    _cachedPort = settings.ankiConnectPort;
    _cachedApiKey = settings.ankiConnectApiKey;
    _cachedUseHttps = settings.ankiConnectUseHttps;
    _cachedService = AnkiConnectService(
      host: settings.ankiConnectHost,
      port: settings.ankiConnectPort,
      apiKey: settings.ankiConnectApiKey,
      useHttps: settings.ankiConnectUseHttps,
    );
    return _cachedService!;
  }

  Future<AnkiConnectService> _getService() async =>
      _serviceForSettings(await loadSettings());

  /// [service] 这条连接此刻的收藏身份：地址 + Anki 当前 profile（拍板台 pr5240a）。
  /// 换 Anki 地址（另一台电脑）或换 profile，同号 note id 指的是另一张卡。
  Future<String> _collectionOf(AnkiConnectService service) async =>
      AnkiNoteHandle.ankiConnectCollection(
        host: service.host,
        port: service.port,
        profile: await service.activeProfile(),
      );

  /// 按句柄操作前的核对：收藏不明或不是 [service] 此刻那份，抛
  /// [AnkiNoteCollectionMismatch]，不碰笔记。AnkiConnect 没有原子的「比对再写」，
  /// 核对与写之间用户恰好切 profile 拦不住（与 [patchSourceNote] 的乐观检查同一限制）。
  Future<void> _requireCollection(
    AnkiConnectService service,
    AnkiNoteHandle note,
  ) async {
    if (!note.hasKnownCollection) {
      throw AnkiNoteCollectionMismatch(handle: note, currentCollection: null);
    }
    BaseAnkiRepository.requireNoteCollection(
      note,
      await _collectionOf(service),
    );
  }

  /// AnkiConnect 此刻在配置的地址上答话（`version`，不弹窗、不开 Anki）。
  @override
  Future<bool> probeLocalAnkiPresent() async =>
      (await _getService()).isAvailable();

  /// 集合级长任务（媒体去重、卡组新卡重排）用的服务：同一组连接设置，单请求
  /// 预算换成 [AnkiConnectService.kLongTaskTimeout]。不改缓存实例——制卡等交互
  /// 路径仍要 10 秒内失败（BUG-2824）。
  Future<AnkiConnectService> _getLongTaskService() async {
    if (_fixedService != null) return _fixedService;
    final AnkiSettings settings = await loadSettings();
    return AnkiConnectService(
      host: settings.ankiConnectHost,
      port: settings.ankiConnectPort,
      apiKey: settings.ankiConnectApiKey,
      useHttps: settings.ankiConnectUseHttps,
      timeout: AnkiConnectService.kLongTaskTimeout,
    );
  }

  @override
  Future<AnkiFetchResult> fetchConfiguration() async {
    final AnkiConnectService service = await _getService();
    try {
      final connectionError = await service.checkConnection();
      if (connectionError != null) {
        return AnkiFetchResult.error(connectionError);
      }

      final Map<String, int> deckIds = await service.getDeckNamesAndIds();
      final Map<String, int> modelIds = await service.getModelNamesAndIds();

      if (deckIds.isEmpty || modelIds.isEmpty) {
        return const AnkiFetchResult.error(
          'No Anki decks or note types found.',
        );
      }

      // 必须是 Anki 的真实 id：列表下标会随牌组增删整体错位，刷新后选中项变成
      // 相邻的另一个（BUG-6451）。
      final decks = <AnkiDeck>[
        for (final MapEntry<String, int> e in deckIds.entries)
          AnkiDeck(id: e.value, name: e.key),
      ];

      final List<String> modelNames = modelIds.keys.toList();
      final fieldLists = await service.getModelFieldsMany(modelNames);
      final noteTypes = <AnkiNoteType>[
        for (var i = 0; i < modelNames.length; i++)
          AnkiNoteType(
            id: modelIds[modelNames[i]]!,
            name: modelNames[i],
            fields: fieldLists[i],
          ),
      ];

      final updated = await updateSettings((current) {
        final selectedDeck = selectDeckAfterFetch(decks, current);
        final selectedNoteType = selectNoteTypeAfterFetch(noteTypes, current);
        return current.copyWith(
          selectedDeckId: selectedDeck.id,
          selectedDeckName: selectedDeck.name,
          selectedNoteTypeId: selectedNoteType.id,
          selectedNoteTypeName: selectedNoteType.name,
          availableDecks: decks,
          availableNoteTypes: noteTypes,
          fieldMappings: fieldMappingsAfterFetch(selectedNoteType, current),
        );
      });
      return AnkiFetchResult.success(
        decks: updated.availableDecks,
        noteTypes: updated.availableNoteTypes,
      );
    } on AnkiConnectException catch (e) {
      return AnkiFetchResult.error(e.message);
    } catch (e) {
      // TODO-752a：连接/网络异常按稳定码分类，主 app 据码本地化展示。绝不把
      // socket/http 的 toString()（可能含 latin1 误解码乱码）当 message 透传给
      // 用户——[message] 仅作主 app 映射缺失时的英文回退。
      final String code = classifyAnkiConnectError(e);
      return AnkiFetchResult.error(
        ankiConnectErrorHint(code, host: service.host, port: service.port),
        code: code,
      );
    }
  }

  // BUG-077: the popup mine button disables itself and `await`s this Future
  // (popup.js), so a thrown exception leaves the '+' stuck forever with no
  // feedback. mineEntry's contract is to *return* a MineOutcome — guarantee it
  // here so the caller's switch (toast + button restore) always runs. The inner
  // body still has unguarded calls (loadSettings, handlebar render, HTML
  // normalize); this is the single place that converts any escape into
  // MineResult.error.
  //
  // BUG-089: carry the real cause back to the UI via MineOutcome (errorDetail
  // for the toast, error/stackTrace for ErrorLogService) instead of swallowing
  // it in debugPrint, which only surfaces when the user manually enables the
  // debug log.
  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    try {
      return await _mineEntryInner(
        rawPayloadJson: rawPayloadJson,
        context: context,
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      return _mineFailureFor(e, stack);
    }
  }

  /// TODO-752a：把 mineEntry / updateMinedNote 的顶层异常统一映射成 [MineOutcome]。
  /// 网络异常（socket/timeout/http）按稳定码分类，errorDetail 只放**英文回退**文案，
  /// errorCode 交给主 app 映射本地化 toast；OS 原文（可能含 latin1 误解码乱码）只进
  /// [MineOutcome.error]（诊断日志）。其余（payload/handlebar/HTML 等编程错误）走
  /// connectionUnknown 的通用文案，同样不把 `$e` 透传给用户（旧实现
  /// 'unexpected error: $e' 会泄漏乱码）。保持 mineEntry 的「永不抛出」契约（BUG-077）：
  /// 本方法不触网、不取服务，绝不抛。
  MineOutcome _mineFailureFor(Object e, StackTrace stack) {
    if (isAnkiConnectTransportError(e)) {
      final String code = classifyAnkiConnectError(e);
      return MineOutcome.failure(
        ankiConnectErrorHint(code),
        errorCode: code,
        error: e,
        stackTrace: stack,
      );
    }
    // 非网络异常（payload/handlebar/HTML 等）不属于连接错误，不套 connectionUnknown，
    // 只给干净的英文 errorDetail（无 `$e`）走主 app 的 card_export_failed_detail 包装。
    return MineOutcome.failure(
      'AnkiConnect: unexpected error.',
      error: e,
      stackTrace: stack,
    );
  }

  Future<MineOutcome> _mineEntryInner({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final AnkiSettings loaded = await loadSettings();
    final service = _serviceForSettings(loaded);

    // 「高级制卡」的卡组覆盖在 payload 里，所以目标卡组必须在 payload 解析**之后**
    // 才能定（见 resolveTargetDeck）。解析失败时沿用旧的判定次序：设置里根本没有
    // 卡组 → 仍报 notConfigured（旧代码先查卡组），否则报同样的 payload failure。
    final AnkiMiningPayload payload;
    try {
      final json = Map<String, dynamic>.from(jsonDecode(rawPayloadJson) as Map);
      payload = AnkiMiningPayload.fromJson(json);
    } catch (e, stack) {
      if (resolveSelectedDeck(loaded) == null) {
        return const MineOutcome.notConfigured();
      }
      return MineOutcome.failure(
        'Invalid card data (payload parse failed): $e',
        error: e,
        stackTrace: stack,
      );
    }
    // 这一次的制卡方案（笔记类型 / 字段模板）叠到设置上，下面一律用这一份。
    final AnkiSettings settings = loaded.forRequest(payload.overrides);

    // 覆盖卡组命中时即便设置里没选卡组也能落卡：它本就取自 availableDecks，是用户
    // 这一次明确挑的；没有覆盖 / 没命中 → 退回设置卡组，为空仍是 notConfigured。
    final AnkiDeck? deck = resolveTargetDeck(settings, payload);
    if (deck == null) return const MineOutcome.notConfigured();

    final noteType =
        settings.availableNoteTypes.firstWhereOrNull(
          (t) => t.id == settings.selectedNoteTypeId,
        ) ??
        (settings.selectedNoteTypeName != null
            ? settings.availableNoteTypes.firstWhereOrNull(
                (t) => t.name == settings.selectedNoteTypeName,
              )
            : null);
    if (noteType == null) return const MineOutcome.notConfigured();

    final _PreparedMinedFields prepared = await _renderMinedFields(
      service: service,
      settings: settings,
      payload: payload,
      context: context,
      deferMediaCommit: true,
    );
    final RenderedMinedFields rendered = prepared.rendered;
    final _MediaUploadTransaction mediaTransaction = prepared.mediaTransaction;
    final Map<String, String> fields = rendered.fields;
    // TODO-779: 单词远程音频下载失败时带可见原因到成功 toast（卡片仍建好）。
    final String? audioWarning = rendered.audioWarning;

    try {
      // BUG/TODO-062: every Fushi-mined card gets the `fushi` tag appended to
      // the user's configured tags (de-duped, order preserved) via the shared
      // base helper, so both backends behave identically.
      final tags = buildNoteTags(
        await newNoteUserTags(settings, context),
        source: context.source,
        includeHibiki: settings.tagIncludeHibiki,
        includeCategory: settings.tagIncludeCategory,
        nestTitleUnderCategory: settings.tagNestTitleUnderCategory,
        // TODO-681 / BUG-393：调用方按「自动添加书名到标签」开关注入已清洗书名/番名标签
        // （书籍/视频同语义）；关闭或无标题时为 null，buildNoteTags 不追加。
        titleTag: context.bookTitleTag,
        // 合集/系列名标签（同上开关）：视频=播放列表系列名、书籍=所属合集名；不属合集时 null。
        collectionTag: context.collectionTag,
        nsfwCover: context.nsfwCover,
      );

      // `fields` only holds entries that rendered to a non-empty value; if it is
      // empty, nothing rendered and adding the note would create a blank card
      // reported as success (HBK-AUDIT-018).
      if (fields.isEmpty) {
        await mediaTransaction.rollback();
        return MineOutcome.failure(
          'All fields are empty — refusing to create a blank card. '
          'Check your note type field mappings.',
          errorCode: AnkiErrorCode.allFieldsEmpty,
        );
      }
      // BUG-1900：字段名必须与**当前**笔记类型求交后再送出。AnkiDroid 后端一直是按
      // `noteType.fields` 的位置取值（`ankidroid/anki_repository.dart` 的 fieldArray），
      // 天然免疫；AnkiConnect 这条路把 map 原样丢给服务端，名字不认识就被静默丢弃。
      final Map<String, String> outgoing = fieldsForNoteType(noteType, fields);
      final MineOutcome? rejected = preflightNoteFields(
        noteType,
        fields,
        outgoing,
      );
      if (rejected != null) {
        await mediaTransaction.rollback();
        return rejected;
      }
      try {
        // 拍板台 pr5240a：收藏身份在加卡**之前**取。两步之间用户切了 profile 时，
        // 句柄标的是旧那份、卡落在新那份——之后按句柄操作只会被拒（安全方向）；
        // 反过来先加后取，句柄会指向新那份里同号的另一张卡。
        final String collection = await _collectionOf(service);
        // TODO-270 A：接住 addNote 返回的 note id，连同收藏带回 MineOutcome.success，
        // 供后续「更新已制卡片」（updateMinedNote）按句柄覆盖字段使用。
        final int? noteId = await service.addNote(
          deckName: deck.name,
          modelName: noteType.name,
          fields: outgoing,
          tags: tags,
          // BUG-2605：用户在「卡已在 Anki」对话框里选了「新增为重复卡」时，这一次
          // 请求放行重复（payload 位），不动全局「允许重复」偏好。
          allowDuplicate: settings.allowDupes || payload.allowDuplicate,
          duplicateScope: settings.duplicateScope,
        );
        mediaTransaction.commit();
        // 制卡成功即「主机可达」的铁证：撤掉查重冷却，否则紧跟着那次 duplicateCheck
        // 会在冷却窗内被短路成 false，刚制好的卡画不出 ✓。
        _noteAnkiConnectReachable();
        // BUG-1549：把实际落卡的牌组名带回成功结果——toast 只认它，不再事后从
        // settings.selectedDeckName 猜（旧存档只有 id 时那是 null → 空引号）。
        // 「高级制卡」覆盖卡组时这里就是覆盖后的卡组。
        return MineOutcome.success(
          note: noteId == null
              ? null
              : AnkiNoteHandle(collection: collection, noteId: noteId),
          deckName: deck.name,
          audioWarning: audioWarning,
          noteTypeFallback: loaded.noteTypeFallbackFor(payload.overrides),
        );
      } on AnkiConnectDuplicateException {
        await mediaTransaction.rollback();
        // 「这张卡已经有了」也是主机给的应答 —— 同样证明可达（见
        // [_noteAnkiConnectReachable]）。此时 popup 会据 duplicate 位画 ✓，
        // 紧随其后的任何查重也该问到真值而不是被冷却短路。
        _noteAnkiConnectReachable();
        return const MineOutcome.duplicate();
      } on AnkiConnectCommitUnknownException catch (e, stack) {
        // Without a separate preflight query, a matching note after a lost
        // response could be either pre-existing or newly created. Do not run
        // another GUI-thread findNotes query or guess which case occurred.
        mediaTransaction.commit();
        return MineOutcome.failure(
          _addNoteCommitUnknownMessage(),
          error: e,
          stackTrace: stack,
        );
      } on AnkiConnectException catch (e, stack) {
        await mediaTransaction.rollback();
        return MineOutcome.failure(
          'AnkiConnect: ${e.message}',
          error: e,
          stackTrace: stack,
        );
      }
    } catch (_) {
      // Socket/pre-delivery failures are known not to have committed addNote;
      // any local failure before a confirmed or unknown commit is likewise
      // safe to compensate. Preserve the original error for mineEntry's mapper.
      await mediaTransaction.rollback();
      rethrow;
    }
  }

  String _addNoteCommitUnknownMessage() =>
      'AnkiConnect may have created the card, but the response was lost. '
      'Fushi could not safely confirm the result. Please check Anki before '
      'retrying.';

  /// 把 [payload] + [context] 按 [settings] 的字段映射渲染成 Anki note 字段。
  ///
  /// BUG-166: 制卡慢的根因是媒体上传逐个往返。封面、句子音频、单词音频、N 个词典
  /// 外字彼此独立，而每次 AnkiConnect 往返至少占它一个 25 ms 轮询周期，且对端逐个
  /// 处理，并发发也省不下来。所以先在本机把整张卡要存的文件备齐，再一次查存在、
  /// 一次存进去；只有要从网上下载的单词音频单独走一路，不让其余媒体等下载。
  ///
  /// TODO-270 C1：制卡（[_mineEntryInner]）与更新已制卡片（[updateMinedNote]）
  /// 共用这一段渲染，避免两份漂移。
  ///
  /// TODO-779：渲染结果携带 fields + audioWarning；制卡路径还保留媒体事务，
  /// 直到 addNote 的确认成功、明确失败或 commit-unknown 结果定案。
  Future<_PreparedMinedFields> _renderMinedFields({
    required AnkiConnectService service,
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
    bool keepEmpty = false,
    bool deferMediaCommit = false,
  }) async {
    final _MediaUploadTransaction mediaTransaction = _MediaUploadTransaction(
      service,
    );
    // 占位符 → 裸引用；文件只登记进 [dictionaryFiles]，跟其余本机媒体一起上传。
    final List<_MediaFile> dictionaryFiles = <_MediaFile>[];
    final Map<String, String> dictionaryMediaTags =
        await buildDictionaryMediaTags(
          payload.dictionaryMedia,
          (media) => _collectDictionaryMedia(media, dictionaryFiles),
        );
    final String? coverPath = context.coverPath;
    final String? sentenceAudioPath = context.synchronizedVideo
        ? null
        : context.sentenceAudioPath;
    final bool downloadsWordAudio =
        AnkiAudioRef.classify(payload.audio) == AnkiAudioRefKind.remoteUrl;

    Future<AudioFetchOutcome> storeDownloadedWordAudio() async {
      final _WordAudio word = await _prepareWordAudio(payload.audio);
      return _wordAudioOutcome(
        word,
        await mediaTransaction.uploadAll(<_MediaFile>[?word.file]),
        payload.audio,
      );
    }

    // 封面 / 句子音频 / 词典媒体存不进去就中止制卡（按这个次序报第一个失败）；
    // 单词音频存不进去只降级成 audioWarning。
    Future<({String? cover, String? sentenceAudio, AudioFetchOutcome? word})>
    storeLocalMedia() async {
      final Future<_MediaFile?> coverFuture = _prepareLocalMedia(
        coverPath,
        'fushi_cover_',
      );
      final Future<_MediaFile?> sentenceAudioFuture = _prepareLocalMedia(
        sentenceAudioPath,
        'fushi_audio_',
      );
      final Future<_WordAudio?> wordFuture = downloadsWordAudio
          ? Future<_WordAudio?>.value()
          : _prepareWordAudio(payload.audio);
      await Future.wait<Object?>(<Future<Object?>>[
        coverFuture,
        sentenceAudioFuture,
        wordFuture,
      ]);
      final _MediaFile? cover = await coverFuture;
      final _MediaFile? sentenceAudio = await sentenceAudioFuture;
      final _WordAudio? word = await wordFuture;
      final List<_MediaFile> required = <_MediaFile>[
        ?cover,
        ?sentenceAudio,
        ...dictionaryFiles,
      ];
      final Map<String, AsyncError> failures = await mediaTransaction.uploadAll(
        <_MediaFile>[...required, ?word?.file],
      );
      for (final _MediaFile media in required) {
        final AsyncError? failure = failures[media.filename];
        if (failure != null) {
          Error.throwWithStackTrace(failure.error, failure.stackTrace);
        }
      }
      return (
        cover: cover?.filename,
        sentenceAudio: sentenceAudio?.filename,
        word: word == null
            ? null
            : _wordAudioOutcome(word, failures, payload.audio),
      );
    }

    try {
      final Future<
        ({String? cover, String? sentenceAudio, AudioFetchOutcome? word})
      >
      localFuture = storeLocalMedia();
      final Future<AudioFetchOutcome?> downloadedFuture = downloadsWordAudio
          ? storeDownloadedWordAudio()
          : Future<AudioFetchOutcome?>.value();
      // Future.wait 接住每一路（不留没人接的失败），有失败就抛第一路的；都成了再逐路取值。
      await Future.wait<Object?>(<Future<Object?>>[
        localFuture,
        downloadedFuture,
      ]);
      final (
        cover: String? coverMediaName,
        sentenceAudio: String? sentenceAudioMediaRef,
        word: AudioFetchOutcome? localWordAudio,
      ) = await localFuture;
      final AudioFetchOutcome remoteAudio =
          localWordAudio ??
          await downloadedFuture ??
          const AudioFetchOutcome.none();

      final String? remoteAudioRef = remoteAudio.ref;
      final RenderedMinedFields rendered = renderMediaPayload(
        settings: settings,
        payload: payload,
        context: context,
        // 图片 `<img>` / 视频片段 `[sound:]` 的分流与 AnkiDroid 共用一处（coverMediaRef）。
        coverRef: coverMediaName != null ? coverMediaRef(coverMediaName) : null,
        sentenceAudioRef: sentenceAudioMediaRef != null
            ? '[sound:$sentenceAudioMediaRef]'
            : null,
        processedAudio: remoteAudioRef != null ? '[sound:$remoteAudioRef]' : '',
        dictionaryMediaTags: dictionaryMediaTags,
        audioWarning: remoteAudio.failureReason,
        keepEmpty: keepEmpty,
      );
      await mediaTransaction.prepareForNoteWrite();
      if (!deferMediaCommit) {
        mediaTransaction.commit();
      }
      return _PreparedMinedFields(
        rendered: rendered,
        mediaTransaction: mediaTransaction,
      );
    } catch (_) {
      // Future.wait completes only after every route settles by default, so all
      // successful parallel writes are known before compensation starts.
      await mediaTransaction.rollback();
      rethrow;
    }
  }

  @override
  Future<Map<String, String>> prepareSourceNoteFields({
    required AnkiSourceNote original,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    requireLocalSourceNote(original);
    final AnkiSettings settings = await loadSettings();
    final AnkiMiningPayload payload = AnkiMiningPayload.fromJson(
      Map<String, dynamic>.from(jsonDecode(rawPayloadJson) as Map),
    );
    final _PreparedMinedFields prepared = await _renderMinedFields(
      service: _serviceForSettings(settings),
      settings: settings,
      payload: payload,
      context: context,
      keepEmpty: true,
    );
    if (prepared.rendered.audioWarning != null) {
      throw StateError(prepared.rendered.audioWarning!);
    }
    return prepared.rendered.fields;
  }

  @override
  bool get supportsSourceNotes => true;

  @override
  Future<List<AnkiNoteHandle>> findSourceNoteCandidates(String sourceId) async {
    final AnkiSettings settings = await loadSettings();
    final AnkiConnectService service = _serviceForSettings(settings);
    final String collection = await _collectionOf(service);
    return <AnkiNoteHandle>[
      for (final int id in await service.findNotesBySourceId(sourceId))
        AnkiNoteHandle(collection: collection, noteId: id),
    ];
  }

  @override
  Future<Map<String, String>?> sourceNoteFields(AnkiNoteHandle note) async {
    final AnkiConnectService service = await _getService();
    await _requireCollection(service, note);
    return service.notesInfo(note.noteId);
  }

  @override
  Future<void> writeSourceNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields, {
    bool nsfwCover = false,
  }) async {
    final AnkiSettings settings = await loadSettings();
    final AnkiConnectService service = _serviceForSettings(settings);
    await _requireCollection(service, note);
    if (nsfwCover) {
      await service.addTags(note.noteId, const <String>[kAnkiNsfwTag]);
    }
    await service.updateNoteFields(note.noteId, fields);
  }

  @override
  bool get canSwapMainDefinition => true;

  @override
  Future<Map<String, String>> renderMainDefinition(
    AnkiNoteHandle note,
    MainDefinitionRequest request,
  ) async {
    final AnkiSettings settings = (await loadSettings()).forRequest(
      request.overrides,
    );
    final AnkiConnectService service = _serviceForSettings(settings);
    await _requireCollection(service, note);
    final AnkiConnectNoteInfo? existing = await service.noteInfo(note.noteId);
    if (existing == null) {
      throw const MainDefinitionSwapException(
        MainDefinitionSwapFailure.noteGone,
      );
    }
    if (!BaseAnkiRepository.isMappedNoteType(existing.modelName, settings)) {
      throw const MainDefinitionSwapException(
        MainDefinitionSwapFailure.otherNoteType,
      );
    }
    final (:Map<String, String> mapping, :AnkiMiningPayload payload) = request
        .plan(settings.fieldMappings);
    final _PreparedMinedFields prepared = await _renderMinedFields(
      service: service,
      settings: settings.copyWith(fieldMappings: mapping),
      payload: payload,
      context: MainDefinitionRequest.context,
      keepEmpty: true,
    );
    return prepared.rendered.fields;
  }

  /// TODO-270 C1：更新一张**已存在**的 Fushi 制卡（[note]）的字段。句柄的收藏不是
  /// 这条连接此刻那份（换了 profile / 地址）或不明时回
  /// [AnkiErrorCode.noteCollectionChanged]，不读不写。
  ///
  /// 复用 [_renderMinedFields]（与制卡同一字段渲染 + 媒体上传链路）从
  /// [rawPayloadJson] + [context] 生成 fields，再调 [AnkiConnectService.updateNoteFields]
  /// 按 id 覆盖。与 [mineEntry] 一样保证**返回** [MineOutcome] 而非抛出（供调用方
  /// 统一 switch 处理 toast/UI）。不新增卡片、不查重（更新语义）。
  ///
  /// BUG-858：覆盖=整体替换。keepEmpty 令 [_renderMinedFields] 保留所有映射字段
  /// （含渲染为空的），使 `updateNoteFields` 真正按 id 替换每个映射字段（句子瞬时选区
  /// 为空时随之清空，不再静默保留旧句）。仅当**所有**字段渲染皆空白时拒绝——那是
  /// 「没有任何字段映射命中」会清空整卡，才拒绝；部分字段有内容时照常整体替换。
  ///
  /// BUG-2606：整体替换要覆盖到 note 的**每个**字段，不只映射到的——先 `notesInfo`
  /// 读现有字段名，没映射的写空串（[fieldsForOverwrite]），否则 Lapis 的
  /// `SentenceFurigana` 这类别的工具填过、模板又优先读的字段会让卡面停在旧句子。
  /// 同时把新制会打的那组标签（`fushi` / 分类 / 书名…）经 `addTags` 并进去——覆盖
  /// 后的卡与新制的卡在字段与标签上都一样，用户原有的其它标签保留。
  ///
  /// 反馈 nWWjBp3Clo：用户给这种笔记类型选了「只覆写这些字段」
  /// （[AnkiSettings.overwriteFieldsFor]）时，只点名选中的字段，其余字段原样保留。
  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final int noteId = note.noteId;
    try {
      final AnkiMiningPayload payload;
      try {
        final json = Map<String, dynamic>.from(
          jsonDecode(rawPayloadJson) as Map,
        );
        payload = AnkiMiningPayload.fromJson(json);
      } catch (e, stack) {
        return MineOutcome.failure(
          'Invalid card data (payload parse failed): $e',
          error: e,
          stackTrace: stack,
        );
      }
      // 制卡方案换了笔记类型时，覆写目标也必须是那种笔记类型（下面的类型守卫）。
      final AnkiSettings settings = (await loadSettings()).forRequest(
        payload.overrides,
      );
      final service = _serviceForSettings(settings);
      try {
        await _requireCollection(service, note);
      } on AnkiNoteCollectionMismatch catch (mismatch) {
        return BaseAnkiRepository.noteCollectionChangedOutcome(mismatch);
      }
      // 现有字段名是整体替换的清单来源；读不到（已删 / 不可达）就没法保证
      // 「每个字段都被写」，明确失败而不是退回只写映射字段的半覆盖。
      final AnkiConnectNoteInfo? existing = await service.noteInfo(noteId);
      if (existing == null) {
        return MineOutcome.failure(
          'AnkiConnect: the card to overwrite could not be read '
          '(was it deleted in Anki?).',
        );
      }
      // 候选是按首字段名搜出来的（[findMatchingNotes]），别的笔记类型只要首字段同名
      // 也会命中；整卡覆盖会把它没映射的字段全部清空，所以类型不符必须拒绝。
      final String? targetModel = settings.selectedNoteType?.name;
      if (!BaseAnkiRepository.isMappedNoteType(existing.modelName, settings)) {
        return MineOutcome.failure(
          'AnkiConnect: the matching card uses note type '
          '"${existing.modelName}", not "$targetModel" — refusing to '
          'overwrite a card of a different note type.',
        );
      }
      // 反馈 u1ikGj0ams：这种笔记类型选了「追加语境」时不覆写，写进下一个空编号槽
      // （下面 [planAppendContext]）；「覆写哪些字段」只管覆写，此时不参与。
      final String? existingModel = existing.modelName ?? targetModel;
      final bool append = settings.appendsContextFor(existingModel);
      // 拍板 lt2wobUYfE：一个字段都没勾就不渲染、不写，直接拒绝。
      final Set<String>? onlyFields = append
          ? null
          : settings.overwriteFieldsFor(existingModel);
      final MineOutcome? noneSelected = rejectNoOverwriteFieldsSelectedOutcome(
        onlyFields,
      );
      if (noneSelected != null) return noneSelected;
      final Map<String, String> existingFields = existing.fields;
      if (context.sourceLink != null ||
          settings.fieldMappings.values.any(
            (String mapping) => mapping.contains('{source-link}'),
          )) {
        context = await contextForExistingSourceNote(
          note,
          context,
          existingFields: existingFields,
        );
      }

      final _PreparedMinedFields prepared = await _renderMinedFields(
        service: service,
        settings: settings,
        payload: payload,
        context: context,
        keepEmpty: true,
      );
      final RenderedMinedFields rendered = prepared.rendered;
      final Map<String, String> toWrite;
      if (append) {
        switch (planAppendContext(
          existingFields: existingFields,
          rendered: rendered.fields,
        )) {
          case final AnkiAppendContextRejected rejected:
            return rejected.toOutcome();
          case AnkiAppendContextWrite(:final Map<String, String> fields):
            toWrite = fields;
        }
      } else {
        toWrite = BaseAnkiRepository.fieldsForOverwrite(
          existingFieldNames: existingFields.keys,
          rendered: rendered.fields,
          onlyFields: onlyFields,
        );

        // 要写的字段渲染皆空白说明会把它们（整卡覆写时 = 整卡）清空——拒绝。部分
        // 字段有内容时按覆盖语义替换（空字段随之清空，Never break userspace 见
        // BUG-858）。
        final MineOutcome? empty = BaseAnkiRepository.rejectEmptyOverwrite(
          toWrite,
          onlyFields: onlyFields,
        );
        if (empty != null) return empty;
      }

      // BUG-2606：与 [mineEntry] 同一组标签、同一个 helper——覆盖后的卡不该比新制
      // 的少 `fushi` / 分类 / 书名标签。
      final List<String> tags = buildNoteTags(
        settings.noteTags,
        source: context.source,
        includeHibiki: settings.tagIncludeHibiki,
        includeCategory: settings.tagIncludeCategory,
        nestTitleUnderCategory: settings.tagNestTitleUnderCategory,
        titleTag: context.bookTitleTag,
        collectionTag: context.collectionTag,
        nsfwCover: context.nsfwCover,
      );

      try {
        // 先标签后字段：反过来时中途失败会留下没有 NSFW 标签的原图。
        await service.addTags(noteId, tags);
        await service.updateNoteFields(noteId, toWrite);
        // TODO-779: 覆盖路径同样把音频下载失败原因带给成功 toast。
        // BUG-1549：覆写成功 toast 的牌组名与新制同源（按设置解析的目标牌组）。
        return MineOutcome.success(
          note: note,
          deckName: resolveSelectedDeck(settings)?.name,
          audioWarning: rendered.audioWarning,
        );
      } on AnkiConnectException catch (e, stack) {
        return MineOutcome.failure(
          'AnkiConnect: ${e.message}',
          error: e,
          stackTrace: stack,
        );
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      return _mineFailureFor(e, stack);
    }
  }

  /// AnkiConnect 传输层被证实不可达后，查重探测的短路冷却窗（BUG-1302）。
  ///
  /// **必须是静态的**：`platformServices.createAnkiRepository()` 每次调用都新建一个
  /// [AnkiConnectRepository]（`AnkiConnectRepository.new` 直接当工厂用），
  /// `overlay_bridge_handlers` 的每次 duplicateCheck 桥调用都走一次——实例字段
  /// 存不住任何跨调用状态。AnkiConnect 主机是全局配置，「连不上」也是全局事实。
  static const Duration kDuplicateCheckUnreachableCooldown = Duration(
    seconds: 30,
  );

  static DateTime? _duplicateCheckUnreachableUntil;

  /// 还在不可达冷却窗内；窗口到期就顺手清掉。
  static bool _duplicateCheckCoolingDown() {
    final DateTime? until = _duplicateCheckUnreachableUntil;
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _duplicateCheckUnreachableUntil = null;
    return false;
  }

  /// AnkiConnect 刚刚给过应答 —— 这台主机此刻**可达**，撤掉查重的不可达冷却。
  ///
  /// 为什么必须在制卡链路上也撤：冷却是进程级的静态窗（30s），此前只有 [isDuplicate]
  /// 自己拿到应答才清零。于是用户的这条原始路径会让 ✓ 不亮：Anki 没开着时查了个词
  /// （冷却武装）→ 打开 Anki → 点「+」制卡 → `addNote` 成功（制卡链路不看冷却）→
  /// popup.js 紧跟着回问 `duplicateCheck` → 还在冷却窗里 → 直接返回 false → 按钮停在
  /// 「+」，用户以为没制上，很可能再制一张重复卡。
  ///
  /// 「制卡拿到了应答」和 [isDuplicate] 的成功分支是同一个事实（主机应答了），所以
  /// 撤冷却的理由完全同源；`addNote` 明确回「这张卡已经有了」同样是应答，一并算。
  static void _noteAnkiConnectReachable() {
    _duplicateCheckUnreachableUntil = null;
  }

  /// 测试用：清掉进程级查重冷却，避免用例间互相污染。
  @visibleForTesting
  static void resetDuplicateCheckCooldown() {
    _duplicateCheckUnreachableUntil = null;
  }

  /// 测试可见：当前查重是否处于不可达冷却窗内。
  @visibleForTesting
  static bool get isDuplicateCheckInCooldown {
    final DateTime? until = _duplicateCheckUnreachableUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  @override
  Future<bool> isDuplicate(String expression, String reading) async =>
      (await probeDuplicate(expression, reading)) ?? false;

  /// 反馈 JAEwvc6Lmr：冷却窗内与 AnkiConnect 应答失败一律回 `null`「没问到」，
  /// [isDuplicate] 再把它折成 `false`（渲染路径的 fail-soft 口径不变）；离线已制卡
  /// 缓存据 `null` 退回本地词表。
  @override
  Future<bool?> probeDuplicate(String expression, String reading) =>
      _probeDuplicate(expression, reading, null);

  /// 制卡方案按钮的 ✓（拍板台 b1JDe8McbS）：与一键「+」同一条判据，只是卡组 / 笔记类型 /
  /// 第一字段值按这一次的方案算（[AnkiSettings.forRequest] / `duplicateKeyFor`）。
  @override
  Future<bool> isDuplicateFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) async => (await _probeDuplicate(expression, reading, overrides)) ?? false;

  /// [probeDuplicate] 的本体；[overrides] 为 null = 一键「+」的口径。
  Future<bool?> _probeDuplicate(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) async {
    // 不可达冷却窗内直接判「没问到」（BUG-1302）。查重是渲染路径上**逐词条**发起的
    // 装饰性探测：popup.js 的 createEntryHeader 对结果里每个词条都发一次 duplicateCheck
    // 桥调用，AnkiConnect 主机被防火墙静默丢包 / VPN 断开 / 配成了远程不在线的主机时，
    // 每次都要挂满连接超时（5s，BUG-665 已把连接阶段单独绑定），N 个词条就是 N 条
    // 并发挂起的 HTTP。
    //
    // 注意口径（复核修正）：`createEntryHeader` 是同步函数，这次探测是脱链的
    // `.then(...)`，既不被 await 也不参与 `popupRendered` 发信——所以它**不会**
    // 让弹窗迟出来，它拖住的是每个词条「已制卡 ✓ / 可制卡 +」徽章的刷新，外加
    // N 条白挂的 socket。修它是为了消除这个延迟和浪费，不要拿它解释「查词慢 4-5 秒」。
    //
    // 返回值语义与下面 catch 完全一致（null = 没问到，[isDuplicate] 折成「不标
    // 已制卡」），只是不再为已证实不可达的主机把超时重复付 N 遍。Anki 一旦重新可达，
    // 冷却窗到期后的第一次探测就会成功并立刻清零（见下方成功分支）。
    if (_duplicateCheckCoolingDown()) return null;
    final AnkiSettings loaded = await loadSettings();
    final AnkiSettings settings = loaded.forRequest(overrides);
    final deck = _duplicateCheckDeck(settings, overrides);
    final noteType = settings.selectedNoteType;
    if (deck == null || noteType == null || noteType.fields.isEmpty) {
      return false;
    }
    // 空词问 Anki 只会拿到「第一字段为空」，不是重复；提前退，别浪费一次往返。
    if (expression.isEmpty) return false;
    final String firstFieldValue = loaded.duplicateKeyFor(
      expression,
      reading,
      overrides,
    );
    final AnkiConnectService service = _serviceForSettings(settings);
    return _DuplicateProbeQueue.ask(
      service,
      // 每次桥调用都新建一个仓库实例（各有各的连接对象），同一个端点才是同一批；
      // 注入的固定实例按实例自己分。
      endpoint: identical(service, _fixedService)
          ? service
          : (service.host, service.port, service.useHttps, service.apiKey),
      probe: (
        deckName: deck.name,
        modelName: noteType.name,
        firstFieldName: noteType.fields.first,
        firstFieldValue: firstFieldValue,
        scope: settings.duplicateScope,
      ),
    );
  }

  /// 查重口径的全部输入：连接目标（不同主机 / 端口是不同的 collection）、笔记类型、
  /// 查重范围与它用到的卡组（与 [probeDuplicate] 的 `duplicatesForAdd` 同一组参数）。
  @override
  Future<String?> minedCacheScope() async {
    final AnkiSettings settings = await loadSettings();
    final AnkiNoteType? noteType = settings.selectedNoteType;
    final AnkiDeck? deck = _duplicateCheckDeck(settings);
    if (deck == null || noteType == null || noteType.fields.isEmpty) {
      return null;
    }
    final String deckFilter = ankiDuplicateDeckFilter(
      deck.name,
      settings.duplicateScope,
    );
    return 'ankiconnect|${settings.ankiConnectUseHttps ? 'https' : 'http'}://'
        '${settings.ankiConnectHost}:${settings.ankiConnectPort}'
        '|model:${noteType.name}|$deckFilter';
  }

  /// 作用域内全部笔记的第一字段：一次 `findNotes`（笔记类型 + 查重范围的卡组过滤）
  /// 拿 id，再分批 `notesInfo` 取第一字段。失败照抛（见基类契约）。
  @override
  Future<List<String>?> listMinedFirstFields() async {
    final AnkiSettings settings = await loadSettings();
    final AnkiNoteType? noteType = settings.selectedNoteType;
    final AnkiDeck? deck = _duplicateCheckDeck(settings);
    if (deck == null || noteType == null || noteType.fields.isEmpty) {
      return null;
    }
    final AnkiConnectService service = await _getLongTaskService();
    final List<int> ids = await service.findNotesByQuery(
      ankiMinedFirstFieldsQuery(
        modelName: noteType.name,
        deckName: deck.name,
        scope: settings.duplicateScope,
      ),
    );
    final String firstField = noteType.fields.first;
    final List<String> out = <String>[];
    for (
      int start = 0;
      start < ids.length;
      start += kAnkiMinedFirstFieldsBatchSize
    ) {
      final int end = min(start + kAnkiMinedFirstFieldsBatchSize, ids.length);
      final Map<int, Map<String, String>> infos = await service.notesInfoMany(
        ids.sublist(start, end),
      );
      for (final Map<String, String> fields in infos.values) {
        final String? value = fields[firstField];
        if (value != null) out.add(value);
      }
    }
    return out;
  }

  /// 查重用的卡组：制卡方案点名的卡组（按名精确命中，与 `resolveTargetDeck` 同一纪律）
  /// 优先；否则按 id 找，找不到再按名字找（与 [probeDuplicate] 同一判据）。
  static AnkiDeck? _duplicateCheckDeck(
    AnkiSettings settings, [
    MiningRequestOverrides? overrides,
  ]) =>
      settings.availableDecks.firstWhereOrNull(
        (d) => d.name == overrides?.deckName,
      ) ??
      settings.availableDecks.firstWhereOrNull(
        (d) => d.id == settings.selectedDeckId,
      ) ??
      (settings.selectedDeckName != null
          ? settings.availableDecks.firstWhereOrNull(
              (d) => d.name == settings.selectedDeckName,
            )
          : null);

  // TODO-614：scope=all 时复用「与查重同一条件」（deck + 第一字段=expression）经
  // findNotes 反查已存在卡的 note id，多张命中取**最近一张**（note id 最大 = Anki
  // 创建时间戳最新）。scope=latest 直接回 null（不查 Anki，等价旧行为）。查询失败
  // 静默降级为 null（与 isDuplicate 同样 fail-soft，绝不让覆写探测把制卡链路搞崩）。
  @override
  Future<AnkiNoteHandle?> findOverwriteTargetNote(
    String expression,
    String reading,
  ) async {
    final settings = await loadSettings();
    if (settings.overwriteScope != AnkiOverwriteScope.all) return null;
    if (expression.isEmpty) return null;
    final deck =
        settings.availableDecks.firstWhereOrNull(
          (d) => d.id == settings.selectedDeckId,
        ) ??
        (settings.selectedDeckName != null
            ? settings.availableDecks.firstWhereOrNull(
                (d) => d.name == settings.selectedDeckName,
              )
            : null);
    final noteType = settings.selectedNoteType;
    if (deck == null || noteType == null || noteType.fields.isEmpty) {
      return null;
    }
    try {
      final service = _serviceForSettings(settings);
      final matches = await service.findNotesByField(
        deckName: deck.name,
        fieldName: noteType.fields.first,
        fieldValue: expression,
        scope: settings.duplicateScope,
      );
      if (matches.isEmpty) return null;
      // 取最近一张：Anki note id 是创建时间戳（毫秒），越大越新。多张同条件命中
      // 时不弹选（用户明确要求别复杂），直接覆写最近那张。
      return AnkiNoteHandle(
        collection: await _collectionOf(service),
        noteId: matches.reduce((a, b) => a > b ? a : b),
      );
    } catch (e, stack) {
      debugPrint('AnkiConnectRepository.findOverwriteTargetNote: $e\n$stack');
      return null;
    }
  }

  // TODO-1007/1008：反查**所有**与当前查词同条件（deck + 第一字段=expression）的已存在
  // 卡，返回 noteId + 一行预览，**不看 overwriteScope**——别处/上次会话建的卡也要能被
  // 发现。先 findNotes 拿全部 id，再 notesInfo 批量拉第一字段做预览。按 id 降序（最近在前）。
  // 任一步失败静默回空列表（与 isDuplicate 同样 fail-soft）。
  @override
  Future<List<MinedNoteRef>> findMatchingNotes(
    String expression,
    String reading,
  ) => _findMatchingNotes(expression, reading, null);

  /// 制卡方案按钮的「已制卡」操作单（拍板台 b1JDe8McbS）：按这一次方案的卡组 / 笔记类型 /
  /// 第一字段值反查（与 [isDuplicateFor] 同一判据）。
  @override
  Future<List<MinedNoteRef>> findMatchingNotesFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) => _findMatchingNotes(expression, reading, overrides);

  Future<List<MinedNoteRef>> _findMatchingNotes(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) async {
    if (expression.isEmpty) return const <MinedNoteRef>[];
    final AnkiSettings loaded = await loadSettings();
    final AnkiSettings settings = loaded.forRequest(overrides);
    final deck = _duplicateCheckDeck(settings, overrides);
    final noteType = settings.selectedNoteType;
    if (deck == null || noteType == null || noteType.fields.isEmpty) {
      return const <MinedNoteRef>[];
    }
    try {
      final service = _serviceForSettings(settings);
      final String collection = await _collectionOf(service);
      final List<int> ids = await service.findNotesByField(
        deckName: deck.name,
        fieldName: noteType.fields.first,
        fieldValue: loaded.duplicateKeyFor(expression, reading, overrides),
        scope: settings.duplicateScope,
      );
      if (ids.isEmpty) return const <MinedNoteRef>[];
      ids.sort((a, b) => b.compareTo(a)); // 最近（id 大）在前
      final Map<int, Map<String, String>> infos = await service.notesInfoMany(
        ids,
      );
      final String firstField = noteType.fields.first;
      return ids.map((id) {
        final fields = infos[id];
        final String raw = fields == null ? '' : (fields[firstField] ?? '');
        return MinedNoteRef(
          note: AnkiNoteHandle(collection: collection, noteId: id),
          preview: BaseAnkiRepository.previewFromFieldValue(raw),
        );
      }).toList();
    } catch (e, stack) {
      debugPrint('AnkiConnectRepository.findMatchingNotes: $e');
      debugPrint('$stack');
      return const <MinedNoteRef>[];
    }
  }

  // TODO-1007/1008：读取一张已存在 note 的现有字段，供 note viewer 只读展示。
  @override
  Future<Map<String, String>?> noteFields(AnkiNoteHandle note) async {
    try {
      final service = await _getService();
      await _requireCollection(service, note);
      return await service.notesInfo(note.noteId);
    } catch (e, stack) {
      debugPrint('AnkiConnectRepository.noteFields: $e');
      debugPrint('$stack');
      return null;
    }
  }

  /// 反馈 nWWjBp3Clo：选择器与 [updateMinedNote] 必须按**同一个**笔记类型名存取
  /// 「只覆写这些字段」。[updateMinedNote] 按这张卡自己的 `modelName` 取选择，所以
  /// 这里也回读卡的 `modelName`——否则命中卡是别的笔记类型（首字段同名也会命中）时，
  /// 选择器列的是那张卡的字段、却存进当前笔记类型的条目里。读不到时退回基类口径。
  @override
  Future<String?> overwriteNoteTypeName(AnkiNoteHandle note) async {
    try {
      final AnkiConnectService service = await _getService();
      await _requireCollection(service, note);
      final AnkiConnectNoteInfo? info = await service.noteInfo(note.noteId);
      final String? modelName = info?.modelName;
      if (modelName != null && modelName.isNotEmpty) return modelName;
    } catch (e, stack) {
      debugPrint('AnkiConnectRepository.overwriteNoteTypeName: $e');
      debugPrint('$stack');
    }
    return super.overwriteNoteTypeName(note);
  }

  // BUG-1799：复核哪些 note 已被用户在 Anki 里删掉。一次 `notesInfo` 批量往返
  // （常数 1 次，不随 id 数增长），把「应答里没出现」的 id 当作已删除。
  //
  // `notesInfoMany` 对不存在的 note 收到的是**空对象项**（没有 noteId 字段），
  // 在那边已被跳过，所以「id 不在返回 map 里」精确等于「Anki 说这张 note 没了」。
  //
  // 传输层/业务层任何失败都返回**空集**（见基类口径）：问不到 ≠ 已删除。这里刻意
  // **不**复用 isDuplicate 的 30s 不可达冷却窗（BUG-1302）——那个冷却是给渲染路径上
  // 每词条一发的高频探测省超时的，而本方法是用户切回来才跑一次的低频复核，
  // 借它的短路只会让「Anki 刚重新可达」的那一次复核白跑。
  @override
  Future<Set<AnkiNoteHandle>> findDeletedNotes(
    Set<AnkiNoteHandle> notes,
  ) async {
    if (notes.isEmpty) return const <AnkiNoteHandle>{};
    try {
      final service = await _getService();
      // 只复核这条连接此刻那份收藏的句柄：别的 profile / 地址、收藏不明的，
      // 这里查不到也不代表被删了。
      final String collection = await _collectionOf(service);
      final List<AnkiNoteHandle> mine = <AnkiNoteHandle>[
        for (final AnkiNoteHandle n in notes)
          if (n.collection == collection) n,
      ];
      if (mine.isEmpty) return const <AnkiNoteHandle>{};
      final Map<int, Map<String, String>> infos = await service.notesInfoMany(
        <int>{for (final AnkiNoteHandle n in mine) n.noteId}.toList()..sort(),
      );
      return mine
          .where((AnkiNoteHandle n) => !infos.containsKey(n.noteId))
          .toSet();
    } catch (e, stack) {
      debugPrint('AnkiConnectRepository.findDeletedNotes: $e');
      debugPrint('$stack');
      return const <AnkiNoteHandle>{};
    }
  }

  // TODO-1007/1008：在 Anki 桌面端打开浏览器并选中该 note（guiBrowse(nid:<id>)）。
  //
  // 光发 guiBrowse 不够：Anki 若已经在后台开着「浏览」窗口，它内部只是 raise 一个
  // **已存在**的窗口，会被 Windows 前台锁定降级成「闪任务栏」而不真正跳出来。解锁
  // 权握在此刻的前台进程（用户刚点按钮的 Fushi）手里，所以在这里前后各夹一步
  // 让渡/兜底，机制详见 [AnkiDesktopForeground]。
  //
  // 只对本机 Anki 生效：host 非 loopback 时说的是另一台机器上的 AnkiConnect，
  // 去激活本机窗口毫无意义。
  //
  // BUG-1837：认 Anki 进程要用 **service.port**（谁在监听我们正在对话的这个
  // AnkiConnect），而不是「exe 叫 anki.exe」——新版 Anki 的 anki.exe 只是启动器，
  // 真正持有窗口的是 venv 里的 pythonw.exe，按名字找必然落空、整套让渡空转。
  @override
  bool get canOpenMinedNote => true;

  @override
  Future<bool> deleteMinedNote(AnkiNoteHandle note) async {
    final AnkiConnectService service = await _getService();
    await _requireCollection(service, note);
    // `deleteNotes` 不回「原本在不在」：先问一次，删一张已经不在的 note 报 false，
    // 界面据此说「卡已经不在了」而不是「已删除」。
    if (await service.notesInfo(note.noteId) == null) return false;
    await service.deleteNotes(<int>[note.noteId]);
    return true;
  }

  @override
  bool get canDeleteMinedNotes => true;

  @override
  Future<bool> openNoteInAnki(AnkiNoteHandle note) async {
    try {
      final service = await _getService();
      await _requireCollection(service, note);
      final int? ankiPid = ankiConnectHostIsLoopback(service.host)
          ? AnkiDesktopForeground.grantForegroundToAnki(
              ankiConnectPort: service.port,
            )
          : null;
      await service.guiBrowse(note.noteId);
      await AnkiDesktopForeground.raiseAnkiWindow(ankiPid);
      return true;
    } catch (e, stack) {
      debugPrint('AnkiConnectRepository.openNoteInAnki: $e');
      debugPrint('$stack');
      return false;
    }
  }

  /// BUG-2051：↗「在 Anki 中打开这个词的卡」。判据与画 ✓ 的 [isDuplicate] 同源
  /// （Anki 内建第一字段 checksum，见 [ankiDuplicateSearchQuery]），所以 ✓ 亮着
  /// 时这里在物理上不可能查不到——包括那张笔记类型不同、字段名叫 `Word` 的旧卡。
  ///
  /// 两步、两个查询串，但**只有一条判据**：
  /// 1. 用同源的 `dupe:` 串 `findNotes` → 这个词**全部同名笔记**的 id（跨笔记类型）；
  /// 2. 把它们变成 `nid:a,b,c` 交给 `guiBrowse` 打开。
  ///
  /// 第 2 步不是第二条判据——它按第 1 步的**结果 id** 定位，不重新匹配任何东西。
  /// 反过来说也别把 `guiBrowse` 的返回值当命中数：见 [AnkiConnectService.guiBrowseQuery]。
  ///
  /// 为什么要多这一次往返：查询串里从此不出现卡组名，浏览器地址栏里也不出现词。
  /// Anki 搜索的 `deck:` 是通配匹配（`_`/`*`），而查重侧是精确名——把名字留在串里
  /// 就等于给判据留了第二个漂移入口（见 [ankiDuplicateDeckIds] 的实测）。
  ///
  /// 卡组解析失败（配置过期）不早退：[ankiDuplicateDeckIds] 对空的/已不存在的卡组名
  /// 退化成不限卡组（fail-open），宁可多列几张也好过对着一张确实存在的卡说没有。
  @override
  Future<AnkiOpenWordOutcome> openWordInAnki(
    String expression,
    String reading,
  ) async {
    if (expression.isEmpty) return AnkiOpenWordOutcome.failed;
    try {
      final settings = await loadSettings();
      final deck =
          settings.availableDecks.firstWhereOrNull(
            (d) => d.id == settings.selectedDeckId,
          ) ??
          (settings.selectedDeckName != null
              ? settings.availableDecks.firstWhereOrNull(
                  (d) => d.name == settings.selectedDeckName,
                )
              : null);
      final service = _serviceForSettings(settings);
      final Map<String, int> models = await service.getModelNamesAndIds();
      final Map<String, int> decks = await service.getDeckNamesAndIds();
      final String query = ankiDuplicateSearchQuery(
        value: expression,
        modelIds: models.values,
        deckIds: ankiDuplicateDeckIds(
          deckName: deck?.name ?? '',
          scope: settings.duplicateScope,
          deckNamesAndIds: decks,
        ),
      );
      // 一个笔记类型都没有 = 这台 Anki 还没建过卡，不该发一条空搜索把整库摊开。
      if (query.isEmpty) return AnkiOpenWordOutcome.noMatch;
      final List<int> noteIds = await service.findNotesByQuery(query);
      final String browseQuery = ankiNoteIdBrowseQuery(noteIds);
      if (browseQuery.isEmpty) return AnkiOpenWordOutcome.noMatch;
      final int? ankiPid = ankiConnectHostIsLoopback(service.host)
          ? AnkiDesktopForeground.grantForegroundToAnki(
              ankiConnectPort: service.port,
            )
          : null;
      // 返回值**一概不读**：命中与否已经由上一步的 `findNotes` 定死，这里只是
      // 「打开」。旧版 AnkiConnect 的 `guiBrowse` 只回 null、新版回 card id 列表，
      // 两种机器在这条路径上从此没有行为差异——那条「浏览器明明开着却说没有卡」
      // 的错话，成因被结构性地拿掉了，而不是靠 null/[] 分流去躲开。
      await service.guiBrowseQuery(browseQuery);
      await AnkiDesktopForeground.raiseAnkiWindow(ankiPid);
      return AnkiOpenWordOutcome.opened;
    } catch (e, stack) {
      debugPrint('AnkiConnectRepository.openWordInAnki: $e');
      debugPrint('$stack');
      return AnkiOpenWordOutcome.failed;
    }
  }

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async {
    final service = await _getService();
    final existing = await service.getModelNames();
    if (existing.contains(template.name)) return false;
    await service.createModel(template);
    return true;
  }

  @override
  Future<bool> createDeck(String name) async {
    final service = await _getService();
    final existing = await service.getDeckNames();
    if (existing.contains(name)) return false;
    await service.createDeck(name);
    return true;
  }

  // ── note type 模板读写（Lapis 客制化/备份/自动迁移）────────────────────

  @override
  bool get supportsNoteTypeEditing => true;

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async {
    final service = await _getService();
    // 一次 `multi` 往返（原先是四次）：落卡前的同步片段探测
    // （[rendersSynchronizedClip]）每张卡都走这里。
    final AnkiConnectModelDefinition? model = await service.readModelDefinition(
      modelName,
    );
    if (model == null) return null;
    return AnkiNoteTypeDefinition(
      name: modelName,
      fields: model.fields,
      templates: model.templates,
      css: model.css,
    );
  }

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async {
    final service = await _getService();
    await service.updateModelStyling(modelName, css);
    return true;
  }

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async {
    final service = await _getService();
    await service.updateModelTemplates(modelName, templates);
    return true;
  }

  // ── 卡组新卡按词频重排 ───────────────────────────────────────────────────

  @override
  bool get supportsDeckReposition => true;

  /// 问这台 AnkiConnect 有没有可用的原生 `scheduling.repositionNewCards`。
  /// `api.describe` 带整份 schema（几百 KB），走长任务预算。
  @override
  Future<bool> probeDeckReposition() async {
    final AnkiConnectService service = await _getLongTaskService();
    return service.supportsNativeRepositionNewCards();
  }

  @override
  Future<List<AnkiCardInfo>> listNewCards(String deckName) async {
    // 整牌组规模：`cardsInfo` 每张卡都带渲染好的问答 HTML，实测一批 200 张就有
    // 18 MB；交互用的 10 秒预算在大牌组 / 慢机器上会把重排拦腰截断（BUG-3272）。
    final AnkiConnectService service = await _getLongTaskService();
    final String query = ankiDeckNewCardsQuery(
      await service.getDeckNamesAndIds(),
      deckName,
    );
    if (query.isEmpty) return const <AnkiCardInfo>[];
    final List<int> ids = await service.findCards(query);
    if (ids.isEmpty) return const <AnkiCardInfo>[];
    final List<AnkiCardInfo> cards = await service.cardsInfo(ids);
    // 搜索串已经限定 is:new 且排除暂停 / 搁置，这里再按 type + queue 二次校验：
    // 查询与写回之间用户可能刚学了几张（复习卡的 due 是日期，绝不能当位置写），
    // 或刚暂停 / 搁置了几张（原生接口对它们回 invalidState，圈进计划就是必败）。
    return <AnkiCardInfo>[
      for (final AnkiCardInfo c in cards)
        if (c.isNew && c.queue == 0) c,
    ];
  }

  @override
  Future<AnkiCardDueWriteResult> setNewCardPositions(
    List<AnkiCardDueUpdate> updates,
  ) async {
    if (updates.isEmpty) {
      return const AnkiCardDueWriteResult(
        written: 0,
        failures: <int, String>{},
      );
    }
    final AnkiConnectService service = await _getLongTaskService();
    // 写之前当场再确认一次能力：新版 AnkiConnect（26.10.11.0 起）的旧协议禁止写
    // `due`，没有原生接口就一张都不写——绝不退回 `setSpecificValueOfCard`。
    if (!await service.supportsNativeRepositionNewCards()) {
      throw const AnkiRepositionUnsupportedException();
    }
    final List<AnkiConnectBatchResult> results = await service
        .repositionNewCards(updates);
    final Map<int, String> failures = <int, String>{};
    int written = 0;
    for (int i = 0; i < results.length; i++) {
      final String? failure = results[i].error;
      if (failure != null) {
        failures[updates[i].cardId] = failure;
      } else {
        written++;
      }
    }
    return AnkiCardDueWriteResult(written: written, failures: failures);
  }

  // ── 媒体存储优化（字节级去重）──────────────────────────────────────

  @override
  bool get supportsMediaMaintenance => true;

  /// AnkiConnect 报的媒体目录，**本机确实存在时**才返回，否则 null。
  ///
  /// 同一个仓库类既服务「桌面本机 Anki」也服务「手机连局域网里的桌面 Anki」，
  /// 后者拿到的是那台机器的路径，本机不存在。判据只写这一份：能力探测
  /// （[probeMediaMaintenance]，UI 据此决定显不显示）与真跑（[runMediaDedup]）
  /// 各写一遍必然漂开，而漂开的表现就是「显示了一个点了只说不可用的区块」。
  Future<Directory?> _localMediaDir() async {
    final AnkiConnectService service = await _getService();
    final String mediaPath = await service.getMediaDirPath();
    if (mediaPath.isEmpty) return null;
    final Directory dir = Directory(mediaPath);
    return dir.existsSync() ? dir : null;
  }

  @override
  Future<bool> probeMediaMaintenance() async =>
      (await _localMediaDir()) != null;

  /// 媒体目录里的一个文件（媒体目录是扁平的，文件名即相对路径）。
  File _mediaFile(Directory mediaDir, String name) =>
      File('${mediaDir.path}${Platform.pathSeparator}$name');

  /// 媒体目录里每个文件的字节数（只 stat，不读内容）。
  ///
  /// collection.media 是 **Anki 拥有的活目录**（媒体同步/媒体检查随时增删
  /// 文件），列举与 stat 之间文件可能已消失——消失的文件当它从不存在，绝不
  /// 让一个 FileSystemException 中止整轮（BUG-1262）。
  Future<Map<String, int>> _scanMediaSizes(
    Directory mediaDir, {
    AnkiMediaDedupOnProgress? onProgress,
  }) async {
    final Map<String, int> sizes = <String, int>{};
    await for (final FileSystemEntity entity in mediaDir.list(
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final String name = entity.uri.pathSegments.last;
      if (name.isEmpty) continue;
      try {
        sizes[name] = await entity.length();
      } on FileSystemException {
        continue;
      }
      if (sizes.length % 100 == 0) {
        onProgress?.call(
          AnkiMediaDedupProgress(
            stage: AnkiMediaDedupStage.scanning,
            done: sizes.length,
          ),
        );
      }
    }
    return sizes;
  }

  /// 只对「大小撞车」的候选算**全文件** sha256（大小不同不可能字节相同）。
  /// 判等永远是全文件哈希 + 删除前逐字节复核，绝不用截断哈希或感知哈希。
  ///
  /// 进度在**读文件之前**上报；扫描后被 Anki 删走的文件读不到就跳过（它既
  /// 当不了保留份也轮不到被删），不中止整轮（BUG-1262）。
  Future<Map<String, String>> _hashSizeCollisions(
    Directory mediaDir,
    Map<String, int> sizes, {
    AnkiMediaDedupOnProgress? onProgress,
    bool Function()? shouldCancel,
  }) async {
    final Map<int, List<String>> bySize = <int, List<String>>{};
    sizes.forEach(
      (String n, int s) => bySize.putIfAbsent(s, () => <String>[]).add(n),
    );
    final List<String> candidates = <String>[
      for (final List<String> names in bySize.values)
        if (names.length >= 2) ...names,
    ];
    final Map<String, String> nameToHash = <String, String>{};
    int done = 0;
    for (final String name in candidates) {
      if (shouldCancel?.call() ?? false) break;
      onProgress?.call(
        AnkiMediaDedupProgress(
          stage: AnkiMediaDedupStage.hashing,
          done: done,
          total: candidates.length,
          currentFile: name,
        ),
      );
      try {
        final File file = _mediaFile(mediaDir, name);
        nameToHash[name] = _readsWhole(sizes[name]!)
            ? ffcSha256Bytes(await file.readAsBytes())
            : await ffcSha256File(file.path);
      } on FileSystemException {
        // 消失的文件不进哈希表 → 不进任何组。
      }
      done++;
    }
    return nameToHash;
  }

  /// 读出所有「会引用别的资源」的文本媒体（css/js/html/svg…）正文。
  ///
  /// 这是引用扫描的第四个面（前三个是笔记字段 / 卡模板 / styling）。缺了它，
  /// `_x.css` 里的 `url(_font.woff2)` 谁都查不到，而本模块又恰好优先保留 `_`
  /// 前缀资产，结果就是把仍在用的字体静默删掉。
  ///
  /// 用 `allowMalformed` 解码：正文可能不是合法 UTF-8（半个序列/别的编码），
  /// 解不动的部分变成替换字符，绝不因为一个坏文件抛异常中断整轮。
  Future<Map<String, String>> _readReferencingMedia(
    Directory mediaDir,
    Iterable<String> names,
  ) async {
    final Map<String, String> out = <String, String>{};
    for (final String name in names) {
      if (!isReferencingMediaFile(name)) continue;
      try {
        out[name] = utf8.decode(
          await _mediaFile(mediaDir, name).readAsBytes(),
          allowMalformed: true,
        );
      } on FileSystemException {
        // 扫描后被删走：没有正文就没有引用，跳过（BUG-1262）。
      }
    }
    return out;
  }

  /// 删除前的最后一道闸：把副本与保留份**逐字节**比一遍（比较在 Rust 里做）。
  ///
  /// 哈希已经是全文件 sha256，这一步兜的是「扫描完到删除前文件被改动」的时间
  /// 差，以及任何哈希实现被换弱时的兜底。读不到（含 exists 判断后被删走的
  /// TOCTOU）或有一个字节不同就绝不删，也绝不抛异常中止整轮（BUG-1262）。
  ///
  /// [scannedSize] 只用来选读法（小文件整读、大文件两路 1 MiB 流式，不把两份
  /// 视频整读进内存）；真正的长度以此刻的文件为准，长度不同即不同。
  Future<bool> _mediaBytesIdentical(
    Directory mediaDir,
    String a,
    String b, {
    required int scannedSize,
  }) async {
    final File fa = _mediaFile(mediaDir, a);
    final File fb = _mediaFile(mediaDir, b);
    try {
      if (_readsWhole(scannedSize)) {
        return ffcBytesEqual(await fa.readAsBytes(), await fb.readAsBytes());
      }
      final RandomAccessFile ra = await fa.open();
      try {
        final RandomAccessFile rb = await fb.open();
        try {
          if (await ra.length() != await rb.length()) return false;
          final Uint8List ba = Uint8List(_wholeReadLimit);
          final Uint8List bb = Uint8List(_wholeReadLimit);
          while (true) {
            final int na = await _readFully(ra, ba);
            final int nb = await _readFully(rb, bb);
            if (na != nb) return false;
            if (na == 0) return true;
            if (!ffcBytesEqual(
              Uint8List.sublistView(ba, 0, na),
              Uint8List.sublistView(bb, 0, nb),
            )) {
              return false;
            }
          }
        } finally {
          await rb.close();
        }
      } finally {
        await ra.close();
      }
    } on FileSystemException {
      return false;
    }
  }

  /// 媒体去重的读法分界：不超过它的文件整读一次（异步 IO 次数最少，基准见
  /// benchmark/media_hash_benchmark.dart），更大的按这么大一块流式读。
  static const int _wholeReadLimit = 1 << 20;

  static bool _readsWhole(int size) => size <= _wholeReadLimit;

  /// 读满 [buffer]（或读到文件尾），返回实际读到的字节数；0 = 已到文件尾。
  static Future<int> _readFully(RandomAccessFile file, Uint8List buffer) async {
    int filled = 0;
    while (filled < buffer.length) {
      final int n = await file.readInto(buffer, filled);
      if (n == 0) break;
      filled += n;
    }
    return filled;
  }

  /// styling 被去重改写后，把 Lapis 客制化指纹跟着对齐。
  ///
  /// 根因：`decideLapisStylingAction` 用 `lapisAppliedCssSha` 认「Anki 端这份
  /// CSS 是 Fushi 自己推的产物」。去重改写 styling 后 Anki 端内容变了而指纹
  /// 没变，判定退化成 `foreignEdit` —— Lapis 的启动自动迁移从此**永久停手**，
  /// 用户完全无感知（模板再也不自动更新）。改写的确实是 Fushi 自己的产物，
  /// 指纹理应跟着走。
  ///
  /// 只在改写前的内容确实等于已记录指纹时才对齐：本来就是用户手改（指纹对
  /// 不上）就保持对不上，不伪造一个「这是我推的」。
  Future<void> _realignLapisCssShaAfterRewrite({
    required String modelName,
    required String cssBefore,
    required String cssAfter,
  }) async {
    if (modelName != LapisNoteType.modelName) return;
    final AnkiSettings settings = await loadSettings();
    final String? recorded = settings.lapisAppliedCssSha;
    if (recorded == null || recorded != lapisCssSha256(cssBefore)) return;
    await updateSettings(
      (AnkiSettings s) =>
          s.copyWith(lapisAppliedCssSha: lapisCssSha256(cssAfter)),
    );
  }

  /// 一条笔记里被 [dupe] 影响的字段 → **去重前的原值**（null = 这条笔记清不
  /// 干净，整份副本不许删）。
  ///
  /// 只记原值、不记改写结果：真正写回的新值在 [_rewriteNoteFieldsBatch] 里按
  /// 笔记合并时重算（同一条笔记可能被本批多个副本命中），提前算一份改写结果
  /// 只会变成没人用的死数据。
  ///
  /// **纯函数**：[fields] 由调用方用 [AnkiConnectService.notesInfoMany] 一次批量
  /// 拉齐，不再每条笔记一次往返。[fields] 为 null = 这条笔记读不到（检索命中后
  /// 被删走、或返回形状异常）——同样按「清不干净」处理。
  Map<String, String>? _planNoteFieldRewrite(
    Map<String, String>? fields,
    String dupe,
    String canonical,
  ) {
    if (fields == null) return null;
    final Map<String, String> before = <String, String>{};
    fields.forEach((String key, String value) {
      if (rewriteMediaReferences(value, dupe, canonical) == value) return;
      before[key] = value;
    });
    // 检索命中却一处也改不动：引用形态无法识别（或恰是别的更长文件名的子串，
    // 检索分不出来）——不删这份副本。
    if (before.isEmpty) return null;
    return before;
  }

  /// 干跑用：哪些 note type 的模板/styling 引用了 [dupe]（不改写，只统计）。
  Set<String> _modelsReferencing(
    List<String> modelNames,
    Map<String, List<AnkiCardTemplate>> modelTemplates,
    Map<String, String> modelCss,
    String dupe,
  ) {
    final Set<String> hits = <String>{};
    for (final String m in modelNames) {
      final bool inTemplates = modelTemplates[m]!.any(
        (AnkiCardTemplate tpl) =>
            textReferencesMediaName(tpl.front, dupe) ||
            textReferencesMediaName(tpl.back, dupe),
      );
      if (inTemplates || textReferencesMediaName(modelCss[m]!, dupe)) {
        hits.add(m);
      }
    }
    return hits;
  }

  /// 分批 `notesInfo`，单次请求最多 [kAnkiMediaDedupIndexBatchSize] 条笔记。
  ///
  /// 一个被几千条笔记引用的副本（词典外字图标很常见）不能把几千条十万字级的
  /// 笔记塞进一次响应。
  Future<Map<int, Map<String, String>>> _notesInfoChunked(
    AnkiConnectService service,
    List<int> noteIds,
  ) async {
    final Map<int, Map<String, String>> out = <int, Map<String, String>>{};
    for (
      int start = 0;
      start < noteIds.length;
      start += kAnkiMediaDedupIndexBatchSize
    ) {
      final int end = min(
        start + kAnkiMediaDedupIndexBatchSize,
        noteIds.length,
      );
      out.addAll(await service.notesInfoMany(noteIds.sublist(start, end)));
    }
    return out;
  }

  /// 建「副本文件名 → 字段里出现它的笔记」本地对照表（BUG-2824）。
  ///
  /// 旧实现让 Anki 对每个副本跑一次全库 `findNotes "<文件名>"`：8400 条十万字级
  /// 笔记的库上单次约 4.4 秒，1.8 万个副本要 3.6 万次全库扫描，第一批就撞上
  /// 10 秒超时。这里改成**一次** `findNotes deck:*` + 分批 `notesInfo` 把字段
  /// 读回本地，用 [MediaNameMatcher]（与 Anki 文本检索同口径）一遍匹配完。
  /// 只留下 note id，不留字段正文——全库正文可达数百 MB。
  ///
  /// 返回 null = 用户中途取消。拿不到字段、却仍然存在的笔记会让整轮中止：
  /// 不知道它引用了什么，就不能断言任何副本「没人引用」。
  Future<Map<String, List<int>>?> _buildNoteReferenceIndex(
    AnkiConnectService service,
    MediaNameMatcher matcher, {
    AnkiMediaDedupOnProgress? onProgress,
    required bool Function() shouldCancel,
  }) async {
    final List<int> ids = (await service.findNotesByQuery('deck:*'))..sort();
    final Map<String, List<int>> index = <String, List<int>>{};
    final List<int> unread = <int>[];
    for (
      int start = 0;
      start < ids.length;
      start += kAnkiMediaDedupIndexBatchSize
    ) {
      if (shouldCancel()) return null;
      onProgress?.call(
        AnkiMediaDedupProgress(
          stage: AnkiMediaDedupStage.indexing,
          done: start,
          total: ids.length,
        ),
      );
      final List<int> chunk = ids.sublist(
        start,
        min(start + kAnkiMediaDedupIndexBatchSize, ids.length),
      );
      final Map<int, Map<String, String>> fields = await service.notesInfoMany(
        chunk,
      );
      final List<int> read = <int>[];
      for (final int id in chunk) {
        if (fields.containsKey(id)) {
          read.add(id);
        } else {
          unread.add(id);
        }
      }
      // 整批笔记一次原生调用扫完（逐条调用的 FFI 往返在十万字级字段上不划算）。
      final List<Set<String>> names = matcher.namesInEach(<Iterable<String>>[
        for (final int id in read) fields[id]!.values,
      ]);
      for (int i = 0; i < read.length; i++) {
        for (final String name in names[i]) {
          (index[name] ??= <int>[]).add(read[i]);
        }
      }
    }
    await _requireNotesGone(service, unread);
    onProgress?.call(
      AnkiMediaDedupProgress(
        stage: AnkiMediaDedupStage.indexing,
        done: ids.length,
        total: ids.length,
      ),
    );
    return index;
  }

  /// `notesInfo` 没给字段的笔记必须是**已经被删掉**的（检索后、读取前被删）；
  /// 还在却读不出来就中止整轮。
  Future<void> _requireNotesGone(
    AnkiConnectService service,
    List<int> noteIds,
  ) async {
    if (noteIds.isEmpty) return;
    final List<int> existing = await service.findNotesByQuery(
      'nid:${noteIds.join(',')}',
    );
    if (existing.isEmpty) return;
    throw AnkiConnectException(
      'AnkiConnect returned no fields for ${existing.length} existing note(s) '
      '(e.g. ${existing.first}); media dedup aborted before changing anything '
      'because their media references are unknown',
    );
  }

  /// 删除前复核：本批 [survivors] 里哪些副本**仍**被笔记字段引用。
  ///
  /// 对照表是本轮开头的快照，之后能变的只有本轮期间改过的笔记（含本批刚写的），
  /// 所以只发一条限定在这些笔记上的检索（[mediaDedupRecheckQuery]），命中的
  /// 少量笔记再拉字段本地判定是哪个副本。返回 null = Anki 拒绝了这条检索
  /// （例如文件名里有它不认的语法）——不知道清没清干净，整批都不许删。
  Future<Set<String>?> _stillReferencedDupes(
    AnkiConnectService service,
    List<_DedupPlan> survivors, {
    required DateTime indexedAt,
  }) async {
    if (survivors.isEmpty) return <String>{};
    final List<String> names = <String>[
      for (final _DedupPlan p in survivors) p.candidate.dupe,
    ];
    final List<int> hits;
    try {
      hits = await service.findNotesByQuery(
        mediaDedupRecheckQuery(
          names,
          editedDays: mediaDedupRecheckEditedDays(
            DateTime.now().difference(indexedAt),
          ),
          noteIds: <int>{
            for (final _DedupPlan p in survivors) ...p.notePlan.keys,
          },
        ),
      );
    } on AnkiConnectException {
      return null;
    }
    if (hits.isEmpty) return <String>{};
    final Map<int, Map<String, String>> fields = await _notesInfoChunked(
      service,
      hits.toSet().toList()..sort(),
    );
    // 命中了却读不到字段：分不出是哪个副本，整批按「仍被引用」处理。
    if (hits.any((int id) => !fields.containsKey(id))) return names.toSet();
    final MediaNameMatcher matcher = MediaNameMatcher(names);
    return <String>{
      for (final Set<String> hit in matcher.namesInEach(<Iterable<String>>[
        for (final Map<String, String> f in fields.values) f.values,
      ]))
        ...hit,
    };
  }

  /// 一批副本的**判定**：查引用、拉字段、逐条过安全闸，返回允许进入删除路径
  /// 的那些（顺序与 [chunk] 一致）。一个字节都不写。
  ///
  /// 谁引用了哪个副本来自本地对照表 [references]（[_buildNoteReferenceIndex]），
  /// Anki 只负责把命中笔记的字段读回来改写——一批里没有任何全库文本检索。
  Future<List<_DedupPlan>> _planDedupChunk(
    AnkiConnectService service,
    Directory mediaDir,
    List<_DedupCandidate> chunk, {
    required Map<String, List<int>> references,
    required Map<String, int> sizes,
    required Map<String, String> referencingMedia,
    required void Function() onSkipped,
  }) async {
    // 整批涉及的全部笔记一次拉齐（同一条笔记被多个副本命中也只拉一次）。
    final Set<int> noteIds = <int>{
      for (final _DedupCandidate c in chunk) ...?references[c.dupe],
    };
    final Map<int, Map<String, String>> noteFields = await _notesInfoChunked(
      service,
      noteIds.toList()..sort(),
    );

    final List<_DedupPlan> survivors = <_DedupPlan>[];
    for (final _DedupCandidate c in chunk) {
      final List<int> ids = references[c.dupe] ?? const <int>[];
      final Map<int, Map<String, String>> notePlan =
          <int, Map<String, String>>{};
      bool referencesResolvable = true;
      for (final int id in ids) {
        final Map<String, String>? planned = _planNoteFieldRewrite(
          noteFields[id],
          c.dupe,
          c.canonical,
        );
        if (planned == null) {
          referencesResolvable = false;
          continue;
        }
        notePlan[id] = planned;
      }

      // 媒体文件内部引用（css/js/svg 的 url()/@import/相对引用）。
      final bool referencedByMedia = referencingMedia.entries.any(
        (MapEntry<String, String> e) =>
            e.key != c.dupe && textReferencesMediaName(e.value, c.dupe),
      );
      if (!referencesResolvable || referencedByMedia) {
        onSkipped();
        continue;
      }

      // 字节级复核：与保留份必须逐字节相同才允许进入删除路径。
      if (!await _mediaBytesIdentical(
        mediaDir,
        c.dupe,
        c.canonical,
        scannedSize: sizes[c.dupe] ?? 0,
      )) {
        onSkipped();
        continue;
      }

      survivors.add(
        _DedupPlan(
          candidate: c,
          notePlan: notePlan,
          deletion: MediaDedupDeletion(
            filename: c.dupe,
            canonical: c.canonical,
            bytes: sizes[c.dupe] ?? 0,
          ),
        ),
      );
    }
    return survivors;
  }

  /// 把整批 [survivors] 对笔记字段的改写**按笔记合并**后一次写回，返回真正写
  /// 成功的 note id。
  ///
  /// 必须合并：同一条笔记可能同时引用本批里的多个副本，而 `updateNoteFields`
  /// 是整字段覆盖——各改各的会让后写的把先写的抹掉。合并 = 在同一份字段原值上
  /// 依次套用每个副本的 `dupe → canonical` 替换；不同文件名的边界安全替换互不
  /// 影响、可交换，结果与旧实现逐个串行改写逐字一致。
  Future<Set<int>> _rewriteNoteFieldsBatch(
    AnkiConnectService service,
    List<_DedupPlan> survivors, {
    Future<void> Function(Map<String, dynamic> entry)? onJournal,
  }) async {
    final Map<int, List<_DedupPlan>> byNote = <int, List<_DedupPlan>>{};
    for (final _DedupPlan plan in survivors) {
      for (final int id in plan.notePlan.keys) {
        (byNote[id] ??= <_DedupPlan>[]).add(plan);
      }
    }
    final List<AnkiNoteFieldsUpdate> updates = <AnkiNoteFieldsUpdate>[];
    for (final MapEntry<int, List<_DedupPlan>> e in byNote.entries) {
      final Map<String, String> merged = <String, String>{};
      for (final _DedupPlan plan in e.value) {
        plan.notePlan[e.key]!.forEach((String field, String original) {
          final String base = merged[field] ?? original;
          merged[field] = rewriteMediaReferences(
            base,
            plan.candidate.dupe,
            plan.candidate.canonical,
          );
        });
      }
      if (merged.isEmpty) continue;
      updates.add(AnkiNoteFieldsUpdate(noteId: e.key, fields: merged));
    }

    // journal 带上改写**前**的原值：这是出事后能把字段还原回去的唯一依据，
    // 只记字段名等于没有保险带。一个副本一条（粒度与旧实现一致），且每条的
    // `before` 都是**本轮去重前**的原值，所以任意子集、任意顺序回放都收敛到
    // 去重前的状态。全部 journal 先落盘，再动 Anki。
    for (final _DedupPlan plan in survivors) {
      for (final MapEntry<int, Map<String, String>> e
          in plan.notePlan.entries) {
        await onJournal?.call(<String, dynamic>{
          'type': 'noteFields',
          'noteId': e.key,
          'from': plan.candidate.dupe,
          'to': plan.candidate.canonical,
          'before': e.value,
        });
      }
    }

    if (updates.isEmpty) return <int>{};
    final List<AnkiConnectBatchResult> results = await service
        .updateNoteFieldsMany(updates);
    final Set<int> written = <int>{};
    for (int i = 0; i < updates.length; i++) {
      // 写失败的笔记不算「已改写」。副本到底能不能删由随后的复核检索说了算
      // ——那条检索直接看 Anki 的真实状态，比逐条返回码更权威（也能兜住部分
      // 写入成功的情况）。
      if (i < results.length && results[i].isError) continue;
      written.add(updates[i].noteId);
    }
    return written;
  }

  /// 整批副本对卡模板/styling 的改写：一起算完，每个 note type 最多写一次
  /// （旧实现是「每个副本 × 每个 note type」各写一次）。
  Future<void> _rewriteModelsBatch(
    AnkiConnectService service,
    List<_DedupPlan> plans,
    List<String> modelNames,
    Map<String, List<AnkiCardTemplate>> modelTemplates,
    Map<String, String> modelCss, {
    Future<void> Function(Map<String, dynamic> entry)? onJournal,
    required Set<String> modelsRewritten,
  }) async {
    if (plans.isEmpty) return;
    for (final String m in modelNames) {
      final List<AnkiCardTemplate> tmpls = modelTemplates[m]!;
      final String css = modelCss[m]!;
      // 哪些副本真的在这个 note type 里出现过——journal 要如实记，而且没人引用
      // 的 note type 一个字都不能碰（碰了 Lapis 指纹就漂）。
      final List<_DedupPlan> touching = plans
          .where(
            (_DedupPlan p) =>
                tmpls.any(
                  (AnkiCardTemplate t) =>
                      textReferencesMediaName(t.front, p.candidate.dupe) ||
                      textReferencesMediaName(t.back, p.candidate.dupe),
                ) ||
                textReferencesMediaName(css, p.candidate.dupe),
          )
          .toList();
      if (touching.isEmpty) continue;

      List<AnkiCardTemplate> newTmpls = tmpls;
      String newCss = css;
      for (final _DedupPlan p in touching) {
        newTmpls = <AnkiCardTemplate>[
          for (final AnkiCardTemplate t in newTmpls)
            AnkiCardTemplate(
              name: t.name,
              front: rewriteMediaReferences(
                t.front,
                p.candidate.dupe,
                p.candidate.canonical,
              ),
              back: rewriteMediaReferences(
                t.back,
                p.candidate.dupe,
                p.candidate.canonical,
              ),
            ),
        ];
        newCss = rewriteMediaReferences(
          newCss,
          p.candidate.dupe,
          p.candidate.canonical,
        );
      }
      final bool templatesChanged = !_templatesEqual(tmpls, newTmpls);
      final bool cssChanged = newCss != css;
      if (!templatesChanged && !cssChanged) continue;

      for (final _DedupPlan p in touching) {
        await onJournal?.call(<String, dynamic>{
          'type': 'model',
          'model': m,
          'from': p.candidate.dupe,
          'to': p.candidate.canonical,
        });
      }
      if (templatesChanged) {
        await service.updateModelTemplates(m, newTmpls);
        modelTemplates[m] = newTmpls;
      }
      if (cssChanged) {
        await service.updateModelStyling(m, newCss);
        modelCss[m] = newCss;
        await _realignLapisCssShaAfterRewrite(
          modelName: m,
          cssBefore: css,
          cssAfter: newCss,
        );
      }
      modelsRewritten.add(m);
    }
  }

  static bool _templatesEqual(
    List<AnkiCardTemplate> a,
    List<AnkiCardTemplate> b,
  ) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].front != b[i].front || a[i].back != b[i].back) return false;
    }
    return true;
  }

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({
    bool dryRun = false,
    Future<void> Function(Map<String, dynamic> entry)? onJournal,
    AnkiMediaDedupOnProgress? onProgress,
    bool Function()? shouldCancel,
  }) async {
    final AnkiConnectService service = await _getLongTaskService();
    final Directory? mediaDir = await _localMediaDir();
    // 媒体目录本机不存在（AnkiConnect 在另一台机器上）= 不支持，绝不盲扫。
    // 判据与 [probeMediaMaintenance] 共用 [_localMediaDir]，不在这里再写一遍。
    if (mediaDir == null) return null;

    bool cancelled = false;
    bool checkCancel() =>
        cancelled = cancelled || (shouldCancel?.call() ?? false);
    AnkiMediaDedupReport cancelledBeforeResolving(int groupCount) =>
        AnkiMediaDedupReport(
          dryRun: dryRun,
          groupCount: groupCount,
          deletions: const <MediaDedupDeletion>[],
          notesRewritten: 0,
          modelsRewritten: 0,
          skipped: 0,
          cancelled: true,
        );

    onProgress?.call(
      const AnkiMediaDedupProgress(stage: AnkiMediaDedupStage.scanning),
    );
    final Map<String, int> sizes = await _scanMediaSizes(
      mediaDir,
      onProgress: onProgress,
    );
    final List<MediaDedupGroup> groups = planMediaDedupGroups(
      await _hashSizeCollisions(
        mediaDir,
        sizes,
        onProgress: onProgress,
        shouldCancel: shouldCancel,
      ),
      sizes: sizes,
    );
    if (checkCancel()) return cancelledBeforeResolving(groups.length);
    // 媒体文件**内部**的引用只作为「不许删」的证据：本轮不改写媒体正文，
    // 所以只要还有人从里面引用，这份副本就留着。
    final Map<String, String> referencingMedia = await _readReferencingMedia(
      mediaDir,
      sizes.keys,
    );

    // 模板/styling 快照一次抓全（随改写更新，避免每个副本重复拉取）。
    final List<String> modelNames = await service.getModelNames();
    final Map<String, List<AnkiCardTemplate>> modelTemplates =
        <String, List<AnkiCardTemplate>>{};
    final Map<String, String> modelCss = <String, String>{};
    for (final String m in modelNames) {
      modelTemplates[m] = await service.modelTemplates(m);
      modelCss[m] = await service.modelStyling(m);
    }

    int skippedCount = 0;
    final List<MediaDedupDeletion> deletions = <MediaDedupDeletion>[];
    final Set<int> notesRewritten = <int>{};
    final Set<String> modelsRewritten = <String>{};

    // 副本拍平成一个确定序的列表：批量以它为单位切块。组的边界在这一步之后
    // 没有意义——每个副本自带它的保留份，跨组同批处理完全安全。
    final List<_DedupCandidate> candidates = <_DedupCandidate>[
      for (final MediaDedupGroup group in groups)
        for (final String dupe in group.duplicates)
          _DedupCandidate(dupe: dupe, canonical: group.canonical),
    ];
    final int totalDupes = candidates.length;
    int processedDupes = 0;
    int bytesFreed = 0;

    // 谁引用了哪个副本：整轮只读一遍笔记，在本地建表（BUG-2824）。没有副本
    // 就没有必要读全库。
    final DateTime indexedAt = DateTime.now();
    final Map<String, List<int>>? references = candidates.isEmpty
        ? const <String, List<int>>{}
        : await _buildNoteReferenceIndex(
            service,
            MediaNameMatcher(<String>[
              for (final _DedupCandidate c in candidates) c.dupe,
            ]),
            onProgress: onProgress,
            shouldCancel: checkCancel,
          );
    if (references == null) return cancelledBeforeResolving(groups.length);

    for (
      int start = 0;
      start < candidates.length;
      start += kAnkiMediaDedupBatchSize
    ) {
      // 取消在**批边界**生效：一批要么完整处理、要么完全没动，绝不半截。
      // （旧实现是副本边界；批量化把粒度换成了速度，见
      // [kAnkiMediaDedupBatchSize] 的取舍说明。）
      if (checkCancel()) break;
      final int end = start + kAnkiMediaDedupBatchSize > candidates.length
          ? candidates.length
          : start + kAnkiMediaDedupBatchSize;
      final List<_DedupCandidate> chunk = candidates.sublist(start, end);
      onProgress?.call(
        AnkiMediaDedupProgress(
          stage: AnkiMediaDedupStage.resolving,
          done: processedDupes,
          total: totalDupes,
          currentFile: chunk.first.dupe,
          bytesFreed: bytesFreed,
        ),
      );

      // ── 阶段一：全部判定与计划，一个字节都不写 ──────────────────────
      // 顺序是刻意的：先把所有「不许删」的证据收齐再动手。曾经把模板/styling
      // 改写放在判定之前，跳过删除时已经把 Anki 端改脏了（Lapis 指纹随之漂掉，
      // 自动迁移永久停手）。
      final List<_DedupPlan> survivors = await _planDedupChunk(
        service,
        mediaDir,
        chunk,
        references: references,
        sizes: sizes,
        referencingMedia: referencingMedia,
        onSkipped: () => skippedCount++,
      );

      if (dryRun) {
        for (final _DedupPlan plan in survivors) {
          deletions.add(plan.deletion);
          bytesFreed += plan.deletion.bytes;
          notesRewritten.addAll(plan.notePlan.keys);
          modelsRewritten.addAll(
            _modelsReferencing(
              modelNames,
              modelTemplates,
              modelCss,
              plan.candidate.dupe,
            ),
          );
        }
        processedDupes += chunk.length;
        continue;
      }

      // 判定阶段纯读：在这里取消仍然一个字节都没写过。
      if (checkCancel()) break;

      // ── 阶段二：落地。笔记字段先写，复核通过后才动模板与文件 ──────────
      notesRewritten.addAll(
        await _rewriteNoteFieldsBatch(service, survivors, onJournal: onJournal),
      );

      // 复核：一条检索把整批「字段里还有没有这个文件名」查完。没清干净的副本
      // 到此为止——模板/styling 一个字都没动，Lapis 指纹不会漂。
      final Set<String>? stillReferenced = await _stillReferencedDupes(
        service,
        survivors,
        indexedAt: indexedAt,
      );
      final List<_DedupPlan> clean = <_DedupPlan>[];
      for (final _DedupPlan plan in survivors) {
        // 复核失败 = 不知道清没清干净 → 不删（与 BUG-1262 的保守口径一致）。
        if (stillReferenced == null ||
            stillReferenced.contains(plan.candidate.dupe)) {
          skippedCount++;
          continue;
        }
        clean.add(plan);
      }

      // 模板与 styling：整批一起算，每个 note type 最多写一次（旧实现是
      // 「每个副本 × 每个 note type」各写一次）。模板先写（写坏了不影响指纹），
      // styling 后写并当场对齐 Lapis 指纹。
      await _rewriteModelsBatch(
        service,
        clean,
        modelNames,
        modelTemplates,
        modelCss,
        onJournal: onJournal,
        modelsRewritten: modelsRewritten,
      );

      // 删除：整批一次往返（旧实现是一个副本一次 deleteMediaFile —— 用户看到
      // 的「真就一个一个删」正是这里）。
      for (final _DedupPlan plan in clean) {
        await onJournal?.call(<String, dynamic>{
          'type': 'delete',
          'filename': plan.candidate.dupe,
          'canonical': plan.candidate.canonical,
          'bytes': plan.deletion.bytes,
        });
      }
      final List<AnkiConnectBatchResult> deleteResults = await service
          .deleteMediaFiles(<String>[
            for (final _DedupPlan p in clean) p.candidate.dupe,
          ]);
      for (int i = 0; i < clean.length; i++) {
        // 批内单条失败只影响它自己：引用已经改指保留份，文件没删掉不会产生
        // 悬空引用，按「跳过」如实计数即可。
        if (i < deleteResults.length && deleteResults[i].isError) {
          skippedCount++;
          continue;
        }
        deletions.add(clean[i].deletion);
        bytesFreed += clean[i].deletion.bytes;
      }
      processedDupes += chunk.length;
    }

    onProgress?.call(
      AnkiMediaDedupProgress(
        stage: AnkiMediaDedupStage.resolving,
        done: processedDupes,
        total: totalDupes,
        bytesFreed: bytesFreed,
      ),
    );
    return AnkiMediaDedupReport(
      dryRun: dryRun,
      groupCount: groups.length,
      deletions: deletions,
      notesRewritten: notesRewritten.length,
      modelsRewritten: modelsRewritten.length,
      skipped: skippedCount,
      cancelled: cancelled,
    );
  }

  /// 读出 [filePath] 并按内容定名；[filePath] 为 null = 这张卡没有这一项。
  Future<_MediaFile?> _prepareLocalMedia(
    String? filePath,
    String prefix,
  ) async {
    if (filePath == null) return null;
    final file = File(filePath);
    if (!file.existsSync()) {
      throw FileSystemException('Mining media file is missing', filePath);
    }
    final bytes = await file.readAsBytes();
    // BUG-1227：只算内容哈希定名；本机 Anki 走 path 上传，不再生成巨大 base64。
    final filename = await fushiAnkiMediaFilenameForBytesAsync(
      prefix: prefix,
      bytes: bytes,
      sourceName: filePath,
    );
    return (file: file, filename: filename, bytes: bytes);
  }

  /// 单词音频上传后的结论。上传失败与取不到同一口径：卡照建，原因给用户看。
  AudioFetchOutcome _wordAudioOutcome(
    _WordAudio word,
    Map<String, AsyncError> failures,
    String url,
  ) {
    final _MediaFile? media = word.file;
    if (media == null) return word.outcome;
    final AsyncError? failure = failures[media.filename];
    if (failure == null) return AudioFetchOutcome.stored(media.filename);
    return _failedWordAudio(failure.error, failure.stackTrace, url);
  }

  AudioFetchOutcome _failedWordAudio(
    Object error,
    StackTrace stack,
    String url,
  ) {
    final reason = audioFetchErrorReason(error, url);
    debugPrint('AnkiConnectRepository: word audio: $reason\n$stack');
    return AudioFetchOutcome.failed(reason);
  }

  /// 把单词音频备成本机文件（解码 / 读取 / 下载），不上传。
  ///
  /// TODO-779：没有文件时带回 [AudioFetchOutcome]（failureReason 可见失败 / none
  /// 无音频），让非 200 与异常不再静默落空，而是把原因冒泡到
  /// [MineOutcome.audioWarning] 给用户看。
  Future<_WordAudio> _prepareWordAudio(String url) async {
    const _WordAudio none = (file: null, outcome: AudioFetchOutcome.none());
    try {
      File? audioFile;
      switch (AnkiAudioRef.classify(url)) {
        case AnkiAudioRefKind.empty:
          return none;
        case AnkiAudioRefKind.dataUri:
          // BUG-1050：查词弹窗把本地音频库命中的单词发音编码成 `data:` URI 塞进
          // fields['audio']。解码内联字节写入缓存文件，走与远端下载相同的入库尾部
          // （同一批上传），不再当成不存在的本地文件丢弃。
          final data = AnkiAudioRef.decodeDataUri(url);
          if (data == null) return none;
          final filename = await fushiAnkiMediaFilenameForBytesAsync(
            prefix: 'fushi_audio_',
            bytes: data.bytes,
            sourceName: 'word_audio.${data.extension}',
            fallbackExtension: data.extension,
          );
          audioFile = await writeAnkiMediaStagingFile(
            filename,
            bytes: data.bytes,
          );
        case AnkiAudioRefKind.localFile:
          // file:// URI or a bare absolute path (Unix `/…` or Windows `C:\…`).
          final file = File(AnkiAudioRef.localPath(url));
          if (!file.existsSync()) return none;
          final bytes = await file.readAsBytes();
          final filename = await fushiAnkiMediaFilenameForBytesAsync(
            prefix: 'fushi_audio_',
            bytes: bytes,
            sourceName: file.path,
            fallbackExtension: 'mp3',
          );
          return (
            file: (file: file, filename: filename, bytes: bytes),
            outcome: const AudioFetchOutcome.none(),
          );
        case AnkiAudioRefKind.remoteUrl:
          // BUG-1498：任意公网 URL（Forvo / 词典音频源），必须经应用代理出口，
          // 否则挂着代理的机器上音频静默抓不到、卡片少一半。
          final client = createAnkiRemoteMediaHttpClient();
          try {
            final request = await client.getUrl(Uri.parse(url));
            final response = await request.close();
            // A non-200 returns an HTML/JSON error body; writing it verbatim to
            // .mp3 would embed a broken "audio" file into the card
            // (HBK-AUDIT-019). TODO-779: surface the failure instead of dropping
            // it silently — the card is still created, only the audio is missing.
            if (response.statusCode != 200) {
              final reason = audioFetchHttpFailureReason(
                response.statusCode,
                url,
              );
              debugPrint('AnkiConnectRepository._prepareWordAudio: $reason');
              return (file: null, outcome: AudioFetchOutcome.failed(reason));
            }
            final bytes = await response.fold<List<int>>(
              [],
              (a, b) => a..addAll(b),
            );
            // HBK-AUDIT-062: derive the real extension from the response
            // Content-Type (falling back to the URL path, then mp3) so non-mp3
            // audio is not mislabeled as .mp3 in Anki.
            final ext = _audioExtension(response.headers.contentType, url);
            // BUG-933：远端音频 sha256 卸到后台 isolate。
            final filename = await fushiAnkiMediaFilenameForBytesAsync(
              prefix: 'fushi_audio_',
              bytes: bytes,
              sourceName: url,
              fallbackExtension: ext,
            );
            audioFile = await writeAnkiMediaStagingFile(filename, bytes: bytes);
          } finally {
            client.close();
          }
      }
      // Every switch branch above either returns or assigns audioFile, so it is
      // non-null here; only existence can still fail (missing local file or a
      // download that produced no file).
      if (!audioFile.existsSync()) return none;
      return (
        file: (
          file: audioFile,
          filename: audioFile.uri.pathSegments.last,
          bytes: null,
        ),
        outcome: const AudioFetchOutcome.none(),
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      // TODO-779: a thrown exception (DNS/connection/timeout) is also a visible
      // audio failure — the card is still created, surface the reason.
      return (file: null, outcome: _failedWordAudio(e, stack, url));
    }
  }

  /// HBK-AUDIT-062: resolve a remote audio file extension from the response
  /// Content-Type, falling back to the URL path extension, then `mp3`.
  String _audioExtension(ContentType? contentType, String url) {
    switch (contentType?.mimeType) {
      case 'audio/mpeg':
        return 'mp3';
      case 'audio/aac':
        return 'aac';
      case 'audio/mp4':
      case 'audio/x-m4a':
        return 'm4a';
      case 'audio/wav':
      case 'audio/x-wav':
        return 'wav';
      case 'audio/ogg':
      case 'audio/opus':
        return 'ogg';
      case 'audio/webm':
        return 'webm';
      case 'audio/flac':
      case 'audio/x-flac':
        return 'flac';
    }
    // Fall back to the extension embedded in the URL path, then mp3.
    final path = Uri.tryParse(url)?.path ?? url;
    final lastDot = path.lastIndexOf('.');
    final lastSlash = path.lastIndexOf('/');
    if (lastDot > lastSlash && lastDot < path.length - 1) {
      return path.substring(lastDot + 1).toLowerCase();
    }
    return 'mp3';
  }

  /// BUG-1265：返回 `null` 表示「这条词典媒体嵌不进去」，**不是**整次制卡失败。
  ///
  /// 词典媒体（gaiji 外字、义项内嵌图）是**装饰性**的，写入方
  /// `writeDictionaryMediaCache` 按设计就是尽力而为：FushiDicts 未初始化、
  /// `FushiDicts.mediaFiles` 取不到字节（分卷 MDD 未挂载、词典里本就没这个资源）、写盘失败，
  /// 三种情况都跳过不写盘，契约是「该条退回 alt 文本，不阻断制卡」。共享的
  /// [BaseAnkiRepository.buildDictionaryMediaTags] 也据此收 `Future<String?>`：
  /// null 就不进映射表。AnkiDroid（`_addDictionaryMedia`）与 AnkiMobile
  /// （`_dictionaryMediaUrl`）都按这个契约返回 null 优雅降级。
  ///
  /// 此处曾 `throw FileSystemException`（commit 35e8c96b5「require media before
  /// adding cards」把封面/句子音频的「缺媒体就别建卡」策略**误扫**到装饰性外字上）：
  /// 一个取不到字节的外字就让 `mineEntry` 整个抛穿，用户一张卡都建不出来，而同一
  /// 词条在 AnkiDroid/AnkiMobile 上照常建卡。封面与句子音频仍由 [_prepareLocalMedia]
  /// 抛异常拦住（那两个缺了卡片就没价值），二者是**不同**策略，不要再合并。
  ///
  /// 这里只把文件登记进 [files]，上传由 [_renderMinedFields] 跟其余本机媒体一批发。
  Future<String?> _collectDictionaryMedia(
    DictionaryMedia media,
    List<_MediaFile> files,
  ) async {
    // 命名/目录与主 app 的 writeDictionaryMediaCache 共用同一 helper（防漂移，
    // 否则文件名对不上→读不到→卡片留坏图）。HBK-AUDIT-062 无扩展名兜底已并入。
    final filename = ankiDictionaryMediaCacheFilename(
      media.dictionary,
      media.path,
    );
    final file = File('${ankiDictionaryMediaCacheDirPath()}/$filename');
    if (!file.existsSync()) {
      debugPrint(
        'AnkiConnectRepository._collectDictionaryMedia: cache miss for '
        '${media.dictionary}/${media.path} (${file.path}); '
        'embedding skipped, card still created',
      );
      return null;
    }
    files.add((file: file, filename: filename, bytes: null));
    // 返回**裸文件名**（与 AnkiDroid 经 ankiInlineMediaReference 对称）。义项 HTML
    // 已是 <img src="fushi_dict_N.ext">，buildMinedFields 用 replaceAll 把 src 里的占位符
    // 替换成真实文件名；这里若返回完整 <img>/[sound:] 标签会嵌进 src 成
    // <img src="<img src=...>"> 嵌套坏图（外字不显示）。两端共用 ankiInlineMediaReference
    // 这一裸化单一真相，杜绝再次漂移回完整标签。
    final mime = mimeTypeForPath(filename);
    final wrapped = mime.startsWith('audio/')
        ? '[sound:$filename]'
        : '<img src="$filename">';
    return ankiInlineMediaReference(wrapped);
  }
}
