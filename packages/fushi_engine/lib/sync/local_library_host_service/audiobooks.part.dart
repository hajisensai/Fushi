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
    required LocalProgressOnlyHost progressOnly,
  }) : _audioDatabaseRoot = audioDatabaseRoot,
       _progressOnly = progressOnly,
       super(context);

  /// importAudiobook 音频文件落盘根目录。
  final Directory _audioDatabaseRoot;

  /// 有声书不在库时的断点记录（progress-only，与书 / 视频模块共用一个）。
  final LocalProgressOnlyHost _progressOnly;

  /// host 当前可导出的有声书清单。
  ///
  /// 两类：
  /// - **srt-backed**（既有 Audiobooks 又有 SrtBooks 行）：身份键 = bookKey（不变）。
  /// - **纯 SRT（standalone）有声书**（SrtBooks 行 bookKey 为空、无 Audiobooks 行）：
  ///   身份键 = uid。旧枚举只遍历 Audiobooks 表，完全遗漏这类书 → 无法跨设备下载。
  @override
  Future<List<RemoteAudiobookInfo>> listAudiobooks() async {
    final List<AudiobookRow> rows = await _db.getAllAudiobooks();
    final List<RemoteAudiobookInfo> result = <RemoteAudiobookInfo>[];
    final Set<String> emittedUids = <String>{};
    // 清单内联断点 + 调轴（互联完整支持批次）：与视频清单同范式，sweep/下载回填
    // 免逐本 GET（旧实现 N 本书 = N 次网络往返）。一趟 prefs 批读。
    final Map<String, String> allPrefs = await _db.getAllPrefs();
    // 上锁的字幕书 / 有声书（按 uid 或配对正文书的 bookKey）标 locked。
    final MediaLockSnapshot locks = await MediaLockSnapshot.load(_db);
    RemoteAudiobookInfo build(
      String bookKey,
      String uid,
      String? title, {
      required int importedAt,
      required AudiobookContentState content,
    }) {
      final String identity = bookKey.isNotEmpty ? bookKey : uid;
      return RemoteAudiobookInfo(
        bookKey: bookKey,
        uid: uid,
        title: title,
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
        importedAt: importedAt,
        locked:
            locks.isSrtBookLocked(uid) ||
            (bookKey.isNotEmpty && locks.isBookLocked(bookKey)),
      );
    }

    // `hasAudio` 与 `contentRevision` 是清单里问磁盘的两个字段（BUG-2551）：其余全是
    // DB 行的投影，而「有行」不等于「有音频」。hasAudio 判据与导出打包同源（音频解析
    // 同一份），否则 client 会收到「清单说有、包里是空」的自相矛盾清单；内容版本与包
    // 端点的导出缓存同源（[audiobookContentState]），一次遍历同时得出。
    for (final AudiobookRow r in rows) {
      final SrtBookRow? srt = await _db.getSrtBookByBookKey(r.bookKey);
      if (srt == null) continue;
      result.add(
        build(
          r.bookKey,
          srt.uid,
          srt.title,
          importedAt: srt.importedAt,
          content: await audiobookContentState(audiobook: r, srtBook: srt),
        ),
      );
      emittedUids.add(srt.uid);
    }
    // 独立字幕书（standalone）：不落 Audiobooks 行，身份 = uid。BUG-4197：判据是
    // 「没有 Audiobooks 行」，不是「bookKey 为空」——字幕书导入时由 cue 生成正文
    // EPUB，bookKey 指向那本正文，旧判据把它们整条漏掉（对端只看到一本没有音频的
    // 普通书）。EPUB 有声书的配对行（正文是用户的书）不算，见 isStandaloneSubtitleBook。
    final Set<String> audiobookKeys = <String>{
      for (final AudiobookRow r in rows) r.bookKey,
    };
    final List<SrtBookRow> srtRows = await _db.getAllSrtBooks();
    for (final SrtBookRow srt in srtRows) {
      if (!isStandaloneSubtitleBook(
        uid: srt.uid,
        bookKey: srt.bookKey,
        audiobookKeys: audiobookKeys,
      )) {
        continue; // srt-backed 已在上面枚举
      }
      if (!emittedUids.add(srt.uid)) continue; // 去重（防重复 uid）
      result.add(
        build(
          '',
          srt.uid,
          srt.title,
          importedAt: srt.importedAt,
          content: await audiobookContentState(audiobook: null, srtBook: srt),
        ),
      );
    }
    return result;
  }

  /// 身份键为 [identity] 的有声书此刻的内容版本（[AudiobookContentRevisionHost]）：
  /// 身份解析与 [exportAudiobook] 同一套（先 Audiobooks.bookKey，再 SrtBooks.uid），
  /// 值与 [listAudiobooks] 的 `contentRevision` 同源。查无此书返回 null。
  @override
  Future<String?> audiobookContentRevision(String identity) async {
    _assertSafeName(identity);
    final AudiobookRow? ab = await _db.getAudiobookByBookKey(identity);
    final SrtBookRow? srt = ab != null
        ? await _db.getSrtBookByBookKey(identity)
        : await _db.getSrtBookByUid(identity);
    if (srt == null) return null;
    return (await audiobookContentState(audiobook: ab, srtBook: srt)).revision;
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
  /// [identity] 解析：先按 bookKey 查 Audiobooks（srt-backed），命中即打含 audiobook
  /// 段的包；否则按 uid 查 SrtBooks（纯 SRT standalone），命中即打无 audiobook 段的
  /// 纯 SRT 包。两者都查不到抛 [StateError]。含路径穿越字符时抛 [ArgumentError]。
  @override
  Future<File> exportAudiobook(String identity) async {
    _assertSafeName(identity);

    // srt-backed：identity = bookKey，Audiobooks 行 + SrtBooks 行齐备。
    final AudiobookRow? ab = await _db.getAudiobookByBookKey(identity);
    if (ab != null) {
      final SrtBookRow? srt = await _db.getSrtBookByBookKey(identity);
      if (srt == null) {
        throw StateError('srtBook not found for bookKey: $identity');
      }
      return _packAudiobook(
        identity: identity,
        srtBookUid: srt.uid,
        bookKey: identity,
      );
    }

    // 纯 SRT（standalone）：identity = uid，无 Audiobooks 行，bookKey 空。
    final SrtBookRow? srtStandalone = await _db.getSrtBookByUid(identity);
    if (srtStandalone != null) {
      return _packAudiobook(
        identity: identity,
        srtBookUid: identity,
        bookKey: null, // 无 Audiobooks 行 → 打纯 SRT 包
      );
    }

    throw StateError('audiobook not found for identity: $identity');
  }

  /// 只打身份键为 [identity] 的有声书**字幕侧**（[AudiobookSubtitleHost]）：身份解析
  /// 与 [exportAudiobook] 同一套（先 Audiobooks.bookKey，再 SrtBooks.uid）。
  @override
  Future<File> exportAudiobookSubtitles(String identity) async {
    _assertSafeName(identity);
    final AudiobookRow? ab = await _db.getAudiobookByBookKey(identity);
    final SrtBookRow? srt = ab != null
        ? await _db.getSrtBookByBookKey(identity)
        : await _db.getSrtBookByUid(identity);
    if (srt == null) {
      throw StateError('audiobook not found for identity: $identity');
    }
    final Directory tmpDir = await Directory.systemTemp.createTemp(
      'fushi_audiobook_subs_export',
    );
    final File out = File(p.join(tmpDir.path, '$identity.fushisubs'));
    await _packages.exportAudioSubtitlePackage(
      srtBookUid: srt.uid,
      outputFile: out,
      bookKey: ab != null ? identity : null,
    );
    return out;
  }

  /// 打包成 `<identity>.fushiaudio` 临时文件（srt-backed 传 [bookKey]；纯 SRT 传
  /// null，包管线据此省略 audiobook 段、cue 走 uid 命名空间）。
  Future<File> _packAudiobook({
    required String identity,
    required String srtBookUid,
    required String? bookKey,
  }) async {
    final Directory tmpDir = await Directory.systemTemp.createTemp(
      'fushi_audiobook_export',
    );
    final File out = File(p.join(tmpDir.path, '$identity.fushiaudio'));
    await _packages.exportAudioDatabasePackage(
      srtBookUid: srtBookUid,
      outputFile: out,
      bookKey: bookKey,
    );
    return out;
  }

  /// 廉价判断 host 库是否存在 bookKey 为 [bookKey] 的有声书（BUG-471a）：仅一次
  /// `Audiobooks` 行查询，不触发 [exportAudiobook] 的整包打包 zip I/O。与
  /// [putAudiobookPosition] 自身用的存在性闸门同一查询。
  @override
  Future<bool> audiobookExists(String identity) async {
    _assertSafeName(identity);
    return _audiobookRowExists(identity);
  }

  /// [audiobookExists] 去掉名字校验的那一半（断点读写用，键可能是任意 client 上报的）。
  Future<bool> _audiobookRowExists(String identity) async {
    if (await _db.getAudiobookByBookKey(identity) != null) return true;
    // 纯 SRT standalone：无 Audiobooks 行，按 uid 查 SrtBooks。
    return await _db.getSrtBookByUid(identity) != null;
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

  /// 从 host 删除 bookKey 为 [bookKey] 的有声书（Audiobooks/SrtBooks/AudioCues 行
  /// + 磁盘音频目录）。[bookKey] 含路径穿越字符时抛 [ArgumentError]；
  /// 不存在则静默跳过（幂等）。
  @override
  Future<void> deleteAudiobook(String bookKey) async {
    _assertSafeName(bookKey);
    await _runExclusive(() async {
      final AudiobookRow? ab = await _db.getAudiobookByBookKey(bookKey);
      if (ab != null) {
        // 先取 audioRoot，再删 DB 行（磁盘清理在 DB 删除后，同 deleteBook 顺序）。
        final String? audioRoot = ab.audioRoot;

        // 删除 SrtBooks 行（按 bookKey），其关联的 SrtBook 级别 audioCues 由事务处理。
        // getSrtBookByBookKey 先拿 uid，再用 deleteSrtBookByUid 级联删 audioCue 行。
        final SrtBookRow? srt = await _db.getSrtBookByBookKey(bookKey);
        if (srt != null) {
          // 关联 SRT 书（bookKey 非空）的跨设备身份是 bookKey，由下面的 audiobook
          // 墓碑覆盖；不另写 srtbook 墓碑，否则对端会弹两条重复确认（与
          // SrtBookRepository.delete 的 standalone 判据同源）。
          await _db.deleteSrtBookByUid(srt.uid);
        }

        // 删除 Audiobooks 行（及其 audioCues 级联，via deleteAudiobookByBookKey）。
        await _db.deleteAudiobookByBookKey(bookKey);
        // BUG-2945：同步删除墓碑，其它设备经 /api/tombstones 跟着删。
        await _writeHostSyncTombstone(SyncTombstoneKind.audiobook, bookKey);

        await _deleteAudioRootIfPersisted(audioRoot);
        return;
      }

      // 纯 SRT standalone：identity = uid，无 Audiobooks 行。按 uid 删 SrtBooks 行
      // （级联 uid 命名空间的 audioCues）+ 其持久音频目录。
      final SrtBookRow? srt = await _db.getSrtBookByUid(bookKey);
      if (srt == null) return; // 幂等：都不存在则静默跳过
      final String? audioRoot = srt.audioRoot;
      // srtbook 墓碑只对 standalone 行写（bookKey 为空，身份 = uid），与
      // SrtBookRepository.delete / _collectPresentDeletionKeys 同一判据。
      if (await _db.deleteSrtBookByUid(srt.uid) > 0 && srt.bookKey.isEmpty) {
        await _writeHostSyncTombstone(SyncTombstoneKind.srtbook, srt.uid);
      }
      await _deleteAudioRootIfPersisted(audioRoot);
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
  ///
  /// host 库里没有这本有声书、但有它的 progress-only 记录（[ProgressOnlyHost]）时回记录；
  /// 没有记录照旧读断点偏好（收养不变式保证有真条目时不会还有记录）。
  @override
  Future<({int positionMs, int updatedAtMs})> getAudiobookPosition(
    String bookKey,
  ) async {
    if (!await _audiobookRowExists(bookKey)) {
      final ProgressOnlyPositionRow? record = await _db.getProgressOnlyPosition(
        ProgressOnlyPositionKind.audiobook,
        bookKey,
      );
      if (record != null) {
        return (positionMs: record.positionMs, updatedAtMs: record.updatedAt);
      }
    }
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
  ///
  /// host 库里没有这本有声书时写它的 progress-only 记录：已有就照常更新；没有且
  /// [createProgressOnly] → 新建（受上限约束）；否则 missing（规则见 [ProgressOnlyHost]）。
  Future<LivePositionWriteOutcome> putAudiobookPositionChecked(
    String identity,
    int positionMs,
    int updatedAtMs, {
    List<int>? expectedPositionsMs,
    bool createProgressOnly = false,
  }) async {
    final String bookKey = identity;
    await _progressOnly._ensureAdopted();
    // 读-比较-写在同步状态窄锁内（与 [putBookProgress] 同纪律）：两个对端并发上报
    // 不会互相用旧值盖掉对方；不用 _runExclusive，免得排在本机整轮同步后面超时。
    // 同时放进一个 DB 事务（BUG-3537）：本机出站同步落地在事务里比较后写入，这里
    // 的读-比较-写也须原子，否则出站落地插在「读 current」与「写 winner」之间会被
    // 按旧 current 算出的 winner 盖掉。前置条件也在同一事务里比较。
    late LivePositionWriteOutcome outcome;
    await _runSyncStateExclusive(
      () => _db.transaction(() async {
        // host 库不存在该有声书 → progress-only 记录（防任意 client 上报任意 key
        // 写脏 prefs）。srt-backed 按 bookKey 查 Audiobooks；纯 SRT standalone 按
        // uid 查 SrtBooks。进度 pref key = audiobook_pos_<identity>：standalone 的
        // identity=uid 恰为 SrtBook 进度键，故写穿即写到正确命名空间。
        if (!await _audiobookRowExists(bookKey)) {
          outcome = await _progressOnly._putPosition(
            ProgressOnlyPositionKind.audiobook,
            bookKey,
            positionMs: positionMs,
            updatedAtMs: updatedAtMs,
            expectedPositionsMs: expectedPositionsMs,
            createProgressOnly: createProgressOnly,
          );
          return;
        }
        // 正常为空操作：万一有漏收养的记录，先并进断点偏好再判定。
        await _db.adoptProgressOnlyAudiobooks(bookKey: bookKey);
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
