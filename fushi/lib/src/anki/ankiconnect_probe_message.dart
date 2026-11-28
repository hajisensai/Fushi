import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 把「打开移动端 AnkiConnect 前的探测结论」译成给用户看的拒绝理由（BUG-5617）。
///
/// 返回 null = 插件接受当前配置，可以打开开关；非 null = 不打开，并把这句话
/// 告诉用户。缺 key 与 key 不对在插件那边是同一句错误，这里也合成一句，指明
/// 去插件配置里看 `apiKey`——那是 key 的唯一出处。
String? mobileAnkiConnectProbeMessage(AnkiConnectProbeResult result) =>
    switch (result) {
      AnkiConnectProbeOk() => null,
      AnkiConnectProbeApiKeyRejected() =>
        t.anki_connect_mobile_api_key_rejected,
      AnkiConnectProbeFailed(:final String message) =>
        t.anki_connect_mobile_unreachable(error: message),
    };
