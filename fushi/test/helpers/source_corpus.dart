// 源码守卫的共享语料缓存：纯 Dart，不依赖 flutter_test / test。
import 'dart:collection';
import 'dart:io';

import 'source_mask.dart';

/// 守卫要的源码视图：原文，或某一种等长掩码（[source_mask.dart] 里的同名函数）。
enum SourceView {
  /// 原文（不做 `\r\n` 归一）。
  raw,

  /// [maskComments]。
  comments,

  /// [maskCommentsAndStrings]。
  commentsAndStrings,

  /// [maskCommentsAndScriptLines]。
  commentsAndScriptLines,
}

/// 进程内共享的源码语料：同一个文件的同一种视图只读、只掩一次。
///
/// 为什么要有它：目录枚举型守卫几乎都是「列一棵树 → 逐文件读 → 掩注释 → 匹配」，而
/// 同一个守卫文件里常有好几条测试各自重走一遍（淘汰词每个词一条、豁免清单「不得虚挂」
/// 与「不得新增」各一条），`lib/` + `test/` 一遍就是一亿多码元：读一遍约 2 秒，掩一遍
/// 约 2～15 秒，重复 N 次就是 N 倍。CI 的 `--experimental-faster-testing` 把一批测试文件
/// 编进同一个进程，这份缓存也跨守卫文件共用。
///
/// 一致性：每次取都先 `stat` 文件（修改时间 + 大小），与缓存时不同就重读，测试中途改写
/// 文件的守卫拿到的仍是磁盘上的当前内容。只缓存内容，不缓存目录列表（列目录很便宜，
/// 而文件的增删必须立刻看得见）。
///
/// 上限：按码元总数做 LRU（[_budget]），整仓原文 + 一两种掩码放得下，再多就淘汰最久没用的。
String sourceOf(String path, [SourceView view = SourceView.raw]) {
  final File file = File(path);
  final FileStat stat = file.statSync();
  final String key = file.absolute.path;
  final _Entry? hit = _cache.remove(key);
  final _Entry entry =
      hit != null && hit.modified == stat.modified && hit.size == stat.size
      ? hit
      : _Entry(file.readAsStringSync(), stat.modified, stat.size);
  if (hit != null && !identical(hit, entry)) _units -= hit.units;
  if (!identical(hit, entry)) _units += entry.units;
  _cache[key] = entry;
  final String text = switch (view) {
    SourceView.raw => entry.raw,
    SourceView.comments => entry.views[view] ??= _account(
      maskComments(entry.raw),
      entry,
    ),
    SourceView.commentsAndStrings => entry.views[view] ??= _account(
      maskCommentsAndStrings(entry.raw),
      entry,
    ),
    SourceView.commentsAndScriptLines => entry.views[view] ??= _account(
      maskCommentsAndScriptLines(entry.raw),
      entry,
    ),
  };
  _evict(keep: key);
  return text;
}

/// 缓存上限（码元）。整仓（app + test + 各包）原文约 2 亿码元。
const int _budget = 400 * 1000 * 1000;

final LinkedHashMap<String, _Entry> _cache = LinkedHashMap<String, _Entry>();
int _units = 0;

String _account(String view, _Entry entry) {
  entry.units += view.length;
  _units += view.length;
  return view;
}

void _evict({required String keep}) {
  while (_units > _budget && _cache.length > 1) {
    final String oldest = _cache.keys.first;
    if (oldest == keep) break;
    _units -= _cache.remove(oldest)!.units;
  }
}

final class _Entry {
  _Entry(this.raw, this.modified, this.size) : units = raw.length;

  final String raw;
  final DateTime modified;
  final int size;
  final Map<SourceView, String> views = <SourceView, String>{};

  /// 这一项占的码元（原文 + 已算出的各视图）。
  int units;
}

/// 字面量闸门：[source] 里含 [literals] 中至少一个。调用方写成
/// `mentionsAny(src, L) ? pattern.allMatches(src) : const <RegExpMatch>[]`——正则调用留在调用点
/// （正则捕获账本按调用点数），这里只给闸门判据。
///
/// 为什么值得单独一层：正则引擎在每个起点都要试一遍，整仓一亿多码元跑一条正则就是几秒到几十秒
/// （带 `\w*` 前导、变长后顾的更慢），而 `contains` 是线性的逐码元比较，快一两个数量级；守卫要找
/// 的东西绝大多数文件根本不含。闸门只省「必然为空」的那部分，匹配结果与直接跑正则逐个相同。
///
/// [literals] 由调用方按 pattern 写明——它必须是匹配的**必要条件**（每条分支都至少含其中一个，
/// 大小写一致）；写成充分条件或漏掉某条分支的字面量，就会把真匹配挡在门外。写不出必要字面量的
/// pattern 不要套这一层。
bool mentionsAny(String source, Iterable<String> literals) =>
    literals.any(source.contains);
