export 'package:fushi/src/media/audiobook/audiobook_session_start_request.dart';

import 'dart:io';

import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_book_meta.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_start_request.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_session.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart'
    show kMangaAlignmentFormat;

/// 从 bookKey 解析出启动 [AudiobookSession] 所需的全部材料（音频文件 / 初值 / persist
/// 回调 / 书元数据），供 reader 页与书架长按入口共用，消除「解析音频文件 + 装 persist」
/// 这套逻辑在两处重复。
///
/// 返回 null = 该书没有可播放的有声书 / 字幕书（无记录或无音频文件），调用方据此提示。
class AudiobookSessionLauncher {
  AudiobookSessionLauncher(this._db, {this.remoteResolver});

  final FushiDatabase _db;

  /// 把字幕书的远端音频绑定变成可播放的接缝（找服务器配置 + 共享协议层实例）。
  /// 为空或返回 null（服务器已删 / 已登出）时，没有本机音频的字幕书照旧判为「没有
  /// 可播放的音频」。
  final AudiobookRemotePlayback? Function(RemoteAudioBinding binding)?
  remoteResolver;

  /// 解析一本书的会话启动材料。[bookKey] 是阅读器 / 书架拿到的正文书 key（独立字幕书是它
  /// 生成的正文 key）。
  ///
  /// v183（I1）：先换算成有声书单一身份，再按身份的正文绑定分派——EPUB / 漫画有声书的
  /// cue 与进度一律挂在正文 bookKey 上，独立字幕书一律挂在 uid 上。以前这里「先查
  /// audiobooks、没音频再退 srt_books」，配对行退过去就按 uid 身份起播：字幕不跟、进度
  /// 归零（反馈 XDtB1kYT0C 那一类），现在退无可退。
  Future<AudiobookSessionStartRequest?> resolve(String bookKey) async {
    final AudiobookRepository repo = AudiobookRepository(_db);
    final String? audiobookId = await repo.audiobookIdForReaderBook(bookKey);
    if (audiobookId == null) return null;
    final AudiobookSessionRecord? record = await repo.resolveSession(
      audiobookId,
    );
    if (record == null) return null;
    return switch (record.identity.binding) {
      StandaloneSrtTextBinding() =>
        record.srtBook == null
            ? Future<AudiobookSessionStartRequest?>.value()
            : _resolveSrtDriven(record.srtBook!, statsMediaKey: bookKey),
      EpubTextBinding() ||
      MangaTextBinding() => _resolveBookBound(record, statsMediaKey: bookKey),
    };
  }

  /// EPUB / 漫画有声书（身份 `bk:<bookKey>`）。谁驱动会话：
  ///
  /// - `audiobooks` 行有可播放音频：它驱动，cue 与进度挂在正文 bookKey（身份的
  ///   `progressKey`）。
  /// - `audiobooks` 行带对齐字幕、但音频一个都解析不到：它仍驱动（cue / 进度还在正文
  ///   bookKey 上），音频取同一身份配对行登记的那批文件（同一批文件的第二份登记）。以前
  ///   这里退到配对行就改按 uid 身份起播：字幕不跟、进度归零（反馈 XDtB1kYT0C 那一类）。
  /// - 没有 `audiobooks` 行，或只有不带对齐字幕的旧版 audioOnly 脏行且它放不出声：配对行
  ///   自己驱动，cue 与进度在它的 uid 命名空间——与它的写入口（`SrtBookRepository.
  ///   saveCues` / `replaceAudio`）同源。
  Future<AudiobookSessionStartRequest?> _resolveBookBound(
    AudiobookSessionRecord record, {
    required String statsMediaKey,
  }) async {
    final Audiobook? audiobook = record.audiobook;
    final SrtBook? paired = record.srtBook;
    if (audiobook != null) {
      final List<File> own = await _resolveAudioFiles(
        audioPaths: audiobook.audioPaths,
        audioRoot: audiobook.audioRoot,
      );
      final bool aligned =
          audiobook.alignmentPath.isNotEmpty ||
          audiobook.alignmentFormat.isNotEmpty;
      final List<File> audioFiles = own.isNotEmpty || !aligned || paired == null
          ? own
          : await _resolveAudioFiles(
              audioPaths: paired.audioPaths,
              audioRoot: paired.audioRoot,
            );
      if (audioFiles.isNotEmpty) {
        return _resolveAudiobook(
          audiobook,
          audioFiles,
          record.identity.progressKey,
          statsMediaKey: statsMediaKey,
        );
      }
      if (aligned) return null;
    }
    if (paired == null) return null;
    return _resolveSrtDriven(paired, statsMediaKey: statsMediaKey);
  }

  /// 由 `srt_books` 行驱动的会话（独立字幕书，或只有配对行的 EPUB 有声书）：cue 与进度
  /// 挂在行的 uid 上。本机没有音频时看是不是绑在服务器上的流式书（本机有音频的书永远
  /// 走本机，远端绑定只在「没有本机音频」时才起作用）。
  Future<AudiobookSessionStartRequest?> _resolveSrtDriven(
    SrtBook srtBook, {
    required String statsMediaKey,
  }) async {
    final List<File> audioFiles = await _resolveAudioFiles(
      audioPaths: srtBook.audioPaths,
      audioRoot: srtBook.audioRoot,
    );
    if (audioFiles.isNotEmpty) {
      return _resolveSrtBook(srtBook, audioFiles, statsMediaKey);
    }
    final AudiobookRemotePlayback? remote = await _resolveRemote(srtBook.uid);
    if (remote == null) return null;
    return _resolveSrtBook(
      srtBook,
      remote.placeholderFiles,
      statsMediaKey,
      remote: remote,
    );
  }

  Future<AudiobookRemotePlayback?> _resolveRemote(String srtBookUid) async {
    final AudiobookRemotePlayback? Function(RemoteAudioBinding)? resolver =
        remoteResolver;
    if (resolver == null) return null;
    final RemoteAudioBinding? binding = await RemoteAudioBindingRepository(
      _db,
    ).get(srtBookUid);
    return binding == null ? null : resolver(binding);
  }

  Future<AudiobookSessionStartRequest?> _resolveAudiobook(
    Audiobook audiobook,
    List<File> audioFiles,
    String bookKey, {
    required String statsMediaKey,
  }) async {
    // 漫画有声成品：播放列表要按清单时间表插入静音、进度口径要换算，与阅读器起播
    // 同一条路径（manga_audio_session.dart）。清单读不出来就当没有可播放的有声书。
    if (audiobook.alignmentFormat == kMangaAlignmentFormat) {
      final MangaAudioRegistration? manga = await loadMangaAudio(_db, bookKey);
      if (manga == null) return null;
      return resolveMangaAudioSessionRequest(
        _db,
        registration: manga,
        overrideTitleOf: ReaderFushiSource.instance.overrideTitleForBookKey,
      );
    }
    final AudiobookRepository repo = AudiobookRepository(_db);
    final SessionPrefs prefs = await _readPrefs(repo, bookKey);
    final SessionPersistCallbacks persist = _persistFor(repo, bookKey);
    final SessionBookMeta meta = await loadSessionBookMeta(
      _db,
      bookKey,
      overrideTitleOf: ReaderFushiSource.instance.overrideTitleForBookKey,
    );
    // 后台听书无 reader 喂 cue（reader 才调 setChapterCues）；这里一次性把全书 cue
    // 取出随 request 返回，让 session.start 直接灌进控制器，否则 _chapterCues 为空、
    // _updateCurrentCue 提前 return、currentCue 恒 null → 悬浮窗推空串（TODO-354
    // 「开着悬浮字幕进书再出来才有字」根因）。后台一本书按扁平 cue 处理（无章节上
    // 下文），与 reader 的 sasayaki/allSrtDefault 分支同序。
    final List<AudioCue> cues = await repo.cuesForBook(bookKey);

    return AudiobookSessionStartRequest(
      info: SessionBookInfo(
        bookKey: bookKey,
        audiobook: audiobook,
        // BUG-1018 (A1)：通知/悬浮窗元数据走与书架同一 override 书名通道
        // （[loadSessionBookMeta]），编辑对话框改名后媒体通知同步显示新名。
        title: meta.title,
        mediaIdentifier: 'fushi://book/$bookKey',
        isSrtBookSource: false,
        author: meta.author,
        coverPath: meta.coverPath,
        format: meta.format,
        // BUG-2558：统计身份 = 调用方传进来的 key，与阅读器 `widget.bookKey` 同源。
        statsMediaKey: statsMediaKey,
      ),
      audioFiles: audioFiles,
      prefs: prefs,
      persist: persist,
      cues: cues,
    );
  }

  Future<AudiobookSessionStartRequest?> _resolveSrtBook(
    SrtBook srtBook,
    List<File> audioFiles,
    String statsMediaKey, {
    AudiobookRemotePlayback? remote,
  }) async {
    final AudiobookRepository repo = AudiobookRepository(_db);
    final String key = srtBook.uid;
    final SessionPrefs prefs = await _readPrefs(repo, key);
    final SessionPersistCallbacks persist = _persistFor(repo, key);
    // 独立字幕书的 cue 全挂在 SrtParser.defaultChapter 下（扁平），按 uid 取（与 reader
    // `_primeAudioCuesForCurrentBook` 的 `_srtBookUid` 分支同源）。
    final List<AudioCue> cues = await SrtBookRepository(_db).cuesFor(key);

    // BUG-1018 (A1)：override 书名按身份取——配对行 / 有生成正文的挂在正文 bookKey 上，
    // 没有正文的挂在 `hoshi://srtbook/<uid>` 身份上（A3）。
    final String? overrideTitle = srtBook.bookKey.isNotEmpty
        ? ReaderFushiSource.instance.overrideTitleForBookKey(srtBook.bookKey)
        : ReaderFushiSource.instance.overrideTitleForSrtUid(srtBook.uid);
    final EpubBookRow? bodyRow = srtBook.bookKey.isEmpty
        ? null
        : await _db.getEpubBook(srtBook.bookKey);

    return AudiobookSessionStartRequest(
      info: SessionBookInfo(
        bookKey: key,
        audiobook: standaloneSrtPlaybackAudiobook(srtBook),
        title: overrideTitle ?? srtBook.title,
        mediaIdentifier:
            'fushi://book/'
            '${srtBook.bookKey.isNotEmpty ? srtBook.bookKey : key}',
        isSrtBookSource: true,
        author: srtBook.author,
        coverPath: srtBook.coverPath,
        format: BookFormat.parseOrEpub(bodyRow?.format),
        // BUG-2558：此处 [SessionBookInfo.bookKey] 是 srt_books.uid，不是阅读器用的
        // 身份——统计一律用调用方传进来的 key。
        statsMediaKey: statsMediaKey,
      ),
      audioFiles: audioFiles,
      prefs: prefs,
      persist: persist,
      cues: cues,
      remote: remote,
    );
  }

  Future<SessionPrefs> _readPrefs(
    AudiobookRepository repo,
    String bookKey,
  ) async {
    final List<Object> prefs = await Future.wait<Object>(<Future<Object>>[
      repo.readFollowAudio(bookKey),
      repo.readDelayMs(bookKey),
      repo.readSpeed(bookKey),
      repo.readPositionMs(bookKey),
      repo.readImagePauseSec(bookKey),
      repo.readVolume(bookKey),
    ]);
    return SessionPrefs(
      followAudio: prefs[0] as bool,
      delayMs: prefs[1] as int,
      speed: prefs[2] as double,
      positionMs: prefs[3] as int,
      imagePauseSec: prefs[4] as int,
      volume: prefs[5] as double,
    );
  }

  SessionPersistCallbacks _persistFor(
    AudiobookRepository repo,
    String bookKey,
  ) {
    return SessionPersistCallbacks(
      onPositionWrite: (String key, int posMs) =>
          repo.updatePositionMs(bookKey: key, positionMs: posMs),
      onDelayPersist: (int ms) => repo.updateDelayMs(bookKey: bookKey, ms: ms),
      onSpeedPersist: (double speed) =>
          repo.updateSpeed(bookKey: bookKey, speed: speed),
      onVolumePersist: (double volume) =>
          repo.updateVolume(bookKey: bookKey, volume: volume),
      onImagePausePersist: (int sec) =>
          repo.updateImagePauseSec(bookKey: bookKey, sec: sec),
      onFollowAudioPersist: (bool value) =>
          repo.updateFollowAudio(bookKey: bookKey, value: value),
    );
  }

  /// 播放装载的文件解析在 fushi_audio 的 [resolveAudiobookPlaybackFiles]。
  ///
  /// 注意它**不是**删除判据：`audioPaths` 为空时这里会枚举 `audioRoot` 整个目录，
  /// 多认一个文件顶多多一条轨；删除走 `audiobook_local_files.dart`，只认显式登记
  /// 的路径。
  Future<List<File>> _resolveAudioFiles({
    required List<String>? audioPaths,
    required String? audioRoot,
  }) => resolveAudiobookPlaybackFiles(
    audioPaths: audioPaths,
    audioRoot: audioRoot,
  );
}
