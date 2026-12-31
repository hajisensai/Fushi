import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/word_audio_cache.dart'
    show cacheWordAudioBytes;
import 'package:fushi_engine/dictionary/word_audio_resolver.dart';
import 'package:fushi_engine/utils/net/app_http.dart';

export 'package:fushi_engine/dictionary/word_audio_resolver.dart';

/// 弱网下的连接超时上限：从 5s 放宽到 8s，减少慢握手被误判为失败（TODO-1057）。
const Duration kRemoteAudioConnectTimeout = Duration(seconds: 8);

/// 远端音源列表响应读取超时上限（保持既有 10s，仅常量化便于统一维护）。
const Duration kRemoteAudioReceiveTimeout = Duration(seconds: 10);

/// 只给 URL 的远端列表 fetcher（条目名留空）。
typedef AudioSourceListFetcher = Future<List<String>> Function(String url);

/// 把远端源直接回的音频字节落盘，返回本地文件路径（默认 [cacheWordAudioBytes]）。
typedef RemoteAudioBytesCache =
    Future<String> Function(Uint8List bytes, String fileExt);

/// app 的单词发音解析：[WordAudioSourceResolver] 加上 app 自己的远端取法（应用 HTTP
/// 客户端、直返的音频落盘缓存、本地化的错误日志）。
class WordAudioResolver extends WordAudioSourceResolver {
  WordAudioResolver({
    required super.queryLocalAudio,
    required super.extractLocalAudio,
    super.queryLocalAudioByDbIndex,
    super.queryLocalAudioListByDbIndex,
    super.queryRemoteAudio,
    AudioSourceListFetcher? fetchAudioSourceList,
    AudioSourceEntryListFetcher? fetchAudioSourceEntries,
  }) : super(
         // 只注入了 URL 列表 fetcher（既有测试 / 调用方）时，变体列表沿用它、
         // 条目名留空——两条路径永远打同一个端点，不会出现「播放走 A、菜单走 B」。
         fetchAudioSourceEntries:
             fetchAudioSourceEntries ??
             (fetchAudioSourceList == null
                 ? WordAudioResolver.defaultFetchAudioSourceEntries
                 : (String url) async => <AudioSourceListEntry>[
                     for (final String u in await fetchAudioSourceList(url))
                       (name: '', url: u),
                   ]),
       );

  // BUG-1498：远端发音源默认是公网 Cloudflare Worker，用户也可自填任意源；原先是裸
  // `Dio(...)` 不走任何代理。经统一装配点后，用户填的 `localhost:5050`（local-audio-
  // yomichan）/ `localhost:8765`（AnkiConnect local-audio）仍走直连——`isDirectProxyTarget`
  // 闸门在解析层就把本机目标挡在代理之外。
  static final Dio _dio = createAppDio(
    options: BaseOptions(
      connectTimeout: kRemoteAudioConnectTimeout,
      receiveTimeout: kRemoteAudioReceiveTimeout,
    ),
  );

  /// 测试钩子：读/换 [defaultFetchAudioSourceList] 底层 [_dio] 的 HTTP 适配器，
  /// 以便用例注入可控 HTTP 响应（如 404）验证 badResponse 归一为空结果（TODO-1265）。
  /// 生产代码从不调用；用例须在 tearDown 里还原原适配器，避免串味。
  @visibleForTesting
  static HttpClientAdapter get debugHttpClientAdapter => _dio.httpClientAdapter;

  @visibleForTesting
  static set debugHttpClientAdapter(HttpClientAdapter adapter) {
    _dio.httpClientAdapter = adapter;
  }

  static Future<List<String>> defaultFetchAudioSourceList(String url) async =>
      <String>[
        for (final AudioSourceListEntry e
            in await defaultFetchAudioSourceEntries(url))
          e.url,
      ];

  /// 把远端音源的连接级失败翻成给用户看的一句话。
  ///
  /// 反馈 uY5I6JRU39：旧实现把**任何** [SocketException] 都报成「无法解析 host」，
  /// 而安卓上配了 `localhost` 音源（本机没有服务在听）时真实错误是 `Connection
  /// refused`——域名解析根本成功了，提示把人引去查网络 / DNS。这里按套接字错误的
  /// 实际种类分开：解析失败 → [Translations.audio_source_dns_error]；连接被拒 →
  /// [Translations.audio_source_connection_refused]；其它套接字错误照实给出系统消息。
  @visibleForTesting
  static String describeAudioSourceFetchError(Object e, String host) {
    if (e is! DioError) return t.audio_source_error(detail: '$e');
    final Object? inner = e.error;
    if (inner is SocketException) {
      if (isSocketHostLookupFailure(inner)) {
        return t.audio_source_dns_error(host: host);
      }
      if (isSocketConnectionRefused(inner)) {
        return t.audio_source_connection_refused(host: host);
      }
      return t.audio_source_request_error(
        detail: inner.osError?.message ?? inner.message,
      );
    }
    if (e.type == DioErrorType.connectionTimeout) {
      return t.audio_source_timeout(host: host);
    }
    return t.audio_source_request_error(detail: e.message ?? e.type.name);
  }

  /// dart:io 的 DNS 失败统一抛 `SocketException('Failed host lookup: ...')`。
  @visibleForTesting
  static bool isSocketHostLookupFailure(SocketException e) =>
      e.message.contains('Failed host lookup');

  /// 连接被拒：Linux / Android `ECONNREFUSED`=111，macOS / iOS 61，Windows
  /// `WSAECONNREFUSED`=10061。
  @visibleForTesting
  static bool isSocketConnectionRefused(SocketException e) {
    final int? code = e.osError?.errorCode;
    return code == 111 || code == 61 || code == 10061;
  }

  /// [defaultFetchAudioSourceList] 的带名版本：保留 `audioSources[].name`，供
  /// 「选择音频源」菜单区分同一源的多个变体。错误语义与它完全一致（它就是本
  /// 函数的投影）。
  ///
  /// 远端源有两种响应形态（对齐 Yomitan 的「Custom URL」与「Custom URL (JSON)」）：
  /// - 响应本身就是音频（`Content-Type: audio/*` 或音频魔数，如 uapis.cn 词典发音、
  ///   GPT-SoVITS `/tts`）：字节经 [cacheAudioBytes] 落盘，返回一条指向本地文件的
  ///   条目——复用这一次请求的字节，播放端不再请求第二遍；
  /// - 响应是 `audioSourceList` JSON：按列表展开。
  ///
  /// 两种都不是（可达、2xx，但格式认不出）记一条「格式不认识」的错误日志并当空
  /// 结果返回——**不** rethrow，因为服务器是通的，计入 host 冷却会把格式问题误判
  /// 成死源（BUG：直返音频的源被当 JSON 解析失败后冷却，永远没声音）。
  static Future<List<AudioSourceListEntry>> defaultFetchAudioSourceEntries(
    String url, {
    RemoteAudioBytesCache cacheAudioBytes = cacheWordAudioBytes,
  }) async {
    final Response<List<int>> response;
    try {
      response = await _dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
    } catch (e, stack) {
      // TODO-1265 根因修：`badResponse`＝服务器**可达**并回了一个非 2xx（最典型是 404
      // ——「这个源没有这个词的发音」），与 200 空 audioSources 语义完全相同，只是端点
      // 用 HTTP 状态而非空列表表达「没有」。**绝不能把它当死源失败**：BUG-488 的冷却
      // 是为「连不上的死源」（连接拒绝/超时/DNS）设计的；把可达源因某个词缺音频而
      // host 级冷却 45s，会让**这个源有音频的其它词也一起没声音**（回归：查一个源没有
      // 的词后，整段时间里该源全哑）。故 badResponse 直接当空结果返回：不记错误日志、
      // 不 rethrow → resolveConfigured 不冷却、继续下一源、该源对下个词仍可用。
      if (e is DioError && e.type == DioErrorType.badResponse) {
        return const <AudioSourceListEntry>[];
      }
      final host = Uri.tryParse(url)?.host ?? url;
      final String detail = describeAudioSourceFetchError(e, host);
      ErrorLogService.instance.log(detail, e, stack);
      // rethrow 让上层 resolveConfigured 把这次失败计入 host 冷却（TODO-1057）；
      // 日志已在此记过一次，冷却窗内 resolveConfigured 会短路不再重入此处，故不刷屏。
      // 仅剩连接级失败（不可达/超时/DNS）走到这里——正是 BUG-488 要冷却的死源。
      rethrow;
    }

    final WordAudioResponse interpreted = WordAudioResponse.interpret(
      Uint8List.fromList(response.data ?? const <int>[]),
      contentType: response.headers.value(Headers.contentTypeHeader),
    );
    switch (interpreted) {
      case WordAudioResponseAudio(:final Uint8List bytes, :final extension):
        return <AudioSourceListEntry>[
          (name: '', url: await cacheAudioBytes(bytes, extension)),
        ];
      case WordAudioResponseList(:final List<AudioSourceListEntry> entries):
        return entries;
      case WordAudioResponseUnrecognized(
        :final UnrecognizedRemoteAudioResponse error,
      ):
        final String host = Uri.tryParse(url)?.host ?? '';
        ErrorLogService.instance.log(
          t.audio_source_unrecognized_response(host: host.isEmpty ? url : host),
          error,
          StackTrace.current,
        );
        return const <AudioSourceListEntry>[];
    }
  }
}
