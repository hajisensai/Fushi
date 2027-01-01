export 'package:fushi/src/media/audiobook/audiobook_launch_result.dart';
export 'package:fushi/src/media/audiobook/audiobook_session_start_request.dart';

import 'dart:io';

import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_launch_result.dart';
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
/// 结果是 [AudiobookLaunchResult]：起不了会话时说清楚为什么——没有有声书
/// （[AudiobookLaunchNoAudio]），还是登记的音频文件缺了（[AudiobookLaunchAudioIncomplete]，
/// 带缺的是哪几个文件，BUG-6019 之后这类书不起会话，调用方必须告诉用户）。
class AudiobookSessionLauncher {
  AudiobookSessionLauncher(
    this._db, {
    this.remoteResolver,
    this.beforeReadingState,
  });

  final FushiDatabase _db;

  /// 把字幕书的远端音频绑定变成可播放的接缝（找服务器配置 + 共享协议层实例）。
  /// 为空或返回 null（服务器已删 / 已登出）时，没有本机音频的字幕书照旧判为「没有
  /// 可播放的音频」。
  final AudiobookRemotePlayback? Function(RemoteAudioBinding binding)?
  remoteResolver;

  /// 读取续播点之前等的一步（参数是 `srt_books.uid`）：属于媒体服务器的书先把别的设备听到
  /// 的位置取回来。实现自己限时、自己吞网络错误，不得挡住起播。
  final Future<void> Function(String srtBookUid)? beforeReadingState;

  /// 解析一本书的会话启动材料。[bookKey] 是阅读器 / 书架拿到的正文书 key（独立字幕书是它
  /// 生成的正文 key）。
  ///
  /// v183（I1）：先换算成有声书单一身份，再按身份的正文绑定分派。cue 与播放状态只挂在
  /// 身份的命名空间（[AudiobookSessionRecord.stateKey]）上：EPUB / 漫画有声书是正文
  /// bookKey，独立字幕书是 uid。以前这里「先查 audiobooks、没音频再退 srt_books」，配对行
  /// 退过去就按 uid 身份起播：字幕不跟、进度归零（反馈 XDtB1kYT0C 那一类），现在没有
  /// 第二个命名空间可退。
  ///
  /// 本机登记了音频但缺文件时不起会话（[AudiobookLaunchAudioIncomplete]，BUG-6019）：
  /// 缺的文件不能从列表里抽掉——`AudioCue.audioFileIndex` 是位置下标，抽掉一个后面每个
  /// 文件都挪到前一个下标上，cue 播到别的文件上。
  Future<AudiobookLaunchResult> resolve(String bookKey) async {
    final AudiobookSessionRecord? record = await AudiobookRepository(
      _db,
    ).resolveReaderBook(bookKey);
    if (record == null) return const AudiobookLaunchNoAudio();
    if (record.srtBook?.uid case final String uid) {
      await beforeReadingState?.call(uid);
    }
    return switch (record.identity.binding) {
      StandaloneSrtTextBinding() => _resolveStandalone(
        record,
        statsMediaKey: bookKey,
      ),
      BookTextBinding() => _resolveBookBound(record, statsMediaKey: bookKey),
    };
  }

  /// [request] 为 null（漫画有声清单读不出来等）= 没有可播放的有声书。
  static AudiobookLaunchResult _ready(AudiobookSessionStartRequest? request) =>
      request == null
      ? const AudiobookLaunchNoAudio()
      : AudiobookLaunchReady(request);

  /// EPUB / 漫画有声书（身份 `bk:<bookKey>`）：控制器描述取 `audiobooks` 行（只剩配对行时
  /// 取配对行登记的同一批音频，见 [AudiobookSessionRecord.playbackAudiobook]），cue 与
  /// 进度一律在正文 bookKey。
  Future<AudiobookLaunchResult> _resolveBookBound(
    AudiobookSessionRecord record, {
    required String statsMediaKey,
  }) async {
    final Audiobook? playback = record.playbackAudiobook;
    if (playback == null) return const AudiobookLaunchNoAudio();
    final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
      audioPaths: playback.audioPaths,
    );
    if (files.isEmpty) return const AudiobookLaunchNoAudio();
    final List<File>? audioFiles = files.completeFiles;
    if (audioFiles == null) {
      return _incomplete(
        files,
        playback.storedAudioPaths,
        record.stateKey,
        relocatable: _relocatable(record.srtBook),
      );
    }
    return _ready(
      await _resolveAudiobook(
        playback,
        audioFiles,
        record.stateKey,
        statsMediaKey: statsMediaKey,
      ),
    );
  }

  /// 独立字幕书：cue 与进度挂在 uid 上。本机没有音频时看是不是绑在服务器上的流式书
  /// （本机有音频的书永远走本机，远端绑定只在「没有本机音频」时才起作用）。
  Future<AudiobookLaunchResult> _resolveStandalone(
    AudiobookSessionRecord record, {
    required String statsMediaKey,
  }) async {
    final SrtBook? srtBook = record.srtBook;
    if (srtBook == null) return const AudiobookLaunchNoAudio();
    final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
      audioPaths: srtBook.audioPaths,
    );
    if (files.hasLocalAudio) {
      final List<File>? audioFiles = files.completeFiles;
      if (audioFiles == null) {
        return _incomplete(
          files,
          srtBook.storedAudioPaths,
          srtBook.uid,
          relocatable: _relocatable(srtBook),
        );
      }
      return _ready(
        await _resolveSrtBook(record, srtBook, audioFiles, statsMediaKey),
      );
    }
    final AudiobookRemotePlayback? remote = await _resolveRemote(srtBook.uid);
    if (remote == null) {
      // 登记了文件但全丢了：与缺一部分同一个结论，告诉用户缺的是哪些。
      if (!files.isEmpty) {
        return _incomplete(
          files,
          srtBook.storedAudioPaths,
          srtBook.uid,
          relocatable: _relocatable(srtBook),
        );
      }
      return const AudiobookLaunchNoAudio();
    }
    return _ready(
      await _resolveSrtBook(
        record,
        srtBook,
        remote.placeholderFiles,
        statsMediaKey,
        remote: remote,
      ),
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
    final List<AudioCue> cues = await AudiobookCueStore.of(
      _db,
    ).cuesOf(AudiobookCueOwner.book(bookKey));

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
    AudiobookSessionRecord record,
    SrtBook srtBook,
    List<File> audioFiles,
    String statsMediaKey, {
    AudiobookRemotePlayback? remote,
  }) async {
    final AudiobookRepository repo = AudiobookRepository(_db);
    final String key = record.stateKey;
    final SessionPrefs prefs = await _readPrefs(repo, key);
    final SessionPersistCallbacks persist = _persistFor(repo, key);
    // 独立字幕书的 cue 全挂在 SrtParser.defaultChapter 下（扁平），按 uid 取（与 reader
    // `_primeAudioCuesForCurrentBook` 的 `_srtBookUid` 分支同源）。
    final List<AudioCue> cues = await AudiobookCueStore.of(
      _db,
    ).cuesOf(AudiobookCueOwner.srtBook(key));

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
        audiobook: record.playbackAudiobook!,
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
      repo.readVolume(bookKey),
    ]);
    return SessionPrefs(
      followAudio: prefs[0] as bool,
      delayMs: prefs[1] as int,
      speed: prefs[2] as double,
      positionMs: prefs[3] as int,
      volume: prefs[4] as double,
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
      onFollowAudioPersist: (bool value) =>
          repo.updateFollowAudio(bookKey: bookKey, value: value),
    );
  }

  /// 本机音频登记了、但缺了文件：不起会话，把缺的是哪几个交给调用方告诉用户。
  ///
  /// [stored] 是同一组登记的库内原值（下标与 [files] 一致）：本机解析不了的那几格本机
  /// 视图是空串，给人看的名字从库里的逻辑路径取（[storedPathNamingText]）。
  static AudiobookLaunchAudioIncomplete _incomplete(
    AudiobookPlaybackFiles files,
    List<StoredPathElement>? stored,
    String key, {
    required bool relocatable,
  }) {
    fushiDebugPrint(
      '[AudiobookSessionLauncher] $key: audio files missing at '
      '${files.missingIndices} of ${files.length}, not starting a session',
    );
    return AudiobookLaunchAudioIncomplete(
      missing: <AudiobookMissingFile>[
        for (final int i in files.missingIndices)
          AudiobookMissingFile(
            index: i,
            path: files.slots[i].path.isNotEmpty || stored == null
                ? files.slots[i].path
                : storedPathNamingText(i < stored.length ? stored[i] : null),
          ),
      ],
      total: files.length,
      relocatableFromShelf: relocatable,
    );
  }

  /// 书架卡菜单的「音频文件丢失 · 重新定位文件」给不给，与书架同一判据
  /// （`SrtBookMissingAudio.hasMissingAudio`：字幕书行登记的文件里有断链）。
  static bool _relocatable(SrtBook? srtBook) {
    final List<String>? paths = srtBook?.audioPaths;
    return paths != null &&
        paths.isNotEmpty &&
        AudiobookStorage.hasMissingPaths(paths);
  }
}
