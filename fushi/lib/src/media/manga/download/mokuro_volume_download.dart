/// 下载服务与「整卷 mokuro 下载器」之间的契约：阶段 / 进度事件、取消异常、下载器接口，
/// 以及卷的入库标题口径。
///
/// 任务表里的 mokuro 卷任务由公共的 `MangaDownloadService` 调度、展示与删除；真正去站点取
/// 卷的实现经 `mihonFeature` 装进来，不带它的构建里服务照常能列出与删除旧任务。
library;

import 'package:fushi_core/fushi_core.dart';

/// 一卷下载所处阶段。
enum MokuroMoeDownloadStage {
  downloadingMokuro,
  downloadingCbz,
  extracting,
  importing,
  done,
}

/// 下载事件：阶段 + 字节进度（total 未知时为 null）+ 导入页进度。
/// [stage] == done 时 [bookKey] 非空（DuplicatePolicy.skip() 命中则 [skippedExisting]
/// 为 true、bookKey 为空——该卷已在库，视作成功但无新行）。
class MokuroMoeVolumeDownloadEvent {
  const MokuroMoeVolumeDownloadEvent({
    required this.stage,
    this.receivedBytes = 0,
    this.totalBytes,
    this.pagesDone = 0,
    this.pagesTotal = 0,
    this.bookKey,
    this.skippedExisting = false,
  });

  final MokuroMoeDownloadStage stage;
  final int receivedBytes;
  final int? totalBytes;
  final int pagesDone;
  final int pagesTotal;
  final String? bookKey;
  final bool skippedExisting;
}

/// [MokuroVolumeDownloader.cancel] 中止时抛出（事件流以此收尾）；`.part`
/// 保留供下次续传。UI 层据类型区分「用户取消」与真实失败。
class MokuroMoeDownloadCancelled implements Exception {
  const MokuroMoeDownloadCancelled();

  @override
  String toString() => 'MokuroMoeDownloadCancelled';
}

/// 一卷的下载 / 解包 / 落库（一次 [run]，不可复用）。
abstract interface class MokuroVolumeDownloader {
  /// 跑完一卷全流程。事件流以 done 事件正常结束；取消以 [MokuroMoeDownloadCancelled]
  /// 错误结束；其余失败以原始异常结束。
  Stream<MokuroMoeVolumeDownloadEvent> run({
    required FushiDatabase db,
    required String seriesName,
    required String volumeName,
  });

  /// 请求中止当前 [run]；半成品保留供续传。
  void cancel();

  /// 用户取消任务（不可恢复）时丢掉这一卷的全部半成品。
  Future<void> discardStaging({
    required String seriesName,
    required String volumeName,
  });
}

/// mokuro 卷的入库标题（书的身份 key 由它推导，冻结）。
abstract final class MokuroVolumeTitles {
  /// 入库标题：`<系列> <卷>`；卷名已含系列名时直接用卷名（照
  /// [MangaImporter] `_deriveTitle` 的去重口径）；卷名只是系列名的 slug 加卷号
  /// （`Karakai Jouzu no Takagi-san` / `Karakai-Jouzu-Takagi-san-02`）时规整成
  /// `<系列> <卷号>`（`Karakai Jouzu no Takagi-san 02`）。
  ///
  /// vECncM6f8Y：以前 slug 卷名原样拼在系列名后，书名成了
  /// `Karakai Jouzu no Takagi-san Karakai-Jouzu-Takagi-san-02`，书架卡与自动合集名
  /// 都带着一串 slug。标题经 `sanitizeTtuFilename` 就是书的身份 key（冻结），
  /// 已入库的卷不改名——「是否已在库」由 [volumeTitleCandidates] 新旧两种口径都认。
  static String volumeTitle(String series, String volume) {
    final String s = series.trim();
    final String v = volume.trim();
    if (s.isNotEmpty && !v.contains(s)) {
      final String? number = _slugVolumeNumber(s, v);
      if (number != null) return '$s $number';
    }
    return legacyVolumeTitle(series, volume);
  }

  /// vECncM6f8Y 之前的起名口径：`<系列> <卷名>`，卷名已含系列名时直接用卷名。
  /// 只用于认出按它起名、已在库的旧卷（书 key 冻结不改）。
  static String legacyVolumeTitle(String series, String volume) {
    final String s = series.trim();
    final String v = volume.trim();
    if (s.isEmpty) return v.isEmpty ? 'manga' : v;
    if (v.isEmpty) return s;
    return v.contains(s) ? v : '$s $v';
  }

  /// 这一卷可能已经用过的入库标题（新口径在前；两种口径相同时只一个）。
  static List<String> volumeTitleCandidates(String series, String volume) =>
      <String>{
        volumeTitle(series, volume),
        legacyVolumeTitle(series, volume),
      }.toList(growable: false);

  /// slug 卷名：拉丁字母结尾的前缀 + `-` / `_` / 空白 + 1–4 位卷号。
  static final RegExp _slugVolume = RegExp(r'^(.*[A-Za-z])[\s_\-]+(\d{1,4})$');

  /// [volume] 的前缀每个词都出现在系列名 [series] 里（slug 常省掉 `no` 之类的
  /// 虚词，所以按「子集」而不是「相等」比）时返回卷号原文；否则 null。非拉丁
  /// 字母的系列名切不出词，一律不规整，走旧口径。
  static String? _slugVolumeNumber(String series, String volume) {
    final RegExpMatch? m = _slugVolume.firstMatch(volume);
    if (m == null) return null;
    final Set<String> seriesWords = _latinWords(series).toSet();
    final List<String> slugWords = _latinWords(m.group(1)!);
    if (slugWords.isEmpty || !slugWords.every(seriesWords.contains)) {
      return null;
    }
    return m.group(2);
  }

  static List<String> _latinWords(String s) => s
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((String w) => w.isNotEmpty)
      .toList(growable: false);
}
