/// 复习历史捐赠（给 anki-rwkv 训练调度模型）：预览、导出捐赠文件、捐赠身份。
///
/// 设计见 docs/specs/2026-11-26-srs-review-donation.md。捐赠文件是 Anki 的研究数据集 `.revlog`
/// （`anki.stats.Dataset` 的 protobuf 字节，同 Anki `Collection::export_dataset`；收集方 2026-12 起只收这种，
/// 不再收带卡面内容的 .apkg）：只有复习记录、卡片 / 牌组的数字 id 与日界，不含任何卡面内容、名字、标签或媒体。
/// 数据由 [buildSrsRevlogDataset] 按 .apkg 导出器的同一份 Fushi→Anki 映射算出，预览与导出共用它，
/// 所以预览的数字就是文件里的数字。
///
/// `.revlog` 保持纯标准 `Dataset`，不加私有字段；它放不下的数字另放一个**附加文件**
/// （`<donorId>.extras.json.gz`，[encodeSrsDonationExtras]）：逐条 revlog（按同一个 revlog id 对齐）的来源与翻面前
/// 用时，以及整份的 UTC 偏移、「次日开始」小时、app 版本与格式版本。只有数字与枚举，不含任何卡面内容。
///
/// 用户同意了「词与查词数据」时还导出第三份：**内容文件**（`<donorId>.content.age`，srs_donation_content.dart）——
/// 卡片的词与全部查词事件，明文只在内存里，由 Rust 内核加密成 age 文件（收件人是训练账户的 age 后量子混合公钥 `age1pq1…`，ML-KEM-768 + X25519）后才落盘；
/// 只 Fushi 自用，不进 anki-rwkv feed（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_content.dart';
import 'package:fushi_engine/srs/apkg/srs_revlog_dataset.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_store_background.dart';
import 'package:fushi_srs/fushi_srs.dart' show FfiFsrsEngine;

/// 捐赠文件的格式名：上传时放在 `x-donation-format` 头里，服务端按它存取（没有这个头的是旧版的 .apkg）。
const String srsDonationFormat = 'revlog';

/// 捐赠文件的扩展名。
const String srsDonationFileExtension = 'revlog';

/// 附加文件的文件名后缀（`<donorId>.extras.json.gz`）。
const String srsDonationExtrasFileSuffix = 'extras.json.gz';

/// 附加文件 JSON 的 `format`。
const String srsDonationExtrasFormat = 'fushi-srs-donation-extras';

/// 附加文件 JSON 的 `version`。
const int srsDonationExtrasVersion = 1;

/// 附加文件：gzip 压缩的紧凑列存 JSON（格式说明见 docs/srs-donation-data-format.md「Extras file」）。
///
/// 为什么是 gzip + 列存 JSON：收集方是 Python 生态，`json.load(gzip.open(f))` 一行读出，不需要任何 schema；
/// 列存把每列压成一个数组（不重复写键名），来源用 `originNames` 下标表示，gzip 再把重复的小整数压掉——几十万条
/// revlog 也只有几 MB（测试里 30 万条有上限断言）。protobuf 也能更小，但没有官方 schema 可用，收集方得另拿
/// 一份我们的 .proto 才能读，不值。
///
/// ```json
/// {"format":"fushi-srs-donation-extras","version":1,"appVersion":"3.4.0+1","exportedAt":<ms>,
///  "utcOffsetMin":540,"rolloverHour":4,"nextDayAt":<s>,"originNames":["fushi","anki"],
///  "revlogs":{"id":[...],"origin":[0,1,...],"questionMs":[1234,null,...]}}
/// ```
/// `revlogs` 三列同长、与 `.revlog` 的 `revlogs` 同序同 id；`questionMs` 没记的是 null。
Uint8List encodeSrsDonationExtras(
  SrsRevlogDatasetExport export, {
  required String appVersion,
  required int exportedAtMs,
}) {
  final List<String> originNames = <String>[];
  final Map<String, int> originIndex = <String, int>{};
  final List<int> ids = <int>[];
  final List<int> origins = <int>[];
  final List<int?> questionMs = <int?>[];
  for (final SrsRevlogExtra e in export.extras) {
    ids.add(e.id);
    origins.add(
      originIndex.putIfAbsent(e.origin, () {
        originNames.add(e.origin);
        return originNames.length - 1;
      }),
    );
    questionMs.add(e.questionMs);
  }
  final String json = jsonEncode(<String, Object?>{
    'format': srsDonationExtrasFormat,
    'version': srsDonationExtrasVersion,
    'appVersion': appVersion,
    'exportedAt': exportedAtMs,
    'utcOffsetMin': export.utcOffsetMin,
    'rolloverHour': export.rolloverHour,
    'nextDayAt': export.dataset.nextDayAt,
    'originNames': originNames,
    'revlogs': <String, Object?>{
      'id': ids,
      'origin': origins,
      'questionMs': questionMs,
    },
  });
  return Uint8List.fromList(GZipCodec(level: 9).encode(utf8.encode(json)));
}

/// 捐赠文件里的数量（上传时的 `x-donation-reviews` / `x-donation-cards`）。
class SrsDonationCounts {
  const SrsDonationCounts({
    required this.reviewCount,
    required this.cardCount,
    required this.firstReviewAt,
    this.exclusionsDigest = '',
  });

  /// 仅在本机用于核对密文是否仍符合排除名单。不进入捐赠文件或上传头。
  final String exclusionsDigest;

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
SrsDonationCounts srsDonationCountsOf(
  AnkiDataset d, {
  String exclusionsDigest = '',
}) {
  int? first;
  final Set<int> cards = <int>{};
  for (final AnkiRevlogEntry r in d.revlogs) {
    cards.add(r.cid);
    final int? f = first;
    if (f == null || r.id < f) first = r.id;
  }
  return SrsDonationCounts(
    exclusionsDigest: exclusionsDigest,
    reviewCount: d.revlogs.length,
    cardCount: cards.length,
    firstReviewAt: switch (first) {
      final int at => DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      null => null,
    },
  );
}

/// 未排除任何卡时兼容旧的待补传文件名。有排除时只保存排序后 ID 集的摘要。
String _exclusionsDigest(Iterable<String> ids) => ids.isEmpty
    ? ''
    : sha256.convert(utf8.encode(jsonEncode(ids.toList()..sort()))).toString();

/// 已加密的内容文件不能原地修改。名单改变后作废旧密文，下一次捐赠重新导出。
Future<String> srsDonationExclusionsDigest(
  SrsDbStore store,
  List<String> excludedDeckIds,
) async => _exclusionsDigest(
  (await srsDonationExclusions(store, excludedDeckIds)).notes.keys,
);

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
}) async => srsDonationCountsOf((await buildSrsRevlogDataset(store)).dataset);

/// 这次捐赠要不要带内容文件、带的话写到哪、加密给谁（[exportSrsDonationFile]）。只有可发送的值（路径与字符串），
/// 整个请求原样带进后台 isolate。
final class SrsDonationContentRequest {
  const SrsDonationContentRequest({
    required this.path,
    required this.recipient,
    this.excludedDeckIds = const <String>[],
  });

  /// 密文写到这里（`<donorId>.content.age`）。
  final String path;

  /// 后量子 age 收件人（`age1pq1…`，app 内常量）。
  final String recipient;

  /// 捐赠页排除的牌组（含子牌组）：这些牌组里的卡只留 id。
  final List<String> excludedDeckIds;
}

/// 同 [exportSrsDonationFile]，整个导出在一次性后台 isolate 里跑（[srsRunWithStoreInBackground]），UI isolate
/// 只等结果。产品代码一律走这里。
Future<SrsDonationCounts> exportSrsDonationFileInBackground({
  required SrsDbStore store,
  required File file,
  required File extrasFile,
  required String appVersion,
  SrsDonationContentRequest? content,
}) => srsRunWithStoreInBackground<SrsDonationCounts>(
  store,
  _donationInBackground(file.path, extrasFile.path, appVersion, content),
  debugName: 'srs-donation-export',
);

/// [exportSrsDonationFileInBackground] 的后台一半（顶层函数：闭包只捕获可发送的值）。
Future<SrsDonationCounts> Function(SrsDbStore) _donationInBackground(
  String path,
  String extrasPath,
  String appVersion,
  SrsDonationContentRequest? content,
) =>
    (SrsDbStore store) => exportSrsDonationFile(
      store: store,
      file: File(path),
      extrasFile: File(extrasPath),
      appVersion: appVersion,
      content: content,
    );

/// 导出捐赠文件（`.revlog`）到 [file]、附加文件（[encodeSrsDonationExtras]）到 [extrasFile]，[content] 非 null 时再导出
/// 内容文件（[buildSrsDonationContent] 的明文在内存里经 [FfiFsrsEngine.ageEncrypt] 加密，只写密文）。几份出自同一次
/// 读库，id 映射与逐条对齐都一致；回文件里的数量（上传头用它，与文件内容一致）。
///
/// 各自先写 `<file>.part` 成功后改名：失败不留半截文件、也不覆盖已有的同名文件。
Future<SrsDonationCounts> exportSrsDonationFile({
  required SrsDbStore store,
  required File file,
  required File extrasFile,
  required String appVersion,
  SrsDonationContentRequest? content,
}) async {
  final SrsRevlogDatasetExport export = await buildSrsRevlogDataset(store);
  final int exportedAtMs = DateTime.now().millisecondsSinceEpoch;
  await _writeAtomically(file, export.dataset.encode());
  await _writeAtomically(
    extrasFile,
    encodeSrsDonationExtras(
      export,
      appVersion: appVersion,
      exportedAtMs: exportedAtMs,
    ),
  );
  String exclusionsDigest = '';
  if (content != null) {
    final Uint8List plain = await buildSrsDonationContent(
      store: store,
      export: export,
      excludedDeckIds: content.excludedDeckIds,
      onExcludedCards: (Iterable<String> ids) =>
          exclusionsDigest = _exclusionsDigest(ids),
      appVersion: appVersion,
      exportedAtMs: exportedAtMs,
    );
    await _writeAtomically(
      File(content.path),
      FfiFsrsEngine.ageEncrypt(content.recipient, plain),
    );
  }
  return srsDonationCountsOf(
    export.dataset,
    exclusionsDigest: exclusionsDigest,
  );
}

Future<void> _writeAtomically(File file, Uint8List bytes) async {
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
}
