import 'dart:convert';
import 'dart:math';

import 'package:fushi_core/sha256_digest.dart';

import 'anki_note_handle.dart';

/// Source identities are library UIDs, never device-local filenames. Book and
/// manga UIDs are machine-local (`book_<time>` minted at import), so those
/// links also carry the cross-device `bookKey` that sync/backup/interconnect
/// align on; a card mined on one device still finds the synced copy.
///
/// [game] (`galgames.id`, no position: hook lines live in the game's text-hook
/// history) and [music] (`music_tracks.track_uid` + the lyric line's time
/// range) were added for 「回到出处」(2026-10-24). Builds before that reject the
/// unknown `kind`, so on those devices such a link renders as plain title text
/// and is not clickable — the card itself is unaffected.
enum CardSourceKind { book, manga, video, game, music }

/// Versioned, portable source locator embedded in a mined Anki note.
/// Character offsets use the reader's chapter anchor convention; all indices
/// are zero based and times are offsets on the original media timeline.
class CardSourceLink {
  CardSourceLink({
    required this.kind,
    required this.uid,
    required this.sourceId,
    this.chapterIndex,
    this.charOffset,
    this.charLength,
    this.pageIndex,
    this.episodeIndex,
    this.startMs,
    this.endMs,
    this.audioFileIndex,
    this.chapterId,
    this.fingerprint,
    String? bookKey,
  }) : bookKey = _portableBookKey(bookKey) {
    _validate();
  }

  /// A galgame card's origin (`galgames.id`). Returns null when [gameId] is not
  /// a portable library identity (empty / path-shaped legacy ids), so mining
  /// never fails because the origin cannot be linked.
  static CardSourceLink? tryGame({required String gameId, String? sourceId}) {
    try {
      return CardSourceLink(
        kind: CardSourceKind.game,
        uid: gameId,
        sourceId: sourceId ?? newSourceId(),
      );
    } on FormatException {
      return null;
    }
  }

  /// A music-lyric card's origin: the track identity (`music_tracks.track_uid`)
  /// and the lyric line's `[startMs, endMs]` on the track timeline. Null when the
  /// identity / range is not representable (same contract as [tryGame]).
  static CardSourceLink? tryMusic({
    required String trackUid,
    required int startMs,
    required int endMs,
    String? sourceId,
  }) {
    try {
      return CardSourceLink(
        kind: CardSourceKind.music,
        uid: trackUid,
        sourceId: sourceId ?? newSourceId(),
        startMs: startMs,
        endMs: endMs,
      );
    } on FormatException {
      return null;
    }
  }

  /// [bookKey] is only a fallback identity next to [uid]. A key that cannot be
  /// carried safely (empty, oversized, or with control characters — EPUB titles
  /// keep embedded newlines/tabs and `sanitizeTtuFilename` leaves them) is
  /// dropped instead of rejected: rejecting it made every card of that book
  /// fail to mine, while dropping it only loses the cross-device fallback.
  static String? _portableBookKey(String? value) {
    if (value == null ||
        value.trim().isEmpty ||
        value.length > 1024 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
      return null;
    }
    return value;
  }

  final CardSourceKind kind;
  final String uid;
  final String sourceId;
  final int? chapterIndex;
  final int? charOffset;
  final int? charLength;
  final int? pageIndex;
  final int? episodeIndex;
  final int? startMs;
  final int? endMs;
  final int? audioFileIndex;
  final String? chapterId;

  /// SHA-256 of the complete source file; mandatory for video identities,
  /// whose existing library UID can otherwise collide across devices — except
  /// [isContentAddressedVideoUid] ones, which name the online content itself.
  final String? fingerprint;

  /// BUG-3490: library identities minted from the online content they play
  /// rather than from a local file name — URL / YouTube stream rows
  /// (`video/stream/<yt:id | url digest>`) and online-video-source episodes
  /// (`anime-source:<package>:<source>:<episode url>`). There are no local
  /// bytes to fingerprint, and the UID itself cannot collide with a different
  /// work, so a video link with such a UID may omit [fingerprint].
  static bool isContentAddressedVideoUid(String uid) =>
      uid.startsWith('video/stream/') || uid.startsWith('anime-source:');

  /// Cross-device library identity of a book/manga (the title-derived key
  /// shared by sync, backup and interconnect). Resolvers try [uid] first and
  /// fall back to this. Absent on links minted before it existed.
  final String? bookKey;

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  static const int _maxInteger = 2147483647;
  static const Set<String> _keys = <String>{
    'v',
    'kind',
    'uid',
    'sourceId',
    'chapterIndex',
    'charOffset',
    'charLength',
    'pageIndex',
    'episodeIndex',
    'startMs',
    'endMs',
    'audioFileIndex',
    'chapterId',
    'fingerprint',
    'bookKey',
  };

  static String newSourceId() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final String hex = bytes
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// The source ID lives only inside the `fushi://source` href written to a
  /// note field (BUG-2527: it used to be duplicated as a `fushi_source_<hex>`
  /// tag, which put one meaningless hash tag on every mined card). Returns the
  /// validated ID so callers can chain it.
  static String validateSourceId(String sourceId) {
    if (!_uuid.hasMatch(sourceId)) {
      throw const FormatException('Invalid card source ID');
    }
    return sourceId;
  }

  /// Anki browser-syntax candidate query for [sourceId]: a substring match
  /// qualified with the `*` field-name wildcard, i.e. over every field of
  /// every note (AnkiConnect `findNotes` and the AnkiDroid notes
  /// ContentProvider accept the same syntax). BUG-4232: an unqualified term
  /// skips fields marked "Exclude from unqualified searches", so a link field
  /// configured that way made the original note unfindable; field-qualified
  /// searches ignore that option. Hits are candidates only; identity is
  /// confirmed by parsing the field hrefs with [fromHtml] and comparing
  /// [sourceId] exactly.
  static String searchQueryForSourceId(String sourceId) =>
      '*:*sourceId=${validateSourceId(sourceId)}*';

  CardSourceLink withSourceId(String value) => CardSourceLink(
    kind: kind,
    uid: uid,
    sourceId: value,
    chapterIndex: chapterIndex,
    charOffset: charOffset,
    charLength: charLength,
    pageIndex: pageIndex,
    episodeIndex: episodeIndex,
    startMs: startMs,
    endMs: endMs,
    audioFileIndex: audioFileIndex,
    chapterId: chapterId,
    fingerprint: fingerprint,
    bookKey: bookKey,
  );

  /// Reads only quoted source hrefs generated for note fields. The locator
  /// parser still validates every parameter after HTML attribute unescaping.
  static Iterable<CardSourceLink> fromHtml(String html) sync* {
    final RegExp href = RegExp(
      r'''href\s*=\s*["'](fushi://source/?\?[^"'<>]+)["']''',
      caseSensitive: false,
    );
    for (final RegExpMatch match in href.allMatches(html)) {
      final CardSourceLink? source = tryParse(
        match.group(1)!.replaceAll('&amp;', '&'),
      );
      if (source != null) yield source;
    }
  }

  void _validate() {
    validateSourceId(sourceId);
    if (fingerprint != null && !isSha256Hex(fingerprint!)) {
      throw const FormatException('Invalid source file fingerprint');
    }
    // Existing video identities contain a relative namespace and the original
    // sanitized title (for example video/夏目友人帳 第1話 (2)). Treat them as
    // opaque database keys; never turn them into filenames or URI destinations
    // (the only consumer is a `bookUid` equality lookup).
    //
    // BUG-3331: a `scheme:` prefix is NOT rejected. Online-video-source episodes
    // keep their row identity when downloaded, and that identity is
    // `anime-source:<package>:<source>:<episode url>` — rejecting URI-shaped
    // UIDs made every card mined from a downloaded extension episode abort with
    // "Invalid library UID". Rejecting a shape the library itself mints is a
    // wrong model of the identity space, not a safety boundary: the UID is
    // never resolved as a URI. What IS rejected is any UID naming a location on
    // this machine's filesystem (absolute path, drive letter, `file:` URI): card
    // links travel with shared decks, so those would leak private local paths.
    if (uid.trim().isEmpty ||
        uid.length > 1024 ||
        uid.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(uid) ||
        uid.toLowerCase().startsWith('file:') ||
        RegExp(r'[\x00-\x1f\x7f\\]').hasMatch(uid) ||
        uid
            .split('/')
            .any((String segment) => segment == '.' || segment == '..')) {
      throw const FormatException('Invalid library UID');
    }
    // Content problems were already dropped by [_portableBookKey]; a book key on
    // a video / game / music identity is a malformed link (only books and manga
    // have the title-derived cross-device key).
    if (bookKey != null &&
        kind != CardSourceKind.book &&
        kind != CardSourceKind.manga) {
      throw const FormatException('Invalid library book key');
    }
    for (final int? value in <int?>[
      chapterIndex,
      charOffset,
      charLength,
      pageIndex,
      episodeIndex,
      startMs,
      endMs,
      audioFileIndex,
    ]) {
      if (value != null && (value < 0 || value > _maxInteger)) {
        throw const FormatException('Source offset is out of range');
      }
    }
    if ((startMs == null) != (endMs == null) ||
        (startMs != null && endMs! < startMs!)) {
      throw const FormatException('Invalid source time range');
    }
    if (chapterId != null &&
        (chapterId!.isEmpty ||
            chapterId!.length > 512 ||
            RegExp(r'[\x00-\x1f\\]').hasMatch(chapterId!) ||
            chapterId!.startsWith('file:'))) {
      throw const FormatException('Invalid chapter identity');
    }
    switch (kind) {
      case CardSourceKind.book:
        if (chapterIndex == null ||
            charOffset == null ||
            pageIndex != null ||
            episodeIndex != null ||
            chapterId != null) {
          throw const FormatException(
            'Book requires a chapter and character anchor',
          );
        }
      case CardSourceKind.manga:
        if (pageIndex == null ||
            chapterIndex != null ||
            charOffset != null ||
            charLength != null ||
            episodeIndex != null ||
            startMs != null ||
            audioFileIndex != null) {
          throw const FormatException('Manga requires a page anchor');
        }
      case CardSourceKind.video:
        if ((fingerprint == null && !isContentAddressedVideoUid(uid)) ||
            episodeIndex == null ||
            startMs == null ||
            chapterIndex != null ||
            charOffset != null ||
            charLength != null ||
            pageIndex != null ||
            chapterId != null ||
            audioFileIndex != null) {
          throw const FormatException(
            'Video requires a file fingerprint, episode and time range',
          );
        }
      case CardSourceKind.game:
        if (chapterIndex != null ||
            charOffset != null ||
            charLength != null ||
            pageIndex != null ||
            episodeIndex != null ||
            startMs != null ||
            audioFileIndex != null ||
            chapterId != null ||
            fingerprint != null) {
          throw const FormatException(
            'Game links carry only the game identity',
          );
        }
      case CardSourceKind.music:
        if (startMs == null ||
            chapterIndex != null ||
            charOffset != null ||
            charLength != null ||
            pageIndex != null ||
            episodeIndex != null ||
            audioFileIndex != null ||
            chapterId != null) {
          throw const FormatException('Music requires a track time range');
        }
    }
  }

  Uri toUri() => Uri(
    scheme: 'fushi',
    host: 'source',
    queryParameters: <String, String>{
      'v': '1',
      'kind': kind.name,
      'uid': uid,
      'sourceId': sourceId,
      if (chapterIndex != null) 'chapterIndex': '$chapterIndex',
      if (charOffset != null) 'charOffset': '$charOffset',
      if (charLength != null) 'charLength': '$charLength',
      if (pageIndex != null) 'pageIndex': '$pageIndex',
      if (episodeIndex != null) 'episodeIndex': '$episodeIndex',
      if (startMs != null) 'startMs': '$startMs',
      if (endMs != null) 'endMs': '$endMs',
      if (audioFileIndex != null) 'audioFileIndex': '$audioFileIndex',
      if (chapterId != null) 'chapterId': chapterId!,
      if (fingerprint != null) 'fingerprint': fingerprint!,
      if (bookKey != null) 'bookKey': bookKey!,
    },
  );

  String toHtml({String label = '↗ Fushi'}) =>
      '<a href="${const HtmlEscape(HtmlEscapeMode.attribute).convert(toUri().toString())}">${const HtmlEscape(HtmlEscapeMode.element).convert(label)}</a>';

  static CardSourceLink? tryParse(String raw) {
    try {
      return parse(raw);
    } on FormatException {
      return null;
    }
  }

  static CardSourceLink parse(String raw) {
    if (raw.length > 16384)
      throw const FormatException('Source URL is too long');
    final Uri uri = Uri.parse(raw);
    if (uri.scheme != 'fushi' ||
        uri.host != 'source' ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        // Windows ShellExecute canonicalizes an empty authority path to '/'.
        // Both denote this endpoint; reject all other paths as before.
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasFragment) {
      throw const FormatException('Invalid source URL');
    }
    final Map<String, List<String>> all = uri.queryParametersAll;
    if (all.entries.any(
      (MapEntry<String, List<String>> entry) =>
          !_keys.contains(entry.key) || entry.value.length != 1,
    )) {
      throw const FormatException('Unknown or duplicate source parameter');
    }
    final Map<String, String> query = uri.queryParameters;
    if (query['v'] != '1')
      throw const FormatException('Unsupported source version');
    final CardSourceKind kind = switch (query['kind']) {
      'book' => CardSourceKind.book,
      'manga' => CardSourceKind.manga,
      'video' => CardSourceKind.video,
      'game' => CardSourceKind.game,
      'music' => CardSourceKind.music,
      _ => throw const FormatException('Unknown source kind'),
    };
    int? number(String key) {
      final String? value = query[key];
      if (value == null) return null;
      if (!RegExp(r'^(0|[1-9][0-9]{0,9})$').hasMatch(value)) {
        throw const FormatException('Invalid source offset');
      }
      return int.parse(value);
    }

    return CardSourceLink(
      kind: kind,
      uid: query['uid'] ?? '',
      sourceId: query['sourceId'] ?? '',
      chapterIndex: number('chapterIndex'),
      charOffset: number('charOffset'),
      charLength: number('charLength'),
      pageIndex: number('pageIndex'),
      episodeIndex: number('episodeIndex'),
      startMs: number('startMs'),
      endMs: number('endMs'),
      audioFileIndex: number('audioFileIndex'),
      chapterId: query['chapterId'],
      fingerprint: query['fingerprint'],
      bookKey: query['bookKey'],
    );
  }
}

/// Where the repository that returned an [AnkiSourceNote] read it. The handle
/// carries it so a later prepare / patch goes exactly where that read went,
/// instead of asking per-source state on the repository instance (which another
/// read of the same source, or a rebuilt repository, could have changed).
///
/// Process-local: never encoded on the wire nor saved in drafts. A note decoded
/// from either has no location, and the repository resolves it explicitly.
abstract class AnkiSourceNoteLocation {
  const AnkiSourceNoteLocation();

  /// The paired device that served the note (a safe display URL), or null when
  /// the note lives on this device. Source review drafts persist it so a resumed
  /// draft returns to the same device.
  String? get peerUrl => null;

  /// Verified pairing identity of [peerUrl]; null when the note lives on this
  /// device.
  String? get peerIdentity => null;
}

/// Read from this device's own Anki backend (AnkiConnect / AnkiDroid).
class LocalAnkiSourceNoteLocation extends AnkiSourceNoteLocation {
  const LocalAnkiSourceNoteLocation();
}

/// The source note could not be resolved or edited at runtime: the source
/// identity matches more than one note, the backend handed back a malformed
/// candidate, or the paired device answered with a failure / not at all.
///
/// A runtime state, not a programming error: receivers (the mining pre-check,
/// source review) catch this type instead of branching on `StateError`
/// (fushi_lints `fushi_no_state_error_receiver`, BUG-5724).
class AnkiSourceNoteException implements Exception {
  const AnkiSourceNoteException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Immutable original fields, bound to an unambiguous source marker.
class AnkiSourceNote {
  AnkiSourceNote({
    required this.sourceId,
    required this.note,
    required Map<String, String> fields,
    this.location,
  }) : fields = Map<String, String>.unmodifiable(fields);

  final String sourceId;

  /// 读到这份快照的那条笔记的句柄（带收藏身份，拍板台 pr5240a）：写回前按它确认
  /// 「还是同一份收藏的同一条笔记」，收藏换了即使同号、字段相同也不写。
  final AnkiNoteHandle note;
  final Map<String, String> fields;

  /// Where this snapshot was read; null when it was decoded from the wire or a
  /// draft (see [AnkiSourceNoteLocation]).
  final AnkiSourceNoteLocation? location;

  /// See [AnkiSourceNoteLocation.peerUrl]; null also when [location] is unknown.
  String? get peerUrl => location?.peerUrl;

  /// See [AnkiSourceNoteLocation.peerIdentity].
  String? get peerIdentity => location?.peerIdentity;

  /// The same snapshot (identity and comparison base) located at [location].
  AnkiSourceNote locatedAt(AnkiSourceNoteLocation location) => AnkiSourceNote(
    sourceId: sourceId,
    note: note,
    fields: fields,
    location: location,
  );
}
