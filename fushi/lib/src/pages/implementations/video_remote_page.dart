import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart'
    show SentenceContextCounts, SentenceContextSlot, kNoSentenceContext;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/favorites/favorite_lookup_context.dart';
import 'package:fushi/src/media/favorites/favorite_video_origin_failure.dart';
import 'package:fushi/src/media/video/video_remote_control_layout.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/pages/implementations/video_remote/video_remote_cover_image.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_episode_sheet.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_library_sheet.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_subtitle_search_sheet.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_touchpad.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart'
    show fushiMotionDuration;
import 'package:fushi/src/pages/implementations/video_remote/video_remote_control_editor.dart'
    show showVideoRemoteControlEditor;
import 'package:fushi/src/pages/implementations/video_remote/video_remote_models.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_scaffold.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_volume_sheet.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart'
    show shouldShowLookupDismissBarrier;
import 'package:fushi/src/pages/implementations/dictionary_popup_resource_source.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show
        AdvancedMineFields,
        DictionaryPopupWebViewState,
        MinePopupResult,
        QueuedOverwriteReply;
import 'package:fushi/src/sync/sync_backend.dart' show SyncAuthError;
import 'package:fushi/src/sync/remote_cover_image.dart';
import 'package:fushi/src/sync/video_remote_client.dart';
import 'package:fushi/src/sync/fushi_remote_lookup_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/app_ui_scale.dart'
    show FushiAppUiScaleNeutralizer;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart'
    show WordAudioRequest, playResolvedLookupAudio;
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi/src/utils/overlay_entry_lifecycle.dart';
import 'package:fushi_anki/fushi_anki.dart'
    show AnkiNoteHandle, AnkiOpenWordOutcome, MiningRequestOverrides;
import 'package:fushi_core/fushi_core.dart'
    show kStatSourceVideo, mimeTypeForFilePath;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/utils/components/fushi_haptics.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/sync/video_remote_service.dart'
    show
        videoRemoteCapabilityCloseVideo,
        videoRemoteActionUnsupported,
        videoRemoteCapabilityCaret,
        videoRemoteCapabilityEpisodes,
        videoRemoteCapabilityMineFreeze,
        videoRemoteCaretMaxCount,
        videoRemoteCaretMoves,
        videoRemoteCapabilityOpenVideo,
        videoRemoteCapabilitySubtitleSearch,
        videoRemoteCapabilitySubtitleTracks,
        videoRemoteCapabilityVolume;
import 'package:fushi/src/media/video/subtitle/subtitle_span_overlap.dart';
import 'package:fushi/src/media/video/subtitle_transcript_text.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart'
    show lookupHighlightGraphemeCount;
import 'package:http/http.dart' as http;
import 'package:fushi_engine/srs/srs_lookup_events.dart';

/// 手机字幕遥控器：字幕列表 + 收藏 + 在手机上查电脑的词典 / 制卡。
///
/// 查词与视频侧栏是**同一个**弹框（[DictionaryPageMixin] → `DictionaryPopupLayer`
/// → popup.js），嵌套查词 / 原地跳转 / 热槽都由 mixin 承担；本页只换三样东西：
/// 数据源（钉住的那台电脑，[searchPopupDictionary]）、词典资源（那台电脑的样式 /
/// 媒体 / 发音，[popupResourceSource]）、制卡（经遥控协议交给那台电脑的 Anki，
/// [onMineEntry]）。会打到手机本机 Anki / 数据库的入口一律禁用。
class VideoRemotePage extends ConsumerStatefulWidget {
  const VideoRemotePage({
    required this.repository,
    required this.peer,
    required this.hostKey,
    this.httpClient,
    super.key,
  });
  final SyncRepository repository;
  final FushiClientUrl peer;

  /// 这台电脑的身份键（`HostIdentity.key`，列主机时按完整配对列表判出）。
  final String hostKey;
  final http.Client? httpClient;
  @override
  ConsumerState<VideoRemotePage> createState() => VideoRemotePageState();
}

/// 一次遥控制卡在提交那一刻定下的：哪次查词，以及电脑冻结的那份输入的编号（旧版电脑没有）。
typedef _RemoteMiningInputs = ({String? contextId, Future<String?> frozenId});

/// 本页的状态与行为：协议、会话与查词在这里；画面是 `video_remote/` 下的
/// [VideoRemoteScaffold]（纯展示），build 把快照投影成它的不可变数据、把它的
/// 回调接回下面这些命令。跟随当前句 / 页签 / 收藏搜索与多选归脚手架自己管。
///
/// * 字幕：[rows]（主副轨按时间交错）/ [currentRowIndex] / [isPrimaryRow] /
///   [previousRowIndex] / [nextRowIndex]。
/// * 播放：[available] / [playing] / [title] / [playbackState] / [positionMs] /
///   [play] / [pause] / [togglePlay] / [seekTo] / [seekToRow] / [previousRow] /
///   [nextRow]。
/// * 收藏：[favorites] / [isRowFavorited] / [toggleRowFavorite] /
///   [favoritesAllVideos] / [setFavoritesAllVideos] / [removeFavorites] /
///   [openFavorite]。
/// * 查词：[openLookup]（行 + 被点字的 grapheme 下标 + 可选锚点）/ [closeLookup] /
///   [lookupOpen]。
/// * 连接：[errorText] / [reconnect]。
class VideoRemotePageState extends ConsumerState<VideoRemotePage>
    with
        WidgetsBindingObserver,
        DictionaryPageMixin,
        StateResourceScope<VideoRemotePage> {
  late final VideoRemoteClient _client = VideoRemoteClient(
    repository: widget.repository,
    peer: widget.peer,
    hostKey: widget.hostKey,
    httpClient: widget.httpClient,
  );
  late FushiRemoteLookupClient _lookup = _createLookup();
  Map<String, dynamic> _state = <String, dynamic>{};

  /// 字幕行（主副轨按时间交错）。只整体换成新的不可变列表，[_transcript] 按身份记忆。
  List<Map<String, dynamic>> _cues = const <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _favorites = <Map<String, dynamic>>[];

  /// 已收藏的 cue id。与 [_cues] 一样只整体替换（不可变集），[_transcriptLines]
  /// 按身份记忆。
  Set<String> _starred = const <String>{};
  bool _foreground = true, _polling = false, _all = false;
  bool _favoritesLoading = false;
  int _active = -1, _revision = 0, _generation = 0;
  VideoRemoteTab _tab = VideoRemoteTab.transcript;

  /// 触控板模式（整屏手势遥控）是否打开。
  bool _touchpad = false;

  /// [_transcript] 的记忆：同一份 [_cues] 只配对一次（BUG-5935）。
  _RemoteTranscriptIndex? _transcriptIndex;

  /// [_transcriptLines] 的记忆：索引与收藏集都没换时交回同一个列表，字幕列表组件
  /// 据列表身份判断「换了一份字幕」（清行 key、跳回当前句）。
  ({
    _RemoteTranscriptIndex index,
    Set<String> starred,
    List<VideoRemoteTranscriptLine> lines,
  })?
  _transcriptLinesMemo;

  /// 当前弹框栈顶层查词（[openLookup]）查的那个词在行内的位置；对外只经
  /// [lookupHighlight] 派生读（栈全关即 null），嵌套查词不改它。
  VideoRemoteLookupHighlight? _lookupHighlight;

  /// 控制卡进度条的读口（本地按速度推算播放头，见 [_position]）。
  late final _RemoteClock _playbackClock = _RemoteClock(this);
  int _favoriteGeneration = 0;
  String _error = '';
  Timer? _clock;
  Timer? _retry;
  int _retryAttempt = 0;
  Future<void> _disconnecting = Future<void>.value();
  Map<String, dynamic>? _favoriteTarget;
  Completer<Map<String, dynamic>>? _favoriteCueWaiter;
  String? _cueSessionId;
  int? _cueSubtitleVersion;
  String? _cueLoadKey;
  Future<List<Map<String, dynamic>>>? _cueLoad;
  DateTime _anchor = DateTime.now();

  // ── 查词会话 ───────────────────────────────────────────────────────────
  /// 弹框栈。手机端查词弹框与视频侧栏同一套（见类注释）。
  final DictionaryPopupController _popup = DictionaryPopupController(
    lowMemory: false,
    onLookupStackDepthChanged: recordLookupStackDepth,
    lookupSource: SrsLookupSource.video,
  );

  /// 电脑端这次查词的上下文（`lookupBegin` 回的 contextId）：整个弹框栈（含嵌套
  /// 查词）共用一个；栈全部关掉才 `lookupEnd`（电脑只恢复自己造成的暂停）。
  String? _lookupContextId;

  /// 上下文绑定的行与字幕会话：点了别的行或字幕会话变了就不能再复用它。
  String? _lookupCueId, _lookupSessionId;
  int? _lookupSubtitleVersion;

  /// 每次 [openLookup] / 关栈自增：在途的 `lookupBegin` 回来时据此判断自己是否已过期。
  int _lookupSerial = 0;

  /// 弹框来自电脑：样式 / 媒体 / 发音都问那台电脑（见 [popupResourceSource]）。
  late final RemoteDictionaryPopupResources _resources =
      RemoteDictionaryPopupResources(
        fetchStyles: () => _lookup.dictionaryStyles(),
        fetchMedia: (String dictionary, String path) async {
          final RemoteDictionaryMedia? media = await _lookup.dictionaryMedia(
            dictionary: dictionary,
            path: path,
          );
          return media == null
              ? null
              : DictionaryPopupMedia(
                  bytes: media.bytes,
                  contentType: media.contentType,
                );
        },
        fetchWordAudio: _lookup.lookupAudioUrl,
        fetchLemmaTokens: (List<String> texts) => _lookup.lemmaTokens(texts),
      );

  /// 弹框挂在根 Overlay（盖过 AppBar / 底栏，与视频页、首页词典同范式）。
  OverlayEntry? _popupOverlayEntry;
  bool _overlayInert = false;

  /// 只在第一次查词时读：没查过词的页面不该为了字幕列表去初始化 AppModel 依赖。
  late final AppModel _appModel = ref.read(appProvider);

  @override
  AppModel get mixinAppModel => _appModel;

  @override
  ThemeData get mixinTheme => Theme.of(context);

  @override
  String get dictionarySourceType => kStatSourceVideo;

  @override
  DictionaryPopupResourceSource? get popupResourceSource => _resources;

  @override
  void initState() {
    super.initState();
    _popup.lookupSentence = lookupSentenceForEvent;
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    _clock = ownTimer(
      Timer.periodic(const Duration(milliseconds: 250), (_) => _highlight()),
    );
    unawaited(_start());
  }

  /// The dictionary hop is bound to the same host, credential and pin.
  FushiRemoteLookupClient _createLookup() => FushiRemoteLookupClient(
    repo: widget.repository,
    onlyCandidate: widget.peer,
    httpClient: widget.httpClient,
    pinnedClientFactory: _client.pinnedClientFactory,
  );

  /// Only `paused` / `detached` release the remote: `inactive` (iOS control
  /// centre, incoming-call banner, app switcher peek) and `hidden` are
  /// transitional and must not drop the lease or resume the computer. One
  /// background period sends exactly one disconnect; `resumed` reconnects.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (_foreground) return;
        _foreground = true;
        _generation++;
        _lookup = _createLookup();
        _clock?.cancel();
        _clock = Timer.periodic(
          const Duration(milliseconds: 250),
          (_) => _highlight(),
        );
        unawaited(_start());
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (!_foreground) return;
        _foreground = false;
        _generation++;
        _clock?.cancel();
        _retry?.cancel();
        _cancelFavoriteWait();
        final String? lookupContext = _dropLookupSession();
        _lookup.cancelPending();
        _client.cancelPending();
        _disconnecting = _disconnecting.then(
          (_) => _disconnect(lookupContextId: lookupContext),
        );
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        break;
    }
  }

  @override
  void dispose() {
    _foreground = false;
    _overlayInert = true;
    _cancelFavoriteWait();
    // 先摘根 Overlay 浮层：entry 一旦移除就不会再用失效的 State 重建。
    final OverlayEntry? entry = _popupOverlayEntry;
    if (entry != null) {
      removeAndDisposeOwnedOverlayEntry(entry);
      _popupOverlayEntry = null;
    }
    final String? lookupContext = _lookupContextId;
    _lookupContextId = null;
    _lookupSerial++;
    _popup.dispose();
    _lookup.cancelPending();
    _client.cancelPending();
    _generation++;
    _clock?.cancel();
    _retry?.cancel();
    unawaited(_disconnect(lookupContextId: lookupContext));
    _contextCounts.dispose();
    _contextLocked.dispose();
    super.dispose();
  }

  @override
  void deactivate() {
    _overlayInert = true;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _overlayInert = false;
  }

  /// [lookupContextId] 非空时先结束这次查词（电脑恢复本次查词造成的暂停），再释放
  /// 控制权。用一次性 client：页面自己的 client 此刻已 [VideoRemoteClient.cancelPending]。
  Future<void> _disconnect({String? lookupContextId}) async {
    final VideoRemoteClient cleanup = VideoRemoteClient(
      repository: widget.repository,
      peer: widget.peer,
      hostKey: widget.hostKey,
      httpClient: widget.httpClient,
    );
    try {
      if (lookupContextId != null) {
        try {
          await cleanup.call('lookupEnd', <String, dynamic>{
            'contextId': lookupContextId,
            'requestId': cleanup.requestId(),
          });
        } catch (e, stack) {
          // 释放控制权仍要继续：断开后电脑按租约清掉这次查词上下文。
          ErrorLogService.instance.log('VideoRemote.lookupEnd', e, stack);
        }
      }
      await cleanup.disconnect();
    } catch (_) {
      // A disconnected device releases its lookup ownership through the host lease.
    } finally {
      cleanup.cancelPending();
    }
  }

  Future<void> _guard(Future<void> Function() action) async {
    final int generation = _generation;
    try {
      if (mounted) setState(() => _error = '');
      await action();
    } catch (e) {
      if (mounted && _foreground && generation == _generation) {
        final String text = videoRemoteErrorText(e);
        if (text.isNotEmpty) setState(() => _error = text);
      }
    }
  }

  Future<void> _start() async {
    if (_polling || !_foreground || !mounted) return;
    _polling = true;
    final int generation = _generation;
    Object? failure;
    try {
      // A background disconnect must finish before reacquiring this peer's lease.
      await _disconnecting;
      if (!mounted || !_foreground || generation != _generation) return;
      _revision = 0;
      final Map<String, dynamic> initial = await _client.snapshot();
      if (!mounted || !_foreground || generation != _generation) return;
      await _apply(initial);
      _retryAttempt = 0;
      while (mounted && _foreground && generation == _generation) {
        final Map<String, dynamic> response = await _client.events(_revision);
        if (!mounted || !_foreground || generation != _generation) break;
        if (response['reset'] == true) {
          final Map<String, dynamic> reset = await _client.snapshot();
          if (!mounted || !_foreground || generation != _generation) break;
          await _apply(reset);
        } else {
          for (final dynamic event
              in response['events'] as List? ?? <dynamic>[]) {
            if (event['type'] == 'state') {
              if ((event['revision'] as num).toInt() >= _revision) {
                await _apply(<String, dynamic>{
                  ...Map<String, dynamic>.from(event['payload'] as Map),
                  'revision': event['revision'],
                });
              }
            }
          }
        }
        _revision = (response['revision'] as num?)?.toInt() ?? _revision;
      }
    } catch (e, stackTrace) {
      failure = e;
      if (mounted && _foreground && generation == _generation) {
        await _guard(() async => Error.throwWithStackTrace(e, stackTrace));
      }
    } finally {
      _polling = false;
      if (mounted && _foreground && generation != _generation) {
        unawaited(_start());
      }
    }
    if (mounted && _foreground && generation != _generation) {
      return;
    } else if (mounted &&
        _foreground &&
        failure is VideoRemoteError &&
        (failure.statusCode == null ||
            <String>{
              'session_changed',
              'subtitles_changed',
              'controller_lease_lost',
            }.contains(failure.message))) {
      _retry?.cancel();
      _retry = ownTimer(
        Timer(
          Duration(seconds: 2 << (_retryAttempt++).clamp(0, 2)),
          () => unawaited(_start()),
        ),
        slot: #retry,
      );
    }
  }

  Map<String, dynamic> get _session => <String, dynamic>{
    'sessionId': _state['sessionId'],
    'subtitleVersion': _state['subtitleVersion'],
  };
  Future<void> _apply(Map<String, dynamic> value) async {
    final int generation = _generation;
    final int revision = (value['revision'] as num?)?.toInt() ?? _revision;
    if (!mounted || !_foreground || revision < _revision) return;
    final bool changed =
        value['sessionId'] != _cueSessionId ||
        value['subtitleVersion'] != _cueSubtitleVersion;
    final bool favoritesChanged =
        value['favoriteVersion'] != _state['favoriteVersion'];
    setState(() {
      _state = value;
      if (value['error'] != null) {
        _error = videoRemoteErrorText(_snapshotError(value));
      }
      _anchor = DateTime.now();
      _revision = (value['revision'] as num?)?.toInt() ?? _revision;
      if (changed) {
        _cues = const <Map<String, dynamic>>[];
        _starred = const <String>{};
        _active = -1;
      }
    });
    _syncNowPlayingCover();
    if (changed) {
      final Map<String, dynamic> session = Map<String, dynamic>.from(_session);
      final String key =
          '$generation|${session['sessionId']}|${session['subtitleVersion']}';
      if (_cueLoadKey != key) {
        _cueLoadKey = key;
        _cueLoad = _loadCues(session, value, generation);
      }
      late final List<Map<String, dynamic>> cues;
      try {
        cues = await _cueLoad!;
      } finally {
        if (_cueLoadKey == key) {
          _cueLoadKey = null;
          _cueLoad = null;
        }
      }
      if (mounted &&
          _foreground &&
          generation == _generation &&
          _state['sessionId'] == session['sessionId'] &&
          _state['subtitleVersion'] == session['subtitleVersion']) {
        setState(() {
          _cues = List<Map<String, dynamic>>.unmodifiable(cues);
          _cueSessionId = session['sessionId'] as String?;
          _cueSubtitleVersion = (session['subtitleVersion'] as num?)?.toInt();
          _starred = Set<String>.unmodifiable(<String>{
            for (final Map<String, dynamic> c in cues)
              if (c['favorited'] == true) c['id'].toString(),
          });
          _active = -1;
        });
      }
    }
    if (favoritesChanged || changed) await _loadFavorites();
    _highlight();
    _checkFavoriteReady();
  }

  /// 「正在播放」封面对应的电脑视频（快照 `identity` = bookUid）；换视频才重拉。
  String? _coverIdentity;

  /// 「正在播放」封面（背景取色 + 控制卡缩略图）；没有 / 还没拉到为 null。
  ImageProvider? _nowPlayingCover;

  /// 每部视频只拉一次封面：失败（没有封面 / 旧版电脑）也记住，不在每次快照
  /// 刷新时重试。
  void _syncNowPlayingCover() {
    final String identity = _state['identity']?.toString() ?? '';
    if (identity == _coverIdentity) return;
    _coverIdentity = identity;
    if (_nowPlayingCover != null) setState(() => _nowPlayingCover = null);
    if (identity.isEmpty) return;
    unawaited(
      _client
          .fetchRemoteCover(videoRemoteCoverPath(identity))
          .then(
            (Uint8List bytes) {
              if (!mounted || _coverIdentity != identity || bytes.isEmpty) {
                return;
              }
              setState(() => _nowPlayingCover = MemoryImage(bytes));
            },
            onError: (Object _) {
              // 没有封面：保留应用主题与图标占位，不是错误。
            },
          ),
    );
  }

  Future<List<Map<String, dynamic>>> _loadCues(
    Map<String, dynamic> session,
    Map<String, dynamic> value,
    int generation,
  ) async {
    if (value['available'] != true) return <Map<String, dynamic>>[];
    // Chunks are cached per (sessionId, subtitleVersion) inside the client, so
    // a reconnect or an interrupted load only fetches what is still missing.
    final List<Map<String, dynamic>>? cues = await _client.subtitles(
      sessionId: session['sessionId'].toString(),
      subtitleVersion: (session['subtitleVersion'] as num?)?.toInt() ?? 0,
      expectedTotal: (value['cueCount'] as num?)?.toInt() ?? 0,
      active: () => mounted && _foreground && generation == _generation,
    );
    return cues ?? <Map<String, dynamic>>[];
  }

  void _cancelFavoriteWait() {
    final Completer<Map<String, dynamic>>? waiter = _favoriteCueWaiter;
    if (waiter != null && !waiter.isCompleted) {
      waiter.completeError(const VideoRemoteError('lookup_cancelled'));
    }
  }

  /// Dual-subtitle lists interleave both tracks by time; the current line and
  /// previous/next navigation follow the primary track only, so a secondary
  /// line at the same instant never steals the highlight or a skip.
  static bool _isPrimary(Map<String, dynamic> cue) =>
      cue['track'] != 'secondary';

  static int _cueStart(Map<String, dynamic> cue) =>
      (cue['startMs'] as num).toInt() +
      ((cue['delayMs'] as num?)?.toInt() ?? 0);

  static int _cueEnd(Map<String, dynamic> cue) =>
      (cue['endMs'] as num).toInt() + ((cue['delayMs'] as num?)?.toInt() ?? 0);

  double get _position {
    final num base = _state['positionMs'] as num? ?? 0;
    final double speed = (_state['speed'] as num?)?.toDouble() ?? 1;
    return base.toDouble() +
        (_state['playing'] == true
            ? DateTime.now().difference(_anchor).inMilliseconds * speed
            : 0);
  }

  void _highlight() {
    if (!mounted || !_foreground || _cues.isEmpty) return;
    final int index = _transcript.cueAt(_position);
    if (index == _active) return;
    setState(() => _active = index);
  }

  /// The neighbouring primary line in [direction] (-1 / 1) from the current
  /// line, or from the playhead when it sits between lines; -1 when none.
  int _primaryNeighbor(int direction) {
    if (_active >= 0) {
      for (
        int i = _active + direction;
        i >= 0 && i < _cues.length;
        i += direction
      ) {
        if (_isPrimary(_cues[i])) return i;
      }
      return -1;
    }
    final double position = _position;
    int found = -1;
    for (int i = 0; i < _cues.length; i++) {
      final Map<String, dynamic> cue = _cues[i];
      if (!_isPrimary(cue)) continue;
      if (direction > 0 && _cueStart(cue) > position) return i;
      if (direction < 0 && _cueEnd(cue) <= position) found = i;
    }
    return found;
  }

  Future<void> _command(
    String action, {
    String? cueId,
    int? positionMs,
    Map<String, dynamic> extra = const <String, dynamic>{},
  }) => _guard(() async {
    await _client.call('command', <String, dynamic>{
      ..._session,
      'requestId': _client.requestId(),
      'action': action,
      if (cueId != null) 'cueId': cueId,
      if (positionMs != null) 'positionMs': positionMs,
      ...extra,
    });
    await _apply(await _client.snapshot());
  });
  Future<void> _loadFavorites() async {
    final int lifecycle = _generation;
    final int generation = ++_favoriteGeneration;
    if (mounted) setState(() => _favoritesLoading = true);
    try {
      await _fetchFavorites(lifecycle, generation);
    } finally {
      if (mounted && generation == _favoriteGeneration) {
        setState(() => _favoritesLoading = false);
      }
    }
  }

  Future<void> _fetchFavorites(int lifecycle, int generation) async {
    final List<Map<String, dynamic>> items = <Map<String, dynamic>>[];
    int total = 0;
    do {
      final Map<String, dynamic> result = await _client.call(
        'favorites',
        <String, dynamic>{
          // 搜索在收藏组件里本地做（与媒体搜索同一归一化口径）。
          'query': '',
          'currentOnly': !_all,
          'sessionId': _state['sessionId'],
          'offset': items.length,
          'limit': 200,
        },
      );
      if (generation != _favoriteGeneration ||
          !mounted ||
          !_foreground ||
          lifecycle != _generation) {
        return;
      }
      final List<dynamic> page = result['items'] as List? ?? <dynamic>[];
      items.addAll(
        page.map((dynamic e) => Map<String, dynamic>.from(e as Map)),
      );
      total = (result['total'] as num?)?.toInt() ?? items.length;
      if (page.isEmpty) break;
    } while (items.length < total);
    final List<Map<String, dynamic>> current = <Map<String, dynamic>>[];
    if (_all) {
      int count = 0;
      do {
        final Map<String, dynamic> page = await _client
            .call('favorites', <String, dynamic>{
              'query': '',
              'currentOnly': true,
              'sessionId': _state['sessionId'],
              'offset': current.length,
              'limit': 200,
            });
        if (generation != _favoriteGeneration ||
            !mounted ||
            !_foreground ||
            lifecycle != _generation) {
          return;
        }
        final List<dynamic> entries = page['items'] as List? ?? <dynamic>[];
        current.addAll(
          entries.map((dynamic e) => Map<String, dynamic>.from(e as Map)),
        );
        count = (page['total'] as num?)?.toInt() ?? current.length;
        if (entries.isEmpty) break;
      } while (current.length < count);
    } else {
      current.addAll(items);
    }
    if (mounted && generation == _favoriteGeneration) {
      setState(() {
        _favorites = items;
        // 收藏按 (正文, 起点) 认回本视频的行：先建集合再逐行查，不逐行扫整张收藏表。
        final Set<(Object?, Object?)> keys = <(Object?, Object?)>{
          for (final Map<String, dynamic> item in current)
            if (item['bookUid'] == _state['identity'])
              (item['text'], item['startMs']),
        };
        _setStarred(<String>{
          for (final Map<String, dynamic> cue in _cues)
            if (keys.contains((cue['text'], cue['startMs'])))
              cue['id'].toString(),
        });
      });
    }
  }

  /// 换收藏集：内容没变就留着原来的集合，字幕列表因此拿到同一个 `lines`，不白白
  /// 跳回当前句。
  void _setStarred(Set<String> next) {
    if (next.length == _starred.length && _starred.containsAll(next)) return;
    _starred = Set<String>.unmodifiable(next);
  }

  Future<void> _star(Map<String, dynamic> cue) => _guard(() async {
    final String id = cue['id'].toString();
    final bool value = !_starred.contains(id);
    await _client.call('favoriteSet', <String, dynamic>{
      ..._session,
      'cueId': id,
      'favorited': value,
      'requestId': _client.requestId(),
    });
    if (mounted) {
      setState(() {
        _setStarred(
          value
              ? <String>{..._starred, id}
              : (<String>{..._starred}..remove(id)),
        );
      });
    }
    await _loadFavorites();
  });
  // ── 对外接口（`video_remote/` 展示组件只经这里读状态、发命令） ─────────────

  /// 字幕行（主副轨按时间交错）。每行 `{id, text, startMs, endMs, delayMs, track}`。
  List<Map<String, dynamic>> get rows =>
      UnmodifiableListView<Map<String, dynamic>>(_cues);

  /// 当前句（只认主轨）在 [rows] 里的下标；播放头落在两句之间时为 -1。
  int get currentRowIndex => _active;

  /// 副轨行不参与当前句与上一句 / 下一句。
  bool isPrimaryRow(Map<String, dynamic> row) => _isPrimary(row);

  /// 上一句 / 下一句主轨行的下标，没有为 -1。
  int get previousRowIndex => _primaryNeighbor(-1);
  int get nextRowIndex => _primaryNeighbor(1);

  /// 电脑上报的播放快照（`available` / `playing` / `positionMs` / `title` …）。
  Map<String, dynamic> get playbackState =>
      UnmodifiableMapView<String, dynamic>(_state);
  bool get available => _state['available'] == true;
  bool get playing => _state['playing'] == true;
  String? get title => _state['title']?.toString();

  /// 本地按速度推算的当前播放位置（毫秒）。
  double get positionMs => _position;

  Future<void> play() => _command('play');
  Future<void> pause() => _command('pause');
  Future<void> togglePlay() => _command(playing ? 'pause' : 'play');

  /// 跳到 [position]（拖进度条 / ±10 秒）。
  Future<void> seekTo(Duration position) =>
      _command('seek', positionMs: position.inMilliseconds.clamp(0, 1 << 30));

  /// 短 / 长步进：电脑支持 `seekStep` 时让电脑按它自己的步长跳（电脑是步长的唯一
  /// 真相源，手机标签显示电脑上报的秒数）；旧版电脑不认这条命令，回退成以当前位置
  /// 为基准的绝对 `seek`（短 10 秒 / 长 30 秒，见 [videoRemoteSeekStepSeconds]）。
  Future<void> seekStep({required bool forward, required bool long}) {
    final Map<String, dynamic>? command = videoRemoteSeekStepCommand(
      capabilities,
      forward: forward,
      long: long,
    );
    if (command != null) return _command('seekStep', extra: command);
    final int deltaMs = VideoAsbplayerConfig.seekStepMs(
      videoRemoteSeekStepSeconds(_state, capabilities, long: long),
    );
    return seekTo(
      Duration(
        milliseconds: positionMs.round() + (forward ? deltaMs : -deltaMs),
      ),
    );
  }

  /// 电脑支持的可选遥控能力（快照 `capabilities`）；旧版电脑不上报 = 全都不支持，
  /// 对应按钮置灰，不会发出它听不懂的命令。
  Set<String> get capabilities => <String>{
    for (final Object? item in _state['capabilities'] as List? ?? <Object?>[])
      item.toString(),
  };

  /// 电脑能否点播（从它的视频库里选片让它播放）；不需要电脑上已开着视频。
  bool get canPickVideo =>
      capabilities.contains(videoRemoteCapabilityOpenVideo);

  /// 点播：列出电脑的视频库，选中后让电脑关掉正在放的（照常落进度）、打开这一部。
  /// 新视频的会话经事件流推过来，本页照常换到它的字幕。
  Future<void> pickVideo() => _guard(() async {
    if (!canPickVideo || !context.mounted) return;
    // 正在查的词属于要被关掉的视频：先收起弹框、结束电脑上的查词上下文。
    closeLookup();
    final String? picked = await showVideoRemoteLibrarySheet(
      context: context,
      load: (String query, int offset) async => VideoRemoteLibraryPage.fromJson(
        await _client.call('library', <String, dynamic>{
          'query': query,
          'offset': offset,
          'limit': 100,
        }),
      ),
      coverFor: _libraryCover,
    );
    if (picked == null || !mounted) return;
    if (available && picked == _state['identity']) return;
    await _client.call('openVideo', <String, dynamic>{
      'bookUid': picked,
      'requestId': _client.requestId(),
    });
  });

  /// 点播行的封面：只拉电脑声明有封面的条目（`coverVersion`），磁盘缓存按
  /// 版本键控（重新刮削换了封面就重拉）。
  ImageProvider? _libraryCover(VideoRemoteLibraryEntry entry) {
    final int? version = entry.coverVersion;
    if (version == null) return null;
    return ResizeImage(
      RemoteCoverImage(
        videoRemoteCoverPath(entry.bookUid),
        _client,
        cacheKey: '${entry.bookUid}@$version',
      ),
      width: 192,
      allowUpscaling: false,
    );
  }

  /// 电脑当前作品的集数（单视频 / 旧版电脑为 0）。
  int get episodeCount => (_state['episodeCount'] as num?)?.toInt() ?? 0;

  /// 电脑音量 0..100；旧版电脑不上报为 null。
  int? get volume => (_state['volume'] as num?)?.round();

  /// 选集 / 字幕轨弹框的数据（电脑上的集列表与主字幕轨）。
  Future<Map<String, dynamic>> _playbackOptions() =>
      _client.call('playbackOptions', <String, dynamic>{..._session});

  /// 选集：列出电脑上这部作品的各集（带封面、打开即在当前集），点选后电脑与剧集
  /// 列表点选同一入口换集。
  Future<void> pickEpisode() => _guard(() async {
    final Map<String, dynamic> session = _session;
    final Map<String, dynamic> options = await _playbackOptions();
    if (!context.mounted) return;
    final List<VideoRemoteEpisodeEntry> episodes = <VideoRemoteEpisodeEntry>[
      for (final Object? item in options['episodes'] as List? ?? <Object?>[])
        if (item is Map)
          VideoRemoteEpisodeEntry.fromJson(Map<String, dynamic>.from(item)),
    ];
    final int? current = episodes
        .where((VideoRemoteEpisodeEntry e) => e.current)
        .map((VideoRemoteEpisodeEntry e) => e.index)
        .firstOrNull;
    final int? picked = await showVideoRemoteEpisodeSheet(
      context: context,
      episodes: episodes,
      coverFor: (VideoRemoteEpisodeEntry entry) =>
          _episodeCover(session, entry.index),
    );
    if (picked == null || picked == current || !mounted) return;
    await _command('episode', extra: <String, dynamic>{'episodeIndex': picked});
  });

  /// 选集第 [index] 集的封面（电脑 `episodeCover`）。缓存键带电脑身份与这次会话：
  /// 换一台电脑、或同一部作品换了集（新会话、同一下标是另一份列表）都不串图。
  ImageProvider _episodeCover(Map<String, dynamic> session, int index) =>
      VideoRemoteCoverImage(
        cacheKey:
            'video-remote-episode-cover|${_client.coverCacheNamespace}|'
            '${session['sessionId']}|$index',
        load: () async {
          final Map<String, dynamic> result = await _client.call(
            'episodeCover',
            <String, dynamic>{...session, 'episodeIndex': index},
          );
          final Object? data = result['data'];
          return data is String ? base64Decode(data) : null;
        },
      );

  /// 电脑能否从手机关掉正在放的视频。
  bool get canCloseVideo =>
      available && capabilities.contains(videoRemoteCapabilityCloseVideo);

  /// 关闭电脑上正在放的视频（电脑走视频页自己的退出流程，进度照常保存）。
  Future<void> closeVideo() => _guard(() async {
    if (!canCloseVideo || !context.mounted) return;
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.video_remote_close_video,
      message: t.video_remote_close_video_confirm,
      confirmLabel: t.video_remote_close_video,
      icon: FushiIcons.stop,
    );
    if (!confirmed || !mounted) return;
    // 正在查的词属于要被关掉的视频：先收起弹框、结束电脑上的查词上下文。
    closeLookup();
    await _client.call('closeVideo', <String, dynamic>{
      'sessionId': _session['sessionId'],
      'requestId': _client.requestId(),
    });
    if (context.mounted) fushiRemoteActionHaptic(context);
    await _apply(await _client.snapshot());
  });

  /// 切换电脑上的主字幕轨（含「关闭字幕」）。
  Future<void> pickSubtitleTrack() => _guard(() async {
    final Map<String, dynamic> options = await _playbackOptions();
    if (!context.mounted) return;
    final List<Map<String, dynamic>> tracks = <Map<String, dynamic>>[
      for (final Object? item
          in options['subtitleTracks'] as List? ?? <Object?>[])
        if (item is Map) Map<String, dynamic>.from(item),
    ];
    // 「关闭字幕」用空串占位（轨 id 永不为空）；「在线搜索字幕」用一个不可能是
    // 轨 id 的值（轨 id 是十六进制摘要）。
    const String off = '';
    const String searchOnline = '\u0000search';
    String? current = options['subtitleOff'] == true ? off : null;
    for (final Map<String, dynamic> track in tracks) {
      if (track['selected'] == true) current = track['id'].toString();
    }
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: t.video_control_subtitle_track,
      icon: FushiIcons.subtitles,
      selected: current,
      options: <FushiChoiceOption<String>>[
        FushiChoiceOption<String>(value: off, label: t.video_subtitle_off),
        for (final Map<String, dynamic> track in tracks)
          FushiChoiceOption<String>(
            value: track['id'].toString(),
            label: track['label']?.toString() ?? '',
            enabled: track['selectable'] != false,
          ),
        if (canSearchSubtitles)
          FushiChoiceOption<String>(
            value: searchOnline,
            label: t.video_subtitle_search_open,
            icon: FushiIcons.search,
          ),
      ],
    );
    if (picked == searchOnline) {
      await searchSubtitlesOnline();
      return;
    }
    if (picked == null || picked == current || !mounted) return;
    await _command(
      'subtitleTrack',
      extra: <String, dynamic>{'trackId': picked == off ? null : picked},
    );
  });

  /// 电脑能否在线搜字幕（快照 `capabilities`）。
  bool get canSearchSubtitles =>
      available && capabilities.contains(videoRemoteCapabilitySubtitleSearch);

  /// 在线搜字幕：电脑按当前视频检索、手机挑一条、电脑下载并应用为主字幕。新字幕
  /// 经事件流（字幕版本变化）推回本页。
  Future<void> searchSubtitlesOnline() async {
    if (!canSearchSubtitles || !context.mounted) return;
    closeLookup();
    final Map<String, Map<String, dynamic>> downloads =
        <String, Map<String, dynamic>>{};
    final bool applied = await showVideoRemoteSubtitleSearchSheet(
      context: context,
      search: (String? query, int? episode) async =>
          VideoRemoteSubtitleSearchResult.fromJson(
            await _client.call('subtitleSearch', <String, dynamic>{
              ..._session,
              if (query != null) 'query': query,
              if (episode != null) 'episode': episode,
            }),
          ),
      // 不走 [_command]：它把错误收进页面错误条，这里要让弹层就地显示原因。
      // 同一条候选重试时原样重发第一次的请求（同 requestId、同会话）：电脑那边
      // 下载若还在跑（超过手机的请求超时）就并进去，不会再下一份、再应用一次。
      // 电脑明确回了错误（有状态码）就丢掉：那个结果会按 requestId 重放，重试
      // 要发新请求。
      download: (String candidateId) async {
        try {
          await _client.call(
            'command',
            downloads.putIfAbsent(
              candidateId,
              () => <String, dynamic>{
                ..._session,
                'requestId': _client.requestId(),
                'action': 'subtitleDownload',
                'candidateId': candidateId,
              },
            ),
          );
        } on VideoRemoteError catch (error) {
          if (error.statusCode != null) downloads.remove(candidateId);
          rethrow;
        }
        downloads.remove(candidateId);
        await _apply(await _client.snapshot());
      },
      errorText: videoRemoteErrorText,
    );
    if (applied && mounted) {
      if (context.mounted) fushiRemoteActionHaptic(context);
      FushiToast.show(
        msg: t.video_remote_subtitle_search_applied,
        severity: ToastSeverity.success,
      );
    }
  }

  /// 把电脑音量设成 [value]（0..100）。
  Future<void> setVolume(int value) => _command(
    'volume',
    extra: <String, dynamic>{'volume': value.clamp(0, 100)},
  );

  /// 音量弹层：松手即把音量发给电脑。
  Future<void> showVolume() => showVideoRemoteVolumeSheet(
    context: context,
    initial: volume ?? 100,
    onCommit: (int value) => unawaited(setVolume(value)),
  );

  /// 跳到 [row] 句首并播放。
  Future<void> seekToRow(Map<String, dynamic> row) =>
      _command('seekCue', cueId: row['id'].toString());

  Future<void> previousRow() {
    final int index = previousRowIndex;
    return index < 0 ? Future<void>.value() : seekToRow(_cues[index]);
  }

  Future<void> nextRow() {
    final int index = nextRowIndex;
    return index < 0 ? Future<void>.value() : seekToRow(_cues[index]);
  }

  /// 收藏列表（当前视频或全部视频，见 [favoritesAllVideos]），已按 [favoritesQuery] 过滤。
  List<Map<String, dynamic>> get favorites =>
      UnmodifiableListView<Map<String, dynamic>>(_favorites);
  bool isRowFavorited(Map<String, dynamic> row) =>
      _starred.contains(row['id'].toString());
  Future<void> toggleRowFavorite(Map<String, dynamic> row) => _star(row);

  bool get favoritesAllVideos => _all;
  Future<void> setFavoritesAllVideos(bool all) {
    setState(() => _all = all);
    return _guard(_loadFavorites);
  }

  /// 批量取消收藏（每批最多 200 条）。
  Future<void> removeFavorites(Set<String> ids) => _guard(() async {
    final List<String> all = ids.toList();
    for (int offset = 0; offset < all.length; offset += 200) {
      final List<String> batch = all.sublist(
        offset,
        (offset + 200).clamp(0, all.length),
      );
      await _client.call('favoritesRemove', <String, dynamic>{
        'ids': batch,
        'requestId': _client.requestId(),
      });
    }
    await _loadFavorites();
  });

  /// 在电脑上打开收藏（跨视频先确认）；[lookup] 为真时打开后直接查这句。
  Future<void> openFavorite(
    Map<String, dynamic> favorite, {
    bool lookup = false,
  }) => _openFavorite(favorite, lookup: lookup);

  /// 当前要给用户看的错误（已本地化，空串 = 无）。
  String get errorText => _error;

  /// 手动重连（重新取快照与事件流）。
  Future<void> reconnect() => _start();

  // ── 查词 ───────────────────────────────────────────────────────────────

  /// 弹框栈里是否有东西在显示（含搜索期占位）。
  bool get lookupOpen => _popup.hasVisiblePopup || _popup.isSearchingUi;

  /// 正在查的词在行内的高亮（画在字幕行 / 收藏卡上）。从存值按「弹框栈还有可见
  /// 层」派生：逐层关到空、返回键、切后台收栈……任何关闭路径都自然清空，不另存
  /// 布尔镜像（与视频页 `_activeSubtitleLookupHighlight` 同口径）。
  VideoRemoteLookupHighlight? get lookupHighlight =>
      _popup.hasVisiblePopup ? _lookupHighlight : null;

  /// 查词入口：在 [row] 的第 [charOffset] 个 grapheme 处查词（行点击传 0 = 从句首
  /// 最长匹配）。[anchor] 是被点词的全局锚点矩形（字幕组件回传的「被点字位→句末」
  /// 字形盒并集，与视频页字幕侧栏同口径），弹框贴着它的上方 / 下方、不盖住词；
  /// 缺省（键盘查词 / 控制卡「制卡」）贴字幕列表当前句高度。[favoriteId] 非空 =
  /// 从收藏卡发起，高亮画在那张卡上，否则画在字幕行上。
  ///
  /// 会话规则：弹框栈与电脑端的一次查词上下文一一对应。第一次点字 `lookupBegin`
  /// （电脑暂停）；弹框开着时再点同一行沿用上下文；点了别的行发带
  /// `replaceContextId`（旧上下文）的 `lookupBegin`，电脑把旧上下文的暂停直接转交给
  /// 新的、不经「恢复再暂停」（老电脑不认这个字段，照旧先结束旧的再开新的）；整个栈
  /// 关掉（[_popAt] 收口）才 `lookupEnd`。
  Future<void> openLookup(
    Map<String, dynamic> row,
    int charOffset, {
    Rect? anchor,
    String? favoriteId,
  }) => _guard(() async {
    if (!_foreground || !mounted) return;
    final String text = row['text'].toString();
    final ({int start, String term}) lookupSpan = subtitleTranscriptLookupSpan(
      text,
      charOffset,
    );
    final String span = lookupSpan.term;
    // 整行入口（charOffset 0：控制卡「制卡」/ 键盘查词）才回落整行；点在句尾标点 /
    // 空白上（取词层判为「无可查的词」）不查，免得点「！」弹出整行句首的词。
    final String term = span.isNotEmpty
        ? span
        : (charOffset == 0 ? text.trim() : '');
    if (term.isEmpty) return;
    // 换词：旧词的高亮先撤掉，新词查完再按匹配长度画。
    if (_lookupHighlight != null) setState(() => _lookupHighlight = null);
    final int serial = ++_lookupSerial;
    final int generation = _generation;
    final String cueId = row['id'].toString();
    final Rect selection = anchor == null || anchor == Rect.zero
        ? _fallbackAnchor()
        : anchor;
    if (!_lookupBoundTo(cueId)) {
      final String? previous = _lookupContextId;
      _clearLookupContext();
      final Map<String, dynamic> begun;
      if (_frozen case final Future<void> frozen) await frozen;
      try {
        begun = await _client.call('lookupBegin', <String, dynamic>{
          ..._session,
          'cueId': cueId,
          'requestId': _client.requestId(),
          if (previous != null) 'replaceContextId': previous,
        });
      } catch (_) {
        // 没开成新上下文：旧的还挂在电脑上（会话 / 字幕已变、这一行没了），照旧
        // 结束它，电脑只恢复它自己造成的暂停。已被转交过的旧上下文，电脑当未知忽略。
        if (previous != null) unawaited(_guard(() => _sendLookupEnd(previous)));
        rethrow;
      }
      final String contextId = begun['contextId'].toString();
      if (mounted) _contextLocked.value = begun['contextLocked'] == true;
      if (serial != _lookupSerial ||
          !mounted ||
          !_foreground ||
          generation != _generation) {
        // 等电脑回话期间用户已关栈 / 换了行 / 切到后台：这次上下文作废。后台时
        // 断开流程会结束它，这里只处理前台的情形。
        if (mounted && _foreground && generation == _generation) {
          await _sendLookupEnd(contextId);
        }
        return;
      }
      _lookupContextId = contextId;
      _lookupCueId = cueId;
      _lookupSessionId = _state['sessionId']?.toString();
      _lookupSubtitleVersion = (_state['subtitleVersion'] as num?)?.toInt();
    }
    _ensureWarmPopup();
    final int matchedRunes = await pushNestedPopup(
      query: term,
      selectionRect: selection,
      controller: _popup,
      replaceStack: true,
      // 顶层查词原地复用常驻热槽 WebView（BUG-094）；低内存无热槽时清栈重建。
      reuseWarmSlot: true,
      autoRead: true,
    );
    // BUG-2091 同语义：按引擎回报的匹配长度在行内高亮被查词；查无词条（0）不高亮。
    // 查词期间又点了别的词 / 栈已关（serial 变了 / 栈空）就不再画这次的。有词条
    // 的结果要等 WebView 渲染才翻可见：这里先存，[lookupHighlight] 翻可见后才露出。
    if (mounted && serial == _lookupSerial && _popup.entries.isNotEmpty) {
      final int count = lookupHighlightGraphemeCount(term, matchedRunes);
      final VideoRemoteLookupHighlight? next =
          count > 0 && lookupSpan.start >= 0 && span.isNotEmpty
          ? VideoRemoteLookupHighlight(
              surface: favoriteId == null
                  ? VideoRemoteLookupSurface.transcript
                  : VideoRemoteLookupSurface.favorite,
              id: favoriteId ?? row['id'].toString(),
              text: text,
              graphemeStart: lookupSpan.start,
              graphemeCount: count,
            )
          : null;
      if (next != _lookupHighlight) setState(() => _lookupHighlight = next);
    }
    // 搜索期间用户可能已把栈关掉（那时上下文已结束）；这里只补「查完发现栈已空」。
    _endLookupIfClosed();
  });

  /// 关掉整个弹框栈（返回键 / 外部调用）。电脑端上下文随之结束。
  void closeLookup() {
    if (_popup.entries.isEmpty && _lookupContextId == null) return;
    _popAt(0);
  }

  /// 当前上下文是否就是 [cueId] 这一行、且字幕会话没变——是才能复用。
  bool _lookupBoundTo(String cueId) =>
      _lookupContextId != null &&
      _lookupCueId == cueId &&
      _lookupSessionId == _state['sessionId']?.toString() &&
      _lookupSubtitleVersion == (_state['subtitleVersion'] as num?)?.toInt();

  void _clearLookupContext() {
    _lookupContextId = null;
    _lookupCueId = null;
    _lookupSessionId = null;
    _lookupSubtitleVersion = null;
    _lookupKeepPaused = false;
    _contextPreview = null;
    _contextCounts.value = kNoSentenceContext;
  }

  /// 本次查词结束时电脑别续播（[dropLookupPauseMark]：制卡后「关闭弹窗、不续播」）。
  /// 随上下文一起清（[_clearLookupContext]），只作用于眼前这次查词。
  bool _lookupKeepPaused = false;

  /// 遥控页控制的是电脑上的视频播放：停靠与「制卡后行为」都听视频那一行（默认关弹窗
  /// 并续播），不落到查词那一行。
  @override
  ModuleId get lookupHostModule => ModuleId.video;

  /// 手机查词会按住电脑上的视频（`lookupBegin` 让电脑以 remoteLookup 暂停）：制卡后
  /// 「关闭弹窗、不续播」先记下，随后关栈发的 `lookupEnd` 带 `resume: false`，电脑放手
  /// 但不续播。没有开着的上下文时无事可做。
  @override
  void dropLookupPauseMark() {
    if (_lookupContextId != null) _lookupKeepPaused = true;
  }

  Future<void> _sendLookupEnd(String contextId, {bool resume = true}) async {
    if (_frozen case final Future<void> frozen) await frozen;
    await _client.call('lookupEnd', <String, dynamic>{
      'contextId': contextId,
      'requestId': _client.requestId(),
      if (!resume) 'resume': false,
    });
  }

  /// 弹框栈关闭的**唯一**收口：barrier 点外面 / 横滑、X、返回键、[closeLookup]
  /// 都走这里。关的只是嵌套的一层（栈里还有可见层）或还在搜索时不结束上下文。
  void _popAt(int index) {
    if (index >= 0) popNestedPopupAt(index, _popup);
    if (mounted &&
        _lookupHighlight != null &&
        !_popup.hasVisiblePopup &&
        !_popup.isSearchingUi) {
      setState(() => _lookupHighlight = null);
    }
    _endLookupIfClosed();
  }

  void _endLookupIfClosed() {
    if (!mounted || _popup.hasVisiblePopup || _popup.isSearchingUi) return;
    final String? contextId = _lookupContextId;
    if (contextId == null) return;
    final bool resume = !_lookupKeepPaused;
    _lookupSerial++;
    _clearLookupContext();
    unawaited(_guard(() => _sendLookupEnd(contextId, resume: resume)));
  }

  /// 后台：收起弹框栈并交出要结束的上下文（由断开流程用一次性 client 发
  /// `lookupEnd`，见 [_disconnect]）。
  String? _dropLookupSession() {
    final String? contextId = _lookupContextId;
    _lookupSerial++;
    _clearLookupContext();
    if (mounted && (_popup.entries.isNotEmpty || _lookupHighlight != null)) {
      setState(() {
        if (_popup.entries.isNotEmpty) _popup.dismissAt(0);
        _lookupHighlight = null;
      });
    }
    return contextId;
  }

  /// 常驻热槽（BUG-094）：第一次查词时才 seed——那时 AppModel 一定已初始化。
  void _ensureWarmPopup() {
    _popup.lowMemory = mixinAppModel.prefsRepo.lowMemoryMode;
    _popup.seedWarmSlot();
  }

  /// 没有按下点（键盘查词）时：贴在字幕列表当前句所在的高度（横屏在右栏）。
  Rect _fallbackAnchor() {
    final Size screen = MediaQuery.sizeOf(context);
    final double x = screen.width > screen.height
        ? screen.width * 0.68
        : screen.width / 2;
    return Rect.fromCenter(
      center: Offset(x, screen.height * 0.42),
      width: 24,
      height: 24,
    );
  }

  void _reportLookupError(Object error) {
    if (!mounted || !_foreground) return;
    final String text = videoRemoteErrorText(error);
    if (text.isNotEmpty) setState(() => _error = text);
  }

  // ── DictionaryPageMixin 注入点：数据源 / 发音 / 制卡都去钉住的那台电脑 ─────

  @override
  Future<DictionarySearchResult> searchPopupDictionary({
    required String term,
    required int maximumTerms,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
  }) async {
    final DictionarySearchResult? found;
    try {
      found = await _lookup.searchDictionary(
        term: term,
        wildcards: true,
        maximumTerms: maximumTerms,
        // 字幕原文自带的振假名（以 term 为坐标系）一并交给电脑，电脑按读音排同长度候选。
        rubySpans: rubySpans,
        // 不带 `language`：被查的字幕在电脑上播放，查词语言归电脑（电脑视频页按字幕
        // 语言登记查词来源语言）。遥控端本机的查词语言与这次查词无关。
        // 词典选择则归遥控端：用户在词典管理里对这台电脑关掉 / 排过的词典照样生效
        // （拍板台 pr3602）。老 host 忽略该字段。
        dictionaryConfigFor: ref
            .read(dictionaryLookupProvider)
            .remoteLookupDictionaryConfigFor,
      );
    } catch (e) {
      // 电脑不可达 / 配对被拒：横幅报原因，弹框按「没查到」收尾（不留半截搜索态）。
      _reportLookupError(e);
      return DictionarySearchResult(searchTerm: term);
    }
    final DictionarySearchResult result =
        found ?? DictionarySearchResult(searchTerm: term);
    try {
      // 渲染前备好那台电脑的词典样式；缺了只是难看，不挡结果。
      await _resources.prefetchStyles(result);
    } catch (e, stack) {
      ErrorLogService.instance.log('VideoRemote.dictionaryStyles', e, stack);
    }
    return result;
  }

  @override
  Future<bool> playPopupWordAudio(
    WordAudioRequest request,
    DictionaryPopupWebViewState? Function()? popupState,
  ) async {
    // 发音问那台设备要：整个词条上下文上送（BUG-5946），远端解析 / TTS 兜底由它按
    // 自己的词典与配置做。
    final String? ref;
    try {
      ref = await _resources.wordAudioRef(request);
    } catch (e, stack) {
      ErrorLogService.instance.log('VideoRemote.wordAudio', e, stack);
      return false;
    }
    return playResolvedLookupAudio(
      ref,
      label: request.expression,
      playInWebView: popupState == null
          ? null
          : DictionaryPopupWebViewState.lazyWordAudioPlayer(popupState),
    );
  }

  // ── 「高级制卡」：草稿只在电脑端（本次查词上下文里），手机只发命令 ──────────────
  //
  // 与视频页同一个「高级制卡」对话框（mixin 的 `_openAdvancedMiningDialog`）：
  // 草稿模型、上下 N 句的取法、预览 map、合成文本 / 区间全在电脑端，手机经
  // `lookupContext` 驱动它；制卡时电脑按这份草稿出卡（见 [onMineEntry]）。试听也在
  // 电脑的播放器上放——手机没有视频音频。

  /// 电脑最近一次回的上下文预览：命令失败时给对话框兜底，不让它卡在加载态。
  Map<String, Object?>? _contextPreview;

  /// 草稿在电脑上：这里是它最近一次回报的前文 / 后文句数，随查词上下文一起归零。
  final ValueNotifier<SentenceContextCounts> _contextCounts =
      ValueNotifier<SentenceContextCounts>(kNoSentenceContext);

  @override
  ValueListenable<SentenceContextCounts> get sentenceContextCounts =>
      _contextCounts;

  /// 电脑上那份上下文有没有锁住：开查词时与每次预览都由电脑报（旧版电脑不报 = 没锁）。
  final ValueNotifier<bool> _contextLocked = ValueNotifier<bool>(false);

  @override
  ValueListenable<bool> get sentenceContextLocked => _contextLocked;

  void _adoptContextPreview(String contextId, Map<String, Object?> preview) {
    // 等电脑回话期间换了词：那是上一次查词的草稿。
    if (!mounted || contextId != _lookupContextId) return;
    _contextPreview = preview;
    _contextLocked.value = preview['locked'] == true;
    int count(String key) => (preview[key] as List<Object?>?)?.length ?? 0;
    _contextCounts.value = (prev: count('prev'), next: count('next'));
  }

  /// 发一条 `lookupContext` 命令，回电脑的最新预览；失败（查词已结束 / 字幕变了 /
  /// 电脑不可达）回 null，并按 [report] 用 toast 报原因（弹框此时停靠屏外，横幅
  /// 被对话框盖住）。
  Future<Map<String, Object?>?> _lookupContext(
    String action, {
    Map<String, dynamic> args = const <String, dynamic>{},
    bool report = true,
  }) async {
    final String? contextId = _lookupContextId;
    try {
      if (contextId == null) throw const VideoRemoteError('lookup_expired');
      if (_frozen case final Future<void> frozen) await frozen;
      final Map<String, dynamic> result = await _client
          .call('lookupContext', <String, dynamic>{
            ...args,
            'contextId': contextId,
            'requestId': _client.requestId(),
            'action': action,
          });
      final Map<String, Object?> preview = Map<String, Object?>.of(result);
      _adoptContextPreview(contextId, preview);
      return preview;
    } catch (e) {
      final String text = report ? videoRemoteErrorText(e) : '';
      if (text.isNotEmpty) {
        FushiToast.show(msg: text, severity: ToastSeverity.warning);
      }
      return null;
    }
  }

  /// 被查那一行字幕的原文；没有开着的查词上下文或那一行已不在列表里时为空串。
  String get _lookupCueText {
    final String? cueId = _lookupCueId;
    if (cueId == null) return '';
    for (final Map<String, dynamic> row in _cues) {
      if (row['id']?.toString() == cueId) return row['text']?.toString() ?? '';
    }
    return '';
  }

  /// 从收藏句里点出来的查词，那一行可能不在当前字幕列表里：退回高亮所在的那行原文。
  @override
  String? get popupBaseSentence =>
      _lookupCueText.isNotEmpty ? _lookupCueText : _lookupHighlight?.text;

  /// 电脑答不上来时的预览：上一份电脑预览，或只有被查那一行。
  Map<String, Object?> _contextFallback() {
    final Map<String, Object?>? last = _contextPreview;
    if (last != null) return last;
    return <String, Object?>{
      'prev': const <String>[],
      'current': _lookupCueText,
      'next': const <String>[],
      'total': 0,
    };
  }

  @override
  Future<Map<String, Object?>> Function()?
  get onSentenceContextPreviewToDraft => () async {
    _contextPreview = null;
    return await _lookupContext('preview') ?? _contextFallback();
  };

  @override
  Future<int> Function(int prevCount, int nextCount)?
  get onSetSentenceContextToDraft => (int prevCount, int nextCount) async {
    final Map<String, Object?> preview =
        await _lookupContext(
          'set',
          args: <String, dynamic>{'prev': prevCount, 'next': nextCount},
        ) ??
        _contextFallback();
    return (preview['total'] as num?)?.toInt() ?? 0;
  };

  @override
  Future<int> Function()? get onClearSentenceDraftToDraft => () async {
    await _lookupContext('clear');
    return 0;
  };

  @override
  Future<void> Function(SentenceContextSlot slot, int index, String text)?
  get onEditSentenceContextText =>
      (SentenceContextSlot slot, int index, String text) async {
        await _lookupContext(
          'edit',
          args: <String, dynamic>{
            'slot': slot.name,
            'index': index,
            'text': text,
          },
        );
      };

  @override
  Future<void> Function(SentenceContextSlot slot, int index, bool removed)?
  get onRemoveSentenceContext =>
      (SentenceContextSlot slot, int index, bool removed) async {
        await _lookupContext(
          'remove',
          args: <String, dynamic>{
            'slot': slot.name,
            'index': index,
            'removed': removed,
          },
        );
      };

  @override
  Future<bool> Function()? get onPreviewSentenceAudioToDraft =>
      () async => (await _lookupContext('previewAudio'))?['played'] == true;

  @override
  Future<void> Function()? get onStopSentenceAudioPreviewToDraft => () async {
    await _lookupContext('stopAudio', report: false);
  };

  /// 卡组由电脑那台的 Anki 设置决定，手机本地的卡组列表对它没有意义——不给卡组分区。
  @override
  bool get advancedMiningDeckChoiceAvailable => false;

  /// 「高级制卡」（手机遥控）：只有句子分区，仍经 `lookupContext` 驱动电脑上的草稿。
  /// 句子音频与画面都在电脑上抽、按电脑的设置出卡，手机这边不提供音频 / 图片分区。
  /// 对话框关闭时停掉电脑上可能还在放的试听。
  @override
  Future<AdvancedMiningSections> buildAdvancedMiningSections({
    required String matched,
  }) async => AdvancedMiningSections(
    sentence: AdvancedMiningSentenceSection(
      fetchPreview: onSentenceContextPreviewToDraft!,
      setContext: onSetSentenceContextToDraft!,
      editSentence: onEditSentenceContextText,
      removeSentence: onRemoveSentenceContext,
      setLocked: (bool locked) async {
        await _lookupContext('lock', args: <String, dynamic>{'locked': locked});
      },
    ),
    onClosed: onStopSentenceAudioPreviewToDraft,
  );

  /// 制卡交给电脑：用电脑本地的 Anki 配置，素材从电脑正在播的视频按本次查词绑定的
  /// 字幕句抽取。网络失败（没拿到任何响应）时才按 requestId 回查任务——电脑明确
  /// 拒绝（lookup_expired / mining_busy …）就是结局，不能被 task_missing 盖掉。
  @override
  Future<MinePopupResult> onMineEntry(Map<String, String> fields) async {
    final _RemoteMiningInputs inputs =
        AdvancedMineFields.inputsOf<_RemoteMiningInputs>(fields) ??
        _captureMiningInputs();
    final String? contextId = inputs.contextId;
    final int generation = _generation;
    if (contextId == null) {
      return _mineFailure(const VideoRemoteError('lookup_expired'));
    }
    FushiToast.showMine(
      msg: t.card_mining_pending,
      status: MineToastStatus.pending,
      term: fields['expression'],
      reading: fields['reading'],
    );
    try {
      final Map<String, dynamic> task = await _runRemoteMine(
        contextId,
        await inputs.frozenId,
        await _portableMineFields(fields),
        generation,
      );
      final MinePopupResult result = _mineResult(task);
      // 卡落地后电脑清空了这次查词的草稿。
      if (task['status'] == 'succeeded' && contextId == _lookupContextId) {
        _contextPreview = null;
        // 锁定的上下文制完卡还在。
        if (!_contextLocked.value) _contextCounts.value = kNoSentenceContext;
      }
      return result;
    } catch (e) {
      return _mineFailure(e);
    }
  }

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(
        isCurrent,
        capture: (_) => _captureMiningInputs(),
      );

  /// 上下文草稿在电脑上：提交那一刻就让电脑把这张卡的句子与区间定下来，字段随后再送。
  /// 之后的换词 / 改上下文 / 结束查词都排在它后面发（[_frozen]）。旧版电脑没有这个动作，
  /// 仍只认提交时的那次查词：已经换了词就报「查词已结束」，不会写成后来的句子。
  _RemoteMiningInputs _captureMiningInputs() {
    final String? contextId = _lookupContextId;
    if (contextId == null ||
        !capabilities.contains(videoRemoteCapabilityMineFreeze)) {
      return (contextId: contextId, frozenId: Future<String?>.value());
    }
    final Future<String?> frozenId = _client
        .call('lookupContext', <String, dynamic>{
          'contextId': contextId,
          'requestId': _client.requestId(),
          'action': 'freeze',
        })
        .then((Map<String, dynamic> reply) => reply['frozenId'] as String?);
    // 失败由制卡那边报（它 await 的是 frozenId）；这里只管先后。
    late final Future<void> settled;
    void done() {
      if (identical(_frozen, settled)) _frozen = null;
    }

    settled = frozenId.then<void>((_) => done(), onError: (Object _) => done());
    _frozen = settled;
    return (contextId: contextId, frozenId: frozenId);
  }

  /// 在途的冻结请求；没有就是 null。
  Future<void>? _frozen;

  Future<Map<String, dynamic>> _runRemoteMine(
    String contextId,
    String? frozenId,
    Map<String, String> fields,
    int generation,
  ) async {
    final String requestId = _client.requestId();
    final String sentence = fields['sentence'] ?? '';
    Map<String, dynamic> task;
    try {
      task = await _client.call('mine', <String, dynamic>{
        'contextId': contextId,
        'frozenId': ?frozenId,
        'requestId': requestId,
        'fields': <String, dynamic>{
          'rawFields': fields,
          // 空句子不发：电脑端用本次查词绑定的字幕句。
          if (sentence.isNotEmpty) 'sentence': sentence,
        },
      });
    } on VideoRemoteError catch (e) {
      if (e.statusCode != null) rethrow;
      task = await _client.call('mineStatus', <String, dynamic>{
        'requestId': requestId,
      });
    }
    while (task['status'] == 'queued' || task['status'] == 'running') {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (!mounted || !_foreground || generation != _generation) {
        throw const VideoRemoteError('lookup_cancelled');
      }
      task = await _client.call('mineStatus', <String, dynamic>{
        'taskId': task['taskId'],
      });
    }
    return task;
  }

  MinePopupResult _mineResult(Map<String, dynamic> task) {
    if (task['status'] == 'succeeded') {
      FushiToast.showMine(
        msg: t.video_remote_mined,
        status: MineToastStatus.added,
      );
      // 卡已在电脑的 Anki 里，但手机查不了那边的重（查重入口已禁用）：按「已收下」
      // 画 ✓，不让弹窗回查本机 Anki 再把按钮翻回「+」。
      return const MinePopupResult.queued();
    }
    final Object? result = task['result'];
    if (result is Map && result['duplicate'] == true) {
      FushiToast.showMine(
        msg: t.card_duplicate,
        status: MineToastStatus.duplicate,
      );
      return const MinePopupResult.told(duplicate: true);
    }
    return _mineFailure(
      VideoRemoteError((task['error'] ?? 'mining_failed').toString()),
    );
  }

  MinePopupResult _mineFailure(Object error) {
    final String text = videoRemoteErrorText(error);
    // 没有文案的只有用户自己取消的那次查词。
    if (text.isEmpty) return const MinePopupResult.cancelled();
    FushiToast.showMine(msg: text, status: MineToastStatus.failed);
    return const MinePopupResult.told();
  }

  /// 弹窗给的单词音频引用若是手机本地文件（钉扎 HTTPS 下电脑发音被物化到本机缓存），
  /// 电脑打不开它：内联成 `data:` URI 带过去；超过上限或已不存在就不带音频。
  Future<Map<String, String>> _portableMineFields(
    Map<String, String> fields,
  ) async {
    final String audio = fields['audio'] ?? '';
    if (audio.isEmpty ||
        audio.startsWith('data:') ||
        audio.startsWith('http://') ||
        audio.startsWith('https://')) {
      return fields;
    }
    final String path = audio.startsWith('file://')
        ? Uri.parse(audio).toFilePath()
        : audio;
    final File file = File(path);
    if (!await file.exists() ||
        await file.length() > _kMaxInlineWordAudioBytes) {
      return <String, String>{...fields, 'audio': ''};
    }
    final String mime = mimeTypeForFilePath(path, fallback: 'audio/mpeg');
    return <String, String>{
      ...fields,
      'audio': 'data:$mime;base64,${base64Encode(await file.readAsBytes())}',
    };
  }

  static const int _kMaxInlineWordAudioBytes = 4 * 1024 * 1024;

  // 以下入口默认打到**手机本机**的 Anki / 收藏库，而卡与收藏都在电脑上：一律禁用，
  // 弹框随之退回「+ / ✓」两态。词收藏没有遥控协议（遥控只有按字幕句收藏）。

  @override
  Future<bool> checkDuplicate(
    String expression,
    String reading, [
    MiningRequestOverrides? overrides,
  ]) async => false;

  @override
  Future<AnkiNoteHandle?> findOverwriteTargetNote(
    String expression,
    String reading,
  ) async => null;

  @override
  Future<MinePopupResult> onUpdateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) async => MinePopupResult.error();

  @override
  Future<MinePopupResult> onMinedCardAction(
    Map<String, String> fields, {
    bool openChooser = false,
  }) async => MinePopupResult.error();

  /// BUG-3492：卡在电脑那边制，手机既查不了那边的重、也不做远程覆盖（所有者
  /// 2026-10-17 拍板）——只如实说一声。
  @override
  Future<QueuedOverwriteReply> onQueueOverwrite(
    Map<String, String> fields,
  ) async => QueuedOverwriteReply(message: t.video_remote_overwrite_pending);

  @override
  Future<AnkiOpenWordOutcome> onOpenInAnki(
    String expression,
    String reading,
  ) async => AnkiOpenWordOutcome.failed;

  @override
  Future<bool> onFavoriteEntry(
    Map<String, String> fields, {
    FavoriteLookupContext? lookupContext,
  }) async => false;

  @override
  Future<bool> onFavoriteCheck(String expression, String reading) async =>
      false;

  // ── 根 Overlay 浮层 ────────────────────────────────────────────────────

  void _syncPopupOverlay() {
    if (!mounted) return;
    if (_popup.entries.isEmpty) {
      final OverlayEntry? entry = _popupOverlayEntry;
      if (entry != null) {
        removeAndDisposeOwnedOverlayEntry(entry);
        _popupOverlayEntry = null;
      }
      return;
    }
    final OverlayEntry? existing = _popupOverlayEntry;
    if (existing != null) {
      if (existing.mounted) existing.markNeedsBuild();
      return;
    }
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final OverlayEntry entry = OverlayEntry(builder: _buildPopupOverlay);
    _popupOverlayEntry = entry;
    overlay.insert(entry);
  }

  /// 浮层子树：dismiss barrier + 搜索期占位 + 各层弹框 + 停驻层。每个子项都接了
  /// 对话框隐藏计数（守卫 `lookup_overlay_dialog_gate_guard_test.dart`）。
  Widget _buildPopupOverlay(BuildContext overlayContext) {
    if (!mounted || _overlayInert) return const SizedBox.shrink();
    return LookupOverlayNavigator(
      child: FushiAppUiScaleNeutralizer(
        child: Theme(
          data:
              mixinAppModel.overrideDictionaryTheme ?? Theme.of(overlayContext),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (!mounted || _overlayInert) return const SizedBox.shrink();
              final Size screen = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              return Stack(
                // 隐藏热槽停在屏幕右外侧预热（BUG-135），不能裁。
                clipBehavior: Clip.none,
                children: <Widget>[
                  if (shouldShowLookupDismissBarrier(
                    hasVisiblePopup: _popup.hasVisiblePopup,
                    isSearching: _popup.isSearchingUi,
                    hiddenByDialog: lookupPopupHiddenByDialog,
                  ))
                    Positioned.fill(
                      child: LookupDismissBarrier(
                        onTapDismiss: (_) => _popAt(0),
                        onSwipeDismiss: () => _popAt(_popup.lastVisibleIndex),
                        swipeEnabled:
                            ReaderFushiSource.instance.enableSwipeToClose,
                        touchSwipeEnabled:
                            ReaderFushiSource.instance.enableTouchSwipeToClose,
                        sensitivity:
                            ReaderFushiSource.instance.dismissSwipeSensitivity,
                        shortcutSurface: dictionaryPopupInputSurface,
                        onNonPrimaryButtonDown:
                            onDismissBarrierNonPrimaryButton,
                      ),
                    ),
                  if (_popup.isSearchingUi && _popup.pendingRect != null)
                    buildPopupLoadingPlaceholder(
                      rect: _popup.pendingRect!,
                      screen: screen,
                      controller: _popup,
                    ),
                  for (int i = 0; i < _popup.entries.length; i++)
                    _buildNestedPopupLayer(i, screen),
                  ...buildParkedRealmLayers(screen: screen, controller: _popup),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildNestedPopupLayer(int index, Size screen) =>
      buildNestedPopupLayer(
        index: index,
        screen: screen,
        controller: _popup,
        // 嵌套查词共用同一个电脑端上下文：只压子层，不再 lookupBegin。
        onPush:
            (
              String text,
              Rect rect,
              List<FushiRubySpan> rubySpans,
              String contextSentence,
            ) => pushNestedPopup(
              query: text,
              selectionRect: rect,
              controller: _popup,
              rubySpans: rubySpans,
              contextSentence: contextSentence,
            ),
        onPop: _popAt,
        autoReadOnNavigate: true,
      );

  bool _isFavoriteSession(Map<String, dynamic> favorite) =>
      _state['available'] == true &&
      favorite['bookUid'] == _state['identity'] &&
      (favorite['sectionIndex'] ?? 0) == (_state['sectionIndex'] ?? 0) &&
      _cueSessionId == _state['sessionId'] &&
      _cueSubtitleVersion == _state['subtitleVersion'];

  Map<String, dynamic>? _favoriteCue(Map<String, dynamic> favorite) {
    if (!_isFavoriteSession(favorite)) return null;
    final List<Map<String, dynamic>> matches = _cues
        .where(
          (Map<String, dynamic> cue) =>
              cue['text'] == favorite['text'] &&
              cue['startMs'] == favorite['startMs'],
        )
        .toList();
    if (matches.length > 1) {
      throw const VideoRemoteError('favorite_subtitle_ambiguous');
    }
    return matches.firstOrNull;
  }

  void _checkFavoriteReady() {
    final Completer<Map<String, dynamic>>? waiter = _favoriteCueWaiter;
    final Map<String, dynamic>? favorite = _favoriteTarget;
    if (waiter == null || waiter.isCompleted || favorite == null) return;
    try {
      if (_state['error'] != null) {
        throw _snapshotError(_state);
      }
      final Map<String, dynamic>? cue = _favoriteCue(favorite);
      if (cue != null) waiter.complete(cue);
    } catch (e, stack) {
      waiter.completeError(e, stack);
    }
  }

  Future<Map<String, dynamic>> _waitForFavoriteCue(
    Map<String, dynamic> favorite,
  ) async {
    final Completer<Map<String, dynamic>> waiter =
        Completer<Map<String, dynamic>>();
    _favoriteTarget = favorite;
    _favoriteCueWaiter = waiter;
    _checkFavoriteReady();
    try {
      return await waiter.future.timeout(
        const Duration(seconds: 35),
        onTimeout: () =>
            throw const VideoRemoteError('favorite_subtitle_unavailable'),
      );
    } finally {
      if (identical(waiter, _favoriteCueWaiter)) {
        _favoriteCueWaiter = null;
        _favoriteTarget = null;
      }
    }
  }

  /// [anchor] 是收藏卡上被点词的全局锚点矩形：收藏就在电脑当前视频里、能直接
  /// 查时贴着它弹；要先确认并切视频、等那句 cue 到位的路径上，收藏列表会随新
  /// 视频重排 / 重取，那个矩形已不可信，退回 [_fallbackAnchor]。
  Future<void> _openFavorite(
    Map<String, dynamic> favorite, {
    bool lookup = false,
    int charOffset = 0,
    Rect? anchor,
  }) => _guard(() async {
    final int generation = _generation;
    if (_favoriteCueWaiter != null) return;
    final String favoriteId = favorite['id'].toString();
    if (lookup) {
      final Map<String, dynamic>? cue = _favoriteCue(favorite);
      if (cue != null) {
        await openLookup(
          cue,
          charOffset,
          anchor: anchor,
          favoriteId: favoriteId,
        );
        return;
      }
    }
    // 根 Overlay 上的查词浮层排在对话框路由之上：对话框期间整栈让位。
    final bool confirmed = await runWithLookupPopupHidden<bool>(
      () => showFushiConfirmDialog(
        context: context,
        title: t.video_remote_open_favorite,
        message: favorite['title'].toString(),
        cancelLabel: t.cancel,
        confirmLabel: t.play,
      ),
    );
    if (!confirmed || !mounted || !_foreground || generation != _generation) {
      return;
    }
    await _client.call('openFavorite', <String, dynamic>{
      'id': favorite['id'],
      'requestId': _client.requestId(),
    });
    await _apply(await _client.snapshot());
    if (lookup) {
      if (!mounted || !_foreground || generation != _generation) return;
      final Map<String, dynamic> cue = await _waitForFavoriteCue(favorite);
      if (mounted && _foreground && generation == _generation) {
        await openLookup(cue, charOffset, favoriteId: favoriteId);
      }
    }
  });
  @override
  Widget build(BuildContext context) {
    // 弹框挂在根 Overlay：本页每次重建（mixin 改栈后都会 setState）后同步过去。
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPopupOverlay());
    return PopScope(
      // 弹框开着时返回键先关弹框（逐层），触控板开着时先退回遥控器，不退出遥控页。
      canPop: !lookupOpen && !_touchpad,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (didPop) return;
        if (_touchpad) {
          setTouchpad(false);
          return;
        }
        final int top = _popup.lastVisibleIndex;
        _popAt(top >= 0 ? top : 0);
      },
      child: Scaffold(
        body: AnimatedSwitcher(
          duration: fushiMotionDuration(context, Durations.short4),
          child: _touchpad ? _touchpadView() : _scaffold(),
        ),
      ),
    );
  }

  /// 触控板：整屏手势遥控（不看手机也能按），见 [VideoRemoteTouchpad]。
  Widget _touchpadView() {
    final Map<String, dynamic>? current = _active >= 0 && _active < _cues.length
        ? _cues[_active]
        : null;
    return VideoRemoteTouchpad(
      key: const ValueKey<String>('video-remote-touchpad-view'),
      line: current?['text']?.toString() ?? '',
      playing: playing,
      caretActive: caretActive,
      caretAvailable: canDriveCaret,
      onAction: _onTouchpadAction,
      onExit: () => setTouchpad(false),
    );
  }

  /// 电脑上字幕选词光标在哪（快照 `caret`：`none` / `video` / `popup`）；旧版
  /// 电脑不上报 = `none`。
  String get caretSurface => _state['caret']?.toString() ?? 'none';

  /// 电脑上的选词光标开着（触控板据此切到选词手势）。
  bool get caretActive => caretSurface != 'none';

  /// 电脑支持从手机驱动选词光标（查词卡弹在电脑屏幕上）。
  bool get canDriveCaret =>
      available && capabilities.contains(videoRemoteCapabilityCaret);

  /// 还没发出的选词光标步（步名, 步数）。按顺序一条接一条发；连拖时排着的同向
  /// 挪动并成一条（`count`），慢网络下手指停了光标也不会继续往前跑很远。
  final List<(String, int)> _caretPending = <(String, int)>[];
  bool _caretSending = false;

  /// 排一步选词光标命令。
  void _sendCaret(String step) {
    final (String, int)? last = _caretPending.isEmpty
        ? null
        : _caretPending.last;
    if (last != null &&
        last.$1 == step &&
        videoRemoteCaretMoves.contains(step) &&
        last.$2 < videoRemoteCaretMaxCount) {
      _caretPending.last = (step, last.$2 + 1);
    } else {
      _caretPending.add((step, 1));
    }
    if (!_caretSending) unawaited(_drainCaret());
  }

  /// 依次发出排着的光标步。电脑回报光标落在哪，本页据此切换触控板手势；回报
  /// `none`（光标已退出，或电脑上有人用键盘退了它）时余下的步作废。
  Future<void> _drainCaret() async {
    _caretSending = true;
    try {
      while (_caretPending.isNotEmpty) {
        final (String step, int count) = _caretPending.removeAt(0);
        if (!mounted || !available) {
          _caretPending.clear();
          return;
        }
        try {
          final Map<String, dynamic> result = await _client
              .call('command', <String, dynamic>{
                ..._session,
                'requestId': _client.requestId(),
                'action': 'caret',
                'caret': step,
                if (count > 1) 'count': count,
              });
          if (!mounted) return;
          final String surface = result['caret']?.toString() ?? 'none';
          setState(
            () => _state = <String, dynamic>{..._state, 'caret': surface},
          );
          if (surface == 'none') {
            _caretPending.clear();
            if (step == 'enter') {
              FushiToast.show(
                msg: t.video_remote_touchpad_caret_unavailable,
                severity: ToastSeverity.warning,
              );
            }
          }
        } catch (error) {
          _caretPending.clear();
          if (!mounted) return;
          final String text = videoRemoteErrorText(error);
          if (text.isNotEmpty) setState(() => _error = text);
        }
      }
    } finally {
      _caretSending = false;
    }
  }

  Widget _scaffold() {
    final _RemoteTranscriptIndex transcript = _transcript;
    return KeyedSubtree(
      key: const ValueKey<String>('video-remote-scaffold-view'),
      child: VideoRemoteScaffold(
        nowPlaying: _nowPlaying(),
        lines: _transcriptLines,
        activeIndex: transcript.rowOfCue(_active),
        favorites: _favoriteEntries(),
        favoritesScope: _all
            ? VideoRemoteFavoritesScope.allVideos
            : VideoRemoteFavoritesScope.currentVideo,
        favoritesLoading: _favoritesLoading,
        controlLayout: _controlLayout(),
        clock: _playbackClock,
        notice: _notice(),
        initialTab: _tab,
        onTabChanged: (VideoRemoteTab tab) {
          _tab = tab;
          if (tab == VideoRemoteTab.favorites) {
            unawaited(_guard(_loadFavorites));
          }
        },
        isControlEnabled: controlEnabled,
        transcriptReplayKey:
            '${_state['sessionId']}|${_state['subtitleVersion']}',
        lookupHighlight: lookupHighlight,
        // 弹框开着时列表区不响应横滑切页（不和弹框的横滑关闭 / 逐字点击抢手势）。
        pageSwipeEnabled: !lookupOpen,
        callbacks: VideoRemoteCallbacks(
          onBack: () => unawaited(Navigator.of(context).maybePop()),
          onControl: (VideoRemoteControlItem item) =>
              unawaited(_onControl(item)),
          // 锚点是字幕组件回传的被点词矩形（与视频页字幕侧栏同口径）：弹框
          // 贴着词的正上方 / 正下方，不盖住它。
          onLookup: (int line, int charOffset, Rect anchor) {
            final Map<String, dynamic>? row = _transcript.rowAt(line);
            if (row == null) return;
            unawaited(openLookup(row, charOffset, anchor: anchor));
          },
          onLineTap: (int line) => _withLine(line, seekToRow),
          onReplayLine: (int line) => _withLine(line, seekToRow),
          onToggleFavoriteLine: (int line) =>
              _withLine(line, toggleRowFavorite),
          // 制卡要先选词：打开这一句的查词弹框，在弹框里点 ＋。
          onMineLine: (int line) =>
              _withLine(line, (Map<String, dynamic> row) => openLookup(row, 0)),
          onFavoritesScopeChanged: (VideoRemoteFavoritesScope scope) =>
              unawaited(
                setFavoritesAllVideos(
                  scope == VideoRemoteFavoritesScope.allVideos,
                ),
              ),
          onOpenFavorite: (VideoRemoteFavoriteEntry entry) {
            final Map<String, dynamic>? favorite = _favoriteById(entry.id);
            if (favorite != null) unawaited(openFavorite(favorite));
          },
          onLookupFavorite:
              (VideoRemoteFavoriteEntry entry, int offset, Rect anchor) {
                final Map<String, dynamic>? favorite = _favoriteById(entry.id);
                if (favorite == null) return;
                unawaited(
                  _openFavorite(
                    favorite,
                    lookup: true,
                    charOffset: offset,
                    anchor: anchor,
                  ),
                );
              },
          onRemoveFavorites: (Set<String> ids) =>
              unawaited(removeFavorites(ids)),
          onRefresh: () => unawaited(reconnect()),
          onPickVideo: canPickVideo ? () => unawaited(pickVideo()) : null,
          onCloseVideo: canCloseVideo ? () => unawaited(closeVideo()) : null,
          onOpenTouchpad: available ? () => setTouchpad(true) : null,
          onSeek: available ? (Duration to) => unawaited(seekTo(to)) : null,
          onCustomizeControls: () => unawaited(
            runWithLookupPopupHidden<void>(
              () => showVideoRemoteControlEditor(context, prefs: _prefs),
            ),
          ),
        ),
      ),
    );
  }

  /// 是否在触控板模式（[setTouchpad]）。
  bool get touchpadOpen => _touchpad;

  /// 进 / 出触控板。进入时收起查词弹框（触控板盖住了它所属的字幕行）。
  void setTouchpad(bool open) {
    if (open == _touchpad) return;
    if (open) closeLookup();
    // 离开触控板时把电脑上的选词光标收掉（逐层关卡、最后退出光标并恢复它暂停
    // 的播放）：回到遥控器后再没有手段操作它。回报 `none` 后余下的后退作废。
    if (!open && canDriveCaret && caretActive) {
      for (int i = 0; i < 6; i++) {
        _sendCaret('back');
      }
    }
    setState(() => _touchpad = open);
  }

  /// 触控板操作 → 遥控命令；返回 false = 这一下做不了（不震、不闪图标）。
  bool _onTouchpadAction(VideoRemotePadAction action) {
    if (!available) return false;
    final Map<String, dynamic>? current = _active >= 0 && _active < _cues.length
        ? _cues[_active]
        : null;
    switch (action) {
      case VideoRemotePadAction.playPause:
        unawaited(togglePlay());
      case VideoRemotePadAction.replayLine:
        if (current == null) return false;
        unawaited(seekToRow(current));
      case VideoRemotePadAction.previousLine:
        if (previousRowIndex < 0) return false;
        unawaited(previousRow());
      case VideoRemotePadAction.nextLine:
        if (nextRowIndex < 0) return false;
        unawaited(nextRow());
      case VideoRemotePadAction.volumeUp:
      case VideoRemotePadAction.volumeDown:
        final int? current = volume;
        if (!capabilities.contains(videoRemoteCapabilityVolume) ||
            current == null) {
          return false;
        }
        final int step = action == VideoRemotePadAction.volumeUp ? 10 : -10;
        final int next = (current + step).clamp(0, 100);
        // 已到头：不发、不震。
        if (next == current) return false;
        // 先记下本地值：连着快滑时下一档在这一档上加，不等电脑的快照回来。
        setState(() => _state = <String, dynamic>{..._state, 'volume': next});
        unawaited(setVolume(next));
      case VideoRemotePadAction.caretEnter:
        if (!canDriveCaret) return false;
        // 先当它已进入：长按的手指还按着，接着拖就该挪字，不等这一来回；电脑
        // 回报 `none`（屏上没有可选字幕）时 [_drainCaret] 改回来。
        setState(() => _state = <String, dynamic>{..._state, 'caret': 'video'});
        _sendCaret('enter');
      case VideoRemotePadAction.caretLeft:
      case VideoRemotePadAction.caretRight:
      case VideoRemotePadAction.caretUp:
      case VideoRemotePadAction.caretDown:
      case VideoRemotePadAction.caretActivate:
      case VideoRemotePadAction.caretLongPress:
      case VideoRemotePadAction.caretBack:
        if (!canDriveCaret || !caretActive) return false;
        _sendCaret(switch (action) {
          VideoRemotePadAction.caretLeft => 'left',
          VideoRemotePadAction.caretRight => 'right',
          VideoRemotePadAction.caretUp => 'up',
          VideoRemotePadAction.caretDown => 'down',
          VideoRemotePadAction.caretActivate => 'activate',
          VideoRemotePadAction.caretLongPress => 'longPress',
          _ => 'back',
        });
    }
    return true;
  }

  // ── 展示投影：协议快照 → `video_remote/` 的不可变数据 ─────────────────────

  /// [_cues] 的展示索引（主轨行、配好的副轨译文、cue 下标 ↔ 行号）。只在 [_cues]
  /// 换成新列表时重算：以前每次 build 都把每句主轨与整条副轨比一遍（O(主 × 副)），
  /// 双语字幕下遥控手机每秒多次重建、卡到不能操作（BUG-5935）。
  _RemoteTranscriptIndex get _transcript {
    final _RemoteTranscriptIndex? cached = _transcriptIndex;
    if (cached != null && identical(cached.cues, _cues)) return cached;
    return _transcriptIndex = _RemoteTranscriptIndex.of(_cues);
  }

  /// 脚手架的行（只放主轨；副轨挂成 secondaryText、收藏挂成星标）。字幕与收藏都
  /// 没变时交回同一个列表。
  List<VideoRemoteTranscriptLine> get _transcriptLines {
    final _RemoteTranscriptIndex index = _transcript;
    final Set<String> starred = _starred;
    final memo = _transcriptLinesMemo;
    if (memo != null &&
        identical(memo.index, index) &&
        identical(memo.starred, starred)) {
      return memo.lines;
    }
    final List<VideoRemoteTranscriptLine> lines = starred.isEmpty
        ? index.lines
        : List<VideoRemoteTranscriptLine>.unmodifiable(
            <VideoRemoteTranscriptLine>[
              for (final VideoRemoteTranscriptLine line in index.lines)
                starred.contains(line.id)
                    ? VideoRemoteTranscriptLine(
                        id: line.id,
                        text: line.text,
                        start: line.start,
                        end: line.end,
                        secondaryText: line.secondaryText,
                        favorited: true,
                      )
                    : line,
            ],
          );
    _transcriptLinesMemo = (index: index, starred: starred, lines: lines);
    return lines;
  }

  void _withLine(
    int line,
    Future<void> Function(Map<String, dynamic> row) action,
  ) {
    final Map<String, dynamic>? row = _transcript.rowAt(line);
    if (row == null) return;
    unawaited(action(row));
  }

  VideoRemoteNowPlaying _nowPlaying() {
    final Map<String, dynamic>? current = _active >= 0 && _active < _cues.length
        ? _cues[_active]
        : null;
    return VideoRemoteNowPlaying(
      title: _state['title']?.toString() ?? '',
      hostName: widget.peer.deviceName,
      cover: _nowPlayingCover,
      isPlaying: playing,
      speed: (_state['speed'] as num?)?.toDouble() ?? 1,
      currentFavorited:
          current != null && _starred.contains(current['id'].toString()),
      volume: volume,
      seekSeconds: videoRemoteSeekStepSeconds(
        _state,
        capabilities,
        long: false,
      ),
      longSeekSeconds: videoRemoteSeekStepSeconds(
        _state,
        capabilities,
        long: true,
      ),
    );
  }

  List<VideoRemoteFavoriteEntry> _favoriteEntries() =>
      <VideoRemoteFavoriteEntry>[
        for (final Map<String, dynamic> favorite in _favorites)
          VideoRemoteFavoriteEntry(
            id: favorite['id'].toString(),
            text: favorite['text'].toString(),
            videoTitle: favorite['title']?.toString() ?? '',
            start: Duration(
              milliseconds: (favorite['startMs'] as num?)?.toInt() ?? 0,
            ),
            isCurrentVideo:
                favorite['bookUid'] == _state['identity'] &&
                (favorite['sectionIndex'] ?? 0) ==
                    (_state['sectionIndex'] ?? 0),
          ),
      ];

  Map<String, dynamic>? _favoriteById(String id) {
    for (final Map<String, dynamic> favorite in _favorites) {
      if (favorite['id'].toString() == id) return favorite;
    }
    return null;
  }

  VideoRemoteNotice? _notice() {
    if (_error.isNotEmpty) {
      return VideoRemoteNotice(
        kind: _error == t.video_remote_error_unreachable
            ? VideoRemoteNoticeKind.disconnected
            : VideoRemoteNoticeKind.error,
        message: _error,
        actionLabel: t.video_remote_retry,
        onAction: () => unawaited(reconnect()),
      );
    }
    if (!available) {
      return VideoRemoteNotice(
        kind: VideoRemoteNoticeKind.waiting,
        message: t.video_remote_waiting,
        actionLabel: canPickVideo ? t.video_remote_library_pick : null,
        onAction: canPickVideo ? () => unawaited(pickVideo()) : null,
      );
    }
    return null;
  }

  /// 按钮布局读偏好。
  PreferencesRepository get _prefs => mixinAppModel.prefsRepo;

  VideoRemoteControlLayout _controlLayout() => _prefs.videoRemoteControlLayout;

  /// 遥控协议没有倍速与电脑端字幕显隐命令：这两个按钮置灰而不是点了没反应。
  /// 选集 / 字幕轨 / 音量要电脑在快照里声明支持（旧版电脑置灰）；选集还要有
  /// 不止一集。
  bool controlEnabled(VideoRemoteControlItem item) => switch (item) {
    VideoRemoteControlItem.speed ||
    VideoRemoteControlItem.subtitleVisibility => false,
    VideoRemoteControlItem.episodes =>
      available &&
          episodeCount > 1 &&
          capabilities.contains(videoRemoteCapabilityEpisodes),
    VideoRemoteControlItem.subtitleTrack =>
      available && capabilities.contains(videoRemoteCapabilitySubtitleTracks),
    VideoRemoteControlItem.volume =>
      available && capabilities.contains(videoRemoteCapabilityVolume),
    VideoRemoteControlItem.previousCue => previousRowIndex >= 0,
    VideoRemoteControlItem.nextCue => nextRowIndex >= 0,
    VideoRemoteControlItem.replayCue ||
    VideoRemoteControlItem.favorite ||
    VideoRemoteControlItem.mine => _active >= 0,
    _ => available,
  };

  Future<void> _onControl(VideoRemoteControlItem item) async {
    final Map<String, dynamic>? current = _active >= 0 && _active < _cues.length
        ? _cues[_active]
        : null;
    switch (item) {
      case VideoRemoteControlItem.playPause:
        await togglePlay();
      case VideoRemoteControlItem.previousCue:
        await previousRow();
      case VideoRemoteControlItem.nextCue:
        await nextRow();
      case VideoRemoteControlItem.replayCue:
        if (current != null) await seekToRow(current);
      case VideoRemoteControlItem.favorite:
        if (current != null) await toggleRowFavorite(current);
      case VideoRemoteControlItem.mine:
        // 制卡要先选词：打开当前句的查词弹框。
        if (current != null) await openLookup(current, 0);
      case VideoRemoteControlItem.seekBack:
        await seekStep(forward: false, long: false);
      case VideoRemoteControlItem.seekForward:
        await seekStep(forward: true, long: false);
      case VideoRemoteControlItem.longSeekBack:
        await seekStep(forward: false, long: true);
      case VideoRemoteControlItem.longSeekForward:
        await seekStep(forward: true, long: true);
      case VideoRemoteControlItem.episodes:
        await pickEpisode();
      case VideoRemoteControlItem.subtitleTrack:
        await pickSubtitleTrack();
      case VideoRemoteControlItem.volume:
        await showVolume();
      case VideoRemoteControlItem.followCurrent:
      case VideoRemoteControlItem.speed:
      case VideoRemoteControlItem.subtitleVisibility:
        // followCurrent 由脚手架自己处理；另两个没有协议命令（已置灰）。
        break;
    }
  }
}

/// 一份字幕行（[VideoRemotePageState._cues]）的展示索引，构造时一次算好、之后只读。
///
/// 主轨行进字幕列表；副轨不成行，按时间重叠挂到主轨行下方
/// （[overlappingSubtitleSpans]，单趟扫描）。当前句与上一句 / 下一句只认主轨。
class _RemoteTranscriptIndex {
  _RemoteTranscriptIndex._(
    this.cues,
    this._primaryCues,
    this._cueRows,
    this._starts,
    this._ends,
    this.lines,
  );

  factory _RemoteTranscriptIndex.of(List<Map<String, dynamic>> cues) {
    final List<int> primaryCues = <int>[];
    final Int32List cueRows = Int32List(cues.length)
      ..fillRange(0, cues.length, -1);
    final List<SubtitleTimeSpan> primary = <SubtitleTimeSpan>[];
    final List<SubtitleTimeSpan> secondary = <SubtitleTimeSpan>[];
    final List<String> secondaryTexts = <String>[];
    for (int i = 0; i < cues.length; i++) {
      final Map<String, dynamic> cue = cues[i];
      final SubtitleTimeSpan span = (
        startMs: VideoRemotePageState._cueStart(cue),
        endMs: VideoRemotePageState._cueEnd(cue),
      );
      if (VideoRemotePageState._isPrimary(cue)) {
        cueRows[i] = primaryCues.length;
        primaryCues.add(i);
        primary.add(span);
      } else {
        secondary.add(span);
        secondaryTexts.add(cue['text'].toString());
      }
    }
    final List<List<int>> overlaps = overlappingSubtitleSpans(
      primary: primary,
      secondary: secondary,
    );
    return _RemoteTranscriptIndex._(
      cues,
      List<int>.unmodifiable(primaryCues),
      cueRows,
      Int32List.fromList(<int>[
        for (final SubtitleTimeSpan p in primary) p.startMs,
      ]),
      Int32List.fromList(<int>[
        for (final SubtitleTimeSpan p in primary) p.endMs,
      ]),
      List<VideoRemoteTranscriptLine>.unmodifiable(<VideoRemoteTranscriptLine>[
        for (int row = 0; row < primaryCues.length; row++)
          VideoRemoteTranscriptLine(
            id: cues[primaryCues[row]]['id'].toString(),
            text: cues[primaryCues[row]]['text'].toString(),
            start: Duration(milliseconds: primary[row].startMs),
            end: Duration(milliseconds: primary[row].endMs),
            secondaryText: overlaps[row].isEmpty
                ? null
                : overlaps[row].map((int s) => secondaryTexts[s]).join('\n'),
          ),
      ]),
    );
  }

  /// 建索引用的那份字幕行（按身份判断索引是否还有效）。
  final List<Map<String, dynamic>> cues;

  /// 行号 → [cues] 下标。
  final List<int> _primaryCues;

  /// [cues] 下标 → 行号；副轨为 -1。
  final Int32List _cueRows;

  /// 每行（主轨）含调轴偏移的起止毫秒。
  final Int32List _starts, _ends;

  /// 不带收藏星标的字幕列表行。
  final List<VideoRemoteTranscriptLine> lines;

  /// 第 [row] 行对应的字幕行；越界为 null。
  Map<String, dynamic>? rowAt(int row) =>
      row >= 0 && row < _primaryCues.length ? cues[_primaryCues[row]] : null;

  /// [cues] 下标 [cue] 所在的行号；副轨 / 越界为 -1。
  int rowOfCue(int cue) =>
      cue >= 0 && cue < _cueRows.length ? _cueRows[cue] : -1;

  /// 播放头 [positionMs] 所在的主轨句（[cues] 下标，主轨句有重叠时取在前的那句）；
  /// 落在两句之间为 -1。
  int cueAt(double positionMs) {
    for (int row = 0; row < _starts.length; row++) {
      if (positionMs >= _starts[row] && positionMs < _ends[row]) {
        return _primaryCues[row];
      }
    }
    return -1;
  }
}

/// 控制卡进度条的读口：位置按电脑上报的快照 + 本地速度推算。
class _RemoteClock implements FushiPlaybackClock {
  _RemoteClock(this._page);

  final VideoRemotePageState _page;

  @override
  Duration get position =>
      Duration(milliseconds: math.max(0, _page.positionMs.round()));

  @override
  Duration get duration => Duration(
    milliseconds: (_page.playbackState['durationMs'] as num?)?.toInt() ?? 0,
  );
}

/// Localized text for a video remote failure. Host error codes map to their
/// own messages; unknown codes keep the code visible so reports stay useful.
/// Raw exception text (including [SyncAuthError.toString]) is never shown.
/// Returns an empty string for silent outcomes such as a cancelled lookup.
String videoRemoteErrorText(Object error) {
  if (error is SyncAuthError) return t.video_remote_error_pairing_rejected;
  if (error is VideoRemotePinRefused) {
    return t.video_remote_error_certificate_mismatch;
  }
  // 查词走同一台电脑的词典端点：全部候选传输层失败 = 电脑不可达。
  if (error is RemoteLookupUnreachableError) {
    return t.video_remote_error_unreachable;
  }
  if (error is! VideoRemoteError) {
    return t.video_remote_error_unknown(code: error.runtimeType.toString());
  }
  final String code = error.message;
  switch (code) {
    case 'lookup_cancelled':
      return '';
    case 'controller_busy':
      return t.video_remote_error_controller_busy;
    case 'controller_lease_lost':
      return t.video_remote_error_controller_lease_lost;
    case 'session_changed':
    case 'subtitles_changed':
    case 'cue_missing':
      return t.video_remote_error_subtitles_changed;
    case 'favorite_missing':
      return t.video_remote_error_favorite_missing;
    case 'favorite_ambiguous':
    case 'favorite_subtitle_ambiguous':
      return t.video_remote_error_favorite_ambiguous;
    case 'favorite_source_unavailable':
      // 新版电脑随码附上细分原因（来源没登录 / 对端离线 / 扩展没装……）；旧版电脑
      // 不带、或带了本机还不认识的原因，退回笼统文案。
      return FavoriteVideoOriginFailure.fromWireReason(error.reason)?.message ??
          t.video_remote_error_favorite_source_unavailable;
    case 'favorite_subtitle_unavailable':
      return t.video_remote_error_favorite_source_unavailable;
    case 'favorite_subtitle_missing':
      return t.video_remote_error_favorite_subtitle_missing;
    case 'video_extraction_unavailable':
      return t.video_remote_error_video_extraction_unavailable;
    case 'lookup_expired':
      return t.video_remote_error_lookup_expired;
    case 'mining_busy':
      return t.video_remote_error_mining_busy;
    case 'mining_failed':
      return t.video_remote_error_mining_failed;
    case 'requests_busy':
      return t.video_remote_error_requests_busy;
    case 'no_video':
      return t.video_remote_error_no_video;
    case 'video_missing':
      return t.video_remote_error_video_missing;
    case 'host_busy':
      return t.video_remote_error_host_busy;
    case 'remote_closed':
      return t.video_remote_error_remote_closed;
    case 'task_missing':
      return t.video_remote_error_task_missing;
    case 'internal_error':
      return t.video_remote_error_internal_error;
    case 'paired_peer_required':
      return t.video_remote_error_pairing_rejected;
    case videoRemoteActionUnsupported:
      return t.video_remote_error_action_unsupported;
    case 'episode_missing':
      return t.video_remote_error_episode_unavailable;
    case 'subtitle_busy':
      return t.video_remote_error_subtitle_busy;
    case 'subtitle_track_missing':
    case 'subtitle_track_unavailable':
      return t.video_remote_error_subtitle_track_unavailable;
    case 'subtitle_source_missing':
      return t.video_remote_error_subtitle_source_missing;
    case 'subtitle_search_failed':
      return t.video_remote_error_subtitle_search_failed;
    case 'subtitle_candidate_missing':
      return t.video_remote_error_subtitle_candidate_missing;
    case 'subtitle_download_failed':
      return t.video_jimaku_download_failed;
    case VideoRemoteError.unreachableCode:
      return t.video_remote_error_unreachable;
    case VideoRemoteError.certificateMismatchCode:
      return t.video_remote_error_certificate_mismatch;
    case 'invalid_action':
    case 'invalid_argument':
    case 'invalid_favorite':
    case 'invalid_favorites':
    case 'invalid_fields':
    case 'invalid_json':
    case 'invalid_number':
    case 'invalid_peer':
    case 'invalid_request_id':
    case 'invalid_revision':
    case 'request_id_conflict':
    case 'unknown_operation':
      return t.video_remote_error_invalid_request(code: code);
  }
  // An old host without the endpoint answers a bare 404/405.
  if (error.statusCode == 404 || error.statusCode == 405) {
    return t.video_remote_unsupported;
  }
  return t.video_remote_error_unknown(code: code);
}

/// 快照上的异步失败（`error` + 可选的细分原因 `errorReason`，见
/// `VideoRemoteHost.reportError`）。
VideoRemoteError _snapshotError(Map<String, dynamic> snapshot) =>
    VideoRemoteError(
      snapshot['error'].toString(),
      reason: switch (snapshot['errorReason']) {
        final String reason when reason.isNotEmpty => reason,
        _ => null,
      },
    );
