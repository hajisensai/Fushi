import 'media_source_util.dart';

/// 来源库（扫描根，`MediaSources` 表）的种类登记（架构重构 E2 `SourceKindSpec`）。
///
/// 每个种类的**领域属性**只在这里写一次：落库串、允许的网络传输、条目落在哪张表、
/// 在每个宿主上的支持状态与缺失策略。消费方（app 的扫描器与来源页、服务端的配置校验 /
/// admin / 扫描分派、引擎的对账）一律从这里派生，不再各写一张种类清单或按落库串比较。
/// UI 能力（显示哪些控件、属于哪个功能模块）不在这里——那是 app 的事，app 按本枚举做
/// 穷举表（`source_kind_ui.dart`），新种类没接上就编译失败。
///
/// ⚠️ 与 [MediaKind](media_kind.dart) **不是**同一值域：来源库分
/// book / video / manga / music / game / audiobook（book 源既装 EPUB 也装 SRT 书，不细分；
/// manga 源落 `EpubBooks.format='manga'` 行），`book`≠`epub` 是真实语义差。
///
/// [dbValue] 即落库串，**逐字节冻结**（守卫：source_library_kind_test）。
enum SourceLibraryKind {
  book(
    'book',
    contentMode: SourceContentMode.copiedIntoLibrary,
    networkTransports: <String>['sftp', 'ftp', 'webdav', 'alist'],
    itemStore: SourceItemStore.bookRows,
    app: SourceKindHosted(SourceMissingPolicy.keep),
    server: SourceKindHosted(SourceMissingPolicy.prune),
  ),
  video(
    'video',
    contentMode: SourceContentMode.referencedInPlace,
    // 网络视频条目原地流播：FTP 读不了区间、拖不了进度条，不在其中。
    networkTransports: <String>['sftp', 'webdav', 'alist'],
    itemStore: SourceItemStore.videoRows,
    app: SourceKindHosted(SourceMissingPolicy.keep),
    server: SourceKindHosted(SourceMissingPolicy.prune),
  ),
  manga(
    'manga',
    contentMode: SourceContentMode.copiedIntoLibrary,
    networkTransports: <String>['sftp', 'ftp', 'webdav', 'alist'],
    itemStore: SourceItemStore.mangaRows,
    app: SourceKindHosted(SourceMissingPolicy.keep),
    server: SourceKindHosted(SourceMissingPolicy.prune),
  ),

  /// 音乐（v130，音乐模块）：扫音频文件 + `.cue`，落 `music_tracks`。
  music(
    'music',
    contentMode: SourceContentMode.referencedInPlace,
    // 网络音乐按区间读标签：FTP 读不了区间。
    networkTransports: <String>['sftp', 'webdav', 'alist'],
    itemStore: SourceItemStore.musicTracks,
    app: SourceKindHosted(SourceMissingPolicy.softDelete),
    server: SourceKindDeferred(
      'music libraries are deferred (owner decision 2026-10-28); '
      'see docs/agent/server-parity-gaps.md',
    ),
  ),

  /// 游戏（反馈 9Rm_8JEkGM，Windows 游戏库）：扫来源根下的游戏目录（含 `.exe` 的
  /// 目录一条），落 `galgames`。只收本地来源（exe 要本机拉起）。来源 ↔ 游戏的归属
  /// 记在来源扫描索引里（`game_source_scanner.dart`），不升 schema。
  game(
    'game',
    contentMode: SourceContentMode.referencedInPlace,
    networkTransports: <String>[],
    itemStore: SourceItemStore.galgameEntries,
    app: SourceKindHosted(SourceMissingPolicy.reconcile),
    server: SourceKindNotApplicable(
      'game libraries launch executables on this machine',
    ),
  ),

  /// 有声书（拍板 E6：有声书是独立的库种类）：每个含音频的目录（分碟子目录并进上一层）
  /// 或根下散放的单个音频算一本，目录里可选的 EPUB / 字幕一起入库，正文落 `epub_books`。
  /// 落库串与服务端一直写进 `media_sources` 的串逐字一致，不迁数据。
  ///
  /// app 上与书来源同属书库模块（来源页同一个列表、「添加来源」多一个「有声书文件夹」），
  /// 书来源里的有声书照旧随书配对；两边划书 / 配对是引擎同一份实现
  /// （`audiobook_source_scan.dart`）。app 上缺失策略与书来源一致（拔掉的移动盘回来时
  /// 行与进度都在，BUG-4055 拍板 B）。
  audiobook(
    'audiobook',
    contentMode: SourceContentMode.referencedInPlace,
    networkTransports: <String>[],
    itemStore: SourceItemStore.bookRows,
    app: SourceKindHosted(SourceMissingPolicy.keep),
    server: SourceKindHosted(SourceMissingPolicy.prune),
  );

  const SourceLibraryKind(
    this.dbValue, {
    required this.contentMode,
    required this.networkTransports,
    required this.itemStore,
    required SourceKindHosting app,
    required SourceKindHosting server,
  }) : _app = app,
       _server = server;

  /// `MediaSources.mediaKind` 列的落库串。
  final String dbValue;

  /// 条目内容是拷进受管库（原件之后不再被引用，丢了能对照原件重建），还是原地引用。
  final SourceContentMode contentMode;

  /// 本种类允许的网络传输（`MediaSources.transport` 的值，`local` 总是允许、不列）。
  /// 空 = 只收本地来源。顺序即来源表单协议分段的顺序。
  final List<String> networkTransports;

  /// 本种类的条目落在哪里（来源累计条目数、对账都按它选表）。
  final SourceItemStore itemStore;

  final SourceKindHosting _app;
  final SourceKindHosting _server;

  /// 本种类在 [host] 上的支持状态（已接 / 延后 / 不适用）。
  SourceKindHosting on(LibraryHost host) => switch (host) {
    LibraryHost.app => _app,
    LibraryHost.server => _server,
  };

  /// 本种类在 [host] 上是否已接（能登记来源、能扫描）。
  bool isHostedOn(LibraryHost host) => on(host) is SourceKindHosted;

  /// 本种类在 [host] 上扫描后怎么处理「行还在、文件已消失」的条目；没接返回 null。
  SourceMissingPolicy? missingPolicyOn(LibraryHost host) => switch (on(host)) {
    SourceKindHosted(:final SourceMissingPolicy missingPolicy) => missingPolicy,
    SourceKindDeferred() || SourceKindNotApplicable() => null,
  };

  /// [transport] 是否是本种类允许的传输（`local` 恒允许）。
  bool allowsTransport(String transport) =>
      isLocalSourceTransport(transport) ||
      networkTransports.contains(transport);

  /// 在 [host] 上已接的全部种类，按枚举顺序。
  static List<SourceLibraryKind> hostedOn(LibraryHost host) =>
      <SourceLibraryKind>[
        for (final SourceLibraryKind kind in values)
          if (kind.isHostedOn(host)) kind,
      ];

  /// 严格解析：未知串返回 null（调用方自行决定回退 / 报错）。
  static SourceLibraryKind? tryParse(String? raw) {
    for (final SourceLibraryKind kind in values) {
      if (kind.dbValue == raw) return kind;
    }
    return null;
  }
}

/// 来源库所在的宿主：app（Flutter 客户端）与无头服务端（`fushi_server`）。
enum LibraryHost { app, server }

/// 种类在某个宿主上的支持状态。三态用类型表达：已接（带缺失策略）/ 延后（以后接，带说明）/
/// 不适用（这个宿主上永远不接，带理由）。
sealed class SourceKindHosting {
  const SourceKindHosting();
}

/// 已接：能登记来源、能扫描；[missingPolicy] 决定扫描后怎么处理消失的文件。
final class SourceKindHosted extends SourceKindHosting {
  const SourceKindHosted(this.missingPolicy);

  final SourceMissingPolicy missingPolicy;
}

/// 延后：这个宿主以后会接，现在不收（[note] 写明原因与去处，进报错文案）。
final class SourceKindDeferred extends SourceKindHosting {
  const SourceKindDeferred(this.note);

  final String note;
}

/// 不适用：这个宿主上这个种类没有意义（[reason] 进报错文案）。
final class SourceKindNotApplicable extends SourceKindHosting {
  const SourceKindNotApplicable(this.reason);

  final String reason;
}

/// 扫描后对「行还在、源文件已消失」的条目怎么办。
enum SourceMissingPolicy {
  /// 行与进度保留（拔掉的移动盘 / 离线网络盘回来时一切都在；BUG-4055 拍板 B）。
  keep,

  /// 扫描后对账回收（护栏 + 刮削租约，见引擎 `library_prune_guard.dart`）。
  prune,

  /// 软删（`music_tracks.deleted_at`），由种类自己的扫描器做。
  softDelete,

  /// 种类自己的扫描器对账（游戏按来源扫描索引认领 / 放手）。
  reconcile,
}

/// 来源条目的内容与源文件的关系。
enum SourceContentMode {
  /// 导入时拷进受管库（书 / 漫画）：原件之后不再被引用；受管内容丢了，重扫对照原件重建。
  copiedIntoLibrary,

  /// 原地引用源文件（视频 / 音乐 / 游戏 / 有声书音频）：库里记的就是源文件。
  referencedInPlace,
}

/// 来源扫描出来的库条目（书行、视频行……）落在哪张表。来源根下「哪个文件归哪个条目」
/// 的成员事实不在这里，统一在 `source_entries`（引擎 `SourceEntryStore`）。
enum SourceItemStore {
  /// `epub_books` 里 `sourceId` 指向本来源的全部行（书、有声书正文、字幕书）。
  bookRows,

  /// `epub_books` 里 `format='manga'` 的行。
  mangaRows,

  /// `video_books`。
  videoRows,

  /// `music_tracks`（软删的不算）。
  musicTracks,

  /// `galgames` 行不带 `sourceId`：归属是 `source_entries` 里本来源的 `primary` 行
  /// （`media_uid` = `galgames.id`）。
  galgameEntries,
}
