/// 同步覆盖本机有声书文件之前问一声「这本书是不是正装在播放器里」的端口（BUG-6282）。
///
/// 自动同步 sweep 会把对端改过的有声书整本拉回来覆盖本机这份：解包写同一个目录、
/// 删掉旧版本不再用的文件。播放器此刻正开着其中的文件时，Windows 上覆盖 / 删除直接
/// 失败（文件句柄占着），其它平台则是正在听的书被换了底。这本书**这一轮不拉**，等下一轮
/// （没在播了）再拉：sweep 是后台动作，不能替用户停掉正在听的书。书架上用户手动点的
/// 「下载更新」则先停掉会话再拉（与删除书同一做法，`stopIfPlayingAny`）。
///
/// 编排器不认 Riverpod / AppModel：进程级有声书会话（`AudiobookSession`）创建时把自己
/// 注册到 [syncAudiobookPlayback]，销毁时注销；同步入口取它传给编排器。没注册（测试 /
/// 无界面宿主）= 没有在播的书。
library;

/// 见库注释。
abstract interface class SyncAudiobookPlayback {
  /// 有声书会话此刻是否装着 [sessionBookKey] 这本书（播放或暂停都算：文件都开着）。
  /// 口径同 `SessionBookInfo.bookKey`：EPUB 有声书是 bookKey，纯字幕书是 srt uid。
  bool holdsAudiobook(String sessionBookKey);

  /// 用户自己发起的覆盖（同步对比页的下载等）：这本书在播就停掉会话，并等到文件句柄
  /// 真的放掉再返回（`AudiobookSession.stopIfPlayingAny`）；不在播是空操作。
  Future<void> releaseAudiobook(String sessionBookKey);
}

/// app 级注册点。
SyncAudiobookPlayback? syncAudiobookPlayback;
