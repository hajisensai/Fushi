import 'package:fushi_anki/fushi_anki.dart';

/// 让只覆写单条方法（`mediaFileExists` / `storeMediaFile` / `deleteMediaFile`）的假服务
/// 也接得住批量入口：批里每条都落到对应的单条覆写上，绝不打真的 localhost:8765。
///
/// 与真 AnkiConnect 同形：业务错误（[AnkiConnectException]）只算那一条的；传输层异常
/// 等全部子请求都处理完后让整批失败（请求送到了、应答丢了）。
mixin PerItemMulti on AnkiConnectService {
  /// 每次批量往返里装了哪些 action。
  final List<List<String>> multiRequests = <List<String>>[];

  @override
  Future<List<AnkiConnectBatchResult>> requestMulti(
    List<AnkiConnectAction> actions,
  ) async {
    multiRequests.add(<String>[
      for (final AnkiConnectAction a in actions) a.action,
    ]);
    return Future.wait(<Future<AnkiConnectBatchResult>>[
      for (final AnkiConnectAction a in actions) _one(a),
    ]);
  }

  Future<AnkiConnectBatchResult> _one(AnkiConnectAction action) async {
    final Map<String, dynamic> p = action.params ?? const <String, dynamic>{};
    try {
      switch (action.action) {
        case 'getMediaFilesNames':
          final String name = p['pattern'] as String;
          return AnkiConnectBatchResult(
            result: <String>[if (await mediaFileExists(name)) name],
          );
        case 'storeMediaFile':
          await storeMediaFile(
            filename: p['filename'] as String,
            data: p['data'] as String?,
            path: p['path'] as String?,
          );
          return AnkiConnectBatchResult(result: p['filename']);
        case 'deleteMediaFile':
          await deleteMediaFile(p['filename'] as String);
          return const AnkiConnectBatchResult();
      }
      throw StateError('unexpected batched action: ${action.action}');
    } on AnkiConnectException catch (e) {
      return AnkiConnectBatchResult(error: e.message);
    }
  }
}

/// HTTP 层的假端点用：把 `multi` 拆成单条交给 [answer]，其余 action 直接交给它。
/// [answer] 抛 [AnkiConnectException] = 那一条回业务错误。返回整个应答信封。
Map<String, Object?> answerAnkiRequest(
  Map<String, dynamic> body,
  Object? Function(String action, Map<String, dynamic> params) answer,
) {
  final Map<String, dynamic> params = body['params'] is Map
      ? Map<String, dynamic>.from(body['params'] as Map)
      : <String, dynamic>{};
  try {
    final String action = body['action'] as String;
    return <String, Object?>{
      'result': action == 'multi'
          ? <Object?>[
              for (final Object? sub in params['actions'] as List<Object?>)
                answerAnkiRequest(
                  Map<String, dynamic>.from(sub! as Map),
                  answer,
                ),
            ]
          : answer(action, params),
      'error': null,
    };
  } on AnkiConnectException catch (e) {
    return <String, Object?>{'result': null, 'error': e.message};
  }
}
