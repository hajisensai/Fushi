/// 在线字幕**搜索面板**：番名/集数 → AniList 系列消歧 → 统一字幕来源
/// （[VideoSubtitleRegistry]：Jimaku + OpenSubtitles + AJATT）→ 版本组/文件列表 →
/// 选一个下载到 [SubtitleSearchPanel.saveDirectory] → [SubtitleSearchPanel.onDownloaded]。
///
/// 只负责搜索状态机与正文渲染，**不带外壳**：对话框壳 `JimakuSubtitleDialog`（存量
/// 调用方与测试）与全屏 `SubtitleWorkbenchPage`（播放页/库页）各自包一层，状态机只有
/// 这一份。历史上它就是 `_JimakuSubtitleDialogState`（BUG-1685 记录的两套实现之一），
/// 2026-08 字幕工作台改造时整体搬出，行为逐字保留。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/media/video/anilist_failure_notice.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_archive_label.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_search_seed.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_series_season.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_version_groups.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_version_language_probe.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_archive.dart'
    show kSubtitleArchiveOperation;
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/src/pages/implementations/jimaku_api_key_field.dart';
import 'package:fushi/src/pages/implementations/subtitle_file_name_text.dart';
import 'package:fushi/src/pages/implementations/subtitle_version_group_list.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_failures/fushi_failures.dart'
    show NativeLibraryUnavailableError;

/// 一条可下载的在线字幕候选：来源条目/发布名 + 文件名 + 回给来源 provider 的句柄。
///
/// **不再绑定 Jimaku**：本对话框此前直连 [JimakuClient]，而下载管线走的是
/// [VideoSubtitleRegistry]（Jimaku + OpenSubtitles）——同一个「找字幕」在两个入口
/// 能力不同，视频页永远搜不到 OpenSubtitles。现在两边共用同一套 provider，本类只是
/// 列表渲染用的投影：语言优先取 provider 给的（OpenSubtitles 有权威 ISO 码），
/// provider 没给才从文件名启发式识别（Jimaku 的老口径）。
class JimakuCandidate {
  const JimakuCandidate({
    required this.entryName,
    required this.name,
    this.providerId = 'jimaku',
    String? language,
    this.source,
  }) : _language = language;

  /// 来源条目名（Jimaku entry / OpenSubtitles release）。
  final String entryName;

  /// 字幕文件名（列表主文案、下载落盘名、语言/集号/类型的启发式来源）。
  final String name;

  /// 来源 provider id（`jimaku` / `opensubtitles`）。
  final String providerId;

  final String? _language;

  /// 真实来源候选；下载时原样回给 registry。null = 测试预置的纯渲染样本。
  final VideoSubtitleCandidate? source;

  /// 语言代码（`ja`/`zh`/`en`/`ko`…）；provider 未给且文件名认不出为 `null`。
  String? get language {
    final String? explicit = _language?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return detectSubtitleLanguage(name);
  }

  /// 从文件名解析出的集号（认不出为 null），用于按集升序排列。
  /// 整季压缩包没有单集集号（`(01-26).zip` 会被解析成第 1 集）。
  int? get episode => source?.isArchivePack ?? false
      ? null
      : source?.episode ?? parseSubtitleEpisode(name);

  /// 字幕文件类型（扩展名小写不含点，如 `ass`/`srt`）。候选在入列前已过文本字幕
  /// 过滤，故这里恒是四种可解析文本格式之一。
  String get format {
    final int dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  /// 由 registry 返回的 provider 候选投影成列表项。
  factory JimakuCandidate.fromProvider(VideoSubtitleCandidate candidate) =>
      JimakuCandidate(
        entryName: candidate.releaseName ?? '',
        name: candidate.fileName,
        providerId: candidate.providerId,
        language: candidate.language,
        source: candidate,
      );
}

/// Jimaku 字幕框按视口宽度自适应：手机接近满宽，中等窗口稍留边距，桌面/2K/4K
/// 稳定占 90%，不再被固定 dp 上限压成屏幕中央的一条窄框。
double resolveJimakuDialogMaxWidth(double viewportWidth) {
  if (!viewportWidth.isFinite || viewportWidth <= 0) return 1040;
  if (viewportWidth < 600) return (viewportWidth - 32).clamp(0, viewportWidth);
  if (viewportWidth < 1000) return viewportWidth * 0.94;
  return viewportWidth * 0.90;
}

/// 两栏模式下左筛选栏随可用正文宽增长，同时限制在适合表单阅读的范围内。
double resolveJimakuFilterPaneWidth(double contentWidth) =>
    (contentWidth * 0.28).clamp(300, 420);

/// 给候选排序，消除 Jimaku 返回的乱序（用户报「集数是乱的」的根因是全程无排序）。
///
/// 排序键（稳定，越靠前越优先）：
/// 1. 语言权重（[jimakuLanguageRank]，优先语言/ja/zh/en/ko），让常用语言集中在顶部；
/// 2. 集号升序（[JimakuCandidate.episode]，认不出的集排在有集号的之后）；
/// 3. 文件名（大小写不敏感）做最终 tie-break，保证确定性。
///
/// 纯函数（返回新列表，不改入参），便于单测。
List<JimakuCandidate> sortJimakuCandidates(
  List<JimakuCandidate> candidates, {
  String? preferredLanguage,
}) {
  final List<JimakuCandidate> out = List<JimakuCandidate>.of(
    candidates,
    growable: false,
  );
  out.sort((JimakuCandidate a, JimakuCandidate b) {
    final int la = jimakuLanguageRank(a.language, preferred: preferredLanguage);
    final int lb = jimakuLanguageRank(b.language, preferred: preferredLanguage);
    if (la != lb) return la.compareTo(lb);
    final int ea = a.episode ?? (1 << 30);
    final int eb = b.episode ?? (1 << 30);
    if (ea != eb) return ea.compareTo(eb);
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return out;
}

/// 按语言代码筛选候选。[language] 为 null（= 全部）时原样返回；非 null 时只留该语言
/// 的候选。纯函数，便于单测。
///
/// 保底：识别不出语言（`candidate.language == null`）的候选在选定具体语言时被过滤掉，
/// 但「全部」永远列出全部——故认不出语言绝不会让候选彻底消失（仍能在「全部」里看到）。
List<JimakuCandidate> filterCandidatesByLanguage(
  List<JimakuCandidate> candidates,
  String? language,
) {
  if (language == null) return candidates;
  return candidates
      .where((JimakuCandidate c) => c.language == language)
      .toList(growable: false);
}

/// 候选里出现过的语言代码集合（去重，稳定顺序 ja/zh/en/ko 优先）。用于渲染语言筛选
/// chip。认不出语言（null）不计入（归到「全部」）。纯函数。
List<String> availableLanguages(List<JimakuCandidate> candidates) {
  const List<String> order = <String>['ja', 'zh', 'en', 'ko'];
  final Set<String> present = <String>{};
  for (final JimakuCandidate c in candidates) {
    final String? lang = c.language;
    if (lang != null) present.add(lang);
  }
  final List<String> out = <String>[];
  for (final String lang in order) {
    if (present.remove(lang)) out.add(lang);
  }
  out.addAll(present);
  return out;
}

/// 用户想要的语言 [wanted] 在这批候选里一条都没有、但别的语言有结果时返回它，
/// 供面板明说「没有 X 字幕，下面是其它语言」；否则 null。纯函数。
///
/// 只在「有结果」时才说：一条都没有是另一种提示（找不到 / 没问到），不能混成语言
/// 问题。
String? missingPreferredSubtitleLanguage(
  String? wanted,
  List<JimakuCandidate> candidates,
) {
  if (wanted == null || wanted.isEmpty || candidates.isEmpty) return null;
  return availableLanguages(candidates).contains(wanted) ? null : wanted;
}

/// 按字幕类型（扩展名）筛选候选。[format] 为 null（= 全部）时原样返回；非 null 时只留
/// 该类型的候选（如 `ass` 只留 ASS/字幕特效轨）。纯函数，便于单测。
///
/// 与 [filterCandidatesByLanguage] 同构：两个维度各自独立，调用方按「语言 → 类型」串联。
List<JimakuCandidate> filterCandidatesByFormat(
  List<JimakuCandidate> candidates,
  String? format,
) {
  if (format == null) return candidates;
  return candidates
      .where((JimakuCandidate c) => c.format == format)
      .toList(growable: false);
}

/// 候选里出现过的字幕类型集合（去重，稳定顺序 ass/srt/ssa/vtt 优先，未知格式按字典序
/// 追在后面）。用于渲染类型筛选 chip；只出现一种类型时调用方不必渲染该区。纯函数。
List<String> availableFormats(List<JimakuCandidate> candidates) {
  const List<String> order = <String>['ass', 'srt', 'ssa', 'vtt'];
  final Set<String> present = <String>{};
  for (final JimakuCandidate c in candidates) {
    if (c.format.isNotEmpty) present.add(c.format);
  }
  final List<String> out = <String>[];
  for (final String format in order) {
    if (present.remove(format)) out.add(format);
  }
  final List<String> rest = present.toList()..sort();
  out.addAll(rest);
  return out;
}

// `jimakuLanguageLabel` 已下沉到 jimaku_client.dart（数据层单一真相源，设置页也要用）。
// 四处共用（本对话框 / 下载对话框 / 批量对话框 / 设置页），各自直接 import 数据层。

/// 远端字幕落盘时的**安全叶名**（BUG-1845）。纯函数，便于单测。
///
/// `download.fileName` 完全由远端 provider 决定。直接 `p.join(dir, fileName)` 时，
/// `../../evil.srt` 这样的名字会**逃出目标目录**写到任意位置——一个在线字幕源就能改写
/// 用户磁盘上的别的文件。
///
/// 不能用 `p.basename`：它只认**当前平台**的分隔符，Linux/macOS 上 `..\evil.srt` 会被
/// 原样当成一个合法文件名放行，而字幕来自远端，攻击面与运行平台无关。这里两种分隔符
/// 一起切，再剥掉 Windows 的盘符段（`C:evil.srt` 是「盘符相对路径」，`p.join` 会把它
/// 当根、直接丢掉目标目录，同样是一次逃逸；冒号在 Windows 文件名里本来就非法）。
String safeSubtitleFileName(String rawFileName) {
  final String leaf = rawFileName.trim().split(RegExp(r'[/\\]')).last.trim();
  final int colon = leaf.lastIndexOf(':');
  final String withoutDrive = colon < 0 ? leaf : leaf.substring(colon + 1);
  if (withoutDrive.isEmpty || withoutDrive == '.' || withoutDrive == '..') {
    return 'subtitle.srt';
  }
  return withoutDrive;
}

/// 一次在线字幕失败的 HTTP 状态码；拿不到（DNS / 超时 / 代理挂了）返回 null。纯函数。
///
/// [ExternalProviderFailure] 是各 provider 已经归一好的失败契约，状态码就在里面——
/// 此前 UI 一路把它吞成一句写死的「下载失败」，401（key 过期）、429（限流）、404
/// （文件下架）对用户长得一模一样，无从下手。
int? subtitleFailureStatusCode(Object? error) =>
    error is ExternalProviderFailure ? error.statusCode : null;

/// 把一次失败拼成**用户能据以行动**的一句话：`<基础文案>（HTTP <状态码>）`。
///
/// 拼法本身走 i18n（`video_subtitle_error_with_code`），不在这里写死全角括号——
/// 中英文的括号形态不同，硬编码等于让英文界面也吃到全角括号。
///
/// 鉴权被拒与连不上两类换成说清原因的文案（BUG-3000）：只给「搜索失败（HTTP 401）」
/// 用户看不出是 key 的问题，会继续换关键词瞎试。
String describeSubtitleFailure(String baseMessage, Object? error) {
  final int? status = subtitleFailureStatusCode(error);
  final String message = switch (error) {
    // 整季压缩包（BUG-3000 跟进）：解不开的格式 / 包里没有这一集。
    ExternalProviderFailure(
      operation: kSubtitleArchiveOperation,
      kind: ExternalProviderFailureKind.unsupported,
    ) =>
      t.video_subtitle_error_archive_unsupported,
    ExternalProviderFailure(
      operation: kSubtitleArchiveOperation,
      kind: ExternalProviderFailureKind.notFound,
    ) =>
      t.video_subtitle_error_archive_episode_missing,
    ExternalProviderFailure(
      kind: ExternalProviderFailureKind.unauthorized ||
          ExternalProviderFailureKind.forbidden,
      :final String providerId,
    ) =>
      t.video_subtitle_error_key_rejected(
        provider: subtitleProviderDisplayName(providerId),
      ),
    ExternalProviderFailure(
      kind: ExternalProviderFailureKind.network ||
          ExternalProviderFailureKind.timeout,
      :final String providerId,
    ) =>
      t.video_subtitle_error_network(
        provider: subtitleProviderDisplayName(providerId),
      ),
    _ => baseMessage,
  };
  if (status == null) return message;
  return t.video_subtitle_error_with_code(msg: message, code: status);
}

/// 一条字幕下载 / 落盘 / 持久化失败进错误日志。
///
/// provider 已归一的失败（401 / 429 / 断网……）是预期内的外部故障，记成诊断信息、
/// 不计入用户可见的报错数；其余（磁盘、数据库、代码缺陷）按错误记。
void logSubtitleDownloadFailure(String source, Object error) {
  if (error is ExternalProviderFailure) {
    ErrorLogService.instance.logDiagnostic(source, error);
  } else {
    ErrorLogService.instance.log(source, error);
  }
}

/// 字幕 provider id → 给用户看的名字（未知 id 原样返回）。纯函数。
String subtitleProviderDisplayName(String providerId) => switch (providerId) {
  'jimaku' => 'Jimaku',
  'opensubtitles' => 'OpenSubtitles',
  'subdl' => 'SubDL',
  'ajatt' => 'AJATT',
  _ => providerId,
};

/// 一批 provider 结果里最值得说给用户听的那条失败；全绿时为 null。纯函数。
///
/// 优先挑**带状态码**的那条：`ExternalProviderFailure` 的 message 是脱敏英文，状态码
/// 才是用户能据以行动的信息。
ExternalProviderFailure? primarySubtitleFailure(
  List<ExternalProviderFailure> failures,
) {
  if (failures.isEmpty) return null;
  for (final ExternalProviderFailure failure in failures) {
    if (failure.statusCode != null) return failure;
  }
  return failures.first;
}

/// 对话框内部提示条的 widget key（错误条 / AniList 降级条共用同一套呈现）。
const ValueKey<String> kSubtitleNoticeBannerKey = ValueKey<String>(
  'jimaku-notice-banner',
);

/// 在 [directory] 下为 [fileName] 取一个**不会覆盖已有文件**的落盘路径。
///
/// 已存在时依次试 `name (2).srt`、`name (3).srt`……批量下载多条候选时，不同
/// provider、不同版本组常常给出一模一样的文件名（`[Group] Show - 01.srt`），
/// 直接写进去就是后一条把前一条盖掉——用户以为下了 5 条，盘上只剩 1 条，而且
/// 盖掉的那几条永远不会有人发现。
///
/// 批量落盘路径（[runSubtitleBatch]）早就踩过同一个坑，用的是 bookUid 前缀；
/// 这里是「同一集的多个候选」，没有 bookUid 可用，故按序号消歧。手机遥控在线
/// 字幕（`RemoteOnlineSubtitleSearch`）落盘同样用它。
String uniqueSubtitleDestination(String directory, String fileName) {
  final String ext = p.extension(fileName);
  final String stem = p.basenameWithoutExtension(fileName);
  String candidate = p.join(directory, fileName);
  int counter = 2;
  while (File(candidate).existsSync()) {
    candidate = p.join(directory, '$stem ($counter)$ext');
    counter++;
  }
  return candidate;
}

class SubtitleSearchPanel extends StatefulWidget {
  const SubtitleSearchPanel({
    required this.onDownloaded,
    this.onSubtitleSaved,
    this.onDownloadingChanged,
    this.onCancel,
    this.showTitle = true,
    required this.initialQuery,
    this.initialEpisode,
    this.initialSeason,
    required this.initialApiKey,
    required this.onApiKeyChanged,
    required this.saveDirectory,
    this.subtitleRegistry,
    this.initialPreferredLanguage,
    this.globalDefaultContentLanguage,
    this.onPreferredLanguageChanged,
    this.httpClientFactory,
    this.seed = const SubtitleSearchSeed(),
    this.videoPath,
    this.subtitleAligner,
    this.debugInitialCandidates,
    this.debugInitialSeriesMatches,
    this.debugInitialSeriesLookupFailed = false,
    super.key,
  });

  /// 下载落盘成功后的回调（绝对路径）。对话框壳用它 `Navigator.pop`，全屏工作台
  /// 用它把路径带回播放页——面板自己**不**碰 Navigator。
  /// 下载完成后回调，参数是**本次落盘的全部字幕绝对路径**，按用户勾选顺序。
  ///
  /// 单选时就是一条。多选时调用方负责「全部登记进字幕轨列表、只应用第一条」——
  /// 单值契约表达不了这件事，所以这里收的是 List。
  final void Function(List<String> paths) onDownloaded;

  /// 多选下载**每落盘一条**就回调一次（绝对路径），早于 [onDownloaded]（BUG-4802）。
  ///
  /// 宿主接了它，多选下载部分失败时面板就不再自动关页（[onDownloaded] 不调）：
  /// 失败原因留在面板里、失败的几条仍勾着可重试，已落盘的由宿主在页面关闭时一并
  /// 带回——否则「失败 N 条」的提示刚画出来就被关页带走，批量途中离开页面时已下好
  /// 的几条也成了没人登记的孤儿文件。null = 宿主没有「关页时带回」的出口，部分失败
  /// 仍走 [onDownloaded]（旧行为）。
  final void Function(String path)? onSubtitleSaved;

  /// 下载（单条或多选批量）开始 / 结束时回调。宿主据此锁住会把本面板移出树的操作
  /// ——全屏工作台的「本集 / 整个合集」作用域开关：面板一被换下就 dispose，在途的
  /// 下载按「页面已关」静默放弃，勾着的其余几条也不再下。
  final ValueChanged<bool>? onDownloadingChanged;

  /// 「取消」按钮回调；null = 不渲染取消按钮（宿主自己有返回入口，如 AppBar）。
  final VoidCallback? onCancel;

  /// 是否在面板顶部渲染标题行；宿主自带标题（AppBar）时传 false。
  final bool showTitle;

  /// 统一字幕来源（Jimaku + OpenSubtitles + AJATT）的**延迟**解析器。
  ///
  /// 延迟是必须的：填 key 会经 [onApiKeyChanged] 触发 provider runtime 重建，早绑
  /// 的 registry 实例正是那个「刚填完 key 还是搜不到」的旧实例。null = 宿主没接
  /// registry（纯渲染用的测试宿主）→ 搜索按未配置来源处理。
  final Future<VideoSubtitleRegistry?> Function()? subtitleRegistry;

  /// 预填的搜索词（由视频文件名解析出的番名）。
  final String initialQuery;

  /// BUG-2626：预填的集号；null = 留空（列出全部版本）。
  ///
  /// 这处改了一条既有决策：集数框原先**恒空**（「用户决策：默认空」），代价是用户每次
  /// 都得自己数当前是第几集再手填，而这个数字调用方本来就知道。现在只在调用方能给出
  /// **可靠**集号时预填；给不出仍留空，那条旧行为在没有集号的来源上原样保留。
  final int? initialEpisode;

  /// 调用方从文件名 / 远端标题解析出的季号；null = 不知道（面板再从预填词、合集名等
  /// 标题里的季度记号推断，见 [subtitleSeasonHint]）。
  ///
  /// AniList 把每一季登记成独立条目、相关度首条恒为第一季：不带季号时看第四季也会按
  /// 第一季的 id 去查 Jimaku，第四季条目里现成的字幕永远列不出来。
  final int? initialSeason;

  /// 该视频**已知的身份**（刮削存下的 AniList / TMDB id 与备选搜索词），BUG-1842。
  ///
  /// 有强身份（[SubtitleSearchSeed.hasStrongIdentity]）且用户没改过输入框时，直接按 id
  /// 检索，跳过「显示名 → AniList 模糊匹配 → anilist_id」这条链——中文译名在那条链上
  /// 匹配不到，而 id 是确定的。缺省是空种子（= 旧行为，纯文本搜）。
  final SubtitleSearchSeed seed;

  /// 当前视频的本地文件绝对路径；非空且存在时用于算 OSDb 文件哈希做精确匹配
  /// （BUG-1847）。远端流 / 无本地文件为 null。
  final String? videoPath;

  /// 落盘前按 [videoPath] 的内嵌字幕轨对时间轴；null = 不对齐。
  final AutomaticSubtitleAligner? subtitleAligner;

  /// 预填的 Jimaku API key。
  final String initialApiKey;

  /// API key 变化时持久化回调。
  final Future<void> Function(String key) onApiKeyChanged;

  /// 下载字幕保存目录（绝对路径，函数内确保存在）。
  final String saveDirectory;

  /// 上次为该系列选过的字幕语言代码（按系列记忆，调起处从偏好读出）；null = 无记忆。
  final String? initialPreferredLanguage;

  /// 设置里的默认内容语言（如 `zh-Hans`）：该系列没有语言记忆、设置也是「跟随视频
  /// 语言」时，拿它推出想要的字幕语言，只当检索的排序提示，不预选筛选 chip。
  final String? globalDefaultContentLanguage;

  /// 选中语言时的持久化回调（TODO-674，与 [onApiKeyChanged] 同范式）；null = 不持久化。
  final Future<void> Function(String langCode)? onPreferredLanguageChanged;

  /// Production injects the download proxy policy; tests/legacy callers use a
  /// plain client.
  final Future<http.Client> Function()? httpClientFactory;

  /// 仅测试用：预置候选结果，免去联网搜索即可验证「已有结果」时的列表布局/滚动。
  @visibleForTesting
  final List<JimakuCandidate>? debugInitialCandidates;

  /// 仅测试用：预置 AniList 系列候选，免联网验证系列选择区在窄/宽两种布局下的渲染
  /// 与滚动（多系列曾把候选列表挤成 0 高、整个中段不可滚，见两栏布局回归测试）。
  @visibleForTesting
  final List<AniListMedia>? debugInitialSeriesMatches;

  /// 仅测试用：预置「上一次 AniList 系列解析没问上」（BUG-1782），免去为验证降级提示
  /// 条而搭一整套 429 HTTP + registry 桩。与上面两个注入点同款。
  @visibleForTesting
  final bool debugInitialSeriesLookupFailed;

  @override
  State<SubtitleSearchPanel> createState() => _SubtitleSearchPanelState();
}

class _SubtitleSearchPanelState extends State<SubtitleSearchPanel>
    with FushiPagePlaceholders<SubtitleSearchPanel> {
  late final TextEditingController _apiKeyCtrl = TextEditingController(
    text: widget.initialApiKey,
  );
  late final TextEditingController _queryCtrl = TextEditingController(
    text: widget.initialQuery,
  );
  // 集数输入框：BUG-2626 起预填调用方给的集号（[SubtitleSearchPanel.initialEpisode]）；
  // 调用方给不出可靠集号时仍为空 → 不传 episode（= 列出全部版本）。
  late final TextEditingController _episodeCtrl = TextEditingController(
    text: widget.initialEpisode?.toString() ?? '',
  );

  bool _searching = false;
  bool _searched = false;

  /// 有下载（单条 / 多选批量）在途。期间不许发起新一轮检索：重搜会清空候选与勾选，
  /// 批量还在按旧勾选往下跑，进度落在看不见的行上，部分失败后「失败的仍勾着可重试」
  /// 也随之丢失。
  bool _downloading = false;

  void _setDownloading(bool value) {
    if (_downloading == value) return;
    if (mounted) setState(() => _downloading = value);
    widget.onDownloadingChanged?.call(value);
  }

  /// 每发起一轮检索（搜索 / 点系列）递增（BUG-4799）。一轮检索里每个 await 之后都
  /// 要过 [_isCurrentSearch]：被更新的一轮顶掉的旧检索不得再写任何状态——否则先
  /// 提交、后返回的那一轮会盖掉后提交的结果，列表与输入框对不上。
  int _searchGeneration = 0;

  bool _isCurrentSearch(int generation) =>
      mounted && generation == _searchGeneration;

  /// 面板所在的路由（对话框壳 / 全屏工作台页）。
  ModalRoute<Object?>? _route;

  /// 面板所在的页面是否已经关了（BUG-4802）。
  ///
  /// 只看 [mounted] 不够：`Navigator.pop` 当下宿主的 push future 就完成了（宿主此刻
  /// 读走「已落盘路径」），而 State 要等退场转场（约 300 ms）跑完才 dispose。这段
  /// 时间里落盘的文件没有人登记，回调宿主的「下载完成」还会 pop 掉底下那一页。
  /// 路由一被 pop 就不再 [ModalRoute.isActive]，与宿主读结果是同一时刻。
  bool get _pageClosed => !mounted || !(_route?.isActive ?? true);

  /// BUG-1782：上一次 AniList 系列解析**没问上**（网络 / 429 限流），而不是「查无此番」。
  /// 为真时本次结果是纯文本回退搜出来的，可能横跨同系列多季，结果区据此如实告知。
  bool _seriesLookupFailed = false;

  /// 降级的**原因**类别（[_seriesLookupFailed] 为 true 时有值）：提示条据此
  /// 补一句「AniList 官方停服 / 限流 / 连不上」，而不是只说「没确认上」。
  AniListFailureKind? _seriesLookupKind;
  String? _busyName; // 正在下载的文件名
  String? _busySourceKey; // 正在下载的候选 identityKey（版本卡视图用）

  /// 已勾选的候选，按点选顺序（下载与「应用第一条」都按这个顺序）。
  final List<VideoSubtitleCandidate> _selectedCandidates =
      <VideoSubtitleCandidate>[];

  bool get _multiSelecting => _selectedCandidates.isNotEmpty;

  Set<String> get _selectedIdentityKeys => <String>{
    for (final VideoSubtitleCandidate c in _selectedCandidates) c.identityKey,
  };

  void _toggleCandidate(VideoSubtitleCandidate candidate) {
    setState(() {
      final int at = _selectedCandidates.indexWhere(
        (VideoSubtitleCandidate c) => c.identityKey == candidate.identityKey,
      );
      if (at >= 0) {
        _selectedCandidates.removeAt(at);
      } else {
        _selectedCandidates.add(candidate);
      }
    });
  }

  List<JimakuCandidate> _candidates = const <JimakuCandidate>[];

  /// true = 平铺文件列表（旧视图）；false（默认）= 版本卡视图。候选缺 source
  /// （测试预置样本）时强制文件视图。
  bool _showFileView = false;

  /// 版本组正文语言探测结果（group.key → 检测值），展示用。
  Map<String, SubtitleContentLanguage> _probedGroupLanguages =
      <String, SubtitleContentLanguage>{};

  /// 每轮搜索递增，丢弃迟到的旧探测结果。
  int _probeGeneration = 0;
  SubtitleVersionLanguageProbe? _probe;

  /// API key 输入区是否折叠（配好 key 且已有候选结果后默认收起腾出列表空间）。
  bool _apiKeyCollapsed = false;
  String _filter = ''; // 候选列表二次关键词筛选（asbplayer 式，按 WEBRip/BD 等过滤）

  /// 当前选中的语言筛选；null = 「全部」（不过滤）。
  String? _selectedLanguage;

  /// 当前选中的字幕类型筛选（扩展名，如 `ass`）；null = 「全部」（不过滤）。
  /// 与语言不同，**不做跨会话记忆**：同一番不同来源的可用类型差别很大，记住一个类型
  /// 反而常让下次搜索空屏。
  String? _selectedFormat;

  /// 上次搜索是否带了集数（用于「该集无结果」时显示「显示全部集」出口）。
  bool _searchedWithEpisode = false;

  /// AniList 对当前 query 的候选系列（romaji/english/native 都能匹上）。用户报「搜索
  /// 一般用罗马音或者英语」——旧实现只盲取 `media.first`，首条猜错就整个搜空且无从纠正。
  /// 存全部候选并渲染系列 chip，用户可切换正确的番。空 = AniList 无命中（回退文本搜）。
  List<AniListMedia> _seriesMatches = const <AniListMedia>[];

  /// 当前选中的 AniList 系列 id（用它按 anilist_id 搜 Jimaku）；null = 未经 AniList
  /// 解析（纯文本回退）。
  int? _selectedSeriesId;

  /// [_selectedSeriesId] 是**用户自己点的**，而不是这一轮推断出来的。
  ///
  /// 两者必须分开：`_fetchCandidates` 对任何一次检索都会把用过的 id 写进
  /// [_selectedSeriesId]（chip 高亮要用），而「用户明确指定了这一个」是完全不同的语义
  /// ——只有后者才该让搜索**就此打住**、不再往下走 AniList/文本回退。混成一个字段会让
  /// 「同一个词搜第二次」凭空变弱：第一次推断出的 id 会被当成用户的选择，把回退路堵死。
  bool _seriesPickedByUser = false;

  /// 产生当前 [_seriesMatches] 的番名。用于判断「这次搜索是不是还在搜同一部番」——
  /// 只有换了番名才该丢弃已解析出的系列列表（BUG-1843）。
  String? _seriesQuery;

  /// 对话框内的**硬失败**信息（搜索 / 下载失败、没有可用来源）；null = 无错。
  ///
  /// 必须显示在对话框内部：本对话框是全屏 modal，而 `ScaffoldMessenger` 的 SnackBar
  /// 挂在底下那层页面的 Scaffold 上，正好被整个盖住——用户只会看到「点了没反应」，
  /// 失败原因一次也没露过面（BUG-1844）。
  String? _error;

  /// 想要的语言本次一条没有（别的语言有）：提示条说明，见
  /// [missingPreferredSubtitleLanguage]。
  String? _missingLanguage;

  /// 本次检索有结果、但某个来源的一次请求失败：结果可能没查全。与
  /// [_missingLanguage] 互斥——没问到不能说成没有。
  bool _partialFailure = false;

  @override
  void initState() {
    super.initState();
    _selectedLanguage = widget.initialPreferredLanguage;
    final List<JimakuCandidate>? seed = widget.debugInitialCandidates;
    if (seed != null && seed.isNotEmpty) {
      _candidates = List<JimakuCandidate>.unmodifiable(seed);
      _searched = true;
      _apiKeyCollapsed = widget.initialApiKey.trim().isNotEmpty;
      _reconcileSelectedFilters();
    }
    final List<AniListMedia>? seedSeries = widget.debugInitialSeriesMatches;
    if (seedSeries != null && seedSeries.isNotEmpty) {
      _seriesMatches = List<AniListMedia>.unmodifiable(seedSeries);
      _selectedSeriesId = seedSeries.first.id;
      // 记下这批系列对应哪个番名：否则下一次搜索会把它判成「换了番」而清空，与真实
      // 搜索路径（_search 里同时写 _seriesMatches 和 _seriesQuery）不一致。
      // `_seriesPickedByUser` 保持 false——首条是自动选中的，不是用户点的。
      _seriesQuery = widget.initialQuery.trim();
    }
    _seriesLookupFailed = widget.debugInitialSeriesLookupFailed;
    // 面板一打开就预热来源连接：用户填集数 / 改番名的这几秒里把 TLS 握手做掉，
    // 点搜索时首个请求直接落在热连接上（jimaku.cc 冷连接首请求 ~0.9 s，热的 ~0.25 s）。
    unawaited(_warmUpSourceConnections());
  }

  /// 预热字幕来源连接（见 [VideoSubtitleRegistry.warmUpConnections]）。只建连、
  /// 不发计配额的请求；拿 registry 失败也只留诊断——预热落空不影响搜索本身。
  Future<void> _warmUpSourceConnections() async {
    try {
      final VideoSubtitleRegistry? registry = await widget.subtitleRegistry
          ?.call();
      if (!mounted || registry == null) return;
      await registry.warmUpConnections();
    } on Object catch (error) {
      ErrorLogService.instance.logDiagnostic(
        'SubtitleSearchPanel._warmUpSourceConnections',
        error,
      );
    }
  }

  /// 把记忆/选中的筛选（语言 + 类型）与当前候选对齐：本次结果里没出现的值 → 退回
  /// 「全部」（保底：绝不因上一轮的筛选值在新结果里无候选而空屏）。
  void _reconcileSelectedFilters() {
    final String? lang = _selectedLanguage;
    if (lang != null && !availableLanguages(_candidates).contains(lang)) {
      _selectedLanguage = null;
    }
    final String? format = _selectedFormat;
    if (format != null && !availableFormats(_candidates).contains(format)) {
      _selectedFormat = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _anilistHttp?.close();
    _anilistHttp = null;
    _apiKeyCtrl.dispose();
    _queryCtrl.dispose();
    _episodeCtrl.dispose();
    super.dispose();
  }

  /// 当前是否有**任何**已配置的在线字幕来源（registry 里有 provider 即算）。
  Future<bool> _hasConfiguredSubtitleSource() async {
    final VideoSubtitleRegistry? registry = await widget.subtitleRegistry
        ?.call();
    return registry != null && registry.providers.isNotEmpty;
  }

  /// 一个字幕来源都拿不到时的提示：没填 Jimaku key 才说「请先填写 key」；填了
  /// key 却仍然没有来源 = 来源全被关掉了（BUG-3000）。
  String _noSourceMessage() => _apiKeyCtrl.text.trim().isEmpty
      ? t.video_jimaku_no_key
      : t.video_subtitle_sources_all_disabled;

  Future<void> _search() async {
    // 下载途中不重搜（见 [_downloading]）；按钮已置灰，这里挡回车 / 候选标题 chip /
    // 「显示全部集」等不经按钮的入口。
    if (_downloading) return;
    final String apiKey = _apiKeyCtrl.text.trim();
    final String query = _queryCtrl.text.trim();
    // 门槛是「有没有可用的字幕来源」，不是「有没有 Jimaku key」：只配了
    // OpenSubtitles 的用户照样能搜。改动前这里硬卡 Jimaku key，等于把另一路来源
    // 挡在门外。已配来源但 key 填错/失效 → 搜索照跑，按无结果呈现（与既有一致）。
    if (query.isEmpty) {
      // 没有番名不算发起一轮检索：只在没配来源时照旧提示，不顶掉在途的那一轮。
      if (apiKey.isEmpty && !await _hasConfiguredSubtitleSource()) {
        _showError(t.video_jimaku_no_key);
      }
      return;
    }
    // 代次在**提交时刻**（任何 await 之前）分配：输入框回车 / 「显示全部集」不看
    // [_searching]，可以在上一轮还没回来时再进来，新一轮顶掉旧一轮（最后提交的赢），
    // 旧一轮在下一个 await 之后自行退出。放到下面那次来源探测之后再分配的话，两次
    // 探测乱序返回时先提交的旧词会拿到更大的代次、反过来赢。
    final int generation = ++_searchGeneration;
    if (apiKey.isEmpty && !await _hasConfiguredSubtitleSource()) {
      if (!_isCurrentSearch(generation)) return;
      // 这一轮的结论就是「没有来源可问」；被它顶掉的在途一轮不会再收转圈，这里收。
      setState(() {
        _searching = false;
        _error = t.video_jimaku_no_key;
      });
      return;
    }
    if (!_isCurrentSearch(generation)) return;
    // 集数：空或非法 → null（不传 episode = 现状列全部），保底逻辑见 §1.2。
    final int? episode = int.tryParse(_episodeCtrl.text.trim());

    FocusManager.instance.primaryFocus?.unfocus();
    // BUG-1843：番名没变（典型场景：只在集数框填了个数字再点搜索）就保留已解析出的系列
    // 列表与当前选中项。旧实现在这里**无条件清空**，而系列列表要等一次网络往返才回填——
    // AniList 限流或任何抖动都会让用户永久失去系列选择面：既搜不到又换不了系列，只能关
    // 掉重开。清空必须跟着「换了番名」走。
    final bool sameSeriesQuery = query == _seriesQuery;
    final int? pickedSeriesId = sameSeriesQuery && _seriesPickedByUser
        ? _selectedSeriesId
        : null;
    setState(() {
      _searching = true;
      _searched = false;
      _error = null;
      _missingLanguage = null;
      _partialFailure = false;
      _candidates = const <JimakuCandidate>[];
      // 勾选跟着结果走（BUG-4802）：上一轮的候选已经不在列表里，留着会让批量栏
      // 继续显示「已选 N」、点下载下的是看不见的文件。
      _selectedCandidates.clear();
      if (!sameSeriesQuery) {
        _seriesMatches = const <AniListMedia>[];
        _selectedSeriesId = null;
        _seriesPickedByUser = false;
        _seriesLookupFailed = false;
        _seriesLookupKind = null;
      }
    });
    // BUG-1509：先让「按钮禁用 + 结果区 loading」完整绘制一帧，再做偏好写入、
    // 代理 client 初始化和联网。旧顺序先 await onApiKeyChanged，慢磁盘/数据库下点击后
    // 首帧没有任何反馈，看起来像整块 UI 卡住；这里与 backup import 的重 IO 遮罩采用
    // 同一条 paint-before-work 约束。
    //
    // 从这里起的每个 await 都在 try 里（BUG-4799）：[_searching] 已经置位，
    // `onApiKeyChanged`（偏好写 + 下载管线重建）抛错时若不经 finally 复位，搜索钮
    // 会一直灰到关页。
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!_isCurrentSearch(generation)) return;
      // 只有真改过才写：每次搜索都写一遍会白白重建一次 provider runtime。
      if (apiKey != widget.initialApiKey.trim()) {
        await widget.onApiKeyChanged(apiKey);
        if (!_isCurrentSearch(generation)) return;
      }
      // BUG-1842：已经**知道**是哪部番时不再去猜名字。两种「已经知道」：
      // ① 用户自己点过系列 chip 且番名没变（只改了集数）——他明确指定了这一个；
      // ② 用户没手动改过番名，刮削存下的 AniList id 就是当前这部番的确定身份。
      // 重跑 AniList 只会白等一次往返、多一次限流机会，还可能把系列面清空。
      final int? directSeriesId =
          pickedSeriesId ??
          (query == widget.initialQuery.trim() ? widget.seed.anilistId : null);
      if (directSeriesId != null) {
        await _fetchCandidates(
          generation: generation,
          anilistId: directSeriesId,
          queryFallback: query,
          episode: episode,
        );
        if (!_isCurrentSearch(generation)) return;
        // 用户手选的系列即便零结果也到此为止——他明确指定了这一个，不该被偷偷换成文本
        // 搜。而刮削推断出的 id 只是「最可能」，零结果时继续往下走文本回退，别让强身份
        // 反倒把回退路堵死。
        final bool settled =
            pickedSeriesId != null || _candidates.isNotEmpty || _error != null;
        if (settled) return;
      }
      // 问 AniList 的这一个往返里，并行把字幕来源的连接预热好：开面板时的预热
      // 可能已经空闲超时被回收，而 AniList 回来后紧接着就是 Jimaku 的条目搜索。
      unawaited(_warmUpSourceConnections());
      final http.Client httpClient = await _anilistHttpClient();
      if (!_isCurrentSearch(generation)) return;
      final AniListClient anilist = AniListClient(client: httpClient);
      // ① 先经 AniList 把番名解析成候选系列（romaji/english/native 都能匹上）；存全部
      //   候选供用户消歧，默认取首条（相关度最高）。② AniList 无命中时回退文本直接搜。
      final AniListSearchOutcome outcome = await anilist.searchAnime(query);
      if (!_isCurrentSearch(generation)) return;
      // BUG-1782：`degraded` 时 media 为空**不代表**查无此番，只代表这次没问上（网络 /
      // 429 限流；放送日历页共用同一个 client 翻页拉 airingSchedules，很容易把配额烧掉）。
      // 此前两种情况共用空列表，回退路径把同系列所有季平铺给用户，且既无提示也无日志——
      // 用户看到的就是「筛选时好时坏、不知怎么触发」。这里如实分开：留诊断日志 + 记状态
      // 供结果区如实告知，用户可重试而不是对着一堆跨季结果发懵。
      if (outcome.degraded) {
        ErrorLogService.instance.logDiagnostic(
          'SubtitleSearchPanel.searchAnime',
          'AniList 搜索降级（${outcome.failure}）：「$query」退化为纯文本条目搜索，'
              '结果可能横跨同系列多季',
        );
      }
      setState(() {
        _seriesLookupFailed = outcome.degraded;
        _seriesLookupKind = outcome.kind;
        // BUG-1843 与 BUG-1782 合成**一套**判据：能不能覆盖已有系列列表，只看这次
        // AniList 有没有给出可信答案（`degraded`）。
        // - 没降级 → 这是权威答案，哪怕是空的（真的查无此番）也照单替换；
        // - 降级 → 这次根本没问上，`media` 恒空，绝不能拿它擦掉用户已有的列表。
        // pr955 那版用的是「media 非空才替换」，把「查无此番」和「没问上」混成一个
        // 判据：查无此番时旧列表会赖着不走，用户以为还能选。`degraded` 才是真信号。
        if (!outcome.degraded) {
          _seriesMatches = outcome.media;
          _seriesQuery = query;
        }
      });
      // 降级但仍留着同一番名的旧系列列表时，按旧列表首条继续检索：比退回纯文本搜准，
      // 也不用再问一次 AniList。
      // 相关度首条恒为第一季：按本集季号挑对应那一季的条目；挑不出就纯文本搜，不拿
      // 别季的 id 冒充本集那一季的身份（HBK-AUDIT-049）。
      final int? season = _seasonHint(query);
      final int? resolvedSeriesId = outcome.media.isNotEmpty
          ? pickAniListSeriesForSeason(outcome.media, season: season)?.id
          : pickAniListSeriesForSeason(_seriesMatches, season: season)?.id;
      await _fetchCandidates(
        generation: generation,
        anilistId: resolvedSeriesId,
        queryFallback: query,
        episode: episode,
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } on Object catch (error, stack) {
      // provider / AniList 的失败都已归一成返回值，走到这里的是保存 key、建 HTTP
      // client 这类本地故障：说给用户听 + 进错误日志，而不是只留一个转圈。
      ErrorLogService.instance.log('SubtitleSearchPanel._search', error, stack);
      if (_isCurrentSearch(generation)) {
        _showError(
          describeSubtitleFailure(t.video_jimaku_search_failed, error),
        );
      }
    } finally {
      // 只有仍是最新一轮才收转圈：被顶掉的旧一轮先返回时，新一轮还在路上。
      if (_isCurrentSearch(generation)) setState(() => _searching = false);
    }
  }

  /// 本次检索的季号提示：输入框里的词自带季度记号就用它；用户没改过番名时再看
  /// 调用方给的季号（文件名 `S04E18`）与种子里的备选词（合集名「… 4th season」）。
  /// 用户改了番名就只信他自己写的，不拿原视频的季号去套另一部作品。
  int? _seasonHint(String query) {
    final bool untouchedQuery = query == widget.initialQuery.trim();
    final int? typed = subtitleSeasonHint(titles: <String>[query]);
    if (typed != null || !untouchedQuery) return typed;
    return subtitleSeasonHint(
      parsedSeason: widget.initialSeason,
      titles: widget.seed.queries,
    );
  }

  /// 用户点某个系列 chip：以该系列 id 重搜 Jimaku（不再重跑 AniList，保留已展示的候选
  /// 系列列表）。query/episode 从当前输入框读取，与首搜一致。
  Future<void> _selectSeries(AniListMedia media) async {
    if (_selectedSeriesId == media.id || _searching || _downloading) return;
    final String apiKey = _apiKeyCtrl.text.trim();
    // 与 [_search] 同一个代次：点系列也是「发起一轮检索」，同样在提交时刻分配。
    // 上面已挡掉 [_searching]，此刻没有在途的一轮会被这次递增顶掉。
    final int generation = ++_searchGeneration;
    if (apiKey.isEmpty && !await _hasConfiguredSubtitleSource()) return;
    if (!_isCurrentSearch(generation)) return;
    final int? episode = int.tryParse(_episodeCtrl.text.trim());
    setState(() {
      _searching = true;
      _error = null;
      _missingLanguage = null;
      _partialFailure = false;
      _candidates = const <JimakuCandidate>[];
      _selectedCandidates.clear();
      // 这一次是用户**自己点的**：后续同番名重搜直接在该系列内重列，零结果也不偷偷
      // 换回文本搜。
      _seriesPickedByUser = true;
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!_isCurrentSearch(generation)) return;
      await _fetchCandidates(
        generation: generation,
        anilistId: media.id,
        queryFallback: _queryCtrl.text.trim(),
        episode: episode,
      );
    } finally {
      if (_isCurrentSearch(generation)) setState(() => _searching = false);
    }
  }

  /// 用户想要的字幕语言（检索排序提示 + 缺失提示用）：当前选中 → 该系列记忆 →
  /// 设置里的默认内容语言，与合集面板同走 [resolveSubtitleDownloadLanguage] 这一个
  /// 解析入口。都没有 → null（不表态）。
  String? _wantedLanguage() => resolveSubtitleDownloadLanguage(
    explicitSubtitlePreference:
        _selectedLanguage ?? widget.initialPreferredLanguage,
    globalDefaultContentLanguage: widget.globalDefaultContentLanguage,
  );

  /// 用给定 [anilistId]（null 时回退文本 [queryFallback]）向**统一字幕来源**
  /// （[VideoSubtitleRegistry]：Jimaku + OpenSubtitles）搜候选 → **排序**
  /// （[sortJimakuCandidates]，消除「集数乱序」）→ 落状态。
  ///
  /// 此前这里自建 [JimakuClient] 直连 Jimaku，而下载管线走 registry——同一个「找
  /// 字幕」在两个入口能力不同。现在两边同一套 provider：来源增减、失败归类、去重
  /// 与优先级都只有一份实现。
  ///
  /// 分类固定按 anime 提请求：registry 对 anime 派发 Jimaku + OpenSubtitles，对非
  /// anime 只派 OpenSubtitles。本对话框是从播放页对一个已在看的片子找字幕，缩窄
  /// 分类只会平白丢掉 Jimaku 这一路，不会带来任何正确性。
  ///
  /// [generation] 是发起这次检索的那一轮（[_searchGeneration]）：每个 await 之后都
  /// 校验，已被新一轮顶掉就不再写状态。
  Future<void> _fetchCandidates({
    required int generation,
    required int? anilistId,
    required String queryFallback,
    required int? episode,
  }) async {
    final VideoSubtitleRegistry? registry = await widget.subtitleRegistry
        ?.call();
    if (!_isCurrentSearch(generation)) return;
    if (registry == null || registry.providers.isEmpty) {
      // BUG-3000：这里曾只把候选清空、不设错误——没有任何来源可问时页面却显示
      // 「找不到字幕」，像是搜过了而 Jimaku 上没有。要说清是「没问」。
      setState(() {
        _candidates = const <JimakuCandidate>[];
        _searched = true;
        _searchedWithEpisode = episode != null;
        _selectedSeriesId = anilistId;
        _error = _noSourceMessage();
      });
      return;
    }
    // 身份种子只在用户**没手动改过**番名时生效：他改了就说明要按自己的词搜，不该被
    // 刮削结果覆盖。判据只有这一条，下面几处一起用。
    final bool untouchedQuery = queryFallback == widget.initialQuery.trim();
    final SubtitleSearchSeed seed = widget.seed;
    // BUG-1842：AniList 解析不出系列（中文译名匹配不上）时，刮削存下的 id 就是最后一道
    // 强身份；此前它一次都没被用过。已经有 AniList 解析结果时以解析结果为准。
    final int? effectiveAnilistId =
        anilistId ?? (untouchedQuery ? seed.anilistId : null);
    // BUG-1847：手动检索路径此前从不带文件指纹，OpenSubtitles 的 moviehash 精确匹配
    // 分支在播放页永远走不到（只有下载流水线传）。
    final LocalVideoFingerprint? fingerprint = await _fingerprint();
    if (!_isCurrentSearch(generation)) return;
    final String? wantedLanguage = _wantedLanguage();
    {
      final ProviderBatchResult<VideoSubtitleCandidate> result = await registry
          .search(
            VideoSubtitleSearchRequest(
              media: VideoMediaReference(
                providerId: 'anilist',
                mediaId: effectiveAnilistId?.toString() ?? queryFallback,
                mediaKind: seed.isMovie
                    ? VideoMetadataMediaKind.movie
                    : VideoMetadataMediaKind.tv,
                discoveryCategory: VideoDiscoveryCategory.anime,
                title: queryFallback,
                // 日文原名交给 provider 当备选检索词（Jimaku 会把它并进 queryFallbacks）。
                originalTitle: untouchedQuery && seed.queries.isNotEmpty
                    ? seed.queries.first
                    : null,
                anilistId: effectiveAnilistId,
                tmdbId: untouchedQuery ? seed.tmdbId : null,
                episode: episode,
              ),
              query: queryFallback,
              // 刮削名 / 显示名 / 合集名：主词搜空后由 provider 依次再试。
              alternateTitles: untouchedQuery
                  ? seed.fallbackQueries
                  : const <String>[],
              // OpenSubtitles / SubDL 据此按 season_number 收敛。只给**显式**季号
              // （调用方从文件名 / 远端标题 `S04E18` 解析的）：从标题推断的季号只
              // 用来挑 AniList 条目——标题里的季度记号与 TMDB 季号并不总对得上，
              // 发给服务端当筛选条件会把同一部剧的另一季当成精确命中。
              season: untouchedQuery ? widget.initialSeason : null,
              episode: episode,
              fingerprint: fingerprint,
              // 只当排序提示（不是过滤）：SubDL 每页 30 条混全部语言，热门剧第一页
              // 常被别的语言占满，用户要的语言连筛选 chip 都出不来。选中的语言与
              // 该系列记忆的语言都带上，由单页有上限的来源另查一轮。
              preferredLanguages: <String>[?wantedLanguage],
            ),
          );
      final List<JimakuCandidate> candidates = <JimakuCandidate>[
        for (final VideoSubtitleCandidate candidate in result.items)
          JimakuCandidate.fromProvider(candidate),
      ];
      final List<JimakuCandidate> sorted = sortJimakuCandidates(
        candidates,
        preferredLanguage: _selectedLanguage,
      );
      // BUG-1844：一条候选都没有**且**有 provider 级失败 → 这不是「没有字幕」，是
      // 「没问到」。此前 registry 的 failures 一路被丢弃，用户只看到「没有找到字幕」，
      // 于是继续换关键词瞎试——而真实原因可能是 key 过期，换多少次关键词都不会好。
      final ExternalProviderFailure? failure = sorted.isEmpty
          ? primarySubtitleFailure(result.failures)
          : null;
      if (!_isCurrentSearch(generation)) return;
      setState(() {
        _candidates = sorted;
        _searched = true;
        _searchedWithEpisode = episode != null;
        _selectedSeriesId = effectiveAnilistId;
        _probedGroupLanguages = <String, SubtitleContentLanguage>{};
        _partialFailure = sorted.isNotEmpty && result.failures.isNotEmpty;
        _missingLanguage = _partialFailure
            ? null
            : missingPreferredSubtitleLanguage(wantedLanguage, sorted);
        if (failure != null) {
          _error = describeSubtitleFailure(
            t.video_jimaku_search_failed,
            failure,
          );
        }
        // 记忆语言 / 上轮类型本次无候选 → 退回「全部」，不空屏（保底）。
        _reconcileSelectedFilters();
        // 配好 key 且搜出结果后，默认收起 API key 输入区腾出列表空间
        // （用户：「apikey 配完是不是可以缩小显示」）。用户仍可点「修改」展开。
        _apiKeyCollapsed = sorted.isNotEmpty;
      });
      unawaited(_probeUnknownLanguageGroups(registry));
    }
  }

  /// 当前视频的指纹（OSDb movie hash + 体积 + 文件名）；无本地文件或读失败 → null。
  ///
  /// 失败一律降级为「没有指纹」而不是报错：指纹只是让匹配更准的加分项，拿不到就退回按
  /// 标题搜，绝不因此让整次搜索失败。但**必须留诊断**——空 catch 会让「指纹永远算不
  /// 出来」这种故障彻底隐身，用户只会觉得 OpenSubtitles 匹配得不准。
  Future<LocalVideoFingerprint?> _fingerprint() async {
    final String? path = widget.videoPath;
    if (path == null || path.trim().isEmpty) return null;
    try {
      final File file = File(path);
      if (!await file.exists()) return null;
      return LocalVideoFingerprint(
        fileSize: await file.length(),
        openSubtitlesMovieHash: await computeOpenSubtitlesMovieHash(path),
        fileName: p.basename(path),
      );
    } on Object catch (error) {
      ErrorLogService.instance.logDiagnostic(
        'SubtitleSearchPanel._fingerprint',
        error,
      );
      return null;
    }
  }

  /// 文件名认不出语言的版本组：后台下载代表文件探正文语言（展示增强，见
  /// [SubtitleVersionLanguageProbe] 的纪律）。最多探 4 组、逐个串行；结果按
  /// generation 丢弃迟到者。
  Future<void> _probeUnknownLanguageGroups(
    VideoSubtitleRegistry registry,
  ) async {
    final int generation = ++_probeGeneration;
    final List<VideoSubtitleCandidate> sources = <VideoSubtitleCandidate>[
      for (final JimakuCandidate candidate in _candidates)
        if (candidate.source != null) candidate.source!,
    ];
    if (sources.isEmpty) return;
    final List<SubtitleVersionGroup> groups = buildSubtitleVersionGroups(
      sources,
      preferredLanguage: _selectedLanguage,
    );
    // 不缓存 registry.download 闭包：填/改 API key 会重建 provider runtime（同文件
    // 下方注释已写明「早绑的实例正是坑」），把 download 撞进长期持有的 _probe 里，
    // 改完 key 后探测仍走旧 runtime，全部失败又被静默吞掉 —— 标签永远不出现，还每次
    // 白发一轮 HTTP。缓存只保留探测结果本身（probe 内部按 identityKey 缓存）。
    final SubtitleVersionLanguageProbe probe = _probe ??=
        SubtitleVersionLanguageProbe(download: _downloadForProbe);
    int probed = 0;
    for (final SubtitleVersionGroup group in groups) {
      if (group.language.isNotEmpty) continue;
      // 有下载配额的源不做探测：OpenSubtitles 的 /download 就是计配额那一步，免费账号
      // 一天 5~20 次，这里最多能一次吞掉 4 次，而失败还被吞成「下载失败」，用户永远
      // 不知道配额是被一个展示标签吃光的。
      if (!registry.allowsFreeProbeDownload(group.representative)) continue;
      if (probed >= 4) break;
      probed++;
      final SubtitleContentLanguage? detected = await probe.probe(
        group.representative,
      );
      if (!mounted || generation != _probeGeneration) return;
      if (detected == null) continue;
      setState(() {
        _probedGroupLanguages = <String, SubtitleContentLanguage>{
          ..._probedGroupLanguages,
          group.key: detected,
        };
      });
    }
  }

  /// 探测用下载：**每次现取** registry（与直接下载路径同纪律），不长期持有闭包。
  Future<VideoSubtitleDownload> _downloadForProbe(
    VideoSubtitleCandidate candidate,
  ) async {
    final VideoSubtitleRegistry? registry = await widget.subtitleRegistry
        ?.call();
    if (registry == null) {
      throw ExternalProviderFailure(
        providerId: candidate.providerId,
        operation: 'probe-download',
        kind: ExternalProviderFailureKind.unsupported,
        message: 'subtitle registry unavailable',
      );
    }
    return registry.download(candidate);
  }

  /// 面板生命周期内复用的 AniList HTTP client（[dispose] 时关闭）。此前每次搜索
  /// 新建、用完即关，换个番名重搜都要重新和 graphql.anilist.co 握一次手。
  http.Client? _anilistHttp;

  Future<http.Client> _anilistHttpClient() async {
    final http.Client? existing = _anilistHttp;
    if (existing != null) return existing;
    final http.Client created = await _createHttpClient();
    // 建 client 的 await 期间另一轮搜索已先建好一个 → 用那个，关掉这个。
    final http.Client? raced = _anilistHttp;
    if (raced != null) {
      created.close();
      return raced;
    }
    // 面板已关（[dispose] 已跑过，不会再来关它）→ 当场关掉、不挂回字段；调用方
    // 紧接着的 [_isCurrentSearch] 检查（含 mounted）会直接返回，不会拿它发请求。
    if (!mounted) {
      created.close();
      return created;
    }
    return _anilistHttp = created;
  }

  Future<http.Client> _createHttpClient() {
    final Future<http.Client> Function()? factory = widget.httpClientFactory;
    return factory == null
        ? Future<http.Client>.value(createAppHttpIoClient())
        : factory();
  }

  /// 下载选中候选：交回**它自己的来源 provider**（registry 按 providerId 分派），
  /// 落盘到 [SubtitleSearchPanel.saveDirectory] 后 pop 回本地路径。
  ///
  /// 任何一路来源失败都归一成同一句「下载失败」提示——provider 的失败分类
  /// （[ExternalProviderFailure]）是给管线重试用的，对用户只有「没下来」一种语义。
  Future<void> _download(JimakuCandidate candidate) async {
    final VideoSubtitleCandidate? source = candidate.source;
    if (source == null) return;
    await _downloadSource(source);
  }

  /// 下载真实来源候选（文件视图与版本卡视图共用）：registry 按 providerId
  /// 分派，落盘后 pop 回本地路径。
  /// 批量下载已勾选的字幕：串行，落盘路径逐条去重，最后一次性回调。
  ///
  /// 串行而非并发：OpenSubtitles 只是**读取并上报**配额与 429（客户端没有任何
  /// 限流器、也没有按 Retry-After 等待的代码），并发下载一勾十条就是主动撞配额；
  /// 顺序执行还让「应用第一条」有确定含义。
  ///
  /// 一条失败不中断整批（某个 provider 挂了不该把其余的也废掉），失败条数与首条
  /// 失败原因汇总到错误提示里、每条原因进错误日志；一条都没成功时不回调，避免调用方
  /// 拿着空列表去「应用第一条」。部分失败见 [SubtitleSearchPanel.onSubtitleSaved]。
  Future<void> _downloadSelected() async {
    if (_downloading || _selectedCandidates.isEmpty) return;
    _setDownloading(true);
    try {
      await _downloadSelectedRun();
    } finally {
      _setDownloading(false);
    }
  }

  Future<void> _downloadSelectedRun() async {
    final VideoSubtitleRegistry? registry = await widget.subtitleRegistry
        ?.call();
    if (!mounted || registry == null || _selectedCandidates.isEmpty) return;
    final List<VideoSubtitleCandidate> targets =
        List<VideoSubtitleCandidate>.of(_selectedCandidates);
    final List<String> saved = <String>[];
    int failed = 0;
    Object? firstError;
    for (final VideoSubtitleCandidate source in targets) {
      if (_pageClosed) return;
      setState(() {
        _busyName = source.fileName;
        _busySourceKey = source.identityKey;
        _error = null;
      });
      try {
        final VideoSubtitleDownload download = await registry.download(source);
        if (download.bytes.isEmpty) {
          failed++;
          continue;
        }
        // 批量途中页面已关：没有人再登记这份字幕，不往盘上写（BUG-4802）。此前
        // 已落盘的几条都经 onSubtitleSaved 交给了宿主。
        if (_pageClosed) return;
        final Directory dir = Directory(widget.saveDirectory);
        if (!dir.existsSync()) dir.createSync(recursive: true);
        final File dest = File(
          uniqueSubtitleDestination(
            dir.path,
            safeSubtitleFileName(download.fileName),
          ),
        );
        await dest.writeAsBytes(await _alignedBytes(download));
        if (_pageClosed) {
          // 对时间轴 / 写盘期间页面关了：同上，不留没人登记的孤儿文件。
          await dest.delete();
          return;
        }
        saved.add(dest.path);
        widget.onSubtitleSaved?.call(dest.path);
        // 成功的一条取消勾选：部分失败留在面板里时，剩下勾着的就是要重试的。
        setState(
          () => _selectedCandidates.removeWhere(
            (VideoSubtitleCandidate c) => c.identityKey == source.identityKey,
          ),
        );
      } on Object catch (error) {
        failed++;
        firstError ??= error;
        logSubtitleDownloadFailure(
          'SubtitleSearchPanel._downloadSelected',
          error,
        );
      }
    }
    if (_pageClosed) return;
    setState(() {
      _busyName = null;
      _busySourceKey = null;
    });
    // 与单条下载同一套文案（BUG-1844）：状态码 / key 被拒 / 连不上。
    final String reason = describeSubtitleFailure(
      t.video_jimaku_download_failed,
      firstError,
    );
    if (saved.isEmpty) {
      _showError(reason);
      return;
    }
    if (failed > 0) {
      _showError('${t.download_batch_failed(n: failed)} · $reason');
      // 宿主能在关页时带回已落盘的几条 → 不自动关页，让用户看到原因、可重试。
      if (widget.onSubtitleSaved != null) return;
    }
    widget.onDownloaded(saved);
  }

  Future<Uint8List> _alignedBytes(VideoSubtitleDownload download) async {
    final AutomaticSubtitleAligner? aligner = widget.subtitleAligner;
    final String? path = widget.videoPath;
    if (aligner == null || path == null) return download.bytes;
    return aligner(download.bytes, path);
  }

  Future<void> _downloadSource(VideoSubtitleCandidate source) async {
    if (_downloading) return;
    _setDownloading(true);
    try {
      await _downloadSourceRun(source);
    } finally {
      _setDownloading(false);
    }
  }

  Future<void> _downloadSourceRun(VideoSubtitleCandidate source) async {
    final VideoSubtitleRegistry? registry = await widget.subtitleRegistry
        ?.call();
    if (registry == null) return;
    setState(() {
      _busyName = source.fileName;
      _busySourceKey = source.identityKey;
      _error = null;
    });
    try {
      final VideoSubtitleDownload download = await registry.download(source);
      if (download.bytes.isEmpty) {
        _showError(t.video_jimaku_download_failed);
        return;
      }
      // 下载途中页面已关：宿主已经读走了结果，这一条没人登记，不往盘上写。
      if (_pageClosed) return;
      final Directory dir = Directory(widget.saveDirectory);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // BUG-1845：文件名来自远端 provider，只取安全叶名——`../` / `..\` 不得逃出
      // [SubtitleSearchPanel.saveDirectory]。
      final File dest = File(
        uniqueSubtitleDestination(
          dir.path,
          safeSubtitleFileName(download.fileName),
        ),
      );
      await dest.writeAsBytes(await _alignedBytes(download));
      if (_pageClosed) {
        // 写盘期间页面关了：不留孤儿文件，也不再回调——宿主的回调是 `pop`，此时
        // 弹掉的会是底下那一页。
        await dest.delete();
        return;
      }
      widget.onDownloaded(<String>[dest.path]);
    } on Object catch (error) {
      // BUG-1844：401（key 过期）/ 429（限流）/ 404（文件下架）对用户是完全不同的三
      // 件事，一律显示「下载失败」等于什么都没说。
      _showError(
        describeSubtitleFailure(t.video_jimaku_download_failed, error),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busyName = null;
          _busySourceKey = null;
        });
      }
    }
  }

  /// 把失败原因显示在**对话框内部**（BUG-1844）。
  ///
  /// 曾经走 [ScaffoldMessenger]：本对话框是全屏 modal，SnackBar 挂在它底下那层页面的
  /// Scaffold 上，被整个盖住——用户看到的就是「点了没反应」，失败原因一次都没露过面。
  void _showError(String message) {
    if (!mounted) return;
    setState(() => _error = message);
  }

  /// API key 输入区：未折叠时为完整密码框（含获取链接提示）；折叠时为一行紧凑
  /// 摘要 + 「修改」按钮，腾出垂直空间给候选列表（用户：配好 key 后缩小显示）。
  Widget _buildApiKeySection() {
    if (_apiKeyCollapsed && _apiKeyCtrl.text.trim().isNotEmpty) {
      return Row(
        children: <Widget>[
          const FushiIcon(FushiIcons.key, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              t.video_jimaku_api_key_set,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          FushiTextButton(
            onPressed: () => setState(() => _apiKeyCollapsed = false),
            child: Text(t.dialog_edit),
          ),
        ],
      );
    }
    return JimakuApiKeyField(controller: _apiKeyCtrl);
  }

  /// 选某语言（[lang]=null 即「全部」）：更新筛选 + 选具体语言时持久化记忆（选择即写）。
  Future<void> _selectLanguage(String? lang) async {
    setState(() => _selectedLanguage = lang);
    if (lang != null) {
      await widget.onPreferredLanguageChanged?.call(lang);
    }
  }

  /// 选某字幕类型（[format]=null 即「全部」）：只更新筛选，不持久化（见 [_selectedFormat]）。
  void _selectFormat(String? format) {
    setState(() => _selectedFormat = format);
  }

  /// 「显示全部集」：清空集数框并重搜（不带 episode），从 Jimaku 启发式误伤里逃生。
  void _showAllEpisodes() {
    _episodeCtrl.clear();
    unawaited(_search());
  }

  /// AniList 系列消歧区：命中 ≥2 个候选番时显示，让用户从罗马音/英文/日文标题里挑对
  /// 正确的番（旧实现盲取首条，首条猜错就整搜空且无从纠正）。只命中 1/0 个时不显示。
  ///
  /// 竖排 dense 行而非 chip Wrap：长罗马音标题在窄面板里两行省略可控、行高可预期，
  /// 不再像 chip 那样一系列换出五六行把结果列表挤没（「手机滑不动」根因之一）。
  Widget _buildSeriesSection(ThemeData theme) {
    if (_seriesMatches.length < 2) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text(
            t.video_jimaku_series,
            style: theme.textTheme.labelMedium,
          ),
        ),
        for (final AniListMedia media in _seriesMatches)
          FushiListTileControl(
            dense: true,
            visualDensity: VisualDensity.compact,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            // M3E：选中行 16 圆角（listActive），与分段列表选中同一形状档。
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(
                Radius.circular(FushiM3eShape.listActive),
              ),
            ),
            selected: _selectedSeriesId == media.id,
            selectedTileColor: theme.colorScheme.secondaryContainer,
            title: Text(
              media.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: _searching || _downloading
                ? null
                : () => _selectSeries(media),
          ),
      ],
    );
  }

  /// 统一的「标签在上、chip 在下」分区：消除旧版把标题标签塞进同一个 Wrap 里、长
  /// 番名 chip 换行后标签和 chip 高低错落的丑排版。标签走 labelMedium + onSurfaceVariant
  /// 弱化，chip 用 8/8 均匀间距。
  Widget _chipSection(String label, List<Widget> chips) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(bottom: 6, left: 2),
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Wrap(spacing: 8, runSpacing: 8, children: chips),
        ],
      ),
    );
  }

  /// 番名备选（BUG-3199）：输入框默认填原名（日文原名排第一，见
  /// [buildSubtitleSearchSeed]），这里一键切到其它标题（服务器 / 刮削的中文译名、
  /// 合集名）并重搜。只有一个候选时不显示。
  Widget _buildQueryAlternatives() {
    final List<String> titles = widget.seed.queries;
    if (titles.length < 2) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: _queryCtrl,
        builder: (BuildContext context, TextEditingValue value, Widget? _) {
          final String current = value.text.trim();
          return Wrap(
            spacing: 8,
            runSpacing: 4,
            children: <Widget>[
              for (int i = 0; i < titles.length; i++)
                FushiChoiceChip(
                  key: ValueKey<String>('subtitle-query-alt-$i'),
                  label: Text(titles[i]),
                  selected: current == titles[i],
                  onSelected: (_) {
                    if (current == titles[i] || _searching || _downloading) {
                      return;
                    }
                    _queryCtrl.text = titles[i];
                    unawaited(_search());
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  /// 语言筛选分区（含「全部」）：仅在搜出结果里出现 ≥1 个可识别语言时显示。
  Widget _buildLanguageChips() {
    final List<String> langs = availableLanguages(_candidates);
    if (langs.isEmpty) return const SizedBox.shrink();
    return _chipSection(t.video_jimaku_language, <Widget>[
      FushiChoiceChip(
        label: Text(t.video_jimaku_language_all),
        selected: _selectedLanguage == null,
        onSelected: (_) => _selectLanguage(null),
      ),
      for (final String lang in langs)
        FushiChoiceChip(
          label: Text(jimakuLanguageLabel(lang)),
          selected: _selectedLanguage == lang,
          onSelected: (_) => _selectLanguage(lang),
        ),
    ]);
  }

  /// 字幕类型筛选分区（含「全部」）：用户按 ass / srt 挑格式（ASS 带样式特效、
  /// srt 纯文本）。只有一种类型时整区不渲染——单选项的筛选器是纯噪声。
  Widget _buildFormatChips() {
    final List<String> formats = availableFormats(_candidates);
    if (formats.length < 2) return const SizedBox.shrink();
    return _chipSection(t.video_jimaku_format, <Widget>[
      FushiChoiceChip(
        label: Text(t.video_jimaku_format_all),
        selected: _selectedFormat == null,
        onSelected: (_) => _selectFormat(null),
      ),
      for (final String format in formats)
        FushiChoiceChip(
          // 类型名是文件扩展名本身（ASS / SRT），不进 i18n：它是格式标识不是可译词。
          label: Text(format.toUpperCase()),
          selected: _selectedFormat == format,
          onSelected: (_) => _selectFormat(format),
        ),
    ]);
  }

  /// 宽屏两栏的最小内容宽（dp）：≥ 此宽度筛选面板与结果列表左右并排，否则退化为
  /// 上下两段（手机竖屏）。720 顶宽减 48 padding 后 672 必两栏；360dp 手机竖屏内容
  /// 宽 ~296 必单栏；横屏手机（640+）正好用两栏吃掉「矮而宽」。
  static const double _twoPaneMinWidth = 560;

  /// 筛选面板（宽屏左栏 / 窄屏上段），配置项按操作顺序分组：① API key（可折叠）
  /// ② 搜索（番名/集数/搜索按钮）③ 系列消歧 ④ 结果筛选（语言/关键词，有结果才显示）。
  ///
  /// 整个面板一体滚动——系列/语言条目再多也只在面板内滚，绝不把结果列表挤成 0 高
  /// （「手机滑不动」根因：系列 chip 区曾是外层 Column 的固定槽位，不可滚也不收缩）。
  Widget _buildFilterPane(ThemeData theme) {
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildApiKeySection(),
          const SizedBox(height: 8),
          FushiTextFieldControl(
            controller: _queryCtrl,
            decoration: InputDecoration(labelText: t.video_jimaku_query),
            onSubmitted: (_) => _search(),
          ),
          _buildQueryAlternatives(),
          const SizedBox(height: 8),
          // 集数输入：默认空 → 列全部（现状）；填数字 → 只搜该集（Jimaku 服务端
          // 启发式）。hint（而非 helperText）内联在框里，不额外占一行垂直空间。
          FushiTextFieldControl(
            controller: _episodeCtrl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: t.video_jimaku_episode,
              hintText: t.video_jimaku_episode_hint,
              isDense: true,
              prefixIcon: const FushiIcon(FushiIcons.tag, size: 18),
            ),
            onSubmitted: (_) => _search(),
          ),
          // 搜索按钮不在这里：本面板是可滚动区，主操作放进来在矮视口下结构上
          // 不可达（见 build 里底部操作栏的注释）。
          _buildSeriesSection(theme),
          if (_candidates.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            _buildLanguageChips(),
            _buildFormatChips(),
            FushiTextFieldControl(
              decoration: InputDecoration(
                labelText: t.video_jimaku_filter,
                isDense: true,
                prefixIcon: const FushiIcon(FushiIcons.filterList, size: 18),
              ),
              onChanged: (String v) => setState(() => _filter = v),
            ),
            // 版本卡视图默认开；想直接翻原始文件列表的用户在这里切换。
            if (_candidates.any(
              (JimakuCandidate c) => c.source != null,
            )) ...<Widget>[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: FushiFilterChip(
                  key: const ValueKey<String>('jimaku-file-view-toggle'),
                  label: Text(t.subtitle_version_view_files),
                  selected: _showFileView,
                  onSelected: (bool value) =>
                      setState(() => _showFileView = value),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// 结果区外壳：有话要说时在正文**上方**加一条提示。
  ///
  /// 对话框是全屏 modal，SnackBar 会被它整个盖住（BUG-1844）——所有要说给用户听的话
  /// 都必须画在这里。两种话共用**同一套**呈现，不再一种走 SnackBar、一种自绘一行：
  ///
  /// - 硬失败（[_error]：搜索 / 下载失败、没有可用来源），带 HTTP 状态码；
  /// - AniList 系列解析降级（[_seriesLookupFailed]，BUG-1782）：结果是纯文本搜出来
  ///   的，会横跨同系列各季（`Yuru Yuri` 搜出 `San Hai!` / `♪♪` / `Nachuyachumi!+`），
  ///   如实说明 + 就地重试。不改结果本身，回退结果仍然有用。
  ///
  /// 没话说时不多包一层：正常路径的 widget 树与改动前逐字节一致，不碰 BUG-279 的
  /// 有界高度 / ListView 滚动不变量。
  Widget _buildResultsArea(ThemeData theme) {
    final Widget body = _buildResultsBody(theme);
    final Widget? notice = _buildNotice(theme);
    if (notice == null) return body;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        notice,
        Expanded(child: body),
      ],
    );
  }

  /// 当前该说的那条提示；没有则 null。硬失败优先于降级说明（前者是「这次彻底没成」，
  /// 后者只是「结果可能不准」）。
  Widget? _buildNotice(ThemeData theme) {
    final String? error = _error;
    if (error != null) {
      return _noticeBanner(
        theme,
        severity: FushiNoticeSeverity.error,
        message: error,
        onRetry: null,
      );
    }
    if (_seriesLookupFailed && !_searching) {
      return _noticeBanner(
        theme,
        severity: FushiNoticeSeverity.warning,
        message: jimakuSeriesLookupNotice(_seriesLookupKind),
        onRetry: _search,
      );
    }
    if (_partialFailure && !_searching) {
      return _noticeBanner(
        theme,
        severity: FushiNoticeSeverity.warning,
        message: t.video_subtitle_search_partial_failed,
        onRetry: _search,
      );
    }
    final String? missing = _missingLanguage;
    if (missing != null && !_searching) {
      return _noticeBanner(
        theme,
        severity: FushiNoticeSeverity.info,
        message: t.video_subtitle_preferred_language_missing(
          language: jimakuLanguageLabel(missing),
        ),
        onRetry: null,
      );
    }
    return null;
  }

  /// 提示条的唯一呈现实现（错误与降级共用）：errorContainer 底色 + 图标 + 文案 +
  /// 可选重试。
  Widget _noticeBanner(
    ThemeData theme, {
    required FushiNoticeSeverity severity,
    required String message,
    required VoidCallback? onRetry,
  }) {
    // 走全 app 唯一的提示横幅（FushiInlineNotice）：中性块 + 语义色图标，
    // Apple / 墨水屏各自分支；重试是横幅自带的动作位。
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FushiInlineNotice(
        key: kSubtitleNoticeBannerKey,
        severity: severity,
        icon: switch (severity) {
          FushiNoticeSeverity.error => FushiIcons.error,
          FushiNoticeSeverity.info => FushiIcons.info,
          _ => FushiIcons.warning,
        },
        message: message,
        actionsInline: true,
        actions: <Widget>[
          if (onRetry != null)
            FushiTextButton(
              onPressed: _searching || _downloading ? null : onRetry,
              child: Text(t.retry),
            ),
        ],
      ),
    );
  }

  /// 搜索中的骨架：五条分段卡片形状的占位（首尾大圆角、行间 2），有界扫光；
  /// 墨水屏 / 减弱动态效果由共享骨架自行降级为静态块。
  Widget _buildResultsSkeleton() {
    const int rows = 5;
    return FushiSkeletonShimmer(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        children: <Widget>[
          for (int i = 0; i < rows; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: FushiSkeleton(
                height: 72,
                borderRadius: fushiGroupedItemRadius(context, i, rows),
              ),
            ),
        ],
      ),
    );
  }

  /// 当前筛选下**看得见**的候选：先按语言（[_selectedLanguage]）、再按类型
  /// （[_selectedFormat]）、再做关键词二次筛选。三层各自独立、顺序不影响结果集。
  ///
  /// 列表渲染与批量栏的全选 / 反选共用这一份（BUG-4802）：全选曾取全量
  /// [_candidates]，筛到「日语 · ASS」后点全选会把所有语言、所有来源的文件一起
  /// 勾上——包括按次计配额的 OpenSubtitles。
  List<JimakuCandidate> _filteredCandidates() => filterByMediaSearch(
    filterCandidatesByFormat(
      filterCandidatesByLanguage(_candidates, _selectedLanguage),
      _selectedFormat,
    ),
    _filter,
    (JimakuCandidate c) => <String>[c.name, c.entryName],
  );

  /// [_filteredCandidates] 里带真实来源（可勾选、可下载）的那些。
  List<VideoSubtitleCandidate> _visibleSources() => <VideoSubtitleCandidate>[
    for (final JimakuCandidate candidate in _filteredCandidates())
      if (candidate.source != null) candidate.source!,
  ];

  /// 全选：把当前看得见的全部勾上。筛选只影响显示、不影响已有勾选——之前在别的
  /// 筛选条件下勾的仍留着（批量栏的计数如实包含它们）。
  void _selectAllVisible() {
    setState(() {
      final Set<String> current = _selectedIdentityKeys;
      _selectedCandidates.addAll(
        _visibleSources().where(
          (VideoSubtitleCandidate c) => !current.contains(c.identityKey),
        ),
      );
    });
  }

  /// 反选：只在当前看得见的范围内翻转，看不见的勾选原样保留。
  void _invertVisibleSelection() {
    setState(() {
      final List<VideoSubtitleCandidate> visible = _visibleSources();
      final Set<String> visibleKeys = <String>{
        for (final VideoSubtitleCandidate c in visible) c.identityKey,
      };
      final Set<String> current = _selectedIdentityKeys;
      _selectedCandidates
        ..removeWhere(
          (VideoSubtitleCandidate c) => visibleKeys.contains(c.identityKey),
        )
        ..addAll(
          visible.where(
            (VideoSubtitleCandidate c) => !current.contains(c.identityKey),
          ),
        );
    });
  }

  /// 结果区正文（宽屏右栏 / 窄屏下段）：搜索中 spinner → 无结果提示（含「显示全部集」
  /// 逃生口）→ 候选列表。列表由外层给定有界高度、内部普通（非 shrinkWrap）ListView
  /// 滚动，保留 BUG-279 不变量。
  Widget _buildResultsBody(ThemeData theme) {
    if (_searching) {
      return _buildResultsSkeleton();
    }
    if (_searched && _candidates.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.searchOff,
            message: t.video_jimaku_no_results,
            // 带了集数却 0 结果：Jimaku 文件名启发式可能误伤整季打包字幕，给一键
            // 「显示全部集」逃生口（清集数框重搜）。
            action: _searchedWithEpisode
                ? FushiFilledButton.tonalIcon(
                    onPressed: _showAllEpisodes,
                    icon: const FushiIcon(FushiIcons.listView, size: 18),
                    label: Text(t.video_jimaku_show_all_episodes),
                  )
                : null,
          ),
        ),
      );
    }
    if (_candidates.isEmpty) {
      // 未搜索的初始态（宽屏右栏占位）：淡图标示意结果将显示在这里，不引入新文案。
      return Center(
        child: FushiIcon(
          FushiIcons.subtitles,
          size: 48,
          color: theme.colorScheme.outlineVariant,
        ),
      );
    }
    final List<JimakuCandidate> filtered = _filteredCandidates();
    // 版本卡视图（默认）：候选全部带真实来源时按「合集 › 格式+语言+组」聚类，
    // 文件名流水账折进卡内（RSS-Subtitle-Manager 式版本选择器）。测试预置样本
    // （source == null）或用户显式切文件视图时走旧平铺列表。
    final List<VideoSubtitleCandidate> sources = <VideoSubtitleCandidate>[
      for (final JimakuCandidate candidate in filtered)
        if (candidate.source != null) candidate.source!,
    ];
    final bool canGroup =
        sources.isNotEmpty && sources.length == filtered.length;
    if (canGroup && !_showFileView) {
      return SubtitleVersionGroupList(
        groups: buildSubtitleVersionGroups(
          sources,
          preferredLanguage: _selectedLanguage,
        ),
        requestedEpisode: int.tryParse(_episodeCtrl.text.trim()),
        busyIdentityKey: _busySourceKey,
        onPickCandidate: _busyName == null ? _downloadSource : null,
        selectedIdentityKeys: _selectedIdentityKeys,
        onToggleCandidate: _busyName == null ? _toggleCandidate : null,
        probedLanguages: _probedGroupLanguages,
      );
    }
    return JimakuCandidateList(
      candidates: filtered,
      filter: '',
      busyName: _busyName,
      onDownload: _busyName == null ? _download : null,
    );
  }

  /// 宽屏（≥[_twoPaneMinWidth]）两栏：左筛选面板（定宽、面板内滚动）+ 竖分隔线 +
  /// 右结果区吃满剩余宽度。stretch 让两栏同高，列表拿到有界高度正常滚动。
  Widget _buildWideBody(ThemeData theme) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double filterPaneWidth = resolveJimakuFilterPaneWidth(
          constraints.maxWidth,
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(width: filterPaneWidth, child: _buildFilterPane(theme)),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: FushiVerticalDivider(width: 1),
            ),
            Expanded(child: _buildResultsArea(theme)),
          ],
        );
      },
    );
  }

  /// 窄屏（手机竖屏）上下两段：筛选面板与结果区各自 [Flexible]（结果区权重更大），
  /// 面板内容再高也只在自身内滚动，结果列表永远分得到空间且可滚——修「手机滑动不了」。
  /// 尚无任何结果态（未搜索）时不渲染结果槽，面板拿满高度、对话框贴合内容。
  Widget _buildNarrowBody(ThemeData theme) {
    final bool showResults = _searching || _searched || _candidates.isNotEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Flexible(child: _buildFilterPane(theme)),
        if (showResults) ...<Widget>[
          const SizedBox(height: 8),
          Flexible(flex: 2, child: _buildResultsArea(theme)),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 外壳由宿主决定（对话框 FushiDialogFrame / 全屏 Scaffold），本面板只要求宿主给
    // **有界高度**：Column(min) 里的 Flexible 才能分到剩余空间，候选列表内部普通
    // （非 shrinkWrap）ListView 正常滚动（BUG-279 不变量）。
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.showTitle) ...<Widget>[
          // 标题限两行：窄机 + 键盘下正文 Flexible 已缩到 0，标题与底栏是仅剩的
          // 固定高，标题再无限换行就把底栏挤出对话框（法语 4 行实测溢出 8px）。
          Text(
            t.video_jimaku_fetch,
            style: theme.textTheme.titleLarge,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 16),
        ],
        // 正文按内容宽自适应：宽屏左右两栏（筛选|结果，手绘稿布局），窄屏上下两段。
        Flexible(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              return constraints.maxWidth >= _twoPaneMinWidth
                  ? _buildWideBody(theme)
                  : _buildNarrowBody(theme);
            },
          ),
        ),
        // 勾了字幕才出现的批量栏：本面板的主操作仍是「搜索」，多选是叠加能力，
        // 没勾东西时不该占掉本来就紧张的固定高（窄机横屏正文只剩百来 dp）。
        if (_multiSelecting)
          BatchActionBar(
            selectedCount: _selectedCandidates.length,
            onSelectAll: _selectAllVisible,
            onInvertSelection: _invertVisibleSelection,
            onExit: () => setState(_selectedCandidates.clear),
            actions: <BatchAction>[
              BatchAction(
                key: 'subtitle-batch-download',
                enabled: _busyName == null,
                label: t.video_jimaku_batch_download,
                icon: FushiIcons.download,
                onPressed: () => unawaited(_downloadSelected()),
              ),
            ],
          ),
        const SizedBox(height: 8),
        // 底部固定操作栏：「取消」+「搜索」。搜索是本面板唯一主操作，必须在不随
        // 正文滚动的槽位——它此前跟着输入框放在筛选面板（可滚区）里，iPhone 横屏
        // 弹出数字键盘后视口只剩百来 dp，面板只露出一个输入框，按钮滚出视野；
        // 而 iOS 数字键盘没有回车键，onSubmitted 也触发不了——用户只看得见「取消」。
        // OverflowBar 而非裸 Row：320dp 窄机内容宽只剩 240，en/de/ru 两个按钮并排
        // 装不下（裸 Row 实测溢出 13~70px），OverflowBar 放不下自动改竖排。
        OverflowBar(
          alignment: MainAxisAlignment.end,
          overflowAlignment: OverflowBarAlignment.end,
          spacing: 8,
          overflowSpacing: 4,
          children: <Widget>[
            if (widget.onCancel != null)
              FushiTextButton(
                onPressed: widget.onCancel,
                child: Text(t.dialog_cancel),
              ),
            FushiFilledButton.icon(
              onPressed: _searching || _downloading ? null : _search,
              icon: const FushiIcon(FushiIcons.search),
              label: Text(t.video_jimaku_search),
            ),
          ],
        ),
      ],
    );
  }
}

/// 可下载 Jimaku 候选的滚动列表区（从对话框抽出便于在小屏约束下做 widget 测试）。
///
/// 关键不变量：由外层（对话框里的 [Flexible]，其祖先 [FushiDialogFrame]（内部仍是
/// [Dialog]，且 `scrollable:false` 仍由 maxHeight 给 [Flexible] 有界高度）已把整个对话框
/// 高度有界化）给定有界高度，内部用普通可滚动 [ListView]（**非** `shrinkWrap`），从而在矮屏
/// 上保持非 0 高度且能正常滚动，保留 BUG-279 不变量。
class JimakuCandidateList extends StatelessWidget {
  const JimakuCandidateList({
    required this.candidates,
    required this.filter,
    required this.busyName,
    required this.onDownload,
    super.key,
  });

  /// 全部候选（未经关键词二次筛选）。
  final List<JimakuCandidate> candidates;

  /// 关键词二次筛选（asbplayer 式，按 WEBRip/BD 等过滤）。
  final String filter;

  /// 正在下载的文件名（用于行内进度指示）；无则为 null。
  final String? busyName;

  /// 点击某行下载的回调；为 null 时禁用所有行点击（下载进行中）。
  final void Function(JimakuCandidate candidate)? onDownload;

  @override
  Widget build(BuildContext context) {
    // G6：与库页搜索同一归一化口径（全角/片假名/标点差异不挡命中），不再是
    // 裸 toLowerCase 子串。
    final List<JimakuCandidate> shown = filterByMediaSearch(
      candidates,
      filter,
      (JimakuCandidate c) => <String>[c.name],
    );
    // 不用 shrinkWrap：外层 [ConstrainedBox] 给了有界 maxHeight，普通 ListView 会
    // 填满该高度并在内容超出时正常滚动。shrinkWrap 反而会让它贴合内容/不产生可滚
    // 余量（maxScrollExtent=0），正是「滚不动」的来源。
    // M3E 分段卡片（首尾大圆角、行间 2），错峰进场；结果集换了（重搜 / 改筛选）
    // 重开进场窗口。
    return FushiEntranceScope(
      replayKey: shown.length,
      child: ListView.builder(
        itemCount: shown.length,
        itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int i) {
          final JimakuCandidate c = shown[i];
          final bool busy = busyName == c.name;
          // 文件名（含集数，如 第01話/E01）整段可见才能区分是第几集：完整换行、
          // 不设行数上限（TODO-673 / BUG-4348：番名都一样，区分集数 / 版本的部分
          // 在末尾，任何上限在窄屏上都会再把它切掉）。与版本视图共用同一组件。
          return FushiGroupedListItem(
            index: i,
            count: shown.length,
            onTap: onDownload == null ? null : () => onDownload!(c),
            child: FushiListItem(
              isThreeLine: true,
              titleMaxLines: null,
              leading: FushiListLeadingIcon(
                FushiIcons.subtitles,
                shape: FushiLeadingShape.square,
                tone: busy ? FushiCardTone.primary : FushiCardTone.secondary,
              ),
              title: SubtitleFileNameText(c.name),
              subtitle: Text(
                switch (c.source) {
                  final VideoSubtitleCandidate source
                      when source.isArchivePack =>
                    '${subtitleArchivePackLabel(source)} · ${c.entryName}',
                  _ => c.entryName,
                },
                maxLines: 2,
                softWrap: true,
                overflow: TextOverflow.fade,
              ),
              trailing: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: FushiCircularProgressIndicator(strokeWidth: 2),
                    )
                  : const FushiIcon(FushiIcons.download),
            ),
          );
        }),
      ),
    );
  }
}
