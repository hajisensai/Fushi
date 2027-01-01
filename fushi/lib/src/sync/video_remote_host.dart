import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/sync/video_remote_cover.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show SubtitleTrackTexts;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart'
    show ProcessLocalId, ProcessLocalTable;
import 'package:fushi_engine/sync/video_remote_service.dart';
import 'package:fushi_engine/sync/video_remote_session_core.dart';

/// A normalized list sentence, retaining its own subtitle clock.
final class VideoRemoteCue {
  const VideoRemoteCue({
    required this.id,
    required this.text,
    required this.startMs,
    required this.endMs,
    required this.delayMs,
    required this.track,
    this.sentence,
    this.sentenceId,
  });
  final String id;
  final String text;

  /// Host-side only (not on the wire): when this row is one line of a sentence
  /// that the subtitle splits into several simultaneously shown cues (ASS
  /// Dialogue lines with identical timing and style), the whole sentence in
  /// display order; null when the row is a sentence on its own. Copy / mining
  /// use [mineText] so the card gets the full sentence (feedback rLCxUJ-2i4).
  final String? sentence;

  /// Host-side only: rows of the same split sentence share this key, so "N
  /// sentences before / after" counts the sentence once. Null = own sentence.
  final String? sentenceId;
  final int startMs;
  final int endMs;
  final int delayMs;
  final String track;

  /// The text a card or copy takes for this row: the whole sentence it belongs
  /// to ([sentence]) or the row itself.
  String get mineText => sentence ?? text;

  /// The sentence-context unit this row belongs to ([sentenceId] or its own id).
  String get sentenceKey => sentenceId ?? id;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'text': text,
    'startMs': startMs,
    'endMs': endMs,
    'delayMs': delayMs,
    'track': track,
  };
}

/// What a remote card is cut from, frozen when the host accepts `mine`.
///
/// Composed from the lookup's sentence-context draft exactly like the desktop
/// video page composes its own (`MiningSentenceDraft.composeText` /
/// `composeAudioRange`): [sentence] is the merged card text, [startMs] /
/// [endMs] the unpadded first-to-last span on the anchor row's subtitle clock
/// (the page pads and shifts it). Without any context both collapse to the
/// looked-up row.
final class VideoRemoteMineSelection {
  const VideoRemoteMineSelection({
    required this.sentence,
    required this.cueSentence,
    required this.startMs,
    required this.endMs,
    required this.adjusted,
  });
  final String sentence;
  final String cueSentence;
  final int startMs;
  final int endMs;

  /// Whether the phone adjusted the context (added rows or edited text). Only
  /// then does [sentence] win over a sentence the phone sent with the fields.
  final bool adjusted;
}

/// One episode of the playing work, as the phone's episode picker lists it.
final class VideoRemoteEpisode {
  const VideoRemoteEpisode({
    required this.index,
    required this.title,
    required this.current,
    this.hasCover = false,
  });

  /// Position in the player's episode list (what `episode` commands name).
  final int index;
  final String title;
  final bool current;

  /// Whether `episodeCover` can answer for this episode (the phone only asks
  /// then).
  final bool hasCover;
  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'title': title,
    'current': current,
    if (hasCover) 'hasCover': true,
  };
}

/// One primary-subtitle choice of the playing video. [id] is opaque to the
/// phone: the player derives it from its own track source, which can be a
/// local file path that must not leave the computer.
final class VideoRemoteSubtitleOption {
  const VideoRemoteSubtitleOption({
    required this.id,
    required this.label,
    required this.kind,
    required this.selected,
    required this.selectable,
  });
  final String id;
  final String label;

  /// `embedded` / `graphic` / `external` / `host` / `youtube`.
  final String kind;
  final bool selected;
  final bool selectable;
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    'kind': kind,
    'selected': selected,
    'selectable': selectable,
  };
}

/// One online subtitle the computer found for the playing video. [id] is
/// opaque and only valid until the next search.
final class VideoRemoteOnlineSubtitle {
  const VideoRemoteOnlineSubtitle({
    required this.id,
    required this.fileName,
    required this.provider,
    this.language,
    this.episode,
    this.aiTranslated = false,
    this.hearingImpaired = false,
  });
  final String id;
  final String fileName;
  final String provider;
  final String? language;
  final int? episode;
  final bool aiTranslated;
  final bool hearingImpaired;
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'fileName': fileName,
    'provider': provider,
    if (language != null) 'language': language,
    if (episode != null) 'episode': episode,
    'aiTranslated': aiTranslated,
    'hearingImpaired': hearingImpaired,
  };
}

/// Result of a `subtitleSearch`: the query / episode the computer actually
/// searched with (its own defaults when the phone sent none) and the hits.
final class VideoRemoteOnlineSubtitleSearch {
  const VideoRemoteOnlineSubtitleSearch({
    required this.query,
    required this.candidates,
    this.episode,
  });
  final String query;
  final int? episode;
  final List<VideoRemoteOnlineSubtitle> candidates;
  Map<String, Object?> toJson() => <String, Object?>{
    'query': query,
    if (episode != null) 'episode': episode,
    'candidates': <Map<String, Object?>>[
      for (final VideoRemoteOnlineSubtitle candidate in candidates)
        candidate.toJson(),
    ],
  };
}

/// One video of the computer's library, as the phone's on-demand picker lists
/// it. Library identity and display text only, never media paths.
final class VideoRemoteLibraryItem {
  const VideoRemoteLibraryItem({
    required this.bookUid,
    required this.title,
    this.collection,
    this.positionMs = 0,
    this.lastPlayedAt,
    this.coverPath,
  });
  final String bookUid;
  final String title;

  /// Title of the collection the video plays in (its episode list), if any.
  final String? collection;
  final int positionMs;
  final int? lastPlayedAt;

  /// The cover file on this computer. Never sent: only its modification time
  /// goes out as `coverVersion` ([videoRemoteCoverVersion]), computed for the
  /// requested page only.
  final String? coverPath;

  Map<String, Object?> toJson({int? coverVersion}) => <String, Object?>{
    'bookUid': bookUid,
    'title': title,
    if (collection != null) 'collection': collection,
    'positionMs': positionMs,
    if (lastPlayedAt != null) 'lastPlayedAt': lastPlayedAt,
    if (coverVersion != null) 'coverVersion': coverVersion,
  };
}

/// Modification time (ms) of a cover file as its version; null without a
/// cover or when the file is gone. The phone fetches a cover (from the
/// interconnect library's cover endpoint, same `coverPath`) only when this is
/// set and keys its cache by it, so a re-scraped cover is fetched again.
Future<int?> videoRemoteCoverVersion(String? coverPath) async {
  if (coverPath == null || coverPath.isEmpty) return null;
  final FileStat stat = await FileStat.stat(coverPath);
  if (stat.type != FileSystemEntityType.file) return null;
  return stat.modified.millisecondsSinceEpoch;
}

/// App-owned access to the computer's video library for on-demand playback
/// (`library` / `openVideo`). Unlike [VideoRemotePlaybackBinding] it does not
/// depend on a video page being open: the phone uses it to start one.
final class VideoRemoteLibrary {
  const VideoRemoteLibrary({
    required this.list,
    required this.open,
    this.openDisc,
  });

  /// The library in display order (most recently played first).
  final Future<List<VideoRemoteLibraryItem>> Function() list;

  /// Closes the open video page through its normal exit and opens [bookUid].
  /// Fails with a [VideoRemoteException] (`video_missing` / `host_busy`).
  final Future<void> Function(String bookUid) open;

  /// Like [open], but enters the disc session of the original disc [bookUid]
  /// is a title of (`openVideo` with `discMenu: true`). Null = this host
  /// cannot (`openDiscMenu` is not advertised).
  final Future<void> Function(String bookUid)? openDisc;
}

/// App-owned callbacks; the HTTP layer never sees media paths or widget state.
/// Applies a subtitle [VideoRemotePlaybackBinding.downloadSubtitle] fetched.
typedef VideoRemoteSubtitleApply = Future<void> Function();

final class VideoRemotePlaybackBinding {
  const VideoRemotePlaybackBinding({
    required this.identity,
    required this.title,
    required this.bookUid,
    required this.sectionIndex,
    required this.cues,
    required this.state,
    required this.command,
    required this.mine,
    required this.openFavorite,
    required this.addListener,
    required this.removeListener,
    this.favoritesChanged,
    this.libraryAnchor,
    this.originSourceId,
    this.originLocator,
    this.favoriteSubtitleTracks,
    this.previewAudio,
    this.stopAudio,
    this.setVolume,
    this.episodes,
    this.switchEpisode,
    this.subtitleTracks,
    this.selectSubtitleTrack,
    this.searchSubtitles,
    this.downloadSubtitle,
    this.caret,
    this.episodeCover,
    this.close,
    this.seekStep,
    this.playbackHolds,
    this.playbackHoldsSettled,
  });
  final String Function() identity;
  final String Function() title;
  final String Function() bookUid;
  final int Function() sectionIndex;
  final List<VideoRemoteCue> Function() cues;
  final Map<String, Object?> Function() state;
  final Future<void> Function(String, Map<String, dynamic>) command;

  /// The player page's own [PlaybackHoldSet]. A phone lookup holds playback as
  /// [PlaybackHoldReason.remoteLookup] in it, next to the page's other pause
  /// sources (in-page lookup, caret, background, dialogs), so closing the
  /// phone lookup never starts playback another source still holds. Null: the
  /// player has no other pause source (a browser tab driven by the extension
  /// host); the phone lookup then keeps a set of its own over [command].
  final PlaybackHoldSet? playbackHolds;

  /// Completes once the player has carried out the pause / resume that
  /// [playbackHolds] last issued (the set itself only starts them). The host
  /// waits on it before reading [state] back, like it used to wait on its own
  /// pause command.
  final Future<void> Function()? playbackHoldsSettled;

  /// The set a phone lookup holds playback in (see [playbackHolds]).
  PlaybackHoldSet get lookupHolds => playbackHolds ?? _standalone.holds;

  /// The pause / resume [lookupHolds] last issued has been carried out.
  Future<void> lookupHoldsSettled() => playbackHolds == null
      ? _standalone.settled
      : playbackHoldsSettled?.call() ?? Future<void>.value();

  _StandaloneLookupHolds get _standalone =>
      _standaloneHolds[this] ??= _StandaloneLookupHolds(this);
  static final Expando<_StandaloneLookupHolds> _standaloneHolds =
      Expando<_StandaloneLookupHolds>();

  final Future<Map<String, Object?>> Function(
    VideoRemoteCue,
    Map<String, dynamic>,
    VideoRemoteMineSelection,
  )
  mine;
  final Future<void> Function(FavoriteSentence) openFavorite;
  final void Function(VoidCallback) addListener;
  final void Function(VoidCallback) removeListener;
  final Future<void> Function()? favoritesChanged;

  /// Where a cue starting at [startMs] on the player's timeline is anchored in
  /// the library: which row and which moment on that row's own timeline.
  /// Favorites are written and matched through it. Null means the player's
  /// timeline is the row's ([bookUid], same milliseconds). A disc's "play all"
  /// playlist spans several episode rows, each with its own timeline
  /// (BUG-5356).
  final ({String bookUid, int ms}) Function(int startMs)? libraryAnchor;

  /// The remote-source identity favorites written through this binding record
  /// ([FavoriteSentence.originSourceId], BUG-5402): the player's
  /// `RemoteLibrarySource.remoteLibrarySourceId` when it streams an item that
  /// is not in the local library. Null (or returning null) = a library row.
  final String? Function()? originSourceId;

  /// The reopen locator favorites written through this binding record for the
  /// row [bookUid] ([FavoriteSentence.originLocator], v180): only sources whose
  /// item id alone cannot find the item again (an online video source episode
  /// needs its work). Null (or returning null) = none.
  final String? Function(String bookUid)? originLocator;

  /// The primary / secondary subtitle texts in [cue]'s own window, frozen into
  /// a favorite written through this binding
  /// ([FavoriteSentence.primarySubtitle] / [FavoriteSentence.secondarySubtitle],
  /// v187) so batch mining renders `{primary-subtitle}` / `{secondary-subtitle}`
  /// like mining on the spot. The player takes them the same way it does for
  /// its own favorites. Null (or returning null) = the player has no subtitle
  /// stream to read them from.
  final SubtitleTrackTexts? Function(VideoRemoteCue cue)?
  favoriteSubtitleTracks;

  /// [libraryAnchor] with its default applied.
  ({String bookUid, int ms}) anchorOf(int startMs) =>
      libraryAnchor?.call(startMs) ?? (bookUid: bookUid(), ms: startMs);

  /// Plays the subtitle-clock span `[startMs, endMs]` of [anchor]'s track on
  /// the desktop player (the context dialog's audio preview). Returns false
  /// when there is nothing to play. Null: the preview is unavailable.
  final Future<bool> Function(VideoRemoteCue anchor, int startMs, int endMs)?
  previewAudio;

  /// Stops [previewAudio]. Null falls back to the `pause` command.
  final Future<void> Function()? stopAudio;

  /// Sets the desktop volume (0..100) the way its own volume slider does.
  /// Null: the `volume` action is unsupported.
  final Future<void> Function(int volume)? setVolume;

  /// The work's episodes (empty for a single video). Together with
  /// [switchEpisode] it enables the `episode` action.
  final List<VideoRemoteEpisode> Function()? episodes;

  /// Switches to episode [index] the way the desktop episode list does. May
  /// complete before the new episode is playing; the new session reaches the
  /// phone through the state journal.
  final Future<void> Function(int index)? switchEpisode;

  /// Primary-subtitle choices. Together with [selectSubtitleTrack] it enables
  /// the `subtitleTrack` action.
  final Future<List<VideoRemoteSubtitleOption>> Function()? subtitleTracks;

  /// Selects the primary subtitle [trackId] from [subtitleTracks], or turns
  /// it off when null. Fails with a [VideoRemoteException].
  final Future<void> Function(String? trackId)? selectSubtitleTrack;

  /// Searches online subtitles for the playing video; null [query] /
  /// [episode] use the computer's own defaults. Together with
  /// [downloadSubtitle] it enables `subtitleSearch` / `subtitleDownload`.
  final Future<VideoRemoteOnlineSubtitleSearch> Function(
    String? query,
    int? episode,
  )?
  searchSubtitles;

  /// Downloads hit [candidateId] of the last [searchSubtitles] and returns
  /// the step that applies it as the primary subtitle. Fails with a
  /// [VideoRemoteException].
  ///
  /// The download is slow and runs beside the command queue, so it must not
  /// touch the player: the host revalidates the session after it and only
  /// then runs the returned step inside the queue. The step itself must also
  /// refuse (409 `session_changed`) when the player it was downloaded for is
  /// no longer the one playing.
  final Future<VideoRemoteSubtitleApply> Function(String candidateId)?
  downloadSubtitle;

  /// Runs one step from [videoRemoteCaretActions] on the computer's subtitle
  /// word cursor and returns its surface afterwards (one of
  /// [videoRemoteCaretSurfaces]). The binding's `state` should report the
  /// same surface as `caret`. Null: the `caret` action is unsupported.
  final Future<String> Function(String action)? caret;

  /// The stored cover bytes of episode [index] (null: it has none); the host
  /// scales them down to a preview before they leave the computer. Null:
  /// `episodeCover` is unsupported.
  final Future<Uint8List?> Function(int index)? episodeCover;

  /// Closes this video page through its normal exit (position saved). Fails
  /// with a [VideoRemoteException] (`host_busy` when something the phone
  /// cannot close sits on top of it). Null: `closeVideo` is unsupported.
  final Future<void> Function()? close;

  /// Seeks by this player's own short / long step (the phone's `seekStep`
  /// command); the state should carry `seekSeconds` / `longSeekSeconds`.
  /// Null: `seekStep` is unsupported (phones fall back to an absolute seek).
  final Future<void> Function({required bool forward, required bool long})?
  seekStep;

  /// Optional controls this player supports (snapshot `capabilities`).
  List<String> get capabilities => <String>[
    if (setVolume != null) videoRemoteCapabilityVolume,
    if (episodes != null && switchEpisode != null)
      videoRemoteCapabilityEpisodes,
    if (subtitleTracks != null && selectSubtitleTrack != null)
      videoRemoteCapabilitySubtitleTracks,
    if (searchSubtitles != null && downloadSubtitle != null)
      videoRemoteCapabilitySubtitleSearch,
    if (caret != null) videoRemoteCapabilityCaret,
    if (seekStep != null) videoRemoteCapabilitySeekStep,
    if (close != null) videoRemoteCapabilityCloseVideo,
  ];
}

/// One selected desktop player, one authenticated controller and fixed drafts.
final class VideoRemoteHost implements VideoRemoteService {
  VideoRemoteHost({
    required FavoriteSentenceRepository Function() favorites,
    required bool Function() pauseOnLookup,
    Stream<void> Function()? favoriteChanges,
    VideoRemoteLibrary? library,
    DateTime Function()? now,
  }) : _favorites = favorites,
       _pauseOnLookup = pauseOnLookup,
       _favoriteChanges = favoriteChanges,
       _library = library,
       _now = now ?? DateTime.now {
    _core = VideoRemoteSessionCore(
      now: _now,
      onLeaseExpired: _expireLookup,
      onOwnerChanged: _syncControlled,
    );
  }
  final FavoriteSentenceRepository Function() _favorites;

  /// The "Pause on lookup" setting (shared with the video page and the
  /// reader), read when a phone lookup begins.
  final bool Function() _pauseOnLookup;
  final Stream<void> Function()? _favoriteChanges;
  StreamSubscription<void>? _favoriteSubscription;
  final VideoRemoteLibrary? _library;
  final DateTime Function() _now;
  late final VideoRemoteSessionCore _core;
  VideoRemotePlaybackBinding? _binding;
  String? _identity;
  String _sessionId = '';

  /// The context the phone locked (`lookupContext` action `lock`): later
  /// lookups of the same phone in the same video reuse this draft until it is
  /// unlocked.
  ({String peerId, MiningSentenceDraft draft})? _lockedContext;
  int _serial = 0;
  int _subtitleVersion = 0;
  int _favoriteVersion = 0;
  String? _playbackError;

  /// [_playbackError] 的细分原因（[reportError] 的 `reason`），随它一起清。
  String? _playbackErrorReason;
  List<VideoRemoteCue> _cues = const <VideoRemoteCue>[];
  Map<String, VideoRemoteCue> _cueMap = <String, VideoRemoteCue>{};
  Map<String, Object?> _lastState = <String, Object?>{};
  DateTime? _lastPublish;
  _RemoteLookup? _lookup;

  /// 查词上下文 id 的发号口（手机按 contextId 继续 / 结束这次查词）：带本进程纪元，
  /// 重启后手机手里的旧 contextId 撞不上新进程里同号的查词。只留最近一条，查词本身的
  /// 存亡仍由 [_lookup] 管：`lookupBegin` 在发号之后还要 await 一轮所有权 / 租约 /
  /// 会话复核，复核过了才把它设成 [_lookup]；收进这张表就会让这条还没确认的查词在
  /// 那几个 await 里被别的请求（停止、超时、换行）当成当前查词处理掉，所以表只发号。
  final ProcessLocalTable<_RemoteLookup> _lookupIds =
      ProcessLocalTable<_RemoteLookup>('lookup', capacity: 1);

  /// Card inputs frozen by `freeze`, waiting for their fields.
  final ProcessLocalTable<_FrozenMine> _frozenMines =
      ProcessLocalTable<_FrozenMine>('mine-input', capacity: 8);

  /// 已受理的制卡任务。任务 id 发给手机、手机按它轮询 `mineStatus`：id 必须带本进程
  /// 纪元（[ProcessLocalTable]），app 重启后手机手里的旧 id 查不到（404），不会撞上
  /// 新进程里恰好同号的另一张卡。最多留 128 条，满了淘汰最早受理的。
  final ProcessLocalTable<_RemoteMineTask> _tasks =
      ProcessLocalTable<_RemoteMineTask>('mine', capacity: 128);
  Future<void> _mutationTail = Future<void>.value();

  /// Players still open, oldest first; the last one is [_binding]. A page
  /// opened over another player (the in-app browser over a native video page,
  /// or the reverse) takes the phone, and closing it hands the phone back to
  /// the one underneath instead of leaving it with no video (BUG-3878).
  final List<VideoRemotePlaybackBinding> _open = <VideoRemotePlaybackBinding>[];

  final ValueNotifier<VideoRemotePlaybackBinding?> _controlled =
      ValueNotifier<VideoRemotePlaybackBinding?>(null);

  /// The player a phone is actually driving right now: the selected binding
  /// while an authenticated controller holds the lease, otherwise null.
  /// "Registered" alone is not "remote-controlled" — players register as soon
  /// as they have a video, phone or no phone (BUG-4084).
  ValueListenable<VideoRemotePlaybackBinding?> get controlledBinding =>
      _controlled;

  void _syncControlled() {
    _controlled.value = _core.owner == null ? null : _binding;
  }

  void register(VideoRemotePlaybackBinding binding) {
    _open
      ..removeWhere((VideoRemotePlaybackBinding b) => identical(b, binding))
      ..add(binding);
    final VideoRemotePlaybackBinding? old = _binding;
    if (old != null) {
      old.removeListener(_changed);
    }
    _binding = binding;
    _identity = null;
    _playbackError = null;
    _playbackErrorReason = null;
    _lookup = null;
    binding.addListener(_changed);
    _syncControlled();
    _refresh();
    _publish();
  }

  void unregister(VideoRemotePlaybackBinding binding) {
    _open.removeWhere((VideoRemotePlaybackBinding b) => identical(b, binding));
    if (!identical(binding, _binding)) {
      return;
    }
    _lockedContext = null;
    binding.removeListener(_changed);
    _binding = null;
    _identity = null;
    _lookup = null;
    _cues = const <VideoRemoteCue>[];
    _cueMap.clear();
    _sessionId = '';
    final VideoRemotePlaybackBinding? underneath = _open.lastOrNull;
    if (underneath != null) {
      register(underneath);
      return;
    }
    _syncControlled();
    _publish();
  }

  /// Reports an asynchronous failure the phone cannot get from a response,
  /// e.g. the page opened by `openFavorite` failing to load its source.
  ///
  /// The code rides on the `state` snapshot until the controller's next
  /// successful operation, a session (video identity) change or a new player
  /// registration; it never outlives the attempt it describes. [reason]
  /// refines [code] (snapshot `errorReason`, see [VideoRemoteException.reason]);
  /// phones that predate it read the bare code.
  void reportError(String code, {String? reason}) {
    _playbackError = code;
    _playbackErrorReason = reason;
    _publish();
  }

  void _refresh() {
    final VideoRemotePlaybackBinding? binding = _binding;
    if (binding == null) {
      return;
    }
    final String identity = binding.identity();
    final List<VideoRemoteCue> next = binding.cues();
    if (identity != _identity) {
      _identity = identity;
      _lockedContext = null;
      _sessionId = '${_now().microsecondsSinceEpoch}_${++_serial}';
      _lookup = null;
      // A reported failure belongs to the session it was raised in.
      _playbackError = null;
      _playbackErrorReason = null;
      _subtitleVersion++;
      _cues = next;
      _cueMap = <String, VideoRemoteCue>{
        for (final VideoRemoteCue cue in next) cue.id: cue,
      };
    } else if (!identical(next, _cues)) {
      _subtitleVersion++;
      // Track/clock changes invalidate the draft and its resume permission.
      // Never schedule an asynchronous play that can overtake the next lookup.
      _lookup = null;
      _cues = next;
      _cueMap = <String, VideoRemoteCue>{
        for (final VideoRemoteCue cue in next) cue.id: cue,
      };
    }
  }

  void _changed() {
    // No phone subscribed: do not compute transcript views on every video tick.
    if (_core.owner == null) {
      return;
    }
    final String oldSession = _sessionId;
    final int oldVersion = _subtitleVersion;
    _refresh();
    final Map<String, Object?> state = _binding?.state() ?? <String, Object?>{};
    final bool immediate =
        oldSession != _sessionId ||
        oldVersion != _subtitleVersion ||
        state['playing'] != _lastState['playing'] ||
        state['speed'] != _lastState['speed'] ||
        // Volume has no periodic tick of its own: a paused player would
        // otherwise keep the phone's volume stale until the next change.
        state['volume'] != _lastState['volume'] ||
        // The word cursor moves with no player tick (see `caret`).
        state['caret'] != _lastState['caret'] ||
        state['controlRevision'] != _lastState['controlRevision'];
    if (immediate ||
        _lastPublish == null ||
        _now().difference(_lastPublish!) >= const Duration(seconds: 1)) {
      _publish();
    }
  }

  Map<String, Object?> _snapshot() => <String, Object?>{
    'available': _binding != null, 'revision': _core.revision,
    'sessionId': _sessionId, 'subtitleVersion': _subtitleVersion,
    'favoriteVersion': _favoriteVersion, 'title': _binding?.title() ?? '',
    if (_playbackError != null) 'error': _playbackError,
    if (_playbackError != null && _playbackErrorReason != null)
      'errorReason': _playbackErrorReason,
    // Public library identity only, never local paths or signed media URLs.
    'identity': _binding?.bookUid() ?? '', 'cueCount': _cues.length,
    'sectionIndex': _binding?.sectionIndex(),
    'capabilities': <String>[
      ...?_binding?.capabilities,
      if (_binding != null) videoRemoteCapabilityMineFreeze,
      if (_library != null) videoRemoteCapabilityOpenVideo,
      if (_library?.openDisc != null) videoRemoteCapabilityOpenDiscMenu,
    ],
    ...?_binding?.state(),
  };

  void _publish() {
    _lastState = _binding?.state() ?? <String, Object?>{};
    _lastPublish = _now();
    _core.publish('state', _snapshot());
  }

  VideoRemotePlaybackBinding _requireSession(Map<String, dynamic> body) {
    _refresh();
    final VideoRemotePlaybackBinding? binding = _binding;
    if (binding == null) {
      throw const VideoRemoteException(409, 'no_video');
    }
    if (body['sessionId'] != _sessionId) {
      throw const VideoRemoteException(409, 'session_changed');
    }
    if (body['subtitleVersion'] != _subtitleVersion) {
      throw const VideoRemoteException(409, 'subtitles_changed');
    }
    return binding;
  }

  VideoRemoteCue _requireCue(Map<String, dynamic> body) {
    final VideoRemoteCue? cue = _cueMap[body['cueId']];
    if (cue == null) {
      throw const VideoRemoteException(404, 'cue_missing');
    }
    return cue;
  }

  @override
  Future<Map<String, Object?>> handle(
    String operation,
    Map<String, dynamic> body,
    String peerId,
  ) async {
    if (operation == 'snapshot') {
      await _core.acquire(peerId);
      _favoriteSubscription ??= _favoriteChanges?.call().listen((void _) {
        _favoriteVersion++;
        final Future<void> Function()? changed = _binding?.favoritesChanged;
        if (changed != null) {
          unawaited(
            changed().catchError((Object error, StackTrace stack) {
              debugPrint(
                'Video remote favorite cache refresh failed: $error\n$stack',
              );
            }),
          );
        }
        _publish();
      });
      _refresh();
      return _snapshot();
    }
    await _core.assertOwner(peerId);
    if (operation == 'events') {
      return _core.events(
        _integer(body, 'afterRevision', 0),
        waitMs: _integer(body, 'waitMs', 25000).clamp(0, 25000),
      );
    }
    if (operation == 'subtitles') {
      _requireSession(body);
      final int offset = _integer(body, 'offset', 0).clamp(0, _cues.length);
      final int limit = _integer(body, 'limit', 200).clamp(1, 200);
      final List<FavoriteSentence> favorites = await _favorites().getAll();
      _requireSession(body);
      return <String, Object?>{
        'offset': offset,
        'total': _cues.length,
        'subtitleVersion': _subtitleVersion,
        'cues': _cues
            .skip(offset)
            .take(limit)
            .map(
              (VideoRemoteCue cue) => <String, Object?>{
                ...cue.toJson(),
                'favorited': favorites.any(
                  (FavoriteSentence favorite) => _matches(favorite, cue),
                ),
              },
            )
            .toList(),
      };
    }
    if (operation == 'favorites') {
      return _listFavorites(body);
    }
    if (operation == 'playbackOptions') {
      return _playbackOptions(body);
    }
    if (operation == 'library') {
      return _listLibrary(body);
    }
    if (operation == 'subtitleSearch') {
      return _searchSubtitles(body);
    }
    if (operation == 'episodeCover') {
      return _episodeCover(body);
    }
    if (operation == 'mineStatus') {
      final Object? taskId = body['taskId'];
      _RemoteMineTask? task = taskId is String ? _tasks[taskId] : null;
      if (task == null && body['requestId'] is String) {
        for (final _RemoteMineTask candidate in _tasks.values) {
          if (candidate.peerId == peerId &&
              candidate.requestId == body['requestId']) {
            task = candidate;
            break;
          }
        }
      }
      if (task == null || task.peerId != peerId) {
        throw const VideoRemoteException(404, 'task_missing');
      }
      return task.toJson();
    }
    if (!videoRemoteOperations.contains(operation)) {
      throw const VideoRemoteException(404, 'unknown_operation');
    }
    final String requestId = body['requestId'] is String
        ? body['requestId'] as String
        : '';
    final String fingerprint = _fingerprint(operation, body);
    if (operation == 'mine') {
      // Mining outlives the generic request journal. Preserve retry identity
      // while the accepted task is still available to mineStatus.
      for (final _RemoteMineTask task in _tasks.values) {
        if (task.peerId == peerId && task.requestId == requestId) {
          if (task.fingerprint != fingerprint) {
            throw const VideoRemoteException(409, 'request_id_conflict');
          }
          return task.toJson();
        }
      }
    }
    Future<Map<String, Object?>> run() async {
      // Queued commands revalidate their owner/session at execution time.
      await _core.assertOwner(peerId);
      final Map<String, Object?> result = await _mutate(
        operation,
        body,
        peerId,
      );
      // A successful controller operation supersedes an earlier failure.
      if (_playbackError != null) {
        _playbackError = null;
        _playbackErrorReason = null;
        _publish();
      }
      return result;
    }

    // A subtitle download (network, archive, alignment against the embedded
    // track) can take longer than the phone's request timeout; queued behind
    // it, play / pause / seek would stall just as long. The download runs
    // beside the queue and a phone retry with the same request ID joins it
    // instead of downloading again; only the apply step re-enters the queue,
    // after revalidating the session (see the `subtitleDownload` branch).
    final bool beside =
        operation == 'command' && body['action'] == 'subtitleDownload';
    return _core.runIdempotent(
      peerId,
      requestId,
      () => beside ? run() : _serialize(run),
      fingerprint: fingerprint,
    );
  }

  Future<Map<String, Object?>> _serialize(
    Future<Map<String, Object?>> Function() action,
  ) {
    final Future<Map<String, Object?>> result = _mutationTail.then(
      (_) => action(),
    );
    _mutationTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  Future<Map<String, Object?>> _mutate(
    String operation,
    Map<String, dynamic> body,
    String peerId,
  ) async {
    final int leaseGeneration = _core.leaseGeneration;
    if (operation == 'disconnect') {
      await _expireLookup(peerId);
      _core.release(peerId);
      return <String, Object?>{'ok': true};
    }
    if (operation == 'lookupEnd') {
      final _RemoteLookup? lookup = _lookup;
      if (lookup != null &&
          lookup.peerId == peerId &&
          body['contextId'] == lookup.id) {
        _lookup = null;
        // `resume: false`: the phone closed the dialog after mining with "close,
        // keep paused" (its dropLookupPauseMark), so the hold ends unresumed.
        await _resume(lookup, allowResume: body['resume'] != false);
      }
      return <String, Object?>{'ok': true};
    }
    if (operation == 'favoritesRemove') {
      final Object? ids = body['ids'];
      if (ids is! List ||
          ids.length > 200 ||
          ids.any((Object? id) => id is! String)) {
        throw const VideoRemoteException(400, 'invalid_favorites');
      }
      final FavoriteSentenceRepository repo = _favorites();
      final List<FavoriteSentence> all = await repo.getAll();
      for (final FavoriteSentence favorite in all) {
        if (favorite.source == kFavoriteSentenceSourceVideo &&
            ids.contains(favorite.id)) {
          await repo.removeById(favorite.id);
        }
      }
      _favoriteVersion++;
      _publish();
      return <String, Object?>{'ok': true, 'favoriteVersion': _favoriteVersion};
    }
    if (operation == 'openFavorite') {
      final List<FavoriteSentence> all = await _favorites().getAll();
      final FavoriteSentence favorite = all.firstWhere(
        (FavoriteSentence favorite) =>
            favorite.id == body['id'] &&
            favorite.source == kFavoriteSentenceSourceVideo,
        orElse: () => throw const VideoRemoteException(404, 'favorite_missing'),
      );
      final VideoRemotePlaybackBinding? binding = _binding;
      if (binding == null) {
        throw const VideoRemoteException(409, 'no_video');
      }
      _lookup = null;
      await binding.openFavorite(favorite);
      _refresh();
      _publish();
      return <String, Object?>{'ok': true};
    }
    if (operation == 'openVideo') {
      final VideoRemoteLibrary? library = _library;
      if (library == null) {
        throw const VideoRemoteException(409, videoRemoteActionUnsupported);
      }
      final Object? bookUid = body['bookUid'];
      if (bookUid is! String || bookUid.isEmpty) {
        throw const VideoRemoteException(400, 'invalid_argument');
      }
      final Future<void> Function(String bookUid)? openDisc = library.openDisc;
      if (body['discMenu'] == true && openDisc == null) {
        throw const VideoRemoteException(409, videoRemoteActionUnsupported);
      }
      // The outgoing page's lookup pause ends with the page; never resume it.
      _lookup = null;
      if (body['discMenu'] == true) {
        await openDisc!(bookUid);
      } else {
        await library.open(bookUid);
      }
      return <String, Object?>{'ok': true};
    }
    if (operation == 'closeVideo') {
      _refresh();
      final VideoRemotePlaybackBinding? binding = _binding;
      if (binding == null) throw const VideoRemoteException(409, 'no_video');
      // Only the video the phone is looking at; the subtitle version is not
      // checked, a reloaded subtitle does not make it another video.
      if (body['sessionId'] != _sessionId) {
        throw const VideoRemoteException(409, 'session_changed');
      }
      final Future<void> Function()? close = binding.close;
      if (close == null) {
        throw const VideoRemoteException(409, videoRemoteActionUnsupported);
      }
      // The closing page's lookup pause ends with the page; never resume it.
      _lookup = null;
      await close();
      return <String, Object?>{'ok': true};
    }
    if (operation == 'lookupContext') {
      return _lookupContext(_requireLookup(body, peerId), body);
    }
    if (operation == 'mine') {
      final String fingerprint = _fingerprint(operation, body);
      final _FrozenMine frozen = switch (body['frozenId']) {
        null => _freeze(_requireLookup(body, peerId)),
        final Object id => _requireFrozen(id, peerId),
      };
      final _RemoteLookup lookup = frozen.lookup;
      final Object? fields = body['fields'];
      if (fields is! Map<String, dynamic>) {
        throw const VideoRemoteException(400, 'invalid_fields');
      }
      if (_tasks.values.any(
        (_RemoteMineTask task) => task.status == 'running',
      )) {
        throw const VideoRemoteException(429, 'mining_busy');
      }
      // The original peer/request can query this task after the draft closes.
      final _RemoteMineTask task = _tasks.add(
        (ProcessLocalId id) => _RemoteMineTask(
          id.value,
          peerId,
          body['requestId'] as String,
          fingerprint,
        ),
      );
      final VideoRemotePlaybackBinding binding = lookup.binding;
      final Future<Map<String, Object?>> work =
          Future<Map<String, Object?>>.sync(
            () => binding.mine(frozen.cue, fields, frozen.selection),
          );
      unawaited(
        work.then<void>(
          (Map<String, Object?> result) {
            task.result = result;
            task.status = result['success'] == true ? 'succeeded' : 'failed';
            if (task.status == 'failed') {
              task.error = result['error']?.toString() ?? 'mining_failed';
            } else if (identical(_lookup, lookup) &&
                (body['frozenId'] == null ||
                    lookup.draft.revision == frozen.draftRevision)) {
              // Same as the desktop page: a landed card consumes the draft. One
              // changed since the submission already belongs to the next card.
              lookup.draft.clear();
            }
            _core.publish('mine', task.toJson());
          },
          onError: (Object error, StackTrace stack) {
            task.status = 'failed';
            task.error = error is VideoRemoteException
                ? error.code
                : 'mining_failed';
            debugPrint('Video remote mining failed: $error\n$stack');
            _core.publish('mine', task.toJson());
          },
        ),
      );
      return task.toJson();
    }
    final VideoRemotePlaybackBinding binding = _requireSession(body);
    if (operation == 'command') {
      final String action = body['action']?.toString() ?? '';
      if (!videoRemoteCommandActions.contains(action)) {
        throw const VideoRemoteException(400, 'invalid_action');
      }
      if (action == 'volume') {
        // Not a playback intent: an open lookup keeps its pause.
        final Future<void> Function(int)? setVolume = binding.setVolume;
        if (setVolume == null) {
          throw const VideoRemoteException(409, videoRemoteActionUnsupported);
        }
        final Object? volume = body['volume'];
        if (volume is! int || volume < 0 || volume > 100) {
          throw const VideoRemoteException(400, 'invalid_number');
        }
        await setVolume(volume);
        _publish();
        return <String, Object?>{'ok': true};
      }
      if (action == 'episode') {
        final List<VideoRemoteEpisode> Function()? episodes = binding.episodes;
        final Future<void> Function(int)? switchEpisode = binding.switchEpisode;
        if (episodes == null || switchEpisode == null) {
          throw const VideoRemoteException(409, videoRemoteActionUnsupported);
        }
        final Object? index = body['episodeIndex'];
        if (index is! int) {
          throw const VideoRemoteException(400, 'invalid_number');
        }
        if (!episodes().any((VideoRemoteEpisode e) => e.index == index)) {
          throw const VideoRemoteException(404, 'episode_missing');
        }
        _lookup = null;
        await switchEpisode(index);
        _refresh();
        _publish();
        return <String, Object?>{'ok': true};
      }
      if (action == 'subtitleTrack') {
        final Future<void> Function(String?)? select =
            binding.selectSubtitleTrack;
        if (binding.subtitleTracks == null || select == null) {
          throw const VideoRemoteException(409, videoRemoteActionUnsupported);
        }
        final Object? trackId = body['trackId'];
        if (trackId != null && (trackId is! String || trackId.isEmpty)) {
          throw const VideoRemoteException(400, 'invalid_argument');
        }
        _lookup = null;
        await select(trackId as String?);
        _refresh();
        _publish();
        return <String, Object?>{'ok': true};
      }
      if (action == 'subtitleDownload') {
        final Future<VideoRemoteSubtitleApply> Function(String)? download =
            binding.downloadSubtitle;
        if (binding.searchSubtitles == null || download == null) {
          throw const VideoRemoteException(409, videoRemoteActionUnsupported);
        }
        final Object? candidateId = body['candidateId'];
        if (candidateId is! String || candidateId.isEmpty) {
          throw const VideoRemoteException(400, 'invalid_argument');
        }
        // The download runs beside the queue (see [handle]); the apply joins
        // it, so it is ordered after any episode switch / track change the
        // phone sent meanwhile, and is refused when the session it was
        // downloaded for is gone.
        final VideoRemoteSubtitleApply apply = await download(candidateId);
        return _serialize(() async {
          await _core.assertOwner(peerId);
          _refresh();
          if (!identical(binding, _binding) ||
              body['sessionId'] != _sessionId) {
            throw const VideoRemoteException(409, 'session_changed');
          }
          // Applying a subtitle replaces the cue list the lookup is bound to.
          _lookup = null;
          await apply();
          _refresh();
          _publish();
          return <String, Object?>{'ok': true};
        });
      }
      if (action == 'seekStep') {
        final Future<void> Function({
          required bool forward,
          required bool long,
        })?
        seekStep = binding.seekStep;
        if (seekStep == null) {
          throw const VideoRemoteException(409, videoRemoteActionUnsupported);
        }
        final Object? step = body['step'];
        final Object? size = body['size'];
        if (step is! String ||
            !videoRemoteSeekSteps.contains(step) ||
            size is! String ||
            !videoRemoteSeekStepSizes.contains(size)) {
          throw const VideoRemoteException(400, 'invalid_argument');
        }
        _lookup = null; // Explicit playback intent supersedes automatic resume.
        await seekStep(forward: step == 'forward', long: size == 'long');
        _publish();
        return <String, Object?>{'ok': true};
      }
      if (action == 'caret') {
        final Future<String> Function(String)? caret = binding.caret;
        if (caret == null) {
          throw const VideoRemoteException(409, videoRemoteActionUnsupported);
        }
        final Object? step = body['caret'];
        if (step is! String || !videoRemoteCaretActions.contains(step)) {
          throw const VideoRemoteException(400, 'invalid_argument');
        }
        final Object? count = body['count'] ?? 1;
        if (count is! int ||
            count < 1 ||
            count > videoRemoteCaretMaxCount ||
            (count > 1 && !videoRemoteCaretMoves.contains(step))) {
          throw const VideoRemoteException(400, 'invalid_number');
        }
        // The phone's own lookup (if any) is untouched: the cursor works on
        // the computer screen, the pause it takes is the page's own.
        String surface = await caret(step);
        for (int i = 1; i < count && surface != 'none'; i++) {
          surface = await caret(step);
        }
        _publish();
        return <String, Object?>{'ok': true, 'caret': surface};
      }
      _lookup = null; // Explicit playback intent supersedes automatic resume.
      final Map<String, dynamic> command = <String, dynamic>{};
      if (action == 'seekCue') {
        final VideoRemoteCue cue = _requireCue(body);
        command['positionMs'] = (cue.startMs + cue.delayMs).clamp(0, 1 << 30);
      } else if (action == 'seek') {
        command['positionMs'] = _integer(
          body,
          'positionMs',
          0,
        ).clamp(0, 1 << 30);
      }
      await binding.command(action, command);
      _publish();
      return <String, Object?>{'ok': true};
    }
    final VideoRemoteCue cue = _requireCue(body);
    if (operation == 'lookupBegin') {
      final _RemoteLookup? previous = _lookup;
      // Switching rows with the dialog open names the lookup it replaces: its
      // pause is handed over as is, never resumed and paused again (that gap
      // leaks a network round trip of audio and picture on the desktop).
      // Without the field (older phones) the previous lookup ends as before.
      _RemoteLookup? handedOver;
      if (previous != null) {
        _lookup = null;
        if (body['replaceContextId'] == previous.id &&
            previous.peerId == peerId) {
          if (await _reclaimPause(previous)) {
            handedOver = previous;
          } else {
            // Someone at the desktop took over: the old lookup's hold ends
            // without a resume, and the new lookup starts from what is there.
            binding.lookupHolds.release(
              PlaybackHoldReason.remoteLookup,
              resume: false,
            );
          }
        } else {
          await _resume(previous);
        }
        await _core.assertOwner(peerId);
        _requireLease(peerId, leaseGeneration);
        _requireSession(body);
      }
      final Map<String, Object?> before = binding.state();
      // The lookup holds playback in the player's hold set (pausing it when it
      // is playing and "Pause on lookup" is on; with it off only a passive
      // hold, BUG-5934). A handed-over lookup already holds it.
      final bool pause = handedOver?.holdsPlayback ?? _pauseOnLookup();
      if (handedOver == null &&
          binding.lookupHolds.acquire(
            PlaybackHoldReason.remoteLookup,
            pause: pause,
          )) {
        await binding.lookupHoldsSettled();
        // The lookup's own pause moves the revision by exactly one. Anything
        // more happened at the desktop while the pause was in flight: the
        // pause is that person's now, and the lookup will not resume it.
        if (_controlRevision(binding.state()) != _controlRevision(before) + 1) {
          binding.lookupHolds.surrender();
        }
      }
      final int control = _controlRevision(binding.state());
      final _RemoteLookup lookup = _lookupIds.add(
        (ProcessLocalId id) => _RemoteLookup(
          id.value,
          peerId,
          body['sessionId'] as String,
          body['subtitleVersion'] as int,
          binding,
          cue,
          control,
          handedOver != null
              ? handedOver.pausedAtMs
              : (before['positionMs'] as num?)?.toInt(),
          holdsPlayback: pause,
          draft: switch (_lockedContext) {
            (peerId: final String owner, draft: final MiningSentenceDraft draft)
                when owner == peerId && draft.isLocked =>
              draft..clear(),
            _ => MiningSentenceDraft(),
          },
        ),
      );
      try {
        await _core.assertOwner(peerId);
        _requireLease(peerId, leaseGeneration);
        _requireSession(body);
        if (!identical(binding, _binding)) {
          throw const VideoRemoteException(409, 'session_changed');
        }
      } catch (_) {
        // Expiry/host stop can clean up before an in-flight pause completes.
        // Undo only that pause, subject to the same local intent safeguards.
        await _resume(lookup);
        rethrow;
      }
      _lookup = lookup;
      _publish();
      return <String, Object?>{
        'contextId': lookup.id,
        'cue': cue.toJson(),
        'sentence': cue.mineText,
        'contextLocked': lookup.draft.isLocked,
      };
    }
    if (operation == 'favoriteSet') {
      if (body['favorited'] is! bool) {
        throw const VideoRemoteException(400, 'invalid_favorite');
      }
      final FavoriteSentenceRepository repo = _favorites();
      final List<FavoriteSentence> all = await repo.getAll();
      await _core.assertOwner(peerId);
      _requireLease(peerId, leaseGeneration);
      _requireSession(body);
      if (!identical(binding, _binding)) {
        throw const VideoRemoteException(409, 'session_changed');
      }
      final List<FavoriteSentence> matches = all
          .where((FavoriteSentence favorite) => _matches(favorite, cue))
          .toList();
      if (body['favorited'] == true && matches.isEmpty) {
        final ({String bookUid, int ms}) anchor = binding.anchorOf(cue.startMs);
        final SubtitleTrackTexts? tracks = binding.favoriteSubtitleTracks?.call(
          cue,
        );
        await repo.add(
          FavoriteSentence(
            text: cue.text,
            bookTitle: binding.title(),
            createdAt: _now(),
            bookKey: anchor.bookUid,
            sectionIndex: binding.sectionIndex(),
            normCharOffset: anchor.ms,
            normCharLength: cue.endMs - cue.startMs,
            source: kFavoriteSentenceSourceVideo,
            // Same statistics-day key as every other favorite write
            // (the active profile's `StatCalendar`), honouring its day reset.
            dateKey: (await repo.resolveStatCalendar()).dateKeyOf(_now()),
            originSourceId: binding.originSourceId?.call(),
            originLocator: binding.originLocator?.call(anchor.bookUid),
            primarySubtitle: tracks?.primary,
            secondarySubtitle: tracks?.secondary,
          ),
        );
      } else if (body['favorited'] == false) {
        for (final FavoriteSentence favorite in matches) {
          await repo.removeById(favorite.id);
        }
      }
      _favoriteVersion++;
      _publish();
      return <String, Object?>{
        'favorited': body['favorited'],
        'favoriteVersion': _favoriteVersion,
      };
    }
    throw const VideoRemoteException(404, 'unknown_operation');
  }

  /// `playbackOptions`: the lists behind the phone's episode and subtitle-track
  /// pickers. Re-validated after the (possibly slow) track enumeration so a
  /// list never describes a session the phone no longer sees.
  Future<Map<String, Object?>> _playbackOptions(
    Map<String, dynamic> body,
  ) async {
    final VideoRemotePlaybackBinding binding = _requireSession(body);
    final List<VideoRemoteSubtitleOption> tracks =
        await binding.subtitleTracks?.call() ??
        const <VideoRemoteSubtitleOption>[];
    if (!identical(binding, _requireSession(body))) {
      throw const VideoRemoteException(409, 'session_changed');
    }
    final List<VideoRemoteEpisode> episodes =
        binding.episodes?.call() ?? const <VideoRemoteEpisode>[];
    return <String, Object?>{
      'episodes': <Map<String, Object?>>[
        for (final VideoRemoteEpisode episode in episodes) episode.toJson(),
      ],
      'subtitleTracks': <Map<String, Object?>>[
        for (final VideoRemoteSubtitleOption track in tracks) track.toJson(),
      ],
      'subtitleOff': !tracks.any(
        (VideoRemoteSubtitleOption track) => track.selected,
      ),
    };
  }

  /// `subtitleSearch`: online subtitles for the playing video. Re-validated
  /// after the (slow, networked) search like [_playbackOptions].
  Future<Map<String, Object?>> _searchSubtitles(
    Map<String, dynamic> body,
  ) async {
    final VideoRemotePlaybackBinding binding = _requireSession(body);
    final Future<VideoRemoteOnlineSubtitleSearch> Function(String?, int?)?
    search = binding.searchSubtitles;
    if (search == null || binding.downloadSubtitle == null) {
      throw const VideoRemoteException(409, videoRemoteActionUnsupported);
    }
    final Object? query = body['query'];
    if (query != null && (query is! String || query.length > 200)) {
      throw const VideoRemoteException(400, 'invalid_argument');
    }
    final Object? episode = body['episode'];
    if (episode != null && (episode is! int || episode < 0)) {
      throw const VideoRemoteException(400, 'invalid_number');
    }
    final VideoRemoteOnlineSubtitleSearch result = await search(
      query as String?,
      episode as int?,
    );
    if (!identical(binding, _requireSession(body))) {
      throw const VideoRemoteException(409, 'session_changed');
    }
    return result.toJson();
  }

  /// `episodeCover`: a small preview of one episode's cover for the phone's
  /// episode picker. Re-validated after the (possibly networked) fetch like
  /// [_playbackOptions].
  Future<Map<String, Object?>> _episodeCover(Map<String, dynamic> body) async {
    final VideoRemotePlaybackBinding binding = _requireSession(body);
    final Future<Uint8List?> Function(int)? cover = binding.episodeCover;
    if (cover == null) {
      throw const VideoRemoteException(409, videoRemoteActionUnsupported);
    }
    final Object? index = body['episodeIndex'];
    if (index is! int || index < 0) {
      throw const VideoRemoteException(400, 'invalid_number');
    }
    final Uint8List? bytes = await cover(index);
    if (!identical(binding, _requireSession(body))) {
      throw const VideoRemoteException(409, 'session_changed');
    }
    final VideoRemoteCoverPreview? preview = bytes == null
        ? null
        : await videoRemoteCoverPreview(bytes);
    if (preview == null) {
      throw const VideoRemoteException(404, 'cover_missing');
    }
    return <String, Object?>{
      'mime': preview.mime,
      'data': base64Encode(preview.bytes),
    };
  }

  /// The open lookup [body] names, still bound to the current session and
  /// subtitle version; anything else is `lookup_expired`.
  _RemoteLookup _requireLookup(Map<String, dynamic> body, String peerId) {
    final _RemoteLookup? lookup = _lookup;
    _refresh();
    if (lookup == null ||
        lookup != _lookup ||
        lookup.peerId != peerId ||
        lookup.id != body['contextId'] ||
        lookup.sessionId != _sessionId ||
        lookup.subtitleVersion != _subtitleVersion) {
      throw const VideoRemoteException(409, 'lookup_expired');
    }
    return lookup;
  }

  /// What a card of [lookup] would be cut from right now; later lookups and
  /// context edits cannot reach it.
  _FrozenMine _freeze(_RemoteLookup lookup) => _FrozenMine(
    lookup: lookup,
    cue: lookup.mineCue,
    selection: _selection(lookup),
    draftRevision: lookup.draft.revision,
  );

  /// The input frozen at submission. The lookup may be over by now, only the
  /// video must still be the same one.
  _FrozenMine _requireFrozen(Object id, String peerId) {
    _refresh();
    final _FrozenMine? frozen = id is String ? _frozenMines[id] : null;
    if (frozen == null ||
        frozen.lookup.peerId != peerId ||
        frozen.lookup.sessionId != _sessionId ||
        !identical(frozen.lookup.binding, _binding)) {
      throw const VideoRemoteException(409, 'lookup_expired');
    }
    return frozen;
  }

  /// `lookupContext`: the desktop page's "adjust context" draft, kept per
  /// lookup so it dies with the lookup (session / subtitle change, lookupEnd).
  Future<Map<String, Object?>> _lookupContext(
    _RemoteLookup lookup,
    Map<String, dynamic> body,
  ) async {
    final Object? action = body['action'];
    if (action is! String ||
        !videoRemoteLookupContextActions.contains(action)) {
      throw const VideoRemoteException(400, 'invalid_action');
    }
    final MiningSentenceDraft draft = lookup.draft;
    bool? played;
    ProcessLocalId? frozenId;
    switch (action) {
      case 'freeze':
        frozenId = _frozenMines.put(_freeze(lookup));
      case 'set':
        _setContext(
          lookup,
          math.max(0, _integer(body, 'prev', 0)),
          math.max(0, _integer(body, 'next', 0)),
        );
      case 'edit':
        final Object? text = body['text'];
        if (text is! String ||
            !draft.editSentence(
              slot: _slot(body, allowCurrent: true),
              index: _integer(body, 'index', 0),
              text: text,
            )) {
          throw const VideoRemoteException(400, 'invalid_argument');
        }
      case 'remove':
        final Object? removed = body['removed'];
        if (removed is! bool ||
            !draft.setSentenceRemoved(
              slot: _slot(body, allowCurrent: false),
              index: _integer(body, 'index', 0),
              removed: removed,
            )) {
          throw const VideoRemoteException(400, 'invalid_argument');
        }
      case 'clear':
        draft.clear();
      case 'lock':
        final Object? locked = body['locked'];
        if (locked is! bool) {
          throw const VideoRemoteException(400, 'invalid_argument');
        }
        if (locked) {
          draft.lock(
            MiningDraftSentence(
              sentence: lookup.cue.mineText,
              audioRange: _cueSpan(lookup.cue),
            ),
            anchor: lookup.cue,
          );
          _lockedContext = (peerId: lookup.peerId, draft: draft);
        } else {
          draft.unlock();
          _lockedContext = null;
        }
      case 'previewAudio':
        lookup.previewed = true;
        final VideoRemoteMineSelection selection = _selection(lookup);
        final Future<bool> Function(VideoRemoteCue, int, int)? preview =
            lookup.binding.previewAudio;
        try {
          await _borrowPlayback(lookup);
          played =
              preview != null &&
              selection.endMs > selection.startMs &&
              await preview(lookup.mineCue, selection.startMs, selection.endMs);
        } finally {
          _adoptAudition(lookup);
        }
      case 'stopAudio':
        lookup.previewed = true;
        final Future<void> Function()? stop = lookup.binding.stopAudio;
        try {
          await _borrowPlayback(lookup);
          if (stop != null) {
            await stop();
          } else {
            await lookup.binding.command('pause', <String, dynamic>{});
          }
        } finally {
          _adoptAudition(lookup);
        }
        played = false;
    }
    return <String, Object?>{
      ...buildSentenceContextPreview(
        draft: draft,
        current: lookup.cue.mineText,
      ),
      if (played != null) 'played': played,
      'frozenId': ?frozenId?.value,
    };
  }

  static AudioPlaybackRange _cueSpan(VideoRemoteCue cue) => AudioPlaybackRange(
    audioFileIndex: 0,
    startMs: cue.startMs,
    endMs: cue.endMs,
  );

  /// The desktop page's "N rows before / after" rule
  /// (`_setSentenceContextToDraft`) over the rows the phone lists: the
  /// anchor's own track in time order, replacing the previous selection.
  /// Rows of one split sentence ([VideoRemoteCue.sentenceKey]) count once, so
  /// "1 before" never picks the other line of the anchor's own sentence.
  void _setContext(_RemoteLookup lookup, int prevCount, int nextCount) {
    final Set<String> seen = <String>{};
    final List<VideoRemoteCue> rows = <VideoRemoteCue>[
      for (final VideoRemoteCue cue in _cues)
        if (cue.track == lookup.cue.track && seen.add(cue.sentenceKey)) cue,
    ];
    final int idx = rows.indexWhere(
      (VideoRemoteCue cue) => cue.sentenceKey == lookup.cue.sentenceKey,
    );
    if (idx < 0) {
      lookup.draft.setContext();
      return;
    }
    MiningDraftSentence entry(VideoRemoteCue cue) =>
        MiningDraftSentence(sentence: cue.mineText, audioRange: _cueSpan(cue));
    final int prevStart = math.max(0, idx - prevCount);
    final int nextEnd = math.min(rows.length, idx + 1 + nextCount);
    lookup.draft.setContext(
      prev: <MiningDraftSentence>[
        for (int i = prevStart; i < idx; i++) entry(rows[i]),
      ],
      next: <MiningDraftSentence>[
        for (int i = idx + 1; i < nextEnd; i++) entry(rows[i]),
      ],
    );
  }

  /// Card text and span from the draft, composed like the desktop page's
  /// `_resolveVideoMiningRange`.
  VideoRemoteMineSelection _selection(_RemoteLookup lookup) {
    final VideoRemoteCue cue = lookup.cue;
    final MiningSentenceDraft draft = lookup.draft;
    final AudioPlaybackRange? range = draft.composeAudioRange(_cueSpan(cue));
    final bool adjusted = !draft.isEmpty || draft.currentSentenceEdit != null;
    final String merged = draft.composeText(cue.mineText);
    return VideoRemoteMineSelection(
      sentence: adjusted ? merged : cue.mineText,
      cueSentence: draft.isEmpty ? cue.mineText : merged,
      startMs: range?.startMs ?? cue.startMs,
      endMs: range?.endMs ?? cue.endMs,
      adjusted: adjusted,
    );
  }

  void _requireLease(String peerId, int leaseGeneration) {
    if (_core.owner != peerId || _core.leaseGeneration != leaseGeneration) {
      throw const VideoRemoteException(409, 'controller_lease_lost');
    }
  }

  bool _matches(FavoriteSentence favorite, VideoRemoteCue cue) {
    final VideoRemotePlaybackBinding? binding = _binding;
    if (binding == null) return false;
    final ({String bookUid, int ms}) anchor = binding.anchorOf(cue.startMs);
    return favorite.source == kFavoriteSentenceSourceVideo &&
        favorite.bookKey == anchor.bookUid &&
        favorite.text == cue.text &&
        (favorite.sectionIndex == null ||
            favorite.sectionIndex == binding.sectionIndex()) &&
        (favorite.normCharOffset == null ||
            favorite.normCharOffset == anchor.ms);
  }

  Future<Map<String, Object?>> _listLibrary(Map<String, dynamic> body) async {
    final VideoRemoteLibrary? library = _library;
    if (library == null) {
      throw const VideoRemoteException(409, videoRemoteActionUnsupported);
    }
    final String query = body['query']?.toString() ?? '';
    final List<VideoRemoteLibraryItem> all = filterByMediaSearch(
      await library.list(),
      query,
      (VideoRemoteLibraryItem item) => <String>[
        item.title,
        if (item.collection != null) item.collection!,
      ],
    );
    final int offset = _integer(body, 'offset', 0).clamp(0, all.length);
    final int limit = _integer(body, 'limit', 100).clamp(1, 200);
    return <String, Object?>{
      'total': all.length,
      'offset': offset,
      'currentBookUid': _binding?.bookUid(),
      // Cover versions only for the page being sent: a stat per row of the
      // whole library on every search keystroke is slow on network drives.
      'items': await Future.wait(
        all
            .skip(offset)
            .take(limit)
            .map(
              (VideoRemoteLibraryItem item) async => item.toJson(
                coverVersion: await videoRemoteCoverVersion(item.coverPath),
              ),
            ),
      ),
    };
  }

  Future<Map<String, Object?>> _listFavorites(Map<String, dynamic> body) async {
    final String query = (body['query']?.toString() ?? '').toLowerCase();
    final List<FavoriteSentence> all = (await _favorites().getAll())
        .where(
          (FavoriteSentence favorite) =>
              favorite.source == kFavoriteSentenceSourceVideo &&
              (body['currentOnly'] != true ||
                  (favorite.bookKey == _binding?.bookUid() &&
                      (favorite.sectionIndex == null ||
                          favorite.sectionIndex ==
                              _binding?.sectionIndex()))) &&
              (query.isEmpty ||
                  favorite.text.toLowerCase().contains(query) ||
                  favorite.bookTitle.toLowerCase().contains(query)),
        )
        .toList();
    final int offset = _integer(body, 'offset', 0).clamp(0, all.length);
    final int limit = _integer(body, 'limit', 200).clamp(1, 200);
    return <String, Object?>{
      'total': all.length,
      'favoriteVersion': _favoriteVersion,
      'items': all
          .skip(offset)
          .take(limit)
          .map(
            (FavoriteSentence favorite) => <String, Object?>{
              'id': favorite.id,
              'text': favorite.text,
              'title': favorite.bookTitle,
              'bookUid': favorite.bookKey,
              'sectionIndex': favorite.sectionIndex,
              'startMs': favorite.normCharOffset,
            },
          )
          .toList(),
    };
  }

  Future<void> _expireLookup(String peerId) async {
    await _favoriteSubscription?.cancel();
    _favoriteSubscription = null;
    final _RemoteLookup? lookup = _lookup;
    if (lookup == null || lookup.peerId != peerId) {
      return;
    }
    _lookup = null;
    await _resume(lookup);
  }

  /// Ends [lookup]: lets go of the playback it held. Whether playback then
  /// resumes is the hold set's call (it paused a playing player, and no other
  /// source still holds it); here only the lookup's own veto applies: someone
  /// at the desktop took over since ([_reclaimPause]), or playback is running
  /// again for a reason that is not the lookup's audition. [allowResume] false
  /// is the phone's own veto (mined, "close, keep paused"): the hold is let go
  /// either way, playback just stays paused.
  Future<void> _resume(_RemoteLookup lookup, {bool allowResume = true}) async {
    final bool owned = await _reclaimPause(lookup);
    final VideoRemotePlaybackBinding binding = lookup.binding;
    // An audition was stopped and rewound by [_reclaimPause]; otherwise the
    // desktop must still be paused exactly as the lookup left it.
    final bool resume =
        allowResume &&
        owned &&
        (lookup.previewed || binding.state()['playing'] == false);
    if (binding.lookupHolds.release(
      PlaybackHoldReason.remoteLookup,
      resume: resume,
    )) {
      await binding.lookupHoldsSettled();
      _publish();
    }
  }

  /// Whether the desktop is still the way [lookup] left it: same session and
  /// no local playback intent since (`controlRevision` equals the lookup's
  /// baseline, see [_RemoteLookup.controlRevision]). Anything else (someone at
  /// the desktop dragged, played or paused) belongs to that person and is
  /// left alone. While it is still owned and the phone auditioned audio, the
  /// audition is undone: a still-running one is stopped and the playhead goes
  /// back to where the lookup paused it.
  Future<bool> _reclaimPause(_RemoteLookup lookup) async {
    _refresh();
    if (!identical(lookup.binding, _binding) ||
        lookup.sessionId != _sessionId ||
        lookup.subtitleVersion != _subtitleVersion ||
        lookup.binding.identity() != _identity) {
      return false;
    }
    final VideoRemotePlaybackBinding binding = lookup.binding;
    if (_controlRevision(binding.state()) != lookup.controlRevision) {
      return false;
    }
    if (!lookup.previewed) return true;
    if (binding.state()['playing'] == true) {
      final Future<void> Function()? stop = binding.stopAudio;
      if (stop != null) {
        await stop();
      } else {
        await binding.command('pause', <String, dynamic>{});
      }
    }
    final int? pausedAt = lookup.pausedAtMs;
    if (pausedAt != null) {
      await binding.command('seek', <String, dynamic>{'positionMs': pausedAt});
    }
    _publish();
    return true;
  }

  /// The audition's own seek / play / stop are the lookup's, not a local
  /// intent: move the lookup's baseline past them. The span-end stop that
  /// follows later is automatic and does not move the revision (see
  /// `VideoPlayerController.remoteControlRevision`), so any change after this
  /// point is someone at the desktop.
  void _adoptAudition(_RemoteLookup lookup) {
    lookup.controlRevision = _controlRevision(lookup.binding.state());
  }

  /// An audition borrows the desktop player (it seeks, plays and stops it). A
  /// lookup begun with "Pause on lookup" off left the video playing under a
  /// passive hold; before its first audition it takes the hold for real:
  /// pauses a playing video (owing the resume) and records the playhead there,
  /// so closing puts the video back and plays on exactly as with the setting
  /// on ([_reclaimPause], [_resume]). The caller's [_adoptAudition] moves the
  /// baseline past this pause.
  Future<void> _borrowPlayback(_RemoteLookup lookup) async {
    if (lookup.holdsPlayback) return;
    lookup.holdsPlayback = true;
    final VideoRemotePlaybackBinding binding = lookup.binding;
    lookup.pausedAtMs = (binding.state()['positionMs'] as num?)?.toInt();
    if (binding.lookupHolds.acquire(
      PlaybackHoldReason.remoteLookup,
      pause: true,
    )) {
      await binding.lookupHoldsSettled();
    }
  }

  Future<void> dispose() async {
    await releaseController();
    _binding?.removeListener(_changed);
    _binding = null;
    _syncControlled();
    _core.dispose();
  }

  /// Hosting can be stopped and restarted while the local player stays open.
  Future<void> releaseController() async {
    final String? owner = _core.owner;
    if (owner == null) {
      return;
    }
    await _expireLookup(owner);
    _core.release(owner);
  }
}

SentenceContextSlot _slot(
  Map<String, dynamic> body, {
  required bool allowCurrent,
}) {
  switch (body['slot']) {
    case 'prev':
      return SentenceContextSlot.prev;
    case 'next':
      return SentenceContextSlot.next;
    case 'current' when allowCurrent:
      return SentenceContextSlot.current;
  }
  throw const VideoRemoteException(400, 'invalid_argument');
}

int _controlRevision(Map<String, Object?> state) =>
    (state['controlRevision'] as num?)?.toInt() ?? 0;

int _integer(Map<String, dynamic> body, String key, int fallback) {
  final Object? value = body[key];
  if (value == null) {
    return fallback;
  }
  if (value is! int) {
    throw const VideoRemoteException(400, 'invalid_number');
  }
  return value;
}

Object? _canonical(Object? value) {
  if (value is Map<String, dynamic>) {
    final List<String> keys = value.keys.toList()..sort();
    return <String, Object?>{
      for (final String key in keys) key: _canonical(value[key]),
    };
  }
  if (value is List) {
    return value.map(_canonical).toList();
  }
  return value;
}

String _fingerprint(String operation, Map<String, dynamic> body) => sha256
    .convert(utf8.encode(jsonEncode(<Object?>[operation, _canonical(body)])))
    .toString();

/// The hold set of a player that has no other pause source: pause / resume go
/// out as the binding's own commands.
final class _StandaloneLookupHolds {
  _StandaloneLookupHolds(VideoRemotePlaybackBinding binding) {
    holds = PlaybackHoldSet(
      CallbackPlaybackHoldTarget(
        isPlaying: () => binding.state()['playing'] == true,
        pause: () => settled = binding.command('pause', <String, dynamic>{}),
        resume: () => settled = binding.command('play', <String, dynamic>{}),
      ),
    );
  }

  late final PlaybackHoldSet holds;

  /// The command the set last issued.
  Future<void> settled = Future<void>.value();
}

final class _RemoteLookup {
  _RemoteLookup(
    this.id,
    this.peerId,
    this.sessionId,
    this.subtitleVersion,
    this.binding,
    this.cue,
    this.controlRevision,
    this.pausedAtMs, {
    required this.holdsPlayback,
    required this.draft,
  });
  final String id, peerId, sessionId;
  final int subtitleVersion;
  final VideoRemotePlaybackBinding binding;
  final VideoRemoteCue cue;

  /// The desktop's `controlRevision` as this lookup last left it: right after
  /// its own pause, then after each audition action
  /// ([VideoRemoteHost._adoptAudition]). A different revision at close means a
  /// local playback intent, which cancels both resuming and the post-audition
  /// restore.
  int controlRevision;

  /// Desktop playhead before the lookup chain paused it (null if the binding
  /// reports none). A handed-over lookup keeps its predecessor's value. A
  /// lookup that began without pausing ("Pause on lookup" off) moves it to the
  /// playhead where its first audition takes the player
  /// ([VideoRemoteHost._borrowPlayback]).
  int? pausedAtMs;

  /// The lookup chain holds playback for real (it pauses, and owes the resume)
  /// rather than only passively: from `lookupBegin` with "Pause on lookup" on,
  /// otherwise from the first audition. A handed-over lookup keeps its
  /// predecessor's value.
  bool holdsPlayback;

  /// Set once the phone auditions audio (`previewAudio` / `stopAudio`). Those
  /// seeks and plays move the playhead, so closing puts back the pre-lookup
  /// playhead ([VideoRemoteHost._reclaimPause]) instead of leaving it at the
  /// span end.
  bool previewed = false;

  /// This lookup's sentence-context draft (`lookupContext`).
  final MiningSentenceDraft draft;

  /// The row a card's span is measured on (its track's delay and padding): the
  /// row the context was locked at, otherwise the looked-up row.
  VideoRemoteCue get mineCue => switch (draft.lockedAnchor) {
    final VideoRemoteCue locked => locked,
    _ => cue,
  };
}

/// What one remote card is cut from ([VideoRemoteHost._freeze]).
final class _FrozenMine {
  const _FrozenMine({
    required this.lookup,
    required this.cue,
    required this.selection,
    required this.draftRevision,
  });

  final _RemoteLookup lookup;
  final VideoRemoteCue cue;
  final VideoRemoteMineSelection selection;
  final int draftRevision;
}

final class _RemoteMineTask {
  _RemoteMineTask(this.id, this.peerId, this.requestId, this.fingerprint);
  final String id, peerId, requestId, fingerprint;
  String status = 'running';
  Map<String, Object?>? result;
  String? error;
  Map<String, Object?> toJson() => <String, Object?>{
    'taskId': id,
    'status': status,
    if (result != null) 'result': result,
    if (error != null) 'error': error,
  };
}
