/// 用同步来的包覆盖一本有声书之前，问「这本书是不是正装在本机播放器里」的端口（BUG-6374）。
///
/// 覆盖发生在两个方向：同步 sweep / 书架下载把对端那份拉回来，以及**本机当 host 时**
/// 对端把它那份推过来。两边都只有一个安装点（`SyncAssetPackageService`），所以这一问也
/// 只在那里问：播放器装着这本书时，后台来的安装一律不切换（抛
/// [AudiobookInUseException]，调用方下一轮再来）；用户自己点的更新则在新文件全部就绪、
/// 切换之前停掉会话（[releaseAudiobook]）。
///
/// 引擎不认 Riverpod / AppModel：进程级有声书会话（`AudiobookSession`）创建时把自己
/// 注册到 [syncAudiobookPlayback]，销毁时注销。没注册（测试 / 无界面宿主）= 没有在播的书。
library;

/// 见库注释。
abstract interface class SyncAudiobookPlayback {
  /// 有声书会话此刻是否装着 [sessionBookKey] 这本书（播放或暂停都算：文件都开着）。
  /// 口径同 `SessionBookInfo.bookKey`：EPUB 有声书是 bookKey，纯字幕书是 srt uid。
  bool holdsAudiobook(String sessionBookKey);

  /// 用户自己发起的覆盖：这本书在播就停掉会话，并等到文件句柄真的放掉再返回
  /// （`AudiobookSession.stopIfPlayingAny`）；不在播是空操作。
  Future<void> releaseAudiobook(String sessionBookKey);
}

/// 进程级注册点。
SyncAudiobookPlayback? syncAudiobookPlayback;

/// 安装一份有声书包被拒绝、本机原来那份**一个字节都没动**。后台同步遇到它不算失败：
/// 下一轮重新判定。
sealed class AudiobookInstallRefused implements Exception {
  const AudiobookInstallRefused(this.bookKey);

  /// 会话身份（EPUB 有声书的 bookKey / 纯字幕书的 uid）。
  final String bookKey;
}

/// 这本书正装在播放器里。
final class AudiobookInUseException extends AudiobookInstallRefused {
  const AudiobookInUseException(super.bookKey);

  @override
  String toString() =>
      'AudiobookInUseException: "$bookKey" is loaded in the player; '
      'its files were left unchanged';
}

/// 这本书在「判定该覆盖」之后又被改过：现在覆盖会丢掉那次改动。
final class AudiobookChangedException extends AudiobookInstallRefused {
  const AudiobookChangedException(super.bookKey);

  @override
  String toString() =>
      'AudiobookChangedException: "$bookKey" changed after this update was '
      'decided; its files were left unchanged';
}

/// 增量包（`audiobook_partial_package.dart`）引用的某个文件，本机这本书已经没有了：装不出
/// 完整的一套。调用方改用整包再来。
final class AudiobookReuseMissingException extends AudiobookInstallRefused {
  const AudiobookReuseMissingException(super.bookKey);

  @override
  String toString() =>
      'AudiobookReuseMissingException: "$bookKey" no longer has a file this '
      'partial package relies on; its files were left unchanged';
}

/// 覆盖的前提：安装切换的那一刻，本机这本书仍是 [revision] 这一版
/// （`audiobookContentState` 的值）；null = 本机还没有这本书。
final class AudiobookExpectedContent {
  const AudiobookExpectedContent(this.revision);

  /// HTTP 头的值（`kExpectedContentRevisionHeader`）。空 / 缺失 → null（不设前提）。
  static AudiobookExpectedContent? fromWire(String? raw) {
    final String value = raw?.trim() ?? '';
    if (value.isEmpty) return null;
    return AudiobookExpectedContent(value == _absent ? null : value);
  }

  static const String _absent = 'none';

  final String? revision;

  String toWire() => revision ?? _absent;
}
