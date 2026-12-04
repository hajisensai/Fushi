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
import 'package:path/path.dart' as p;

/// 从 bookKey 解析出启动 [AudiobookSession] 所需的全部材料（音频文件 / 初值 / persist
/// 回调 / 书元数据），供 reader 页与书架长按入口共用，消除「解析音频文件 + 装 persist」
/// 这套逻辑在两处重复。
///
/// 结果是 [AudiobookLaunchResult]：起不了会话时说清楚为什么——没有有声书
/// （[AudiobookLaunchNoAudio]），还是登记的音频文件缺了（[AudiobookLaunchAudioIncomplete]，
/// 带缺的是哪几个文件，BUG-5842 之后这类书不起会话，调用方必须告诉用户）。
class AudiobookSessionLauncher {
  AudiobookSessionLauncher(this._db, {this.remoteResolver});

  final FushiDatabase _db;

  /// 把字幕书的远端音频绑定变成可播放的接缝（找服务器配置 + 共享协议层实例）。
  /// 为空或返回 null（服务器已删 / 已登出）时，没有本机音频的字幕书照旧判为「没有
  /// 可播放的音频」。
  final AudiobookRemotePlayback? Function(RemoteAudioBinding binding)?
  remoteResolver;

  /// 解析一本书的会话启动材料。优先 Audiobook 记录，回退 SrtBook（与 reader
  /// `_resolveAudioSlot` 同序）。
  Future<AudiobookLaunchResult> resolve(String bookKey) async {
    final _SourcePick pick = await _pickSource(bookKey);
    final _SessionSource source;
    switch (pick) {
      case _SourceNone():
        return const AudiobookLaunchNoAudio();
      case _SourceIncomplete(:final AudiobookLaunchAudioIncomplete refusal):
        return refusal;
      case final _SessionSource picked:
        source = picked;
    }
    final SrtBook? srtBook = source.srtBook;
    final AudiobookSessionStartRequest? request = srtBook != null
        ? await _resolveSrtBook(
            srtBook,
            source.audiobook,
            source.audioFiles,
            bookKey,
            remote: source.remote,
          )
        : await _resolveAudiobook(source.audiobook, source.audioFiles, bookKey);
    return request == null
        ? const AudiobookLaunchNoAudio()
        : AudiobookLaunchReady(request);
  }

  /// 会话来源的唯一裁决点：Audiobook 行（有本机音频）优先，否则 SrtBook 行（有本机
  /// 音频，或远端流式绑定），都没有 = 无有声书。本机音频登记了但缺文件 = 不起会话，
  /// 带上缺的是哪几个。
  Future<_SourcePick> _pickSource(String bookKey) async {
    // 行 → 模型只走仓库的那一份映射（gap-novelmisc-7：这里曾各抄一份、漏了
    // importedAt / language / 健康度等列）。
    final Audiobook? audiobook = await AudiobookRepository(
      _db,
    ).findByBookKey(bookKey);
    final SrtBookRepository srtRepo = SrtBookRepository(_db);
    // Audiobook 行登记了文件、但一个都不在盘上：先看字幕书行（可能已换过新音频，
    // 见 heal），那边也起不了会话时，这本书的结论是「音频文件全丢了」而不是
    // 「没有有声书」。
    AudiobookPlaybackFiles? audiobookAllMissing;
    if (audiobook != null) {
      final AudiobookPlaybackFiles files = await _resolveAudioFiles(
        audioPaths: audiobook.audioPaths,
        audioRoot: audiobook.audioRoot,
      );
      if (!files.isEmpty && !files.hasLocalAudio) audiobookAllMissing = files;
      if (files.hasLocalAudio) {
        final List<File>? audioFiles = files.completeFiles;
        if (audioFiles == null) {
          return _incomplete(
            files,
            bookKey,
            relocatable: _relocatable(await srtRepo.findByBookKey(bookKey)),
          );
        }
        return _SessionSource(
          audiobook: audiobook,
          audioFiles: audioFiles,
          positionKey: bookKey,
        );
      }
    }
    final SrtBook? srtBook = await srtRepo.findByBookKey(bookKey);
    if (srtBook == null) {
      return audiobookAllMissing == null
          ? const _SourceNone()
          : _incomplete(audiobookAllMissing, bookKey, relocatable: false);
    }
    final AudiobookPlaybackFiles files = await _resolveAudioFiles(
      audioPaths: srtBook.audioPaths,
      audioRoot: srtBook.audioRoot,
    );
    if (!files.hasLocalAudio) {
      // 本机没有音频：看是不是绑在服务器上的流式书（本机有音频的书永远走上面的老路，
      // 远端绑定只在「没有本机音频」时才起作用）。
      final AudiobookRemotePlayback? remote = await _resolveRemote(srtBook.uid);
      if (remote == null) {
        // 登记了文件但全丢了：与缺一部分同一个结论，告诉用户缺的是哪些。
        if (!files.isEmpty) {
          return _incomplete(
            files,
            srtBook.uid,
            relocatable: _relocatable(srtBook),
          );
        }
        return audiobookAllMissing == null
            ? const _SourceNone()
            : _incomplete(
                audiobookAllMissing,
                bookKey,
                relocatable: _relocatable(srtBook),
              );
      }
      return _SessionSource(
        audiobook: Audiobook()
          ..bookKey = srtBook.uid
          ..alignmentFormat = 'srt'
          ..alignmentPath = srtBook.srtPath,
        audioFiles: remote.placeholderFiles,
        positionKey: srtBook.uid,
        srtBook: srtBook,
        remote: remote,
      );
    }
    final List<File>? audioFiles = files.completeFiles;
    if (audioFiles == null) {
      return _incomplete(
        files,
        srtBook.uid,
        relocatable: _relocatable(srtBook),
      );
    }
    return _SessionSource(
      audiobook: Audiobook()
        ..bookKey = srtBook.uid
        ..audioRoot = srtBook.audioRoot
        ..audioPaths = srtBook.audioPaths
        ..alignmentFormat = 'srt'
        ..alignmentPath = srtBook.srtPath,
      audioFiles: audioFiles,
      positionKey: srtBook.uid,
      srtBook: srtBook,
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
    String bookKey,
  ) async {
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
        statsMediaKey: bookKey,
      ),
      audioFiles: audioFiles,
      prefs: prefs,
      persist: persist,
      cues: cues,
    );
  }

  Future<AudiobookSessionStartRequest?> _resolveSrtBook(
    SrtBook srtBook,
    Audiobook synthetic,
    List<File> audioFiles,
    String statsMediaKey, {
    AudiobookRemotePlayback? remote,
  }) async {
    final AudiobookRepository repo = AudiobookRepository(_db);
    final String key = srtBook.uid;
    final SessionPrefs prefs = await _readPrefs(repo, key);
    final SessionPersistCallbacks persist = _persistFor(repo, key);
    // SRT 书的 cue 全挂在 SrtParser.defaultChapter 下（扁平），用 SrtBookRepository
    // 按 uid 取（与 reader `_primeAudioCuesForCurrentBook` 的 `_srtBookUid` 分支同源）。
    final SrtBookRepository srtRepo = SrtBookRepository(_db);
    final List<AudioCue> cues = await srtRepo.cuesFor(key);

    // BUG-1018 (A1)：override 书名按身份取——EPUB 配对行挂在 bookKey 身份上，
    // standalone SRT 书挂在 `hoshi://srtbook/<uid>` 身份上（A3）。
    final String? overrideTitle = srtBook.bookKey.isNotEmpty
        ? ReaderFushiSource.instance.overrideTitleForBookKey(srtBook.bookKey)
        : ReaderFushiSource.instance.overrideTitleForSrtUid(srtBook.uid);
    // 配对书的 format（PDF 有声书的后台听书统计按 PDF 记）；standalone 字幕书的正文
    // 是生成的 EPUB。
    final EpubBookRow? pairedRow = srtBook.bookKey.isEmpty
        ? null
        : await _db.getEpubBook(srtBook.bookKey);

    return AudiobookSessionStartRequest(
      info: SessionBookInfo(
        bookKey: key,
        audiobook: synthetic,
        title: overrideTitle ?? srtBook.title,
        mediaIdentifier:
            'fushi://book/'
            '${srtBook.bookKey.isNotEmpty ? srtBook.bookKey : key}',
        isSrtBookSource: true,
        author: srtBook.author,
        coverPath: srtBook.coverPath,
        format: BookFormat.parseOrEpub(pairedRow?.format),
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
  Future<AudiobookPlaybackFiles> _resolveAudioFiles({
    required List<String>? audioPaths,
    required String? audioRoot,
  }) => resolveAudiobookPlaybackFiles(
    audioPaths: audioPaths,
    audioRoot: audioRoot,
  );

  /// 本机音频登记了、但缺了文件：不起会话（BUG-5842：缺的文件不能从列表里抽掉——
  /// `AudioCue.audioFileIndex` 是位置下标，抽掉一个后面每个文件都挪到前一个下标上，
  /// cue 播到别的文件上），把缺的是哪几个交给调用方告诉用户。
  _SourceIncomplete _incomplete(
    AudiobookPlaybackFiles files,
    String key, {
    required bool relocatable,
  }) {
    fushiDebugPrint(
      '[AudiobookSessionLauncher] $key: audio files missing at '
      '${files.missingIndices} of ${files.length}, not starting a session',
    );
    return _SourceIncomplete(
      AudiobookLaunchAudioIncomplete(
        missing: <AudiobookMissingFile>[
          for (final int i in files.missingIndices)
            AudiobookMissingFile(index: i, path: files.slots[i].path),
        ],
        total: files.length,
        relocatableFromShelf: relocatable,
      ),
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

/// [AudiobookSessionLauncher.resolve] 的结果。起不了会话的每种原因各是一个类型，
/// 调用方按 `switch` 穷举处理——「登记的音频缺文件」不能再和「没有有声书」混成一个
/// null（以前阅读器开书时这类书静默不出声，用户不知道为什么）。
sealed class AudiobookLaunchResult {
  const AudiobookLaunchResult();
}

/// 可以起会话。
final class AudiobookLaunchReady extends AudiobookLaunchResult {
  const AudiobookLaunchReady(this.request);

  final AudiobookSessionStartRequest request;
}

/// 这本书没有可播放的有声书 / 字幕书音频（无记录、没登记本机音频且无远端绑定，或
/// 漫画有声清单读不出来）。
final class AudiobookLaunchNoAudio extends AudiobookLaunchResult {
  const AudiobookLaunchNoAudio();
}

/// 本机登记了音频，但缺了 [missing] 这几个文件（共 [total] 个，可能全缺），不起会话。
///
/// [relocatableFromShelf]：书架卡菜单上有「音频文件丢失 · 重新定位文件」（字幕书行
/// 登记的文件断链）；否则只能重新导入音频。
final class AudiobookLaunchAudioIncomplete extends AudiobookLaunchResult {
  const AudiobookLaunchAudioIncomplete({
    required this.missing,
    required this.total,
    required this.relocatableFromShelf,
  });

  /// 缺的文件，按下标升序，至少一个。
  final List<AudiobookMissingFile> missing;

  /// 登记的文件总数（含缺的）。
  final int total;

  final bool relocatableFromShelf;
}

/// 播放顺序里缺的一个文件：[index] 是 0 起的下标（= `AudioCue.audioFileIndex`），
/// [path] 是登记的路径。
final class AudiobookMissingFile {
  const AudiobookMissingFile({required this.index, required this.path});

  final int index;
  final String path;

  /// 给人看的序号（1 起）。
  int get position => index + 1;

  /// 给人看的文件名（不含目录）。
  String get fileName => p.basename(path);
}

sealed class _SourcePick {
  const _SourcePick();
}

final class _SourceNone extends _SourcePick {
  const _SourceNone();
}

final class _SourceIncomplete extends _SourcePick {
  const _SourceIncomplete(this.refusal);

  final AudiobookLaunchAudioIncomplete refusal;
}

/// 一本书的会话启动材料聚合。
/// [AudiobookSessionLauncher._pickSource] 的裁决结果：要播的 [audiobook]（SrtBook 来源
/// 时是 uid 身份的合成对象）、已确认存在的 [audioFiles]、持久化位置用的
/// [positionKey]；[srtBook] 非空 = 来源是 SrtBook 行。
final class _SessionSource extends _SourcePick {
  const _SessionSource({
    required this.audiobook,
    required this.audioFiles,
    required this.positionKey,
    this.srtBook,
    this.remote,
  });

  final Audiobook audiobook;
  final List<File> audioFiles;
  final String positionKey;
  final SrtBook? srtBook;

  /// 非空 = 音频在服务器上流式播放，[audioFiles] 是占位文件。
  final AudiobookRemotePlayback? remote;
}
