/// 统一更新提醒的域枚举与事件身份构造（v101）。
///
/// 这一层是纯的：不碰数据库、不碰 UI，只回答两个问题——「有哪些域」和「这条
/// 事件的身份怎么拼」。四个投递方各自 import 它，身份格式因此只有一份定义。
library;

/// 一类通知的已读 / 清除状态在配对设备之间同不同步（反馈 Zb7o3jYFLb）。
///
/// 判据只有一条：这条通知说的事实是不是**与设备无关**。
enum NoticeSyncScope {
  /// 外部世界发生的事（出了新集 / 新章 / 新版本）：每台设备说的是同一件事，在一台上看过
  /// 或清掉就不用再看第二遍。
  shared,

  /// 这台设备自己做的一次操作的结果（装上了某个扩展、某次下载失败了）：别的设备上没有
  /// 发生这件事，也不能由别的设备替它「看过」。不同步。
  deviceLocal,
}

/// 更新提醒的域。值域**独立于**其它媒体枚举（`MediaKind` 等）：这里分的是
/// 「提醒的来源」而不是「媒体种类」——扩展更新和 app 更新根本不是媒体，硬塞
/// 进 `MediaKind` 只会让那个枚举多两个没人用的成员。跨域换算不存在，也不需要。
enum UpdateFeedKind {
  /// 订阅的番剧下载到新集。
  videoEpisode(
    'videoEpisode',
    'updates_notify_video_episode',
    NoticeSyncScope.shared,
  ),

  /// 在线漫画（Mihon / Aidoku 源）出新章。
  mangaChapter(
    'mangaChapter',
    'updates_notify_manga_chapter',
    NoticeSyncScope.shared,
  ),

  /// 已装漫画扩展有新版本。
  mangaExtension(
    'mangaExtension',
    'updates_notify_manga_extension',
    NoticeSyncScope.shared,
  ),

  /// Fushi 自身有新发布版本。
  appRelease(
    'appRelease',
    'updates_notify_app_release',
    NoticeSyncScope.shared,
  ),

  /// 已装视频（Aniyomi）扩展有新版本。与 [mangaExtension] 分开成域：两个生态的
  /// 扩展页、开关与「要不要提醒」各自独立，混成一个域就没法只关其中一边。
  ///
  /// **追加在末尾**：`updateNotificationId` 的分组 id 用 `index` 占高位，插在
  /// 中间会让既有域的分组通知 id 跨版本漂移，撤不掉上个进程发的那条。
  animeExtension(
    'animeExtension',
    'updates_notify_anime_extension',
    NoticeSyncScope.shared,
  ),

  /// 已装小说（LNReader）插件有新版本。同样**追加在末尾**（理由见
  /// [animeExtension]）；与漫画 / 视频扩展各自成域，开关独立。
  novelExtension(
    'novelExtension',
    'updates_notify_novel_extension',
    NoticeSyncScope.shared,
  );

  const UpdateFeedKind(this.dbValue, this.enabledPrefKey, this.syncScope);

  /// 落 `update_feed_entries.kind` 的字面量。与枚举名同形，但**显式写死**：
  /// 枚举名是可重构的代码符号，列值是已落地的数据，两者不该被同一次改名连坐。
  final String dbValue;

  /// 每个域一个「要不要提醒」的开关，落 `preferences`（键名冻结）。写成构造参数而不是
  /// 计算型 getter：键的值域由枚举常量闭合，`fushi_raw_pref_access` 按常量值判它受限。
  final String enabledPrefKey;

  /// 本域通知的已读 / 清除状态跨不跨设备（判据见 [NoticeSyncScope]）。必填：新增一个域
  /// 不表态就编不过。域内个别条目是本机操作结果的，由那类条目自己的枚举再声明
  /// （[ExtensionAutoUpdateOutcome.syncScope]）。
  final NoticeSyncScope syncScope;

  /// 未登记的 [dbValue] 返回 null（旧版本写下的、本版本已删的域，读回来不该崩）。
  static UpdateFeedKind? fromDbValue(String value) {
    for (final UpdateFeedKind kind in UpdateFeedKind.values) {
      if (kind.dbValue == value) return kind;
    }
    return null;
  }
}

/// 系统通知总开关（关掉后仍照常投递、照常出红点，只是不弹系统通知）。
const String kUpdateSystemNotificationsPref = 'updates_system_notifications';

/// 已读条目的保留时长：超过这么久的**已读**条目会被清掉（未读的永不清，见
/// `pruneSeenUpdateFeedEntries`）。
const Duration kUpdateFeedSeenRetention = Duration(days: 30);

/// 事件主键 = `'<kind>|<targetKey>'`。
String updateFeedEntryId(UpdateFeedKind kind, String targetKey) =>
    '${kind.dbValue}|$targetKey';

/// 番剧新集的域内身份。集号带进身份是刻意的：下一集是**另一条**事件，不该
/// 复用上一集的已读状态。
String videoEpisodeTargetKey({
  required int collectionId,
  required String episodeKey,
}) => '$collectionId|$episodeKey';

/// [videoEpisodeTargetKey] 里的 `episodeKey`（视频 uid）。合集 id 是本机自增 id，跨设备
/// 只能认 uid。
String videoEpisodeUidOf(String targetKey) =>
    targetKey.substring(targetKey.indexOf('|') + 1);

/// 漫画新章的域内身份。
///
/// `bookKey` 是 `epub_books` 主键（在线漫画那支是 `<runtime>-<sha256 前 32>`，
/// 由源身份摘要而来，不随标题改名变化）；`chapterKey` 是**源内**章节身份
/// （Mihon = `chapter.url`，Aidoku = `chapter['key']`），与
/// `manga_chapter_states.chapterKey` 同一族——源刷新后章节顺序和索引都会变，
/// key 不变，所以这里同样刻意不用 index。
String mangaChapterTargetKey({
  required String bookKey,
  required String chapterKey,
}) => '$bookKey|$chapterKey';

/// 扩展新版的域内身份（漫画 / 视频 / 小说扩展三个域共用）。带版本令牌：同一
/// 扩展的下一个版本是另一条事件。[versionKey] 是宿主的稳定版本令牌（Mihon =
/// versionCode 的十进制串，与 v101 起落库的身份同形；LNReader = 版本号串）。
String extensionTargetKey({
  required String extensionId,
  required String versionKey,
}) => '$extensionId|$versionKey';

/// 后台自动更新扩展的结果（[ExtensionAutoUpdateOutcome]）在更新中心的身份：
/// 在「有新版」那条身份后缀结果名。与「有新版」**不是同一条**事件——那条可能
/// 早就投递过（自动更新关着时、或上次被推迟），插入是幂等的，复用同一身份结果就
/// 永远落不进去。
String extensionAutoUpdateTargetKey({
  required String extensionId,
  required String versionKey,
  required ExtensionAutoUpdateOutcome outcome,
}) =>
    '${extensionTargetKey(extensionId: extensionId, versionKey: versionKey)}'
    '|${outcome.name}';

/// 后台自动更新一个扩展的结局。
enum ExtensionAutoUpdateOutcome {
  /// 已装上新版。
  installed(NoticeSyncScope.deviceLocal),

  /// 没装上，需要用户回扩展页手动处理（签名变了、下载失败……原因进 detailJson）。
  failed(NoticeSyncScope.deviceLocal);

  const ExtensionAutoUpdateOutcome(this.syncScope);

  /// 这种结局的通知跨不跨设备（判据见 [NoticeSyncScope]）。
  final NoticeSyncScope syncScope;
}

/// [extensionAutoUpdateTargetKey] 的逆：扩展域的一条 [targetKey] 是哪种自动更新结局；
/// 「有新版」那种条目返回 null。
ExtensionAutoUpdateOutcome? extensionAutoUpdateOutcomeOf(String targetKey) {
  final List<String> parts = targetKey.split('|');
  // 至少是 `<扩展>|<版本>|<结局>`：扩展 id 恰好叫 `installed` 的不会误认。
  if (parts.length < 3) return null;
  for (final ExtensionAutoUpdateOutcome outcome
      in ExtensionAutoUpdateOutcome.values) {
    if (outcome.name == parts.last) return outcome;
  }
  return null;
}

/// app 新版的域内身份 = 版本串本身。
String appReleaseTargetKey(String version) => version;
