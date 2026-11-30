// 测试夹具：远程复习线格式的唯一测试入口（engine / app / 无头服务端的测试共用）。
//
// - 本代请求体一律经产品的 srsRemoteCallBody 构造（与客户端同一份）：代号跟着 kSrsRemoteWireGeneration 走，换代时
//   测试不用改、也不会有一处手写的请求体还停在旧代上（PR #4671 换到第 5 代时三条用例就是这样拿到 426 的）。
// - 旧线格式（V1 客户端、别的代号的客户端、握手不带操作集合的旧主机）只能经 [SrsLegacyRemoteWire] 构造，名字写明是
//   哪一种旧端。守卫 fushi/test/srs/srs_collection_scope_guard_test.dart 拦本文件以外手写的请求体 / 旧格式。
import 'dart:convert';

import 'package:fushi_engine/srs/srs_remote_generation.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/srs/srs_remote_store_routes.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 经主机路由走一次的结果：`(HTTP 状态, 回包)`。
typedef SrsRemoteRouteResult = (int, Map<String, Object?>);

Future<shelf.Response> _post(
  SrsRemoteStoreService service,
  String path,
  Map<String, Object?> body,
) => handleSrsRemoteStoreRequest(
  service,
  shelf.Request('POST', Uri.parse('http://host$path'), body: jsonEncode(body)),
  'POST',
  path,
);

Future<shelf.Response> _get(SrsRemoteStoreService service, String path) =>
    handleSrsRemoteStoreRequest(
      service,
      shelf.Request('GET', Uri.parse('http://host$path')),
      'GET',
      path,
    );

Future<SrsRemoteRouteResult> _json(shelf.Response res) async {
  final Object? body = jsonDecode(await res.readAsString());
  return (
    res.statusCode,
    body is Map ? body.cast<String, Object?>() : <String, Object?>{},
  );
}

/// 本代 V2 调用经主机路由走一遍 JSON（与真实网络同一份编码）。[fields] 是请求体里代号之外的字段（`op` / `args` /
/// `profile` / `request` / `col` / `tz`；形状不对的也照发，测主机的校验）。
Future<SrsRemoteRouteResult> srsRemoteRoute(
  SrsRemoteStoreService service,
  Map<String, Object?> fields,
) async =>
    _json(await _post(service, kSrsRemoteCallPath, srsRemoteCallBody(fields)));

/// 本代 V2 调用（[srsRemoteRoute] 的常用形）。
Future<SrsRemoteRouteResult> srsRemoteCall(
  SrsRemoteStoreService service,
  String op, {
  Map<String, Object?> args = const <String, Object?>{},
  String? profile,
  String? request,
  String? collection,
}) => srsRemoteRoute(service, <String, Object?>{
  'op': op,
  'args': args,
  'profile': ?profile,
  'request': ?request,
  'col': ?collection,
});

/// 本代的媒体请求（`GET <V2 前缀>media/<名字>`）。
Future<shelf.Response> srsRemoteMedia(
  SrsRemoteStoreService service,
  String name,
) => _get(service, '${kSrsRemoteStoreV2PathPrefix}media/$name');

/// 旧线格式的唯一构造处：测「新代主机拒旧客户端」「新客户端拒旧主机」用。每个入口的名字写明模拟的是哪一种旧端，
/// 测试里看不到裸的旧代号 / 旧前缀 / 去掉操作集合的握手。
abstract final class SrsLegacyRemoteWire {
  /// V1 客户端（协议 3 及以前）的调用端点。
  static const String v1CallPath = '${kSrsRemoteStorePathPrefix}call';

  /// V1 客户端的媒体端点。
  static String v1MediaPath(String name) =>
      '${kSrsRemoteStorePathPrefix}media/$name';

  /// 说别的线格式代号的 V2 客户端（第 4 代 = `4`；[generation] 为 null 时发 JSON null，测类型不对 / 缺值）的请求体。
  /// [omitGeneration] = 连代号键都不带。
  static Map<String, Object?> oldClientBody(
    Map<String, Object?> fields, {
    Object? generation,
    bool omitGeneration = false,
  }) {
    // 只拦与本代字面相同的整数：`5.0` 在 Dart 里 == 5，但线上是另一个值（主机按类型拒），属于要测的旧端。
    if (!omitGeneration &&
        generation is int &&
        generation == kSrsRemoteWireGeneration) {
      throw ArgumentError.value(
        generation,
        'generation',
        '本代请求经 srsRemoteCallBody',
      );
    }
    return <String, Object?>{
      ...fields,
      if (!omitGeneration) kSrsRemoteGenerationKey: generation,
    };
  }

  /// 说别的线格式代号的 V2 客户端经主机路由调一次（见 [oldClientBody]）。
  static Future<SrsRemoteRouteResult> oldClientCall(
    SrsRemoteStoreService service,
    Map<String, Object?> fields, {
    Object? generation,
    bool omitGeneration = false,
  }) async => _json(
    await _post(
      service,
      kSrsRemoteCallPath,
      oldClientBody(
        fields,
        generation: generation,
        omitGeneration: omitGeneration,
      ),
    ),
  );

  /// V1 客户端经主机路由调一次（V1 请求体没有代号）。
  static Future<SrsRemoteRouteResult> v1ClientCall(
    SrsRemoteStoreService service,
    Map<String, Object?> fields,
  ) async => _json(await _post(service, v1CallPath, fields));

  /// V1 客户端拉一个媒体文件。
  static Future<shelf.Response> v1ClientMedia(
    SrsRemoteStoreService service,
    String name, {
    String method = 'GET',
  }) => method == 'GET'
      ? _get(service, v1MediaPath(name))
      : _post(service, v1MediaPath(name), const <String, Object?>{});

  /// 线格式第 5 代以前的主机的握手回包：本代主机的回包去掉操作集合（[kSrsRemoteOpsKey]）。
  static Map<String, Object?> oldHostHello(Map<String, Object?> hello) =>
      <String, Object?>{...hello}..remove(kSrsRemoteOpsKey);
}
