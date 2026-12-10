/// 复习历史捐赠（给 anki-rwkv 训练调度模型）：预览、导出捐赠文件、捐赠身份。
///
/// 设计见 docs/specs/2026-11-26-srs-review-donation.md。捐赠文件是 Anki 的研究数据集 `.revlog`
/// （`anki.stats.Dataset` 的 protobuf 字节，同 Anki `Collection::export_dataset`；收集方 2026-12 起只收这种，
/// 不再收带卡面内容的 .apkg）：只有复习记录、卡片 / 牌组的数字 id 与日界，不含任何卡面内容、名字、标签或媒体。
/// 数据由 [buildSrsRevlogDataset] 按 .apkg 导出器的同一份 Fushi→Anki 映射算出，预览与导出共用它，
/// 所以预览的数字就是文件里的数字。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/apkg/srs_revlog_dataset.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_store_background.dart';

/// 捐赠文件的格式名：上传时放在 `x-donation-format` 头里，服务端按它存取（没有这个头的是旧版的 .apkg）。
const String srsDonationFormat = 'revlog';

/// 捐赠文件的扩展名。
const String srsDonationFileExtension = 'revlog';

/// 捐赠文件里的数量（上传时的 `x-donation-reviews` / `x-donation-cards`）。
class SrsDonationCounts {
  const SrsDonationCounts({
    required this.reviewCount,
    required this.cardCount,
    required this.firstReviewAt,
  });

  /// 捐赠文件里的 revlog 条数。
  final int reviewCount;

  /// 至少有一条 revlog 的卡片数（同笔记里没复习过的兄弟卡也在 `cards` 里，不计在内）。
  final int cardCount;

  /// 最早一次复习；没有复习时 null。
  final DateTime? firstReviewAt;
}

/// 捐赠预览（同 [SrsDonationCounts]；页面用它判门槛、显示数量）。
typedef SrsDonationPreview = SrsDonationCounts;

/// 数据集里的数量：revlog 条数、出现在 revlog 里的卡数、最早复习（revlog id 即复习时刻，撞号 +1 ms 不影响最早那条）。
SrsDonationCounts srsDonationCountsOf(AnkiDataset d) {
  int? first;
  final Set<int> cards = <int>{};
  for (final AnkiRevlogEntry r in d.revlogs) {
    cards.add(r.cid);
    final int? f = first;
    if (f == null || r.id < f) first = r.id;
  }
  return SrsDonationCounts(
    reviewCount: d.revlogs.length,
    cardCount: cards.length,
    firstReviewAt: switch (first) {
      final int at => DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      null => null,
    },
  );
}

/// 捐赠身份：`donorId` = sha256("fushi-srs-donation-id:" + uid) 前 32 位十六进制，
/// `donorKey` = sha256("fushi-srs-donation-key:" + uid) 全 64 位（上传 / 查询 / 撤回的 Bearer 凭据）。
({String donorId, String donorKey}) srsDonationIdentity(String profileUid) => (
  donorId: sha256
      .convert(utf8.encode('fushi-srs-donation-id:$profileUid'))
      .toString()
      .substring(0, 32),
  donorKey: sha256
      .convert(utf8.encode('fushi-srs-donation-key:$profileUid'))
      .toString(),
);

/// 同 [previewSrsDonation]，整个预览在一次性后台 isolate 里跑（[srsRunWithStoreInBackground]），UI isolate
/// 只等结果。产品代码一律走这里（反馈 wo-JxHl6hI：在 UI isolate 上读全库、全部卡的血统与日志，安卓上
/// UI isolate 就是平台主线程，直接 ANR）。
Future<SrsDonationPreview> previewSrsDonationInBackground({
  required SrsDbStore store,
}) => srsRunWithStoreInBackground<SrsDonationPreview>(
  store,
  _previewInBackground,
  debugName: 'srs-donation-preview',
);

/// [previewSrsDonationInBackground] 的后台一半（顶层函数：不捕获任何东西）。
Future<SrsDonationPreview> _previewInBackground(SrsDbStore store) =>
    previewSrsDonation(store: store);

/// 预览：算一遍捐赠数据集、只回数量。整库读：产品代码走 [previewSrsDonationInBackground]。
Future<SrsDonationPreview> previewSrsDonation({
  required SrsDbStore store,
}) async => srsDonationCountsOf(await buildSrsRevlogDataset(store));

/// 同 [exportSrsDonationFile]，整个导出在一次性后台 isolate 里跑（[srsRunWithStoreInBackground]），UI isolate
/// 只等结果。产品代码一律走这里。
Future<SrsDonationCounts> exportSrsDonationFileInBackground({
  required SrsDbStore store,
  required File file,
}) => srsRunWithStoreInBackground<SrsDonationCounts>(
  store,
  _donationInBackground(file.path),
  debugName: 'srs-donation-export',
);

/// [exportSrsDonationFileInBackground] 的后台一半（顶层函数：闭包只捕获可发送的值）。
Future<SrsDonationCounts> Function(SrsDbStore) _donationInBackground(
  String path,
) =>
    (SrsDbStore store) => exportSrsDonationFile(store: store, file: File(path));

/// 导出捐赠文件（`.revlog`）到 [file]，回文件里的数量（上传头用它，与文件内容一致）。
///
/// 先写 `<file>.part` 成功后改名：失败不留半截文件、也不覆盖已有的同名文件。
Future<SrsDonationCounts> exportSrsDonationFile({
  required SrsDbStore store,
  required File file,
}) async {
  final AnkiDataset dataset = await buildSrsRevlogDataset(store);
  final Uint8List bytes = dataset.encode();
  final File part = File('${file.path}.part');
  try {
    await part.writeAsBytes(bytes, flush: true);
    await part.rename(file.path);
  } on Object {
    if (part.existsSync()) {
      try {
        await part.delete();
      } on FileSystemException {
        // 句柄晚释放：留给系统清理临时目录。
      }
    }
    rethrow;
  }
  return srsDonationCountsOf(dataset);
}
