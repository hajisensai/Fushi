/// 需要用户自备凭据的游戏资料源（IGDB / SteamGridDB）在本机的凭据。
///
/// 凭据只在设置页填、只存本机偏好（登记成凭据：不同步、不进备份 / Profile 导出、ctl 读值
/// 打码），不随应用分发。开关默认关；开关关着或凭据没填全时读到的就是 null，源据此不发
/// 任何请求（游戏名不出本机）。
library;

/// IGDB 用的 Twitch 应用凭据。
class IgdbAppCredentials {
  const IgdbAppCredentials({
    required this.clientId,
    required this.clientSecret,
  });

  final String clientId;
  final String clientSecret;

  @override
  bool operator ==(Object other) =>
      other is IgdbAppCredentials &&
      other.clientId == clientId &&
      other.clientSecret == clientSecret;

  @override
  int get hashCode => Object.hash(clientId, clientSecret);

  /// 不带值：异常与日志里拼到它也不会泄漏。
  @override
  String toString() => 'IgdbAppCredentials(***)';
}

/// 凭据的来源：偏好仓库实现它，适配器每次请求现取，改设置立即生效。
abstract interface class GalgameSourceCredentials {
  /// 开关开着且两项都填了才非 null。
  IgdbAppCredentials? get igdbCredentials;

  /// 开关开着且填了才非 null。
  String? get steamGridDbApiKey;

  /// 本进程当前的凭据来源。偏好装载完成时由 `AppModel` 接上；没接上 = 两个源都没配置。
  static GalgameSourceCredentials current = const _NoCredentials();
}

class _NoCredentials implements GalgameSourceCredentials {
  const _NoCredentials();

  @override
  IgdbAppCredentials? get igdbCredentials => null;

  @override
  String? get steamGridDbApiKey => null;
}
