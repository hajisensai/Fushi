import 'package:flutter/foundation.dart';

/// 一个来源此刻要用户自己动手的事。
enum OnlineSourceAttentionKind {
  /// 站点要求过一遍人机验证（Cloudflare）。
  verify,

  /// 站点要求登录（未登录 / 登录过期）。
  login,
}

/// [kind] 与引出它的错误：解验证要用错误里带的挑战地址。
@immutable
class OnlineSourceAttention {
  const OnlineSourceAttention(this.kind, {this.error});

  final OnlineSourceAttentionKind kind;
  final Object? error;
}

/// 一个宿主的「哪些来源要登录 / 要验证」。
///
/// 只记本次运行里真的撞到过的：取数（单源浏览、搜全部来源）失败时由
/// `OnlineSourceCatalog.reportOutcome` 记下，之后取数成功、登录或验证完成就清掉。不落盘、
/// 不主动探测——没去取过的来源不知道要不要登录，界面也就不提。已装来源列表监听它，把
/// 「登录」「去验证」直接放在那一行。
class OnlineSourceAttentionBoard extends ChangeNotifier {
  final Map<String, OnlineSourceAttention> _entries =
      <String, OnlineSourceAttention>{};

  /// [sourceKey] 是宿主自己的源身份（Mihon = `扩展包#源 id`，LNReader = 插件 id）。
  OnlineSourceAttention? operator [](String sourceKey) => _entries[sourceKey];

  void raise(String sourceKey, OnlineSourceAttention attention) {
    final OnlineSourceAttention? previous = _entries[sourceKey];
    _entries[sourceKey] = attention;
    if (previous?.kind != attention.kind) notifyListeners();
  }

  void clear(String sourceKey) {
    if (_entries.remove(sourceKey) != null) notifyListeners();
  }
}

/// 源站以 401 / 403 拒绝：多半是没登录或登录过期。只认来源站点自己的状态码
/// （`SOURCE_HTTP_401`、`HTTP 403`），不认桌面桥自己的 `BRIDGE_HTTP_*`。
bool isOnlineSourceLoginError(Object error) => RegExp(
  r'(?<!BRIDGE_)HTTP(?:[\s_]+error)?[\s_:]*(401|403)\b|log ?in via webview',
  caseSensitive: false,
).hasMatch('$error');
