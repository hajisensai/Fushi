/// 复习历史捐赠的 HTTP 客户端：`rank.fushi.moe` 上的 `/v1/srs-donations/:donorId`
/// （设计 `docs/specs/2026-11-26-srs-review-donation.md`「服务端」）。
///
/// - `PUT`：body 是捐赠文件（`.revlog`，Anki 研究数据集的 protobuf 字节）原始字节（流式上传，带进度），
///   头 `x-donation-format: revlog`（标明新格式；没有这个头的是旧版客户端的 .apkg）/ `x-donation-reviews` /
///   `x-donation-cards` / `x-donation-app-version`；同一 donorId 覆盖旧文件（含旧格式的）；
/// - `PUT …/extras`：附加文件（`.extras.json.gz`，`.revlog` 放不下的数字），带它对齐的那份 `.revlog` 的
///   updatedAt（`x-donation-revlog-updated-at`），存为同一 donorId 的第二个对象；
/// - `PUT …/content`：内容文件（`.content.age`，卡片的词 + 查词事件的 age 密文；只 Fushi 自用、不进 anki-rwkv
///   feed），同样带它对齐的那份 `.revlog` 的 updatedAt；
/// - `GET`：查状态；
/// - `DELETE`：撤回（幂等；附加文件与内容文件一并删掉）。
///
/// 四个请求都带 `Authorization: Bearer <donorKey>`。失败抛 [SrsDonationHttpException]，
/// 不自动重试（界面给「重试」按钮）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/srs/apkg/srs_donation_export.dart'
    show srsDonationFormat;
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:http/http.dart' as http;

import 'package:fushi/src/leaderboard/leaderboard_endpoint.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';

/// 服务端对旧格式（2026-12 前上传的 .apkg）捐赠回的 `format`。
const String kSrsDonationLegacyFormat = 'apkg';

/// 附加文件 / 内容文件上传：对齐的 `.revlog` 已被重传 / 撤回（409 `revlog_changed` / `no_revlog`），这份文件作废。
const int kSrsDonationExtrasStaleStatus = 409;

/// 查询 / 撤回的超时。
const Duration kSrsDonationRequestTimeout = Duration(seconds: 30);

/// 上传的超时（整包上传 + 服务端写 R2；包上限 64 MiB）。
const Duration kSrsDonationUploadTimeout = Duration(minutes: 10);

/// 服务端状态（GET 与 PUT 成功响应同一形状：`{donated: false}` 或
/// `{donated: true, reviews, cards, updatedAt, format}`）。捐过时前三项都必须有，缺了按坏响应处理，
/// 不拿 0 / 现在时刻顶上（那样会显示「捐出 0 次」）。`format` 是 `'apkg'`（旧格式，带单词）或
/// `'revlog'`；没有这个字段（服务端还没升级）时不当旧格式，免得误报。有附加文件时还带
/// `extrasBytes` / `extrasUpdatedAt`（[hasExtras]），有内容文件时还带 `contentBytes` / `contentUpdatedAt`（[hasContent]）；
/// 捐过时都带内容撤回代号 `contentGen`（[contentGen]）。
class SrsDonationStatus {
  const SrsDonationStatus.none()
    : donation = null,
      revlogFormat = false,
      hasExtras = false,
      hasContent = false,
      contentGen = 0;
  const SrsDonationStatus.donated(
    SrsDonationRecord this.donation, {
    this.revlogFormat = false,
    this.hasExtras = false,
    this.hasContent = false,
    this.contentGen = 0,
  });

  /// null = 没捐过 / 已撤回。
  final SrsDonationRecord? donation;

  /// 服务端上这份捐赠是 `.revlog`（只有它能带附加文件）。
  final bool revlogFormat;

  /// 服务端上已有对齐这份 `.revlog` 的附加文件。
  final bool hasExtras;

  /// 服务端上已有对齐这份 `.revlog` 的内容文件（词与查词数据的密文）。
  final bool hasContent;

  /// 服务端的内容撤回代号：每次关掉「词与查词数据」（[SrsDonationClient.deleteContent]）+1。内容上传原样带回
  /// （[SrsDonationClient.uploadContent] 的 `contentGen`），期间被撤回的上传服务端不收（409 content_revoked）。
  /// 服务端还没有这一项（迁移 0036 之前）时为 0，与服务端列的默认值一致。
  final int contentGen;

  bool get donated => donation != null;

  /// 是 `.revlog` 捐赠、却还没有附加文件（上次附加文件没传上）：有本机待补传的就补传。
  bool get needsExtras => donated && revlogFormat && !hasExtras;

  /// 是 `.revlog` 捐赠、却还没有内容文件：本机有待补传的（用户同意过）就补传。
  bool get needsContent => donated && revlogFormat && !hasContent;

  /// 解析服务端 JSON；`donated == true` 却缺字段时抛 [FormatException]。
  factory SrsDonationStatus.fromJson(Map<String, Object?> json) {
    if (json['donated'] != true) return const SrsDonationStatus.none();
    final int? reviews = _int(json['reviews']);
    final int? cards = _int(json['cards']);
    final DateTime? updatedAt = _time(json['updatedAt']);
    if (reviews == null || cards == null || updatedAt == null) {
      throw const FormatException('incomplete donation status');
    }
    return SrsDonationStatus.donated(
      (
        reviews: reviews,
        cards: cards,
        updatedAt: updatedAt,
        legacyFormat: json['format'] == kSrsDonationLegacyFormat,
      ),
      revlogFormat: json['format'] == srsDonationFormat,
      hasExtras: json['extrasUpdatedAt'] != null,
      hasContent: json['contentUpdatedAt'] != null,
      contentGen: _int(json['contentGen']) ?? 0,
    );
  }

  static int? _int(Object? v) => v is num ? v.toInt() : null;

  static DateTime? _time(Object? v) {
    if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
    if (v is String) return DateTime.tryParse(v);
    return null;
  }
}

/// 请求失败：[statusCode] 为 null 表示网络层失败（连不上 / 超时 / 响应不是 JSON）。
class SrsDonationHttpException implements Exception {
  const SrsDonationHttpException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode == null
      ? 'SrsDonationHttpException: $message'
      : 'SrsDonationHttpException($statusCode): $message';
}

/// 上传进度：已发送字节、总字节。
typedef SrsDonationProgress = void Function(int sent, int total);

/// 捐赠接口客户端。[clientFactory] 每次请求建一个 [http.Client]、用完关掉（生产是
/// [createAppHttpIoClient]，走全应用代理装配；测试注入 `MockClient`）。
class SrsDonationClient {
  SrsDonationClient({http.Client Function()? clientFactory, Uri? baseUrl})
    : _clientFactory = clientFactory ?? createAppHttpIoClient,
      _baseUrl = baseUrl ?? Uri.parse(kLeaderboardDefaultBaseUrl);

  final http.Client Function() _clientFactory;
  final Uri _baseUrl;

  Uri _uri(String donorId) =>
      _baseUrl.resolve('/v1/srs-donations/${Uri.encodeComponent(donorId)}');

  static Map<String, String> _auth(String donorKey) => <String, String>{
    'Authorization': 'Bearer $donorKey',
    'Accept': 'application/json',
  };

  /// 查状态；无记录时 `donated == false`。
  Future<SrsDonationStatus> status({
    required String donorId,
    required String donorKey,
  }) => _run((http.Client client) async {
    final http.Response res = await client
        .get(_uri(donorId), headers: _auth(donorKey))
        .timeout(kSrsDonationRequestTimeout);
    return _parse(res.statusCode, res.bodyBytes);
  });

  /// 上传捐赠文件（`.revlog`；同一 donorId 覆盖旧文件，旧格式的 .apkg 也一并替换掉）。
  Future<SrsDonationStatus> upload({
    required String donorId,
    required String donorKey,
    required File file,
    required int reviews,
    required int cards,
    required String appVersion,
    SrsDonationProgress? onProgress,
  }) => _run((http.Client client) async {
    final int total = await file.length();
    final http.StreamedRequest req = http.StreamedRequest('PUT', _uri(donorId))
      ..contentLength = total
      ..headers.addAll(<String, String>{
        ..._auth(donorKey),
        'Content-Type': 'application/octet-stream',
        'x-donation-format': srsDonationFormat,
        'x-donation-reviews': '$reviews',
        'x-donation-cards': '$cards',
        'x-donation-app-version': appVersion,
      });
    onProgress?.call(0, total);
    // 先发请求再灌 body：StreamedRequest 的 body 由 send 消费。
    final Future<http.StreamedResponse> sent = client.send(req);
    unawaited(() async {
      int done = 0;
      try {
        await for (final List<int> chunk in file.openRead()) {
          req.sink.add(chunk);
          done += chunk.length;
          onProgress?.call(done, total);
        }
      } catch (e, stack) {
        req.sink.addError(e, stack);
      } finally {
        await req.sink.close();
      }
    }());
    final http.StreamedResponse res = await sent.timeout(
      kSrsDonationUploadTimeout,
    );
    final List<int> body = await res.stream.toBytes().timeout(
      kSrsDonationRequestTimeout,
    );
    return _parse(res.statusCode, body);
  });

  /// 上传附加文件（gzip JSON，[encodeSrsDonationExtras]），对齐服务端上 updatedAt 为 [revlogUpdatedAt] 的那份
  /// `.revlog`；那份已被重传 / 撤回时服务端回 409（[kSrsDonationExtrasStaleStatus]）。
  Future<SrsDonationStatus> uploadExtras({
    required String donorId,
    required String donorKey,
    required File file,
    required DateTime revlogUpdatedAt,
  }) => _run((http.Client client) async {
    final http.Response res = await client
        .put(
          _baseUrl.resolve(
            '/v1/srs-donations/${Uri.encodeComponent(donorId)}/extras',
          ),
          headers: <String, String>{
            ..._auth(donorKey),
            'Content-Type': 'application/gzip',
            'x-donation-revlog-updated-at':
                '${revlogUpdatedAt.millisecondsSinceEpoch}',
          },
          body: await file.readAsBytes(),
        )
        .timeout(kSrsDonationUploadTimeout);
    return _parse(res.statusCode, res.bodyBytes);
  });

  /// 上传内容文件（age 密文，`.content.age`），对齐服务端上 updatedAt 为 [revlogUpdatedAt] 的那份 `.revlog`，并带上这次上传
  /// 依据的内容撤回代号 [contentGen]（取自同一份状态的 [SrsDonationStatus.contentGen]）；那份 `.revlog` 已被重传 / 撤回，
  /// 或期间用户关掉了「词与查词数据」时服务端回 409（[kSrsDonationExtrasStaleStatus]）。
  Future<SrsDonationStatus> uploadContent({
    required String donorId,
    required String donorKey,
    required File file,
    required DateTime revlogUpdatedAt,
    required int contentGen,
  }) => _run((http.Client client) async {
    final http.Response res = await client
        .put(
          _baseUrl.resolve(
            '/v1/srs-donations/${Uri.encodeComponent(donorId)}/content',
          ),
          headers: <String, String>{
            ..._auth(donorKey),
            'Content-Type': 'application/octet-stream',
            'x-donation-revlog-updated-at':
                '${revlogUpdatedAt.millisecondsSinceEpoch}',
            'x-donation-content-gen': '$contentGen',
          },
          body: await file.readAsBytes(),
        )
        .timeout(kSrsDonationUploadTimeout);
    return _parse(res.statusCode, res.bodyBytes);
  });

  /// 只删服务端上的内容文件（词与查词数据，`DELETE …/content`）：用户关掉这一项时立即调。`.revlog` 与附加文件不动；
  /// 幂等（没有内容文件 / 没捐过也成功）。回删除后的状态（[SrsDonationStatus.hasContent] 为 false）。
  Future<SrsDonationStatus> deleteContent({
    required String donorId,
    required String donorKey,
  }) => _run((http.Client client) async {
    final http.Response res = await client
        .delete(
          _baseUrl.resolve(
            '/v1/srs-donations/${Uri.encodeComponent(donorId)}/content',
          ),
          headers: _auth(donorKey),
        )
        .timeout(kSrsDonationRequestTimeout);
    return _parse(res.statusCode, res.bodyBytes);
  });

  /// 撤回：服务端删文件（含附加文件与内容文件）、记撤回清单；无记录也成功。
  Future<void> withdraw({required String donorId, required String donorKey}) =>
      _run((http.Client client) async {
        final http.Response res = await client
            .delete(_uri(donorId), headers: _auth(donorKey))
            .timeout(kSrsDonationRequestTimeout);
        _parse(res.statusCode, res.bodyBytes);
      });

  Future<T> _run<T>(Future<T> Function(http.Client client) body) async {
    final http.Client client = _clientFactory();
    try {
      return await body(client);
    } on SrsDonationHttpException {
      rethrow;
    } on TimeoutException catch (e) {
      throw SrsDonationHttpException('timeout: ${e.message ?? ''}');
    } on Object catch (e) {
      throw SrsDonationHttpException('$e');
    } finally {
      client.close();
    }
  }

  static SrsDonationStatus _parse(int statusCode, List<int> body) {
    final String text = utf8.decode(body, allowMalformed: true);
    if (statusCode < 200 || statusCode >= 300) {
      throw SrsDonationHttpException(
        text.length > 200 ? text.substring(0, 200) : text,
        statusCode: statusCode,
      );
    }
    try {
      final Object? json = jsonDecode(text);
      if (json is Map<String, Object?>) return SrsDonationStatus.fromJson(json);
    } on FormatException {
      // 落到下面统一报错。
    }
    throw SrsDonationHttpException('unexpected response: $statusCode');
  }
}
