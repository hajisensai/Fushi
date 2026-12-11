/// 有声书播放状态的唯一读写口（第 3 批设计 §3.8 I2）。
///
/// 两张表：
/// - `audiobook_progress`（备份「进度」类别）：全书毫秒位置 + LWW 戳，值与戳同行。
/// - `audiobook_playback_settings`（备份「设置」类别）：调轴（值与戳同行）、倍速、音量、
///   正文跟随。`image_pause_sec` 列已冻结：「图片暂停」改成全局偏好（拍板台
///   SKqOPc00k6），这里只剩给一次性接续用的 [AudiobookStateStore.legacyImagePauseSec]。
///
/// 两张表都按 **progress key** 键控：与 `audiobook_identities.progress_key` 同口径——有正文
/// 书（EPUB / 漫画 / 配对字幕书）取 bookKey，纯字幕书取 `srt_books.uid`；互联 / 云同步
/// 的有声书身份（`RemoteAudiobookInfo.identity`）也是它。不加外键：远端有声书在本机可能
/// 没有行（写穿的远端进度）。
///
/// v182 以前这些状态是 `audiobook_<kind>_<key>` 一族偏好键，值与戳分两键存，BUG-4825 /
/// BUG-5610 那类「值与戳分两次提交」要靠专门的事务原语兜；搬表后值与戳是同一行的两列，
/// 一条语句写下，结构上不可能拆开。旧键族已退役（`kV183RetiredPrefKeyFamilies`），写它们
/// 直接抛。
library;

import 'package:drift/drift.dart';

import 'database.dart';
import 'sync_stamp.dart';

/// 一本有声书的位置：全书毫秒 + 最后变动时刻（epoch 毫秒；0 = 时刻未知 / 无记录）。
typedef AudiobookPosition = ({int positionMs, int updatedAtMs});

/// 一本有声书的调轴：毫秒（可负）+ 最后变动时刻（epoch 毫秒；0 = 无记录）。
typedef AudiobookDelay = ({int delayMs, int updatedAtMs});

/// 一本有声书的逐本播放设置，缺省值已填好（没有行 / 列为 NULL 时的值）。
final class AudiobookPlaybackPrefs {
  /// 见字段。
  const AudiobookPlaybackPrefs({
    required this.delayMs,
    required this.speed,
    required this.volume,
    required this.followAudio,
  });

  /// 从表行还原（[row] 为 null = 这本书从未设置过）。
  factory AudiobookPlaybackPrefs.fromRow(AudiobookPlaybackSettingsRow? row) =>
      AudiobookPlaybackPrefs(
        delayMs: row?.delayMs ?? 0,
        speed: row?.speed ?? 1.0,
        volume: row?.volume ?? 1.0,
        followAudio: row?.followAudio ?? true,
      );

  /// 字幕调轴（毫秒，可负）。
  final int delayMs;

  /// 倍速。
  final double speed;

  /// 音量。
  final double volume;

  /// 正文跟随音频。
  final bool followAudio;
}

/// 有声书播放状态的唯一读写口（见库文档）。
final class AudiobookStateStore {
  /// 见库文档。
  const AudiobookStateStore(this._db);

  final FushiDatabase _db;

  $AudiobookProgressRecordsTable get _progress => _db.audiobookProgressRecords;
  $AudiobookPlaybackSettingsTable get _settings =>
      _db.audiobookPlaybackSettings;

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  // ── 位置（audiobook_progress）────────────────────────────────────────

  /// [progressKey] 的位置；无记录 = `(0, 0)`。
  Future<AudiobookPosition> position(String progressKey) async {
    final AudiobookProgressRow? row = await _progressRow(progressKey);
    return (
      positionMs: row?.positionMs ?? 0,
      updatedAtMs: row?.positionAt ?? 0,
    );
  }

  /// 全部有记录的位置（progress key → 位置），同步 sweep 的一次批读。
  Future<Map<String, AudiobookPosition>> allPositions() async {
    final List<AudiobookProgressRow> rows = await _db.select(_progress).get();
    return <String, AudiobookPosition>{
      for (final AudiobookProgressRow r in rows)
        r.progressKey: (positionMs: r.positionMs, updatedAtMs: r.positionAt),
    };
  }

  /// 本机发起的位置写（播放器落断点、用户重置进度）：位置没变（无记录按 0 读）什么都
  /// 不写、返回 false——戳的语义是「位置最后一次变动的时刻」（BUG-2328），暂停 / 退后台 /
  /// 关书的强制 flush 不得重盖戳，否则开书 LWW 会被写入顺序而不是用户行为决定。变了就
  /// 把位置与戳一次写下、返回 true。
  ///
  /// 戳取 [localSyncStampAfter]（`max(now, 已存戳 + 1)`，已存毒戳按 0）：已存戳可能来自
  /// 时钟略快的对端（host 允许 +5 分钟偏差），本机这次写入在因果上晚于它，必须严格更新，
  /// 否则下一轮 LWW 会让旧的对端值把用户刚做的改动拉回去。
  Future<bool> recordLocalPosition(String progressKey, int positionMs) =>
      _db.transaction(() async {
        final AudiobookProgressRow? row = await _progressRow(progressKey);
        if ((row?.positionMs ?? 0) == positionMs) return false;
        await _upsertProgress(
          progressKey,
          positionMs: positionMs,
          positionAt: localSyncStampAfter(
            row?.positionAt ?? 0,
            nowMs: _nowMs(),
          ),
        );
        return true;
      });

  /// 落地对端带戳位置（同步 pull、下载后回填）：仅当 [stampMs] **严格新于**已存戳（无
  /// 记录 0）时写下，返回是否写入。判定与落地戳都经 [syncStampToLand]（两侧毒戳按 0、
  /// 落地戳截到未来余量内，BUG-3367 / BUG-5716）。比较与写入同一事务，调用方拿着过期
  /// 快照也不会盖掉期间本机写下的更新位置；平局保留本机。[nowMs] 缺省 = 现在。
  Future<bool> applyPositionIfNewer(
    String progressKey, {
    required int positionMs,
    required int stampMs,
    int? nowMs,
  }) => _db.transaction(() async {
    final AudiobookProgressRow? row = await _progressRow(progressKey);
    final int? landed = syncStampToLand(
      stampMs,
      row?.positionAt ?? 0,
      nowMs: nowMs ?? _nowMs(),
    );
    if (landed == null) return false;
    await _upsertProgress(
      progressKey,
      positionMs: positionMs,
      positionAt: landed,
    );
    return true;
  });

  /// 比较后写入（BUG-3537）：仅当已存戳（无记录 0）仍是判定时读到的 [expectedStampMs]
  /// 才写，返回是否写入。[positionMs] / [stampMs] 为 null 的一项保持原值（只抬戳、或
  /// 只落位置不动戳——云同步导入的断点没有戳）。重读与写入同一事务。
  Future<bool> compareAndSetPosition(
    String progressKey, {
    required int expectedStampMs,
    int? positionMs,
    int? stampMs,
  }) => _db.transaction(() async {
    final AudiobookProgressRow? row = await _progressRow(progressKey);
    final int storedStamp = row?.positionAt ?? 0;
    if (storedStamp != expectedStampMs) return false;
    await _upsertProgress(
      progressKey,
      positionMs: positionMs ?? row?.positionMs ?? 0,
      positionAt: stampMs ?? storedStamp,
    );
    return true;
  });

  /// 无条件写下位置与戳。只给已经在**调用方事务**里做完判定的写者用（host 收 PUT 的
  /// `resolveLivePositionWrite` 判定）；其余写者走上面三个带判定的入口。
  Future<void> putPosition(
    String progressKey, {
    required int positionMs,
    required int stampMs,
  }) =>
      _upsertProgress(progressKey, positionMs: positionMs, positionAt: stampMs);

  /// 同一个位置换一种编码（BUG-3197：cue 整组换过之后，全书毫秒按新文件时长重算）：
  /// [rebase] 拿到已存位置（> 0 才调用）返回新值；**不盖戳**——用户听到的地方一毫秒
  /// 没动，盖了新戳开书 LWW 会让音频进度无故压过阅读进度。返回换算前后的值，没写返回
  /// null。
  Future<({int before, int after})?> rebasePosition(
    String progressKey,
    int Function(int current) rebase,
  ) => _db.transaction(() async {
    final AudiobookProgressRow? row = await _progressRow(progressKey);
    final int current = row?.positionMs ?? 0;
    if (row == null || current <= 0) return null;
    final int next = rebase(current);
    if (next == current) return null;
    await _upsertProgress(
      progressKey,
      positionMs: next,
      positionAt: row.positionAt,
    );
    return (before: current, after: next);
  });

  Future<AudiobookProgressRow?> _progressRow(String progressKey) =>
      (_db.select(_progress)..where(
            ($AudiobookProgressRecordsTable t) =>
                t.progressKey.equals(progressKey),
          ))
          .getSingleOrNull();

  Future<void> _upsertProgress(
    String progressKey, {
    required int positionMs,
    required int positionAt,
  }) => _db
      .into(_progress)
      .insertOnConflictUpdate(
        AudiobookProgressRecordsCompanion.insert(
          progressKey: progressKey,
          positionMs: Value<int>(positionMs),
          positionAt: Value<int>(positionAt),
        ),
      );

  // ── 播放设置（audiobook_playback_settings）──────────────────────────

  /// [progressKey] 的逐本播放设置（缺省值已填）。
  Future<AudiobookPlaybackPrefs> playbackPrefs(String progressKey) async =>
      AudiobookPlaybackPrefs.fromRow(await _settingsRow(progressKey));

  /// [progressKey] 的调轴；无记录 = `(0, 0)`。
  Future<AudiobookDelay> delay(String progressKey) async {
    final AudiobookPlaybackSettingsRow? row = await _settingsRow(progressKey);
    return (delayMs: row?.delayMs ?? 0, updatedAtMs: row?.delayAt ?? 0);
  }

  /// 全部有设置行的调轴（progress key → 调轴），互联清单 / sweep 的一次批读。
  Future<Map<String, AudiobookDelay>> allDelays() async {
    final List<AudiobookPlaybackSettingsRow> rows = await _db
        .select(_settings)
        .get();
    return <String, AudiobookDelay>{
      for (final AudiobookPlaybackSettingsRow r in rows)
        r.progressKey: (delayMs: r.delayMs ?? 0, updatedAtMs: r.delayAt),
    };
  }

  /// 本机发起的调轴写（与 [recordLocalPosition] 同纪律）：值没变不写、返回 false；变了
  /// 值与戳一次写下，戳严格晚于已存戳（BUG-5610）。
  Future<bool> recordLocalDelay(String progressKey, int delayMs) =>
      _db.transaction(() async {
        final AudiobookPlaybackSettingsRow? row = await _settingsRow(
          progressKey,
        );
        if ((row?.delayMs ?? 0) == delayMs) return false;
        await _patchSettings(
          progressKey,
          AudiobookPlaybackSettingsCompanion(
            delayMs: Value<int?>(delayMs),
            delayAt: Value<int>(
              localSyncStampAfter(row?.delayAt ?? 0, nowMs: _nowMs()),
            ),
          ),
        );
        return true;
      });

  /// 落地对端带戳调轴（同步 pull / host 收 PUT）：仅当 [stampMs] 严格新于已存戳时写下，
  /// 返回是否写入；平局保留本机（与 `resolveDelayLww` 的 a 侧平局规则一致）。判定与落地
  /// 戳经 [syncStampToLand]（与 [applyPositionIfNewer] 同一纪律）。[nowMs] 缺省 = 现在。
  Future<bool> applyDelayIfNewer(
    String progressKey, {
    required int delayMs,
    required int stampMs,
    int? nowMs,
  }) => _db.transaction(() async {
    final AudiobookPlaybackSettingsRow? row = await _settingsRow(progressKey);
    final int? landed = syncStampToLand(
      stampMs,
      row?.delayAt ?? 0,
      nowMs: nowMs ?? _nowMs(),
    );
    if (landed == null) return false;
    await _patchSettings(
      progressKey,
      AudiobookPlaybackSettingsCompanion(
        delayMs: Value<int?>(delayMs),
        delayAt: Value<int>(landed),
      ),
    );
    return true;
  });

  /// 写倍速。
  Future<void> setSpeed(String progressKey, double speed) => _patchSettings(
    progressKey,
    AudiobookPlaybackSettingsCompanion(speed: Value<double?>(speed)),
  );

  /// 写音量。
  Future<void> setVolume(String progressKey, double volume) => _patchSettings(
    progressKey,
    AudiobookPlaybackSettingsCompanion(volume: Value<double?>(volume)),
  );

  /// 写正文跟随音频。
  Future<void> setFollowAudio(String progressKey, bool value) => _patchSettings(
    progressKey,
    AudiobookPlaybackSettingsCompanion(followAudio: Value<bool?>(value)),
  );

  /// 冻结列 `image_pause_sec` 里**最近改过设置的那本书**的值（没有任何书写过 = null）。
  ///
  /// 「图片暂停」原先按书存，拍板台 SKqOPc00k6 改成全局偏好后，本列不再读写；只有 app
  /// 在全局键还没写过时读它一次，把用户最近一次的选择接续成全局值。按 `updated_at`
  /// 取最新——它是这一行任何设置列的最后变动时刻，是「用户最近一次在哪本书上调过设置」
  /// 的最近似量；同刻并列时按 progress key 定序，结果确定。
  Future<int?> legacyImagePauseSec() async {
    final AudiobookPlaybackSettingsRow? row =
        await (_db.select(_settings)
              ..where(
                ($AudiobookPlaybackSettingsTable t) =>
                    t.imagePauseSec.isNotNull(),
              )
              ..orderBy(<OrderClauseGenerator<$AudiobookPlaybackSettingsTable>>[
                ($AudiobookPlaybackSettingsTable t) =>
                    OrderingTerm.desc(t.updatedAt),
                ($AudiobookPlaybackSettingsTable t) =>
                    OrderingTerm.asc(t.progressKey),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row?.imagePauseSec;
  }

  Future<AudiobookPlaybackSettingsRow?> _settingsRow(String progressKey) =>
      (_db.select(_settings)..where(
            ($AudiobookPlaybackSettingsTable t) =>
                t.progressKey.equals(progressKey),
          ))
          .getSingleOrNull();

  /// 只改 [patch] 里给出的列（没有行就建一行，其余列 NULL = 缺省），并盖 `updated_at`。
  /// 单条 upsert 语句：并发写不同列的两个写者不会互相盖掉对方的列。
  Future<void> _patchSettings(
    String progressKey,
    AudiobookPlaybackSettingsCompanion patch,
  ) {
    final AudiobookPlaybackSettingsCompanion row = patch.copyWith(
      progressKey: Value<String>(progressKey),
      updatedAt: Value<int>(_nowMs()),
    );
    return _db
        .into(_settings)
        .insert(
          row,
          onConflict: DoUpdate(
            (_) => row,
            target: <Column<Object>>[_settings.progressKey],
          ),
        );
  }
}
