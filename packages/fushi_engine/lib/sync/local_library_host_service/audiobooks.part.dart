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
        AudiobookContentRevisionHost,
        AudiobookPartialPackageHost {
  LocalAudiobookLibraryHost({
    required LibraryHostContext context,
    required Directory audioDatabaseRoot,
    required LocalProgressOnlyHost progressOnly,
  }) : _audioDatabaseRoot = audioDatabaseRoot,
       _progressOnly = progressOnly,
       super(context);

  /// importAudiobook 音频文件落盘根目录。
  final Directory _audioDatabaseRoot;

  /// 有声书不在库时的位置记录（progress-only，与书 / 视频模块共用一个）。
  final LocalProgressOnlyHost _progressOnly;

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
    // 免逐本 GET（旧实现 N 本书 = N 次网络往返）。两张状态表各一趟批读。
    final AudiobookStateStore state = AudiobookStateStore(_db);
    final Map<String, AudiobookPosition> positions = await state.allPositions();
    final Map<String, AudiobookDelay> delays = await state.allDelays();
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
        _db,
        audiobook: rows.audiobooksRow,
        srtBook: srt,
      );
      // 跨设备可比的内容指纹（BUG-6374），只有 EPUB 有声书有（自动 sweep 只管它们）。
      final AudiobookRow? audiobookRow = rows.audiobooksRow;
      final String? fingerprint = audiobookRow == null
          ? null
          : await audiobookContentFingerprint(
              _db,
              audiobook: audiobookRow,
              srtBook: srt,
              revision: content.revision,
            );
      final List<int> fileDurations =
          audiobookRow?.alignmentFormat == kMangaAlignmentFormat
          ? const <int>[]
          : await audiobookStoredFileDurations(_db, identity);
      result.add(
        RemoteAudiobookInfo(
          bookKey: bookKey,
          uid: srt.uid,
          title: srt.title,
          hasAudio: content.hasAudio,
          contentRevision: content.revision,
          contentFingerprint: fingerprint,
          fileDurationsMs: fileDurations.isEmpty ? null : fileDurations,
          inUse: _packages.audiobookInUse(identity),
          positionMs: positions[identity]?.positionMs ?? 0,
          positionUpdatedAtMs: positions[identity]?.updatedAtMs ?? 0,
          delayMs: delays[identity]?.delayMs ?? 0,
          delayUpdatedAtMs: delays[identity]?.updatedAtMs ?? 0,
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
      _db,
      audiobook: rows.audiobooksRow,
      srtBook: srt,
    )).revision;
  }

  /// 读 host 端有声书 [identity] 的调轴（[AudiobookDelayHost]）：
  /// `audiobook_playback_settings` 的值与戳（无记录 (0, 0)，被任何带戳对端值盖过）。
  @override
  Future<({int delayMs, int updatedAtMs})> getAudiobookDelay(String identity) =>
      AudiobookStateStore(_db).delay(identity);

  /// 把 client 上报的有声书 [identity] 调轴写入 host（[AudiobookDelayHost]）。
  /// 存在性闸门 / clamp / 未来戳截断 / LWW 与视频 [putVideoDelay] 同纪律；
  /// 有声书调轴本地读取就是这一行，写入即对 host 本机播放生效（无行写穿）。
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
    // 「严格较新者胜」（[resolveDelayLww] 的 a=已存值 平局规则）的比较与写入同一
    // 事务（BUG-5610），值与戳同一行一次写下。未来戳截断与毒戳比较在原语里做
    // （[AudiobookStateStore.applyDelayIfNewer]，BUG-3367 / BUG-5716），这里不另截。
    await AudiobookStateStore(
      _db,
    ).applyDelayIfNewer(identity, delayMs: clamped, stampMs: updatedAtMs);
  }

  /// 即时把身份键为 [identity] 的有声书打包成临时文件，返回该文件。
  /// 调用方负责删除返回的临时文件（及其父临时目录）。
  ///
  /// [identity] 是 wire 身份（= `progress_key`），换算成有声书单一身份后按绑定分派：
  /// 有正文书打含 audiobook 段的包（要求配对 `srt_books` 行在），独立字幕书打无 audiobook
  /// 段的纯 SRT 包。查不到抛 [StateError]；含路径穿越字符时抛 [ArgumentError]。
  @override
  Future<File> exportAudiobook(String identity) => _exportPackage(identity);

  @override
  Future<File> exportAudiobookPartial(
    String identity, {
    required Set<AudiobookPackageFile> omit,
  }) => _exportPackage(identity, omit: omit);

  @override
  Future<Set<AudiobookPackageFile>?> checkAudiobookFiles(
    String identity,
    Set<AudiobookPackageFile> offered,
  ) async {
    _assertSafeName(identity);
    if (!await audiobookExists(identity)) return null;
    return offered.intersection(
      (await _packages.audiobookFileDigests(identity)).values.toSet(),
    );
  }

  Future<File> _exportPackage(
    String identity, {
    Set<AudiobookPackageFile> omit = const <AudiobookPackageFile>{},
  }) async {
    _assertSafeName(identity);
    final _ExportSource source = await _exportSourceOf(identity);
    final Directory tmpDir = await createScratchTemp('fushi_audiobook_export');
    // 临时目录独占：固定安全文件名保留扩展名，避免身份串含特殊字符或过长时在 Windows 写盘失败。
    final File out = File(p.join(tmpDir.path, 'audiobook.fushiaudio'));
    await _packages.exportAudioDatabasePackage(
      srtBookUid: source.srtBookUid,
      outputFile: out,
      bookKey: source.bookKey,
      omit: omit,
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
    final File out = File(p.join(tmpDir.path, 'subtitles.fushisubs'));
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
  /// 与它名下的行，不触发 [exportAudiobook] 的整包打包 zip I/O。判据只在
  /// [_existingAudiobookIdentity] 一处，进度读写的存在性闸门用同一个函数。
  @override
  Future<bool> audiobookExists(String identity) async {
    _assertSafeName(identity);
    return await _existingAudiobookIdentity(identity) != null;
  }

  /// wire 身份 [identity] 换算成 host 库里**存在**的有声书身份（[AudiobookIdentityRows.exists]）；
  /// 不存在时 null。[audiobookExists]、进度读写都经它：v182 的「先查 audiobooks 行、再按
  /// uid 查 srt_books 行」会放行配对行 uid（`srtbook_epub_*`），往迁移已并掉的 uid 命名
  /// 空间写孤儿进度（v183 I1 复审）。
  Future<AudiobookIdentity?> _existingAudiobookIdentity(String identity) async {
    final AudiobookIdentityRows? rows =
        await loadAudiobookIdentityRowsByWireIdentity(_db, identity);
    return rows != null && rows.exists ? rows.identity : null;
  }

  /// 把有声书包文件导入 host（解包写 DB + 音频文件）。
  @override
  Future<void> importAudiobook(File packageFile, {String? bookKeyOverride}) =>
      _importPackage(packageFile, bookKeyOverride: bookKeyOverride);

  @override
  Future<void> importAudiobookIfUnchanged(
    File packageFile, {
    required String bookKeyOverride,
    required AudiobookExpectedContent expected,
  }) => _importPackage(
    packageFile,
    bookKeyOverride: bookKeyOverride,
    expected: expected,
  );

  Future<void> _importPackage(
    File packageFile, {
    required String? bookKeyOverride,
    AudiobookExpectedContent? expected,
  }) async {
    final Directory root = _audioDatabaseRoot;
    await _runExclusive(() async {
      await _packages.importAudioDatabasePackage(
        packageFile: packageFile,
        audioDatabaseRoot: root,
        bookKeyOverride: bookKeyOverride,
        expected: expected,
      );
    });
  }

  /// 从 host 删除 wire 身份为 [identity] 的有声书：换算成单一身份后交给
  /// [AudiobookRepository.deleteAudiobookIdentity]（与 app 的删除弹窗、消费远端墓碑同一
  /// 实现：身份名下全部行、cue、持久目录，墓碑按绑定写——BUG-2945，其它设备经
  /// /api/tombstones 跟着删）。[identity] 含路径穿越字符时抛 [ArgumentError]；不存在则
  /// 静默跳过（幂等）。
  @override
  Future<void> deleteAudiobook(String identity) async {
    _assertSafeName(identity);
    await _runDeletion((PeerDeleteOperation? operation) async {
      final AudiobookIdentityRows? rows =
          await loadAudiobookIdentityRowsByWireIdentity(_db, identity);
      if (rows == null) return; // 幂等：不存在则静默跳过
      if (operation != null &&
          (rows.srtBook?.localAddedAt ?? 0) > operation.cutoff) {
        return;
      }
      await AudiobookRepository(_db).deleteAudiobookIdentity(
        rows.identity.audiobookId,
        propagateDeletion: true,
      );
    });
  }

  /// 读 host 端有声书 [identity] 的播放断点（BUG-471）。真相源是 `audiobook_progress`
  /// 的位置与戳（host 本机播放与远端 resume 路径写同一行，见 [AudiobookStateStore]）。
  ///
  /// 戳 0 = 时刻未知（v182 只写位置不写时间戳的旧数据），被任何带时间戳的对端进度在
  /// [resolvePositionLww] 中盖过。
  ///
  /// [identity] 是 wire 身份（[AudiobookIdentity.progressKey]）。host 库有这本有声书 → 先收养
  /// 同身份的 progress-only 记录（[ProgressOnlyHost]）再读；没有 → 它的记录；都没有恒为
  /// `(0, 0)`（存在性判据同 [audiobookExists]），不读任意键的残留进度。
  @override
  Future<({int positionMs, int updatedAtMs})> getAudiobookPosition(
    String identity,
  ) async {
    await _progressOnly._ensureAdopted();
    return _syncStateLocked(
      () => _db.transaction(() async {
        final AudiobookIdentity? resolved = await _existingAudiobookIdentity(
          identity,
        );
        if (resolved == null) {
          final ProgressOnlyPositionRow? record = await _db
              .getProgressOnlyPosition(
                ProgressOnlyPositionKind.audiobook,
                identity,
              );
          return (
            positionMs: record?.positionMs ?? 0,
            updatedAtMs: record?.updatedAt ?? 0,
          );
        }
        await _progressOnly._adoptAudiobook(identity, resolved);
        return AudiobookStateStore(_db).position(resolved.progressKey);
      }),
    );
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
  /// host 库有这本有声书 → 先收养同身份的 progress-only 记录，再写身份的 progress_key（正文书
  /// 绑定是正文 bookKey、独立字幕书是 uid），不写调用方传来的原串。没有 → 写这个 wire 身份的
  /// 记录：已有就照常更新；没有且 [createProgressOnly] → 新建（受上限约束）；否则
  /// [LiveWriteResult.missing]，不写（规则见 [ProgressOnlyHost]）。`audiobook_progress` 从不
  /// 写库里没有的身份（与视频、书同语义）。判定口径只在 [resolveRegisterWrite] 一处。
  Future<LivePositionWriteOutcome> putAudiobookPositionChecked(
    String identity,
    int positionMs,
    int updatedAtMs, {
    List<int>? expectedPositionsMs,
    bool createProgressOnly = false,
  }) async {
    await _progressOnly._ensureAdopted();
    // 读-比较-写在同步状态窄锁内（与 [putBookProgress] 同纪律）：两个对端并发上报
    // 不会互相用旧值盖掉对方；不用 _runExclusive，免得排在本机整轮同步后面超时。
    // 同时放进一个 DB 事务（BUG-3537）：本机出站同步落地在事务里比较后写入，这里
    // 的读-比较-写也须原子，否则出站落地插在「读 current」与「写 winner」之间会被
    // 按旧 current 算出的 winner 盖掉。前置条件也在同一事务里比较；在不在库也在事务里判。
    late LivePositionWriteOutcome outcome;
    await _runSyncStateExclusive(
      () => _db.transaction(() async {
        final AudiobookIdentity? resolved = await _existingAudiobookIdentity(
          identity,
        );
        if (resolved == null) {
          outcome = await _progressOnly._putPosition(
            ProgressOnlyPositionKind.audiobook,
            identity,
            positionMs: positionMs,
            updatedAtMs: updatedAtMs,
            expectedPositionsMs: expectedPositionsMs,
            createProgressOnly: createProgressOnly,
          );
          return;
        }
        await _progressOnly._adoptAudiobook(identity, resolved);
        final String bookKey = resolved.progressKey;
        final ({int positionMs, int updatedAtMs}) current =
            await AudiobookStateStore(_db).position(bookKey);
        // BUG-3367：上报戳截到 host 当前时刻 + 余量；已存的超限毒戳按 0 比较以便自愈。
        final ({
          LiveWriteResult result,
          ({int positionMs, int updatedAtMs}) next,
        })
        decision = resolveRegisterWrite(
          kPlaybackPositionRegister,
          current: current,
          incoming: (positionMs: positionMs, updatedAtMs: updatedAtMs),
          expected: expectedPositionsMs,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        if (decision.result == LiveWriteResult.applied) {
          await AudiobookStateStore(_db).putPosition(
            bookKey,
            positionMs: decision.next.positionMs,
            stampMs: decision.next.updatedAtMs,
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
