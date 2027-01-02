/// 统一发现页的领域模型：跨媒体域（小说/有声书/游戏/漫画）的在线**资源**发现契约。
///
/// 与视频域的元数据发现（`video_discovery_provider.dart`，TMDB/AniList 作品条目 +
/// 跨源身份合并）不同，这里发现的是**可下载资源**（种子/HTTP 直链）：资源天然按源
/// 展示、不做跨源去重合并；聚合只做扇出与部分成功语义（`media_discovery_service.dart`）。
///
/// 条目分两形：目录（[DiscoveryFolder]，仅目录型源产生，点进去继续 browse）与
/// 资源（[DiscoveryResourceItem]，可下载）。用 sealed 层级而不是 `isDirectory` 布尔位，
/// 让「目录没有 payload/体积/做种数」在类型上成立，而不是一堆可空字段的运行时约定。
library;

/// 发现页覆盖的媒体域。各域独立枚举（见 docs/agent/naming.md 术语表），与持久化的
/// `MediaKind` 等值域互不混用；本枚举只活在发现/下载编排层，不落库。
enum DiscoveryMediaKind { novel, audiobook, game, manga }

/// 条目将来会产出的 payload 形态。源在**列表阶段**就已知自己产什么
/// （nyaa 恒 torrent、AList 恒 http），UI 拿到条目即可分流下载动作：
/// torrent 走既有 torrent 后端（`pushGenericMagnet` 链路），http 走
/// `DiscoveryDownloadQueue`——不需要先 resolve 再分流。
enum DiscoveryPayloadKind { torrent, httpFile }

/// 一份 EPUB / PDF 资源要不要「当漫画导入」。这两种格式装文字书还是扫图页，文件名看不出来，
/// 默认一律归书；是漫画只有用户知道，所以做成下载时的选择，而不是来源替他猜。
enum DiscoveryMangaOption {
  /// 不是这类文件，没有可选的。
  unavailable,

  /// 可以选；没选就照 [DiscoveryResourceItem.kind] 入库。
  offered,

  /// 当漫画导入：用户选了（[DiscoveryResourceItem.asManga]），或它就是在漫画页里列出来的。
  chosen,
}

/// 可执行的下载 payload。列表阶段能给就随条目带上（[DiscoveryResourceItem.payload]）；
/// 直链带临期签名的源（AList `/api/fs/get`）列表阶段给 null，下载时经
/// `MediaDiscoverySource.resolvePayload` 延迟物化。
sealed class DiscoveryPayload {
  const DiscoveryPayload();
}

/// 磁链/种子：交给 torrent 后端。
final class DiscoveryTorrentPayload extends DiscoveryPayload {
  const DiscoveryTorrentPayload({required this.magnetUri});

  final String magnetUri;
}

/// 由某个下载后端自己认的 payload：公共代码只转交、不看内容。具体类型在那个后端的目录里
/// （已解析、只下一部分文件的 `.torrent` 见 `media/torrent/discovery_selected_torrent_payload.dart`）。
abstract base class DiscoveryBackendPayload extends DiscoveryPayload {
  const DiscoveryBackendPayload();
}

/// [DiscoveryHttpPayload.companions] 的一项。
final class DiscoveryCompanionFile {
  const DiscoveryCompanionFile({
    required this.url,
    required this.fileName,
    this.headers = const <String, String>{},
    this.required = false,
  }) : text = null;

  /// 内容已经在手里的随附文件（源从接口拿到的歌词 / 字幕文本），落盘时直接写。
  const DiscoveryCompanionFile.text({
    required String this.text,
    required this.fileName,
  }) : url = '',
       headers = const <String, String>{},
       required = false;

  final String url;
  final String fileName;
  final Map<String, String> headers;

  /// 非 null = 不发请求，把它按 UTF-8 写成文件（[url] 为空）。
  final String? text;

  /// 缺了它这个条目就不完整（分成多个音频的有声书）：下不下来整个任务失败，不入库半本。
  final bool required;
}

/// HTTP 直链：交给 HTTP 下载队列。
final class DiscoveryHttpPayload extends DiscoveryPayload {
  const DiscoveryHttpPayload({
    required this.url,
    this.headers = const <String, String>{},
    this.fileName,
    this.sizeBytes,
    this.companions = const <DiscoveryCompanionFile>[],
    this.subdirectory,
  });

  final String url;

  /// 与主文件一起下到同一目录、入库时和主文件一并分类的随附文件（字幕 / 正文 EPUB /
  /// 同一本书的其余音频）。尽力而为：随附文件下不下来不影响主文件，除非它是
  /// [DiscoveryCompanionFile.required]。
  final List<DiscoveryCompanionFile> companions;

  /// 下到落点目录下的这个子目录里（净化后的单级目录名）；null = 直接放落点目录。
  ///
  /// 服务器上文件名只在自己的文件夹里唯一（每本书都有 `01.mp3`、每部漫画都有
  /// `Vol 01.cbz`）的源要给它：都堆在一个目录里，后下的会被当成「已经下过」而导入
  /// 前一本。多个音频的有声书还靠目录名起书名。
  final String? subdirectory;

  /// 该直链要求的额外请求头（Referer/UA 防盗链等）。
  final Map<String, String> headers;

  /// 服务端真实文件名（可与展示标题不同）；null 时由下载侧从 URL 推导。
  final String? fileName;

  /// 源在目录/列表里声称的体积，只作进度提示，不是完整性判据（BUG-2649）。
  final int? sizeBytes;
}

/// 发现结果里的一个条目：目录或资源。
sealed class DiscoveryEntry {
  const DiscoveryEntry({required this.sourceId, required this.title});

  /// 产生本条目的源 id（聚合列表里渲染源徽标用）。
  final String sourceId;

  final String title;
}

/// 目录：点击后以 [DiscoveryRequest.path] = [path] 对同源继续 browse。
final class DiscoveryFolder extends DiscoveryEntry {
  const DiscoveryFolder({
    required super.sourceId,
    required super.title,
    required this.path,
    this.note,
    this.itemCount,
  });

  /// 源内路径（源自定义语义，聚合层只透传）。
  final String path;

  /// 来源补充信息（例如作者）。
  final String? note;

  /// 目录直属资源数；UI 可据此显示卷数。
  final int? itemCount;
}

/// 可下载资源。
final class DiscoveryResourceItem extends DiscoveryEntry {
  const DiscoveryResourceItem({
    required super.sourceId,
    required super.title,
    required this.id,
    required this.kind,
    required this.payloadKind,
    this.payload,
    this.sizeBytes,
    this.dateText,
    this.seeders,
    this.leechers,
    this.coverUrl,
    this.coverHeaders,
    this.detailUrl,
    this.note,
    this.isDownloadable = true,
    this.category,
    this.trusted = false,
    this.remake = false,
    this.contentHint = DiscoveryContentHint.none,
    this.mangaOption = DiscoveryMangaOption.unavailable,
    this.ownerWorkKey,
  });

  /// 同一份资源，下完当漫画导入。只对给得出这个选择的条目有意义。
  DiscoveryResourceItem asManga() =>
      _importedAs(DiscoveryMediaKind.manga, DiscoveryMangaOption.chosen);

  /// 撤回「当漫画导入」：同一份 EPUB / PDF 当书导入。漫画页里列出的条目也一样归书——
  /// 它本来就不是漫画。
  DiscoveryResourceItem asBook() =>
      _importedAs(DiscoveryMediaKind.novel, DiscoveryMangaOption.offered);

  DiscoveryResourceItem _importedAs(
    DiscoveryMediaKind kind,
    DiscoveryMangaOption mangaOption,
  ) {
    assert(this.mangaOption != DiscoveryMangaOption.unavailable);
    return DiscoveryResourceItem(
      sourceId: sourceId,
      title: title,
      id: id,
      kind: kind,
      payloadKind: payloadKind,
      payload: payload,
      sizeBytes: sizeBytes,
      dateText: dateText,
      seeders: seeders,
      leechers: leechers,
      coverUrl: coverUrl,
      coverHeaders: coverHeaders,
      detailUrl: detailUrl,
      note: note,
      isDownloadable: isDownloadable,
      category: category,
      trusted: trusted,
      remake: remake,
      contentHint: contentHint,
      mangaOption: mangaOption,
      ownerWorkKey: ownerWorkKey,
    );
  }

  /// 已知归属的作品键（如从作品入口创建的直链下载）；null 表示入队时尚未绑定作品。
  final String? ownerWorkKey;

  /// 源内稳定 id（去重/防重复入队的身份键；语义源自定义：文件路径、种子页 URL 等）。
  final String id;

  final DiscoveryMediaKind kind;

  final DiscoveryPayloadKind payloadKind;

  /// 列表阶段已物化的 payload；null 表示需要下载时向源 resolve。
  final DiscoveryPayload? payload;

  final int? sizeBytes;

  /// 展示用的发布时间原文（不解析成 DateTime——各源格式/时区五花八门，
  /// 排序仍按源返回顺序，解析只会制造错序假象）。
  final String? dateText;

  /// 种子健康度（仅 torrent 源）。
  final int? seeders;
  final int? leechers;

  final String? coverUrl;

  /// 取 [coverUrl] 时要附的请求头（私有目录的凭据，BUG-3535）；null / 空 = 匿名取。
  ///
  /// 由源按「只给自己 origin」的规则填（OPDS 走 `OpdsServerConfig.credentialHeadersFor`），
  /// 消费方原样转交图片加载器，**不得**拿它去请求别的地址。只存在于内存里的
  /// 列表条目上：图片磁盘缓存只按 URL 记键，不落请求头。
  final Map<String, String>? coverHeaders;

  /// 外部详情页（nyaa view 页等）；「在浏览器打开」动作用。
  final String? detailUrl;

  /// 源特定的一句话标注（nyaa 的 `trusted`、平台标签等），原样展示，
  /// 不参与任何逻辑。
  final String? note;

  /// false 表示该来源只支持展示/辨认，当前下载模块没有可执行 payload。
  final bool isDownloadable;

  /// 源内分类 id（nyaa `categoryId`，如 `3_1` = Literature English-translated）；
  /// 源不给分类时为 null。
  final String? category;

  /// 源标记的 trusted 发布（nyaa HTML 行 class `success`）。
  final bool trusted;

  /// 源标记的 remake（nyaa HTML 行 class `danger`）。nyaa 的行颜色只有一种，
  /// remake 会盖掉 trusted——两者同真在 HTML 路径上不会出现。
  final bool remake;

  /// 标题/体积推断出的内容形态，见 [DiscoveryContentHint]。默认 [DiscoveryContentHint.none]
  /// = 源没跑分类器（非 nyaa 小说域、OPDS、直链源）。
  final DiscoveryContentHint contentHint;

  /// 能不能 / 要不要当漫画导入。直链来源用 `discoveryMangaOptionFor(文件名)` 填。
  final DiscoveryMangaOption mangaOption;
}

/// 资源条目的内容形态提示：Nyaa Literature（`3_x`）里轻小说与扫图漫画、同人志
/// 图包混放，站方没有「小说 vs 漫画」维度，只能靠标题命名规范 + 体积推断
/// （`nyaa_literature_classifier.dart`）。
///
/// 这是**提示**不是事实：发现页默认只隐藏 [manga] 档，[undecided] 保留显示，
/// 用户随时能一键显示被隐藏的条目。
enum DiscoveryContentHint {
  /// 判定为漫画（漫画分领先小说分 ≥ 2）。
  manga,

  /// 判定为小说。
  novel,

  /// 两边信号打平或都没有：保留显示。
  undecided,

  /// 有声书（`Audiobook|MP3|M4B|FLAC|M4A`），不参与小说/漫画判定。
  audiobook,

  /// 该条目没有跑分类器。
  none,
}

/// 一次发现请求。[query] 非空白即搜索，否则是目录浏览（[path] null = 源根）。
class DiscoveryRequest {
  const DiscoveryRequest({
    required this.kind,
    this.query,
    this.path,
    this.page = 1,
    this.pageSize = 50,
  }) : assert(page > 0),
       assert(pageSize > 0),
       // BUG-1768：[query] 与 [path] 互斥。服务层按 [isSearch] 二选一分发，
       // 两个都给时 [path] 会被**静默**丢弃，调用方却以为自己在浏览那个目录
       // ——发现页当初就是这样把「进文件夹」变成「重发同一次全站搜索」的。
       // 让它在构造点炸，而不是等用户看见同名目录无限自嵌套。
       // 写成 `a == null || b == null`（不是 `query.trim().isEmpty`）是因为本类
       // 有 const 构造点：const 断言只接受潜在常量表达式，方法调用会让所有
       // `const DiscoveryRequest(...)` 编译不过。
       assert(
         query == null || path == null,
         'DiscoveryRequest: query 与 path 互斥（isSearch 时 path 会被丢弃）',
       );

  final DiscoveryMediaKind kind;
  final String? query;

  /// browse 位置（源内路径）。**浏览整个是源内语义**（根目录也一样）：聚合
  /// （全部来源）模式只允许 search，见 `MediaDiscoveryService.load` 的入参
  /// 约束与 BUG-1711。
  final String? path;

  final int page;
  final int pageSize;

  bool get isSearch => query?.trim().isNotEmpty == true;
}

/// 单源单页结果。
class DiscoveryResultPage {
  DiscoveryResultPage({
    required Iterable<DiscoveryEntry> entries,
    required this.page,
    required this.hasMore,
  }) : entries = List<DiscoveryEntry>.unmodifiable(entries);

  final List<DiscoveryEntry> entries;
  final int page;
  final bool hasMore;
}

/// 源能力声明：聚合层据此决定一次请求扇出到哪些源，而不是调了再看报错。
class DiscoveryCapabilities {
  DiscoveryCapabilities({
    required Iterable<DiscoveryMediaKind> kinds,
    this.supportsSearch = true,
    this.supportsBrowse = false,
    this.supportsPaging = false,
  }) : kinds = Set<DiscoveryMediaKind>.unmodifiable(kinds);

  final Set<DiscoveryMediaKind> kinds;
  final bool supportsSearch;
  final bool supportsBrowse;
  final bool supportsPaging;
}
