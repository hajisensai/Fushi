import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiOpenWordOutcome;

import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show LemmaToken, lemmaTokensToJson, parseLemmaTokensRequest;
import 'package:fushi_engine/dictionary/dictionary_media_types.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/remote_existing_card.dart';
import 'package:fushi_engine/sync/remote_mine_preview.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart';
import 'package:fushi_engine/utils/net/bounded_read.dart';
import 'package:shelf/shelf.dart' as shelf;

/// [RemoteLookupRoutes.dictionaryMedia] 的 CSP。词典是用户装进来的第三方内容，里面的
/// SVG / HTML 按原 MIME 从本服务的源下发，直接当网页打开就成了同源文档。`sandbox` 不给
/// 任何放行（不执行脚本、不提交表单、源变成不透明源），`default-src 'none'` 让它发不出请求；
/// 内联样式与内嵌（`data:`）图片 / 字体放行，词典自己画的图照样显示。弹窗用 `<img>` 取图，
/// 本来就不执行其中的脚本，加这条不改变它的样子。
const String kDictionaryMediaContentSecurityPolicy =
    "sandbox; default-src 'none'; style-src 'unsafe-inline'; "
    'img-src data:; font-src data:';

/// 单词音频短命 token：`/api/lookup/audio` 存字节、返回免鉴权的
/// `/api/lookup/audio/file?id=` URL；命中即续期，TTL 内无访问后 prune。
///
/// `createdAt` 不是 final——每次被 [RemoteAudioTokenStore.take] 命中都刷新，重置
/// 过期窗口，使「正在被访问」的音频 token 不会在使用途中过期（TODO-766）。
class RemoteAudioToken {
  RemoteAudioToken({
    required this.bytes,
    required this.contentType,
    required this.createdAt,
    this.issuer,
  });

  final Uint8List bytes;
  final String contentType;

  /// 签发请求所用凭据的指纹（BUG-4393）；null = 签发方不记。
  final String? issuer;
  DateTime createdAt;
}

/// 音频 token 的签发 / 取用 / 过期 / 上限，[FushiSyncServer] 与 [FushiApiServer]
/// 共用一份（原本两边各一份「同款模型」，且只有前者修了 BUG-908(a) 的上限）。
///
/// * TTL prune：[ttl] 内无访问的 token 被清掉；签发与取用前都先 prune。
/// * 上限（BUG-908(a)）：prune 后仍达到 [maxTokens] 时按 createdAt 淘汰最旧者，
///   使插入新 token 后总数 <= [maxTokens]。只 POST 不 GET 的调用者再也撑不爆内存。
/// * [now] 可注入，测试用固定时钟验证 TTL 与逐出。
class RemoteAudioTokenStore {
  RemoteAudioTokenStore({
    DateTime Function()? now,
    this.maxTokens = 128,
    this.ttl = const Duration(minutes: 5),
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final int maxTokens;
  final Duration ttl;
  final Map<String, RemoteAudioToken> _tokens = <String, RemoteAudioToken>{};

  /// 当前驻留的 token 数（验证 cap 逐出行为的测试钩子）。
  int get count => _tokens.length;

  /// 签发一个不可猜的 id 并存入字节；先 prune 再收束上限。
  String mint(Uint8List bytes, String contentType, {String? issuer}) {
    prune();
    _enforceCap();
    final String id = _generateId();
    _tokens[id] = RemoteAudioToken(
      bytes: bytes,
      contentType: contentType,
      createdAt: _now(),
      issuer: issuer,
    );
    return id;
  }

  /// 作废 [id]（签发凭据已被吊销，BUG-4393）。
  void revoke(String id) => _tokens.remove(id);

  /// 取 [id] 对应的 token；命中即续期。未命中 / [id] 为空返回 null。
  RemoteAudioToken? take(String? id) {
    prune();
    final RemoteAudioToken? token = id == null ? null : _tokens[id];
    if (token != null) token.createdAt = _now();
    return token;
  }

  /// 清掉 [ttl] 之前最后一次被访问的 token。
  void prune() {
    final DateTime cutoff = _now().subtract(ttl);
    _tokens.removeWhere(
      (String _, RemoteAudioToken token) => token.createdAt.isBefore(cutoff),
    );
  }

  void _enforceCap() {
    while (_tokens.length >= maxTokens) {
      String? oldestKey;
      DateTime? oldestAt;
      for (final MapEntry<String, RemoteAudioToken> e in _tokens.entries) {
        if (oldestAt == null || e.value.createdAt.isBefore(oldestAt)) {
          oldestAt = e.value.createdAt;
          oldestKey = e.key;
        }
      }
      if (oldestKey == null) break;
      _tokens.remove(oldestKey);
    }
  }

  static String _generateId() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(18, (_) => random.nextInt(256));
    return base64UrlEncode(bytes);
  }
}

/// 互联 host / 扩展 API 已鉴权 JSON 请求体的默认上限。已知最大的合法体是
/// `PUT /api/library/aggregate` 的整库快照，64 MiB 留足余量。
const int kInterconnectJsonBodyMaxBytes = 64 * 1024 * 1024;

/// 免鉴权配对端点（`/api/pair`、`/api/pair/v2`、`/api/pair/v2/confirm`）的请求体
/// 上限。合法体只有 name / nonce / deviceId / pubkey / ticket，远小于 1 KiB。
const int kPairingBodyMaxBytes = 16 * 1024;

/// 有界读取请求体并按请求声明的字符集（缺省 UTF-8）解码。声明的 Content-Length
/// 或实际累计字节超过 [maxBytes] 抛 [BodyTooLargeException]，由
/// [bodyLimitMiddleware] 统一回 413——绝不先整读进内存再比长度。
Future<String> readBoundedBodyString(
  shelf.Request request, {
  int maxBytes = kInterconnectJsonBodyMaxBytes,
}) async {
  final Uint8List bytes = await readBoundedRequestBody(
    request.read(),
    declaredLength: request.contentLength,
    maxBytes: maxBytes,
  );
  return (request.encoding ?? utf8).decode(bytes);
}

/// 读请求体为 JSON object；非法 JSON / 空体 / 非 object 一律 null，由调用方回 400。
/// 超过 [maxBytes] 抛 [BodyTooLargeException]（不吞，交给 [bodyLimitMiddleware]）。
Future<Map<String, dynamic>?> readJsonObjectBody(
  shelf.Request request, {
  int maxBytes = kInterconnectJsonBodyMaxBytes,
}) async {
  try {
    final String raw = await readBoundedBodyString(request, maxBytes: maxBytes);
    if (raw.isEmpty) return null;
    final dynamic decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } on BodyTooLargeException {
    rethrow;
  } catch (_) {
    // 客户端请求体非法 JSON：当作无 body 处理。
  }
  return null;
}

/// 把处理链里任何一处有界读取抛出的 [BodyTooLargeException] 统一翻成
/// 413 `{"reason":"body_too_large"}`。互联 host 与扩展 API 的 pipeline 都挂它，
/// 路由只管抛、不各自拼 413。
shelf.Middleware bodyLimitMiddleware() {
  return (shelf.Handler inner) {
    return (shelf.Request request) async {
      try {
        return await inner(request);
      } on BodyTooLargeException {
        return shelf.Response(
          413,
          body: jsonEncode(<String, String>{'reason': 'body_too_large'}),
          headers: const <String, String>{'Content-Type': 'application/json'},
        );
      }
    };
  };
}

/// 200 + `application/json; charset=utf-8`。
///
/// TODO-752a：必须带 charset=utf-8。否则远程查词 client 用 package:http 的 `.body`
/// 读取时按 latin1 默认解码，CJK 词典义项/书名直接乱码。[extraHeaders] 铺在前面，
/// Content-Type 不可被覆盖。
shelf.Response jsonRawResponse(
  String body, {
  Map<String, String> extraHeaders = const <String, String>{},
}) => shelf.Response.ok(
  body,
  headers: <String, String>{
    ...extraHeaders,
    'Content-Type': 'application/json; charset=utf-8',
  },
);

shelf.Response jsonResponse(Object body) => jsonRawResponse(jsonEncode(body));

/// 两台 HTTP 服务器（互联 host [FushiSyncServer]、浏览器扩展 [FushiApiServer]）
/// 共同服务的查词/制卡端点的 handler 正文。payload 契约本就共享在
/// `fushi_remote_api_handlers.dart`（BUG-530 单一真相源）；这里再把「读体 → 400 门 →
/// 调 builder → JSON 信封」这层壳也收成一份。
///
/// **「查词 / 制卡接没接」不在这里判**：各条正文只收已经取好的（非空）service。互联 host 由端点表按
/// 功能声明判（没装回 404 `not_available`），扩展服务器没有端点表、在它自己的分发里判一遍（回它协议里
/// 既有的 404 文本）。例外只有 [handleDuplicate] / [handleOpenInAnki]：协议规定制卡没接时照常回 200 的
/// 降级结果（弹窗不阻断），那不是「没装」的拒绝。
///
/// **不在这里的东西**（两边有真实差异，各留各的）：路由分发与 405 门、鉴权、
/// `/api/lookup/dictionary`（扩展侧多下发主题/音频源/自动朗读/扩展版本/弹窗 CSS）、
/// `/api/extension/status`（扩展侧上报扩展版本）、互联独有的 `/api/anki/media/dedup/*`。
class RemoteLookupRoutes {
  static RemoteMiningButton? _resolveButton(
    Map<String, dynamic> body,
    RemoteMiningButton? Function(String)? resolveButton,
  ) {
    final Object? id = body['miningButtonId'];
    return id is String ? resolveButton?.call(id) : null;
  }

  RemoteLookupRoutes({
    required this.audioTokens,
    this.lookup,
    FushiRemoteMiningService? mining,
    this.issuerValid,
  }) : _mining = mining;

  final RemoteAudioTokenStore audioTokens;

  /// 取音频字节时核对签发凭据仍有效；不再有效即作废该 id、回 403。null = 不核对。
  final Future<bool> Function(String? issuer)? issuerValid;
  final FushiRemoteLookupService? lookup;
  final FushiRemoteMiningService? _mining;

  /// 此刻可用的制卡 service（见 [activeRemoteMiningService]）；不可用时各制卡路由当没接线。
  FushiRemoteMiningService? get mining => activeRemoteMiningService(_mining);

  /// 单词音频①：查到字节就签发 token，返回免鉴权的取字节 URL；未命中返回
  /// `{url:null}`（弹窗降级为 ✕）。[issuer]：签发这个音频 id 的凭据指纹（BUG-4393；互联 host 传门产出的
  /// 凭证指纹，[FushiApiServer] 的 key 模型独立、不记）。
  Future<shelf.Response> audioLookup(
    shelf.Request request,
    FushiRemoteLookupService service, {
    String? issuer,
  }) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');

    final WordAudioRequest wordAudio = WordAudioRequest.fromJson(body);
    if (wordAudio.isEmpty) return _audioMissResponse();

    final RemoteAudioLookup? found = await service.lookupAudio(wordAudio);
    if (found == null) return _audioMissResponse();

    final String id = audioTokens.mint(
      found.bytes,
      found.contentType,
      issuer: issuer,
    );
    final Uri url = remoteAudioFileUrl(
      request.requestedUri,
      id,
      choice: wordAudio.choice,
    );
    return jsonResponse(<String, dynamic>{
      'type': 'audioResult',
      'url': url.toString(),
      'contentType': found.contentType,
    });
  }

  /// TODO-1215：`GET|HEAD /api/media/dictionary?dictionary=<名>&path=<相对路径>[&ink=<rrggbb>]`：
  /// 词典媒体（外字 / 音调 SVG 等）的字节。真浏览器没有 `image://` 处理器，扩展弹窗把 `<img src>`
  /// 改写到这里。[provider] 按「词典名 + 相对路径」在引擎的媒体索引里取字节，不碰文件系统；取不到、
  /// 或词典名 / 路径为空都是 404。MIME 与 app 内 scheme handler 同一份 [dictionaryMediaMimeType]。
  ///
  /// [allowAnyOrigin]：回 `Access-Control-Allow-Origin: *`，让网页里的扩展跨源读得到字节（drawImage
  /// 重涂也不会污染 canvas）。互联 host 恒有凭据，可以开；[FushiApiServer] 可以不设密钥，跨源由它自己的
  /// 来源层判，不开。
  Future<shelf.Response> dictionaryMedia(
    shelf.Request request,
    FutureOr<Uint8List?> Function(String dictionary, String path) provider, {
    required bool headOnly,
    bool allowAnyOrigin = false,
  }) async {
    final String dictionary = request.url.queryParameters['dictionary'] ?? '';
    final String path = normalizeDictionaryMediaPath(
      request.url.queryParameters['path'] ?? '',
    );
    if (dictionary.isEmpty || path.isEmpty) {
      return shelf.Response.notFound('Not found');
    }
    final Uint8List? raw = await provider(dictionary, path);
    if (raw == null || raw.isEmpty) {
      return shelf.Response.notFound('Not found');
    }
    // 与 app 内 image:// 同一个出口：扩展弹窗把 image:// 改写成本端点时带上同一个
    // ink（拍板台 design-popup-svg-mono-tint），单色 SVG 在这里重涂。
    final Uint8List bytes = inkDictionaryMedia(
      raw,
      path,
      parseDictionaryMediaInk(
        request.url.queryParameters[kDictionaryMediaInkParam],
      ),
    );
    return shelf.Response.ok(
      headOnly ? null : bytes,
      headers: <String, String>{
        'Content-Type': dictionaryMediaMimeType(path),
        'Content-Length': '${bytes.length}',
        'Content-Security-Policy': kDictionaryMediaContentSecurityPolicy,
        // 按声明的 MIME 用：不许把别的文件嗅探成 HTML / 脚本。
        'X-Content-Type-Options': 'nosniff',
        if (allowAnyOrigin) 'Access-Control-Allow-Origin': '*',
      },
    );
  }

  /// 查词弹窗变形匹配：`POST /api/lookup/lemmas`（请求体 `{texts:[…]}`）→
  /// `{type:'lemmaTokens', tokens:[[[start, length, [lemma, …]], …], …] | null}`。service 没实现
  /// [FushiRemoteLemmaService]、请求超限或引擎给不出时 `tokens` 为 null（弹窗退回子串匹配）。
  Future<shelf.Response> lemmas(
    shelf.Request request,
    FushiRemoteLookupService service,
  ) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    final List<String>? texts = parseLemmaTokensRequest(body);
    final List<List<LemmaToken>>? tokens =
        texts == null || service is! FushiRemoteLemmaService
        ? null
        : await (service as FushiRemoteLemmaService).lemmaTokens(texts);
    return jsonResponse(<String, Object?>{
      'type': 'lemmaTokens',
      ...lemmaTokensToJson(tokens),
    });
  }

  /// 单词音频「选择音频源」菜单：`POST /api/lookup/audio/list`（请求体 = [WordAudioRequest]）
  /// → `{type:'audioSourceList', audioSources:[{name, variant, url, sourceIndex,
  /// variantIndex}]}`（后两个是 [WordAudioChoiceRef] 的身份，-1 = 不对应已配置源），每项与
  /// [audioLookup] 一样签发免鉴权的短命取字节 URL。service 没实现
  /// [FushiRemoteAudioListService] 时回落成默认源单项（名字留空，弹窗按「默认」显示）。
  /// [issuer] 同 [audioLookup]。
  Future<shelf.Response> audioList(
    shelf.Request request,
    FushiRemoteLookupService service, {
    String? issuer,
  }) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');

    final WordAudioRequest wordAudio = WordAudioRequest.fromJson(body);
    final List<RemoteAudioChoice> choices;
    if (wordAudio.isEmpty) {
      choices = const <RemoteAudioChoice>[];
    } else if (service is FushiRemoteAudioListService) {
      choices = await (service as FushiRemoteAudioListService).listAudio(
        wordAudio,
      );
    } else {
      final RemoteAudioLookup? found = await service.lookupAudio(wordAudio);
      choices = found == null
          ? const <RemoteAudioChoice>[]
          : <RemoteAudioChoice>[
              RemoteAudioChoice(name: '', variant: '', audio: found),
            ];
    }

    return jsonResponse(<String, dynamic>{
      'type': 'audioSourceList',
      'audioSources': <Map<String, String>>[
        for (final RemoteAudioChoice choice in choices)
          <String, String>{
            'name': choice.name,
            'variant': choice.variant,
            WordAudioChoiceRef.sourceIndexKey:
                '${choice.choice?.sourceIndex ?? -1}',
            WordAudioChoiceRef.variantIndexKey:
                '${choice.choice?.variantIndex ?? 0}',
            'url': remoteAudioFileUrl(
              request.requestedUri,
              audioTokens.mint(
                choice.audio.bytes,
                choice.audio.contentType,
                issuer: issuer,
              ),
              choice: choice.choice,
            ).toString(),
          },
      ],
    });
  }

  /// 单词音频②的门：`?id=` 是不可猜的短时 id（免 Basic）；命中即续期。id 不在 / 过期，或签发它的凭据
  /// 已被吊销（连带作废）→ null。互联 host 把它登记成端点表的票据校验器。
  Future<RemoteAudioToken?> admitAudioFile(shelf.Request request) async {
    final String? id = request.url.queryParameters['id'];
    final RemoteAudioToken? token = audioTokens.take(id);
    if (token == null) return null;
    final Future<bool> Function(String? issuer)? valid = issuerValid;
    if (valid != null && !await valid(token.issuer)) {
      audioTokens.revoke(id!);
      return null;
    }
    return token;
  }

  /// 把一张已过门（[admitAudioFile]）的音频回出去。
  shelf.Response serveAudioFile(
    RemoteAudioToken token, {
    required bool headOnly,
  }) {
    return shelf.Response.ok(
      headOnly ? null : token.bytes,
      headers: <String, String>{
        'Content-Type': token.contentType,
        'Content-Length': '${token.bytes.length}',
      },
    );
  }

  shelf.Response _audioMissResponse() => jsonResponse(<String, dynamic>{
    'type': 'audioResult',
    'url': null,
    'contentType': null,
  });

  /// 制卡（BUG-530）。fields 缺失/类型错 → 400。
  ///
  /// [onMined]：制卡有了结果（任意 `result`）后回调请求体与响应体，供调用方按请求里的
  /// 额外字段做旁路记账（浏览器扩展把成功的卡记到网页视频名下）。回调同步、不影响响应。
  Future<shelf.Response> mine(
    shelf.Request request,
    FushiRemoteMiningService svc, {
    void Function(Map<String, dynamic> body, Map<String, dynamic> response)?
    onMined,
    RemoteMiningButton? Function(String)? resolveButton,
  }) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    final RemoteMiningButton? button = _resolveButton(body, resolveButton);
    if (body.containsKey('miningButtonId') && button == null) {
      return shelf.Response(409, body: 'mining_button_unavailable');
    }
    try {
      final Map<String, dynamic> response = await buildRemoteMineResponse(
        body,
        mining: svc,
        wordAudio: resolveMineWordAudio,
        button: button,
      );
      onMined?.call(body, response);
      return jsonResponse(response);
    } on FormatException {
      return shelf.Response(400, body: 'Missing fields');
    }
  }

  /// BUG-2189：制卡时把 `fields.audio` 里本机签发的短命 token 换成自包含 `data:` URI
  /// （见 [landPeerWordAudio]）。token 仍活 → 直接取字节；已被 prune（批量
  /// 队列几十分钟后才生成）→ 按同一个 [WordAudioRequest] 重走 [FushiRemoteLookupService.lookupAudio]。
  /// 选过的那条发音（[WordAudioRequest.choice]）已给不出时退回音频源顺序。
  /// 音频库没这个词 → null，调用方置空并在回包里说明。
  Future<String?> resolveMineWordAudio(
    String tokenId,
    WordAudioRequest request,
  ) async {
    final RemoteAudioToken? token = audioTokens.take(tokenId);
    if (token != null) {
      return remoteAudioLookupToDataUri(
        RemoteAudioLookup(bytes: token.bytes, contentType: token.contentType),
      );
    }
    final FushiRemoteLookupService? service = lookup;
    if (service == null || request.isEmpty) return null;
    final RemoteAudioLookup? found =
        await service.lookupAudio(request) ??
        (request.choice == null
            ? null
            : await service.lookupAudio(request.withChoice(null)));
    return found == null ? null : remoteAudioLookupToDataUri(found);
  }

  /// `POST /api/mine/preview`（[buildRemoteMinePreviewResponse]）：落卡前列各字段的值。主机没有
  /// 这项能力由挂路由的那一层判（404，扩展据此说明要更新）。
  Future<shelf.Response> minePreview(
    shelf.Request request,
    FushiRemoteMinePreviewService preview,
  ) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    try {
      return jsonResponse(
        await buildRemoteMinePreviewResponse(body, preview: preview),
      );
    } on FormatException {
      return shelf.Response(400, body: 'Missing fields');
    }
  }

  /// `POST /api/mine/targets`（§4.8）：主机能让手机挑的落点。只有互联 host 提供；主机不支持挑时端点表
  /// 回「没装」的 404（客户端据此只显示「主机默认」）。
  Future<shelf.Response> miningTargets(
    FushiRemoteMiningTargetService targeted,
  ) async => jsonResponse(await targeted.miningTargets());

  /// 「制卡到服务端」：客户端转发未渲染的制卡请求 + 全部媒体字节，本机用自己的
  /// Anki 配置落卡。rawPayloadJson 缺失/类型错 → 400。
  Future<shelf.Response> mineForward(
    shelf.Request request,
    FushiRemoteMiningService svc,
  ) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    try {
      return jsonResponse(
        await buildForwardedMineResponse(
          body,
          mining: svc,
          wordAudio: resolveMineWordAudio,
        ),
      );
    } on FormatException {
      return shelf.Response(400, body: 'Missing rawPayloadJson');
    }
  }

  /// Exposed only by the paired-device server, after its gate: the endpoint table answers 404 when the
  /// mining service cannot edit source notes.
  Future<shelf.Response> sourceNote(
    shelf.Request request,
    FushiRemoteSourceNoteService service,
    String path,
  ) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    try {
      return jsonResponse(
        await buildSourceNoteResponse(
          path,
          body,
          mining: service,
          wordAudio: resolveMineWordAudio,
        ),
      );
    } on FormatException catch (error) {
      return shelf.Response(400, body: error.message);
    } catch (error) {
      // Explicit application failure is a response, never permission to try a
      // second host's Anki collection with the same note id.
      return jsonResponse(<String, dynamic>{'ok': false, 'message': '$error'});
    }
  }

  /// Lapis 客制化：客户端（手机 AnkiDroid 等无模板 API 的平台）读写本机 Anki 的
  /// note type（读定义 / 写 styling / 写卡模板）。制卡没接时宿主回 404（旧版主机对新客户端
  /// 返回 404 → 客户端按「后端不支持」降级）；modelName/css/templates 缺失或类型错 → 400；
  /// [path] 不是三者之一 → 404。
  Future<shelf.Response> ankiNoteType(
    shelf.Request request,
    FushiRemoteMiningService svc,
    String path,
  ) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    try {
      switch (path) {
        case '/api/anki/note-type/read':
          return jsonResponse(
            await buildAnkiNoteTypeReadResponse(body, mining: svc),
          );
        case '/api/anki/note-type/styling':
          return jsonResponse(
            await buildAnkiNoteTypeStylingResponse(body, mining: svc),
          );
        case '/api/anki/note-type/templates':
          return jsonResponse(
            await buildAnkiNoteTypeTemplatesResponse(body, mining: svc),
          );
        default:
          return shelf.Response.notFound('Unknown endpoint');
      }
    } on FormatException catch (e) {
      return shelf.Response(400, body: e.message);
    }
  }

  /// TODO-1176：查词弹窗制卡按钮真查重（`+`→`✓`）。未注入挖词 service 时返回
  /// `{duplicate:false}`（弹窗降级为「+」，绝不阻断查词）；读体在判 service 之前，
  /// 故非法 JSON 的 400 优先于降级。
  Future<shelf.Response> handleDuplicate(
    shelf.Request request, {
    RemoteMiningButton? Function(String)? resolveButton,
  }) async {
    final FushiRemoteMiningService? svc = mining;
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    final RemoteMiningButton? button = _resolveButton(body, resolveButton);
    if (body.containsKey('miningButtonId') && button == null) {
      return shelf.Response(409, body: 'mining_button_unavailable');
    }
    if (svc == null) {
      return jsonResponse(<String, dynamic>{'duplicate': false});
    }
    return jsonResponse(
      await buildRemoteDuplicateResponse(body, mining: svc, button: button),
    );
  }

  /// 反馈 NRFGJuBBVY：扩展对已有卡片的查看 / 覆写 / 撤销（[kRemoteExistingCardPaths]）。
  /// 主机有没有这项能力由挂路由的那一层判（没有 → 404，扩展照旧只问「新增为重复卡 / 取消」），
  /// 这里收到的 [cards] 恒可用；非法 JSON / 缺字段 → 400。
  Future<shelf.Response> existingCards(
    shelf.Request request,
    FushiRemoteExistingCardService cards,
    String path, {
    RemoteMiningButton? Function(String)? resolveButton,
  }) async {
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    final RemoteMiningButton? button = _resolveButton(body, resolveButton);
    if (body.containsKey('miningButtonId') && button == null) {
      return shelf.Response(409, body: 'mining_button_unavailable');
    }
    try {
      return switch (path) {
        kRemoteCardMatchesPath => jsonResponse(
          await buildRemoteCardMatchesResponse(
            body,
            cards: cards,
            button: button,
          ),
        ),
        kRemoteCardOpenPath => jsonResponse(
          await buildRemoteCardOpenResponse(body, cards: cards),
        ),
        kRemoteCardOverwritePath => jsonResponse(
          await buildRemoteOverwriteResponse(
            body,
            cards: cards,
            wordAudio: resolveMineWordAudio,
            button: button,
          ),
        ),
        kRemoteCardOverwriteUndoPath => jsonResponse(
          await buildRemoteOverwriteUndoResponse(body, cards: cards),
        ),
        _ => shelf.Response.notFound('Unknown endpoint'),
      };
    } on FormatException catch (e) {
      return shelf.Response(400, body: e.message);
    }
  }

  /// Issue #1409：查词弹窗 ↗「在 Anki 中打开这个词的卡」。回 `{outcome}` 三态名；
  /// 未注入挖词 service → `{outcome:'failed'}`（弹窗提示打不开，而不是 404 让扩展
  /// 猜）；非法 JSON / 空 expression → 400。
  Future<shelf.Response> handleOpenInAnki(shelf.Request request) async {
    final FushiRemoteMiningService? svc = mining;
    final Map<String, dynamic>? body = await readJsonObjectBody(request);
    if (body == null) return shelf.Response(400, body: 'Invalid JSON');
    if (svc == null) {
      return jsonResponse(<String, dynamic>{
        'outcome': AnkiOpenWordOutcome.failed.name,
      });
    }
    try {
      return jsonResponse(
        await buildRemoteOpenInAnkiResponse(body, mining: svc),
      );
    } on FormatException catch (e) {
      return shelf.Response(400, body: e.message);
    }
  }
}
