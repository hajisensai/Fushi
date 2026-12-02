part of '../local_library_host_service.dart';

/// 有声书域（B4 按域拆出）：清单、字幕延迟、导出 / 打包 / 导入 / 删除、播放位置。
/// 持有自己的装配期依赖（见构造器）。
@hostAssembly
final class LocalAudiobookLibraryHost extends _LibraryHostModule
    with _LocalLibraryHostShared
    implements
        AudiobookLibraryHost,
        AudiobookDelayHost,
        AudiobookSubtitleHost,
        AudiobookContentRevisionHost {
  LocalAudiobookLibraryHost({
    required LibraryHostContext context,
    required Directory audioDatabaseRoot,
  }) : _audioDatabaseRoot = audioDatabaseRoot,
       super(context);

  /// importAudiobook 音频文件落盘根目录。
  final Directory _audioDatabaseRoot;

  /// host 当前可导出的有声书清单：按有声书单一身份（`audiobook_identities`，v183 I1）
  /// 逐个列出，wire 身份 = `progress_key`（有正文书是 bookKey、独立字幕书是 uid）。
  ///
  /// - 有正文书（EPUB / 漫画）：要求 `audiobooks` 行与同一身份的配对 `srt_books` 行齐备
  ///   （旧对端的 `hasAudiobook` 判据），发 `bookKey` + 配对行 uid。
  /// - 独立字幕书（含 BUG-4197 那种 book_key 指向生成正文的）：发 `bookKey = ''` + uid。
  ///
  /// 以前按「audiobooks 行 → 按 bookKey 找 srt 行」与「srt 行里不是配对的」两趟枚举再
  /// 去重，判据散在 `isStandaloneSubtitleBook`；现在是身份的绑定种类。
  @override
  Future<List<RemoteAudiobookInfo>> listAudiobooks() async {
    final List<RemoteAudiobookInfo> result = <RemoteAudiobookInfo>[];
    // 清单内联断点 + 调轴（互联完整支持批次）：与视频清单同范式，sweep/下载回填
    // 免逐本 GET（旧实现 N 本书 = N 次网络往返）。一趟 prefs 批读。
    final Map<String, String> allPrefs = await _db.getAllPrefs();
    // 上锁的字幕书 / 有声书（按 uid 或配对正文书的 bookKey）标 locked。
    final MediaLockSnapshot locks = await MediaLockSnapshot.load(_db);
    // `hasAudio` 与 `contentRevision` 是清单里问磁盘的两个字段（BUG-2551）：其余全是
    // DB 行的投影，而「有行」不等于「有音频」。hasAudio 判据与导出打包同源（音频解析
    // 同一份），否则 client 会收到「清单说有、包里是空」的自相矛盾清单；内容版本与包
    // 端点的导出缓存同源（[audiobookContentState]），一次遍历同时得出。
    for (final AudiobookIdentityRows rows in await loadAllAudiobookIdentityRows(
      _db,
    )) {
      final SrtBookRow? srt = rows.srtBook;
      if (srt == null || !rows.exists) continue;
      final String identity = rows.identity.progressKey;
      final String bookKey = rows.identity.bookKey ?? '';
      final AudiobookContentState content = await audiobookContentState(
        audiobook: rows.audiobook,
        srtBook: srt,
      );
      result.add(
        RemoteAudiobookInfo(
          bookKey: bookKey,
          uid: srt.uid,
          title: srt.title,
          hasAudio: content.hasAudio,
          contentRevision: content.revision,
          positionMs: PrefCodec.decode<int>(
            allPrefs[audiobookPositionPrefKey(identity)] ?? '',
            0,
          ),
          positionUpdatedAtMs: PrefCodec.decode<int>(
            allPrefs[audiobookPositionAtPrefKey(identity)] ?? '',
            0,
          ),
          delayMs: PrefCodec.decode<int>(
            allPrefs[audiobookDelayPrefKey(identity)] ?? '',
            0,
          ),
          delayUpdatedAtMs: PrefCodec.decode<int>(
            allPrefs[audiobookDelayAtPrefKey(identity)] ?? '',
            0,
          ),
          // `SrtBooks.importedAt`：client 书架的远端占位卡据此排进「导入时间」序
          // （与 [RemoteBookInfo.importedAt] 同范式）。
          importedAt: srt.importedAt,
          locked:
              locks.isSrtBookLocked(srt.uid) ||
              (bookKey.isNotEmpty && locks.isBookLocked(bookKey)),
        ),
      );
    }
    return result;
  }

  /// 身份键为 [identity] 的有声书此刻的内容版本（[AudiobookContentRevisionHost]）：
  /// 身份换算与 [exportAudiobook] 同一处（[loadAudiobookIdentityRowsByWireIdentity]），
  /// 值与 [listAudiobooks] 的 `contentRevision` 同源。查无此书返回 null。
  @override
  Future<String?> audiobookContentRevision(String identity) async {
    _assertSafeName(identity);
    final AudiobookIdentityRows? rows =
        await loadAudiobookIdentityRowsByWireIdentity(_db, identity);
    final SrtBookRow? srt = rows?.srtBook;
    if (rows == null || srt == null || !rows.exists) return null;
    return (await audiobookContentState(
      audiobook: rows.audiobook,
      srtBook: srt,
    )).revision;
  }

  /// 读 host 端有声书 [identity] 的调轴（[AudiobookDelayHost]）。值键是既有
  /// `audiobook_delay_` pref（旧数据无戳记 0，被任何带戳对端值盖过）。
  @override
  Future<({int delayMs, int updatedAtMs})> getAudiobookDelay(
    String identity,
  ) async {
    final int delay = await _db.getPrefTyped<int>(
      audiobookDelayPrefKey(identity),
      0,
    );
    final int at = await _db.getPrefTyped<int>(
      audiobookDelayAtPrefKey(identity),
      0,
    );
    return (delayMs: delay, updatedAtMs: at);
  }

  /// 把 client 上报的有声书 [identity] 调轴写入 host（[AudiobookDelayHost]）。
  /// 存在性闸门 / clamp / 未来戳截断 / LWW 与视频 [putVideoDelay] 同纪律；
  /// 有声书调轴本地读取就是这对 prefs，写入即对 host 本机播放生效（无行写穿）。
  @override
  Future<void> putAudiobookDelay(
    String identity,
    int delayMs,
    int updatedAtMs,
  ) async {
    if (!await audiobookExists(identity)) return;
    final int clamped = delayMs.clamp(
      -kVideoSubtitleDelayLimitMs,
      kVideoSubtitleDelayLimitMs,
    );
    final int cappedAt = capFutureSyncStamp(
      updatedAtMs,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    // 「严格较新者胜」（[resolveDelayLww] 的 a=已存值 平局规则）的比较与写入同一
    // 事务（BUG-5610）：旧实现先读后写，读与写之间 host 本机调轴写下的更新值会被
    // 这次过期判定盖掉，值与戳也分两次提交。
    await _db.applyStampedIntPrefIfNewer(
      valueKey: audiobookDelayPrefKey(identity),
      stampKey: audiobookDelayAtPrefKey(identity),
      value: clamped,
      stampMs: cappedAt,
    );
  }

  /// 即时把身份键为 [identity] 的有声书打包成临时文件，返回该文件。
  /// 调用方负责删除返回的临时文件（及其父临时目录）。
  ///
  /// [identity] 是 wire 身份（= `progress_key`），换算成有声书单一身份后按绑定分派：
  /// 有正文书打含 audiobook 段的包（要求配对 `srt_books` 行在），独立字幕书打无 audiobook
  /// 段的纯 SRT 包。查不到抛 [StateError]；含路径穿越字符时抛 [ArgumentError]。
  @override
  Future<File> exportAudiobook(String identity) async {
    _assertSafeName(identity);
    final _ExportSource source = await _exportSourceOf(identity);
    final Directory tmpDir = await createScratchTemp('fushi_audiobook_export');
    final File out = File(p.join(tmpDir.path, '$identity.fushiaudio'));
    await _packages.exportAudioDatabasePackage(
      srtBookUid: source.srtBookUid,
      outputFile: out,
      bookKey: source.bookKey,
    );
    return out;
  }

  /// 只打身份键为 [identity] 的有声书**字幕侧**（[AudiobookSubtitleHost]）：身份换算
  /// 与 [exportAudiobook] 同一处。
  @override
  Future<File> exportAudiobookSubtitles(String identity) async {
    _assertSafeName(identity);
    final _ExportSource source = await _exportSourceOf(identity);
    final Directory tmpDir = await createScratchTemp(
      'fushi_audiobook_subs_export',
    );
    final File out = File(p.join(tmpDir.path, '$identity.fushisubs'));
    await _packages.exportAudioSubtitlePackage(
      srtBookUid: source.srtBookUid,
      outputFile: out,
      bookKey: source.bookKey,
    );
    return out;
  }

  /// wire 身份 → 打包来源（srt 行 uid + 有正文书时的 bookKey；纯 SRT 包传 null，包管线
  /// 据此省略 audiobook 段、cue 走 uid 命名空间）。
  Future<_ExportSource> _exportSourceOf(String identity) async {
    final AudiobookIdentityRows? rows =
        await loadAudiobookIdentityRowsByWireIdentity(_db, identity);
    final SrtBookRow? srt = rows?.srtBook;
    if (rows == null || srt == null || !rows.exists) {
      throw StateError('audiobook not found for identity: $identity');
    }
    return (srtBookUid: srt.uid, bookKey: rows.identity.bookKey);
  }

  /// 廉价判断 host 库是否存在 wire 身份为 [identity] 的有声书（BUG-471a）：只查身份
  /// 与它名下的行，不触发 [exportAudiobook] 的整包打包 zip I/O。与
  /// [putAudiobookPosition] 自身用的存在性闸门同一判据。
  @override
  Future<bool> audiobookExists(String identity) async {
    _assertSafeName(identity);
    final AudiobookIdentityRows? rows =
        await loadAudiobookIdentityRowsByWireIdentity(_db, identity);
    return rows?.exists ?? false;
  }

  /// 把有声书包文件导入 host（解包写 DB + 音频文件）。
  @override
  Future<void> importAudiobook(
    File packageFile, {
    String? bookKeyOverride,
  }) async {
    final Directory root = _audioDatabaseRoot;
    await _runExclusive(() async {
      await _packages.importAudioDatabasePackage(
        packageFile: packageFile,
        audioDatabaseRoot: root,
        bookKeyOverride: bookKeyOverride,
      );
    });
  }

  /// 从 host 删除 wire 身份为 [identity] 的有声书（身份名下的 Audiobooks / SrtBooks /
  /// AudioCues 行 + 磁盘音频目录）。[identity] 含路径穿越字符时抛 [ArgumentError]；
  /// 不存在则静默跳过（幂等）。
  @override
  Future<void> deleteAudiobook(String identity) async {
    _assertSafeName(identity);
    await _runExclusive(() async {
      final AudiobookIdentityRows? rows =
          await loadAudiobookIdentityRowsByWireIdentity(_db, identity);
      if (rows == null || !rows.exists) return; // 幂等：不存在则静默跳过
      final String audiobookId = rows.identity.audiobookId;
      switch (rows.identity.binding) {
        case EpubTextBinding(:final String bookKey):
        case MangaTextBinding(:final String bookKey):
          // 先取 audioRoot，再删 DB 行（磁盘清理在 DB 删除后，同 deleteBook 顺序）。
          final String? audioRoot = rows.audiobook!.audioRoot;
          // 同一身份名下的 srt 行（配对行）一起删，cue 由 deleteSrtBookByUid 级联。
          // 它们的跨设备身份是 bookKey，由下面的 audiobook 墓碑覆盖；不另写 srtbook
          // 墓碑，否则对端会弹两条重复确认（与 SrtBookRepository.delete 同源）。
          for (final SrtBookRow srt in await (_db.select(
            _db.srtBooks,
          )..where((t) => t.audiobookId.equals(audiobookId))).get()) {
            await _db.deleteSrtBookByUid(srt.uid);
          }
          // 删除 Audiobooks 行（及其 audioCues 级联，via deleteAudiobookByBookKey）。
          await _db.deleteAudiobookByBookKey(bookKey);
          // BUG-2945：同步删除墓碑，其它设备经 /api/tombstones 跟着删。
          await _writeHostSyncTombstone(SyncTombstoneKind.audiobook, bookKey);
          await _deleteAudioRootIfPersisted(audioRoot);
        case StandaloneSrtTextBinding():
          // 独立字幕书：按 uid 删 SrtBooks 行（级联 uid 命名空间的 audioCues）+ 其持久
          // 音频目录。srtbook 墓碑只对 [ownsSrtbookTombstone] 的行写（有生成正文的由正文书的 book
          // 墓碑覆盖），与 SrtBookRepository.delete / _collectPresentDeletionKeys 同一
          // 判据。
          final SrtBookRow srt = rows.srtBook!;
          final String? audioRoot = srt.audioRoot;
          if (await _db.deleteSrtBookByUid(srt.uid) > 0 &&
              ownsSrtbookTombstone(srt)) {
            await _writeHostSyncTombstone(SyncTombstoneKind.srtbook, srt.uid);
          }
          await _deleteAudioRootIfPersisted(audioRoot);
      }
    });
  }

  /// 删除 [audioRoot] 磁盘目录，但仅当它在 app 内部持久根（<appDoc>/audiobooks）下
  /// —— 绝不递归删用户「引用导入」的原始外部目录（TODO-935 ①A）。
  Future<void> _deleteAudioRootIfPersisted(String? audioRoot) async {
    if (audioRoot == null || audioRoot.isEmpty) return;
    final String persistRoot = await AudiobookStorage.audiobooksRootDir();
    final bool referenced = AudiobookStorage.isReferencedPath(
      filePath: audioRoot,
      persistRoot: persistRoot,
    );
    if (!referenced) {
      final Directory dir = Directory(audioRoot);
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }

  /// 读 host 端有声书 [bookKey] 的播放断点（BUG-471）。真相源是
  /// `audiobook_pos_<bookKey>` + `audiobook_pos_at_<bookKey>` prefs（host 本机播放
  /// 与远端 resume 路径统一写此键空间，见 [AudiobookRepository.updatePositionMs]）。
  ///
  /// 向后兼容：旧数据只写位置不写时间戳，缺时间戳时记 0，被任何带时间戳的对端进度
  /// 在 [resolvePositionLww] 中盖过——既能读出旧本机播放位置，又不让无时间戳
  /// 旧值盖过更新的对端进度。
  @override
  Future<({int positionMs, int updatedAtMs})> getAudiobookPosition(
    String bookKey,
  ) async {
    final int pos = await _db.getPrefTyped<int>(
      audiobookPositionPrefKey(bookKey),
      0,
    );
    final int at = await _db.getPrefTyped<int>(
      audiobookPositionAtPrefKey(bookKey),
      0,
    );
    return (positionMs: pos, updatedAtMs: at);
  }

  /// 把 client 上报的有声书 [bookKey] 断点写入 host（BUG-471）。旧口径（无前置
  /// 条件、丢弃回执），等价于 [putAudiobookPositionChecked]`(expectedPositionsMs: null)`。
  @override
  Future<void> putAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  ) async {
    await putAudiobookPositionChecked(bookKey, positionMs, updatedAtMs);
  }

  /// 带回执与可选前置条件的有声书断点写入（BUG-4431，[LivePositionWriteHost]）。
  ///
  /// 存在性闸门：host 无该 bookKey 的 Audiobooks 行 → [LiveWriteResult.missing]，
  /// 不写孤儿 `audiobook_pos_` pref（与视频「视频不存在不写脏」、书「书不存在不写
  /// 孤儿行」同语义）。判定口径只在 [resolveLivePositionWrite] 一处。
  Future<LivePositionWriteOutcome> putAudiobookPositionChecked(
    String identity,
    int positionMs,
    int updatedAtMs, {
    List<int>? expectedPositionsMs,
  }) async {
    final String bookKey = identity;
    // host 库不存在该有声书 → missing（防任意 client 上报任意 key 写脏 prefs）。
    // srt-backed 按 bookKey 查 Audiobooks；纯 SRT standalone 按 uid 查 SrtBooks。
    // 进度 pref key = audiobook_pos_<identity>：standalone 的 identity=uid 恰为
    // SrtBook 进度键，故写穿即写到正确命名空间。
    if (await _db.getAudiobookByBookKey(bookKey) == null &&
        await _db.getSrtBookByUid(bookKey) == null) {
      return const LivePositionWriteOutcome(
        result: LiveWriteResult.missing,
        positionMs: 0,
        updatedAtMs: 0,
      );
    }
    // 读-比较-写在同步状态窄锁内（与 [putBookProgress] 同纪律）：两个对端并发上报
    // 不会互相用旧值盖掉对方；不用 _runExclusive，免得排在本机整轮同步后面超时。
    // 同时放进一个 DB 事务（BUG-3537）：本机出站同步落地在事务里比较后写入，这里
    // 的读-比较-写也须原子，否则出站落地插在「读 current」与「写 winner」之间会被
    // 按旧 current 算出的 winner 盖掉。前置条件也在同一事务里比较。
    late LivePositionWriteOutcome outcome;
    await _runSyncStateExclusive(
      () => _db.transaction(() async {
        final ({int positionMs, int updatedAtMs}) current =
            await getAudiobookPosition(bookKey);
        // BUG-3367：上报戳截到 host 当前时刻 + 余量；已存的超限毒戳按 0 比较以便自愈。
        final ({
          LiveWriteResult result,
          ({int positionMs, int updatedAtMs}) next,
        })
        decision = resolveLivePositionWrite(
          current: current,
          positionMs: positionMs,
          updatedAtMs: updatedAtMs,
          expectedPositionsMs: expectedPositionsMs,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        if (decision.result == LiveWriteResult.applied) {
          await _db.setPrefTyped<int>(
            audiobookPositionPrefKey(bookKey),
            decision.next.positionMs,
          );
          await _db.setPrefTyped<int>(
            audiobookPositionAtPrefKey(bookKey),
            decision.next.updatedAtMs,
          );
        }
        outcome = LivePositionWriteOutcome(
          result: decision.result,
          positionMs: decision.next.positionMs,
          updatedAtMs: decision.next.updatedAtMs,
        );
      }),
    );
    return outcome;
  }
}

/// [LocalAudiobookLibraryHost._exportSourceOf] 的结果。
typedef _ExportSource = ({String srtBookUid, String? bookKey});
