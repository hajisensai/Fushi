/// 控制通道的进程内结果暂存：搜索 / 发现 / 候选这类「先列出来、后续命令按 id
/// 取回原对象」的结果。
library;

import 'package:fushi_cli/fushi_cli.dart' show newProcessLocalId;

/// 结果按 id 暂存，后续命令取回原对象（`discover get <id>`、`video.discovery.acquire`、
/// 字幕下载、视频整理的撤销回执……）。
///
/// 这些条目没有跨进程稳定的短身份（源内 id 常是整条 URL），而后续动作必须拿到
/// 搜索时的原对象（带已物化的 payload），所以由 app 进程持有、按插入顺序保留最近
/// [capacity] 条。
///
/// id 由 [newProcessLocalId] 发（`<kind>-<进程纪元>-<序号>`）：存档对话或 CLI 用户
/// 记着的旧 id 在 app 重启后查不到（调用方回 404 / 让对方重新搜索），不会指到新进程
/// 里的另一条结果。消费方把 id 当不透明串。
class CtlResultCache<T> {
  CtlResultCache(this.kind, {this.capacity = 500});

  /// id 的种类前缀（只给人看，区分是哪一类结果）。
  final String kind;
  final int capacity;
  final Map<String, T> _byId = <String, T>{};

  String put(T value) {
    final String id = newProcessLocalId(kind);
    _byId[id] = value;
    while (_byId.length > capacity) {
      _byId.remove(_byId.keys.first);
    }
    return id;
  }

  T? operator [](String id) => _byId[id.trim()];

  /// 取走（一次性回执用）：取到就从暂存里删掉。
  T? take(String id) => _byId.remove(id.trim());

  int get length => _byId.length;
}
