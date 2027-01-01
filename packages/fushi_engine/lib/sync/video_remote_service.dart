/// Application-owned video player adapter. The engine has no player dependency.
abstract interface class VideoRemoteService {
  Future<Map<String, Object?>> handle(
    String operation,
    Map<String, dynamic> body,
    String peerId,
  );
}

final class VideoRemoteException implements Exception {
  const VideoRemoteException(this.status, this.code, {this.reason});

  final int status;
  final String code;

  /// Optional refinement of [code], sent next to it as `reason` in the error
  /// body (and as `errorReason` on the snapshot for asynchronous failures).
  /// The code itself never changes, so phones that predate a reason still
  /// read the failure they always knew; newer phones word the reason (e.g.
  /// [videoRemoteFavoriteSourceReasons] for `favorite_source_unavailable`).
  final String? reason;

  @override
  String toString() => reason == null
      ? 'VideoRemoteException($status, $code)'
      : 'VideoRemoteException($status, $code, $reason)';
}

/// The failure code of `openFavorite` when the favorite's video cannot be
/// opened on the computer. Its `reason` says why (one of
/// [videoRemoteFavoriteSourceReasons]); hosts that predate the reasons send
/// the bare code.
const String videoRemoteFavoriteSourceUnavailable =
    'favorite_source_unavailable';

/// Every `reason` a host may attach to [videoRemoteFavoriteSourceUnavailable].
/// Phones map unknown reasons (a newer host) to the generic text of the code.
const Set<String> videoRemoteFavoriteSourceReasons = <String>{
  // The favorite has no video key.
  'no_link',
  // A library row whose local file is gone.
  'local_file_missing',
  // The favorite's episode is past the end of the playing video's episodes.
  'episode_missing',
  // An old favorite that recorded no source, and no signed-in source has it.
  'origin_unknown',
  // Media server: not signed in / item gone / unreachable.
  'server_signed_out',
  'server_item_missing',
  'server_unreachable',
  // Interconnect peer: interconnect off or not paired / peer offline / the
  // peer's library no longer has the video.
  'peer_unavailable',
  'peer_offline',
  'peer_item_missing',
  // Cloud backup: off or switched to another cloud / unreachable / gone /
  // a cloud that cannot stream (FTP).
  'cloud_unavailable',
  'cloud_unreachable',
  'cloud_item_missing',
  // Online video source: the extension is not installed or disabled / this
  // device cannot run online video sources (the iOS store build, or no
  // extension runtime on the platform).
  'online_source_missing',
  'online_source_unsupported',
  // A source that has no way back (pasted stream URL, music MV, an online
  // source favorite from before the work was recorded).
  'not_reopenable',
  // The video opened on the computer but its stream failed to play.
  'playback_failed',
  // The player in front (a web page) can only jump within its own video.
  'other_video',
};

/// Error code returned (HTTP 500) when the adapter fails with an unexpected
/// exception. Expected failures carry their own [VideoRemoteException.code].
const String videoRemoteInternalError = 'internal_error';

const Set<String> videoRemoteOperations = <String>{
  'snapshot',
  'events',
  'subtitles',
  'command',
  // `{sessionId, subtitleVersion, cueId, requestId, replaceContextId?}`.
  // `replaceContextId` names the open lookup this one replaces (the phone
  // switched rows with the dialog open): the host hands that lookup's pause
  // over instead of resuming and pausing again. Hosts that predate the field
  // ignore it and end the open lookup first, which is the old behaviour.
  'lookupBegin',
  // `{contextId, requestId, resume?}`. `resume: false` (the phone mined and the
  // user's "after mining" choice is "close, keep paused") lets go of the
  // lookup's pause without resuming. Hosts that predate the field ignore it and
  // resume as before.
  'lookupEnd',
  // Sentence context of the open lookup (the desktop video page's "adjust
  // context" draft): body `{contextId, requestId, action, ...}`, see
  // [videoRemoteLookupContextActions].
  'lookupContext',
  'mine',
  'mineStatus',
  'favorites',
  'favoriteSet',
  'favoritesRemove',
  'openFavorite',
  // Read-only lists behind the episode / subtitle-track pickers:
  // `{sessionId, subtitleVersion}` -> `{episodes: [{index, title,
  // current, hasCover?}], subtitleTracks: [{id, label, kind, selected,
  // selectable}], subtitleOff: bool}`. Only hosts that advertise
  // [videoRemoteCapabilityEpisodes] / [videoRemoteCapabilitySubtitleTracks]
  // answer it; older hosts reject the path as an unknown operation.
  'playbackOptions',
  // Cover preview of one episode in the phone's episode picker, read only:
  // `{sessionId, subtitleVersion, episodeIndex}` -> `{mime, data}` (base64
  // image, large covers scaled down to a preview on the computer). Phones
  // only ask for episodes whose `playbackOptions` entry says `hasCover`, so
  // hosts that predate the field never receive it. Covers the episode list
  // of any source (local files and media-server episodes alike), unlike the
  // library cover endpoint that only knows library rows. Errors:
  // `404 cover_missing`, `502 cover_unavailable` (fetching a media-server
  // episode's cover failed).
  'episodeCover',
  // On-demand playback ([videoRemoteCapabilityOpenVideo]): pick a video from
  // the computer's library on the phone and have the computer play it, with
  // or without a video page already open.
  //
  // * `library` — `{query?, offset?, limit?}` -> `{total, offset, items:
  //   [{bookUid, title, collection?, positionMs, lastPlayedAt?,
  //   coverVersion?}], currentBookUid}`. Read only; `query` filters by title
  //   / collection. `coverVersion` (cover file mtime) is present only when
  //   the video has a cover, served by the interconnect library's
  //   `GET /api/library/videos/<bookUid>/cover`.
  // * `openVideo` — `{bookUid, requestId}`: closes the open video page (its
  //   normal exit, position saved) and opens [bookUid]. Answers before the
  //   new page is playing; its session reaches the phone through the state
  //   journal. Errors: `404 video_missing`, `409 host_busy` (the computer is
  //   showing something that cannot be closed from the phone, e.g. a dialog).
  'library',
  'openVideo',
  // Online subtitle search for the playing video
  // ([videoRemoteCapabilitySubtitleSearch]), read only:
  // `{sessionId, subtitleVersion, query?, episode?}` -> `{query, episode?,
  // candidates: [{id, fileName, provider, language?, episode?, aiTranslated,
  // hearingImpaired}]}`. Without `query` the computer searches with what it
  // derives from the video (title / scraped identity, episode) and reports it
  // back so the phone can prefill. `id` is opaque and only valid until the
  // next search; the `subtitleDownload` command fetches and applies one.
  // Errors: `409 subtitle_source_missing` (no source configured),
  // `502 subtitle_search_failed` (no result and a source failed).
  'subtitleSearch',
  // `closeVideo` — `{sessionId, requestId}` ([videoRemoteCapabilityCloseVideo]):
  // closes the open video page through its normal exit (position saved),
  // leaving the computer on whatever is underneath. Errors: `409 no_video`,
  // `409 session_changed` (the phone still shows an earlier video), `409
  // host_busy` (the page cannot be closed from the phone, e.g. another media
  // page or a dialog is on top of it).
  'closeVideo',
  'disconnect',
};

/// Actions of the `command` operation (body `{sessionId, subtitleVersion,
/// requestId, action, ...}`).
///
/// * `play` / `pause`.
/// * `seek` — `{positionMs: int}`; `seekCue` — `{cueId}`.
/// * `volume` — `{volume: int 0..100}` ([videoRemoteCapabilityVolume]).
/// * `episode` — `{episodeIndex: int}` ([videoRemoteCapabilityEpisodes]).
/// * `subtitleTrack` — `{trackId: String?}`, null turns the primary subtitle
///   off ([videoRemoteCapabilitySubtitleTracks]).
/// * `subtitleDownload` — `{candidateId}` from the last `subtitleSearch`:
///   the computer downloads it into its subtitle folder and applies it as
///   the primary subtitle ([videoRemoteCapabilitySubtitleSearch]). Errors:
///   `404 subtitle_candidate_missing`, `502 subtitle_download_failed`.
/// * `caret` — `{caret: String, count?: int}` from [videoRemoteCaretActions]
///   (`count`, 1..[videoRemoteCaretMaxCount], repeats one of
///   [videoRemoteCaretMoves] so a quick drag is one request): drives the
///   computer's own subtitle word cursor (the keyboard / gamepad one) so the
///   lookup card opens on the computer screen ([videoRemoteCapabilityCaret]).
///   Answers `{ok, caret}` with the cursor's surface afterwards (see
///   [videoRemoteCaretSurfaces]); the snapshot carries the same `caret`.
/// * `seekStep` — `{step: 'back'|'forward', size: 'short'|'long'}`
///   ([videoRemoteSeekSteps] / [videoRemoteSeekStepSizes],
///   [videoRemoteCapabilitySeekStep]): a relative seek by the computer's own
///   configured step (its keyboard short / long seek), so the computer stays
///   the single source of the step length. The snapshot carries the lengths
///   as `seekSeconds` / `longSeekSeconds` (seconds; int when
///   whole, up to 3 decimals otherwise) for the phone's labels.
///   A phone talking to a host without the capability falls back to an
///   absolute `seek` by its own fixed step.
///
/// The last six are newer than the protocol itself: a host that predates
/// them answers `400 invalid_action`, a host whose player cannot do one
/// answers `409 action_unsupported`. Phones only offer an action when the
/// snapshot's `capabilities` list names it, so neither reaches a user.
const Set<String> videoRemoteCommandActions = <String>{
  'play',
  'pause',
  'seek',
  'seekCue',
  'volume',
  'episode',
  'subtitleTrack',
  'subtitleDownload',
  'caret',
  'seekStep',
};

/// `step` values of the `seekStep` command.
const Set<String> videoRemoteSeekSteps = <String>{'back', 'forward'};

/// `size` values of the `seekStep` command: the computer's short (keyboard
/// arrow) or long (Shift+arrow) seek step.
const Set<String> videoRemoteSeekStepSizes = <String>{'short', 'long'};

/// Steps of the `caret` command. The computer routes each by where its cursor
/// is: on the subtitle `enter` starts it (pausing playback) on the first
/// visible character, `left` / `right` step one character back / forward in
/// reading order, `up` / `down` move a line, `activate` looks the character
/// up (the card opens and the cursor moves onto its ＋ / ✓ button, or onto the
/// first text when it shows none); inside the card the same steps move through
/// it, `activate` presses what the cursor is on (the ＋ button mines) and `longPress` is the card's long press. `back` closes the
/// top card, or leaves the cursor (resuming playback it paused).
const Set<String> videoRemoteCaretActions = <String>{
  'enter',
  'left',
  'right',
  'up',
  'down',
  'activate',
  'longPress',
  'back',
};

/// The `caret` steps that take a `count`.
const Set<String> videoRemoteCaretMoves = <String>{
  'left',
  'right',
  'up',
  'down',
};

/// Upper bound of the `caret` command's `count`.
const int videoRemoteCaretMaxCount = 20;

/// Where the computer's word cursor is (`caret` in the snapshot and in the
/// `caret` command's answer): `none` (off), `video` (on the subtitle) or
/// `popup` (inside a lookup card).
const Set<String> videoRemoteCaretSurfaces = <String>{'none', 'video', 'popup'};

/// Snapshot `capabilities` entries: optional controls this host's player
/// supports. A snapshot without the list (older hosts) supports none of them.
const String videoRemoteCapabilityVolume = 'volume';
const String videoRemoteCapabilityEpisodes = 'episodes';
const String videoRemoteCapabilitySubtitleTracks = 'subtitleTracks';
const String videoRemoteCapabilitySubtitleSearch = 'subtitleSearch';
const String videoRemoteCapabilityCaret = 'caret';

/// The player answers `seekStep` and publishes `seekSeconds` /
/// `longSeekSeconds` in its state.
const String videoRemoteCapabilitySeekStep = 'seekStep';

/// The open video can be closed from the phone (`closeVideo`).
const String videoRemoteCapabilityCloseVideo = 'closeVideo';

/// Host-level capability (present with or without an open video): the host
/// answers `library` / `openVideo`.
const String videoRemoteCapabilityOpenVideo = 'openVideo';

/// Host-level capability: `openVideo` accepts `discMenu: true` and opens the
/// title's disc in its authored menu (remote discs, phase 2). Older hosts
/// would silently play the title instead, so the phone checks this first.
const String videoRemoteCapabilityOpenDiscMenu = 'openDiscMenu';

/// Host-level capability: `lookupContext` accepts `freeze`, and `mine` takes the
/// `frozenId` it answered. Without it `mine` is cut from the draft as it is when
/// the request arrives.
const String videoRemoteCapabilityMineFreeze = 'mineFreeze';

/// Error code for a known action the current player cannot perform.
const String videoRemoteActionUnsupported = 'action_unsupported';

/// Actions of the `lookupContext` operation. Every action answers with the
/// draft preview (`{prev, current, currentOffset, next, prevRemoved,
/// nextRemoved, prevOriginal, nextOriginal, total, locked}`, the same map the desktop
/// dialog renders); the audio actions add `played`. `prev` / `next` carry the
/// effective text (`''` = text cleared, audio kept); `prevOriginal` /
/// `nextOriginal` carry the untouched source rows index-aligned with them
/// (absent from older desktops). `locked` tells whether the context is locked;
/// desktops that predate the `lock` action leave it out, and the phone then
/// shows no lock switch.
///
/// * `preview` — read only.
/// * `set` — `{prev: int, next: int}`: replace the context with the N rows
///   before / after the looked-up row on its own subtitle track.
/// * `edit` — `{slot: 'prev'|'current'|'next', index: int, text: String}`.
///   An empty `text` on `prev` / `next` clears that row's text but keeps its
///   audio; on `current` it restores the original.
/// * `remove` — `{slot: 'prev'|'next', index: int, removed: bool}`.
/// * `clear` — drop the context and every edit.
/// * `lock` — `{locked: bool}`: keep this context (looked-up row included) for
///   every later lookup of this phone in this video, until unlocked.
///   `lookupBegin` answers `contextLocked` so the phone can show it.
/// * `freeze` ([videoRemoteCapabilityMineFreeze]) — keep what a card would be
///   cut from right now and answer its `frozenId`. The phone sends it the moment
///   the user submits a card; the fields follow in `mine {frozenId, ...}`, which
///   then no longer depends on the lookup still being open or unchanged.
/// * `previewAudio` / `stopAudio` — play / stop the span the card would get,
///   on the desktop player (the phone has no video audio).
const Set<String> videoRemoteLookupContextActions = <String>{
  'preview',
  'set',
  'edit',
  'remove',
  'clear',
  'lock',
  'freeze',
  'previewAudio',
  'stopAudio',
};
