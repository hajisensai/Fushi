// tests-for-changes: tool/bug.dart
// 撞号态的历史判据：谁先进来、一处引用是冲着哪一份写的。只做计算，git 由 bug.dart 一次性
// 取好（一次 `rev-list --parents`、一次带范围的 `log -G -p -U0`）再传进来。
//
// 为什么不按「整个首父提交改过的文件」划：集成 PR 一次合十几个分支，develop 首父链上只有
// 一个合并提交，里面的同号文档全是「同时进来」，它们的引用也全落在同一个改动集里。可是历史
// 本身分得很清楚：每份文档在自己那条分支上由一个普通提交新增，每一行引用也是某个提交写下的。
// 所以先后和归属都落到**提交**上，沿合并往里走，几层集成都一样。

import 'dart:convert';

/// 还没提交的改动（工作区 / 暂存区 / 未跟踪文件）当成 HEAD 之后的一个伪提交。
const String workingTree = 'WORKTREE';

/// 一个提交「怎么进来的」的一级：经第几个父提交那一侧、是那一侧首父链上的第几个。
/// 首级是基线首父链（侧别恒为 0）；还没进基线的提交，首级序号等于基线首父链的长度。
typedef IntroStep = (int side, int index);

/// 首父链在一层里的展开：[chain] 从旧到新，[arrival] 是「这一层里每个提交最早随第几个进来」。
class _Level {
  _Level(this.chain, this.arrival);

  final List<String> chain;
  final Map<String, int> arrival;
}

/// 提交图。[introPath] 给出提交进入基线的路径：
/// `[(0, 基线首父序号), (第几父, 那一侧的首父序号), …]`，逐层往合并里走，最后一级是提交自己。
class CommitGraph {
  CommitGraph(this._parents, {required String base, required this.head})
    : _base = _expand(_parents, <String>[base], (String _) => true).single;

  /// 解析 `git rev-list --parents` 的输出。
  factory CommitGraph.parse(
    String revListParents, {
    required String base,
    required String head,
  }) {
    final parents = <String, List<String>>{};
    for (final line in const LineSplitter().convert(revListParents)) {
      final shas = line.trim().split(' ');
      if (shas.first.isNotEmpty) parents[shas.first] = shas.sublist(1);
    }
    return CommitGraph(parents, base: base, head: head);
  }

  final Map<String, List<String>> _parents;
  final String head;
  final _Level _base;

  /// 还没进基线的那一段，从 HEAD 往回展开。
  late final List<_Level> _local = _expand(_parents, <String>[
    head,
  ], (String c) => !_base.arrival.containsKey(c));

  final Map<String, List<_Level>> _inside = <String, List<_Level>>{};

  /// 基线首父链，从旧到新。
  List<String> get baseChain => _base.chain;

  /// [commit] 随基线首父链上第几个提交进来；不在基线上返回 null。
  int? basePosition(String commit) => _base.arrival[commit];

  static List<_Level> _expand(
    Map<String, List<String>> parents,
    Iterable<String> tips,
    bool Function(String) inRegion,
  ) {
    final claimed = <String>{};
    final levels = <_Level>[];
    for (final tip in tips) {
      final chain = <String>[];
      String? c = tip;
      while (c != null && inRegion(c) && !claimed.contains(c)) {
        chain.add(c);
        final p = parents[c];
        c = p == null || p.isEmpty ? null : p.first;
      }
      final oldestFirst = chain.reversed.toList();
      final arrival = <String, int>{};
      for (var i = 0; i < oldestFirst.length; i++) {
        final stack = <String>[oldestFirst[i]];
        while (stack.isNotEmpty) {
          final x = stack.removeLast();
          if (!inRegion(x) || !claimed.add(x)) continue;
          arrival[x] = i;
          stack.addAll(parents[x] ?? const <String>[]);
        }
      }
      levels.add(_Level(oldestFirst, arrival));
    }
    return levels;
  }

  List<IntroStep> introPath(String commit) {
    final position = _base.arrival[commit];
    if (position != null) {
      final path = <IntroStep>[(0, position)];
      _descend(_base, position, commit, path);
      return path;
    }
    final path = <IntroStep>[(0, _base.chain.length)];
    if (commit == workingTree) {
      // 在 HEAD 那条线的最后面。
      path.add((1, _local.single.chain.length));
      return path;
    }
    _walk(_local, commit, path);
    return path;
  }

  void _walk(List<_Level> levels, String commit, List<IntroStep> path) {
    for (var side = 0; side < levels.length; side++) {
      final index = levels[side].arrival[commit];
      if (index == null) continue;
      path.add((side + 1, index));
      _descend(levels[side], index, commit, path);
      return;
    }
  }

  void _descend(_Level level, int index, String commit, List<IntroStep> path) {
    final at = level.chain[index];
    if (at == commit) return;
    final inside = _inside[at] ??= _expand(
      _parents,
      (_parents[at] ?? const <String>[]).skip(1),
      (String c) => c != at && level.arrival[c] == index,
    );
    _walk(inside, commit, path);
  }
}

/// 进来的先后。同一条链上按序号；一条路径是另一条的前缀时，合并提交自己排在它带进来的后面。
int compareIntroPaths(List<IntroStep> a, List<IntroStep> b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    final side = a[i].$1.compareTo(b[i].$1);
    if (side != 0) return side;
    final index = a[i].$2.compareTo(b[i].$2);
    if (index != 0) return index;
  }
  return b.length.compareTo(a.length);
}

/// 两条路径从外到内有几级是一起进来的。
int sharedIntro(List<IntroStep> a, List<IntroStep> b) {
  var n = 0;
  while (n < a.length && n < b.length && a[n] == b[n]) {
    n++;
  }
  return n;
}

/// 两个提交是不是同一条分支上的（同一条首父链，且不是基线本身）。
bool onSameBranch(List<IntroStep> a, List<IntroStep> b) =>
    a.length == b.length &&
    a.length > 1 &&
    a.last.$1 == b.last.$1 &&
    sharedIntro(a, b) >= a.length - 1;

/// 一个提交在一个文件里的一段改动，只留带 BUG 引用的行（行文 → 出现次数）。
class RefHunk {
  RefHunk(this.commit, this.path);

  final String commit;
  final String path;
  final Map<String, int> removed = <String, int>{};
  final Map<String, int> added = <String, int>{};
}

/// 解析 `git log -p -U0 --format=%x01C%H`（或 `git diff -U0`，此时提交记为 [workingTree]）。
/// [raw] 是按 latin1 解出来的字节；留下的行再按 UTF-8 解回来，行尾 `\r` 去掉。
List<RefHunk> parseRefPatch(String raw, RegExp ref) {
  final out = <RefHunk>[];
  var commit = workingTree;
  var from = '';
  var path = '';
  var oldLeft = 0;
  var newLeft = 0;
  RefHunk? hunk;
  for (final line in raw.split('\n')) {
    if (oldLeft > 0 || newLeft > 0) {
      if (line.startsWith(r'\')) continue;
      final isOld = line.startsWith('-');
      isOld ? oldLeft-- : newLeft--;
      final body = line.substring(1);
      if (!ref.hasMatch(body)) continue;
      final text = decodeRefLine(latin1.encode(body));
      if (hunk == null) out.add(hunk = RefHunk(commit, path));
      final side = isOld ? hunk.removed : hunk.added;
      side[text] = (side[text] ?? 0) + 1;
      continue;
    }
    if (line.startsWith('\x01C')) {
      commit = line.substring(2).trim();
    } else if (line.startsWith('--- ')) {
      from = _patchPath(line);
    } else if (line.startsWith('+++ ')) {
      path = _patchPath(line);
      if (path.isEmpty) path = from;
    } else if (line.startsWith('@@ ')) {
      final m = _hunkHeader.firstMatch(line)!;
      oldLeft = int.parse(m[1] ?? '1');
      newLeft = int.parse(m[2] ?? '1');
      hunk = null;
    }
  }
  return out;
}

final RegExp _hunkHeader = RegExp(r'^@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@');

/// `--- a/<路径>` / `+++ b/<路径>` 里的路径；`/dev/null` 返回空串。
String _patchPath(String line) {
  var p = line.substring(4);
  if (p.endsWith('\t')) p = p.substring(0, p.length - 1);
  if (p == '/dev/null') return '';
  return utf8.decode(latin1.encode(p.substring(2)), allowMalformed: true);
}

/// 一行字节 → 比较用的文字：宽松 UTF-8，去掉行尾 `\r`（Windows 检出是 CRLF，git 里是 LF）。
String decodeRefLine(List<int> bytes) {
  final s = utf8.decode(bytes, allowMalformed: true);
  return s.endsWith('\r') ? s.substring(0, s.length - 1) : s;
}

/// 一份同号文档。[origins] 是在它自己的分支上新增它的提交。
class DocOrigin {
  DocOrigin(this.path, this.origins, this.introPaths);

  final String path;
  final Set<String> origins;
  final List<List<IntroStep>> introPaths;
}

/// 判一处 `BUG-N` 是冲着哪一份 N 号文档写的。结果是候选集：恰好一份才算判出来了。
///
/// 证据按强弱用，前一条给不出唯一答案才看下一条：
///   1. 这一行是改旧行改出来的 → 跟着旧行走；
///   2. 写它的提交就是新增某份文档的提交；
///   3. 写它的提交与某一份文档在同一条分支上（取号会避开本地已有的号，所以分支上写的 N
///      指分支自己那份，哪怕后来把带着另一份 N 的基线合了进来）；
///   4. 写它的那一刻，仓库里只有一份 N 号文档；
///   5. 写它的提交与某一份随同一次（最里层的）合并进来。
class RefAttribution {
  RefAttribution({
    required this.graph,
    required this.docs,
    required Iterable<RefHunk> hunks,
    required this.numbersIn,
  }) {
    for (final h in hunks) {
      h.added.forEach((String text, int count) {
        // 同一段里删了又加的是挪位置，不是新写的。
        if (count <= (h.removed[text] ?? 0)) return;
        ((_writers[h.path] ??= <String, List<RefHunk>>{})[text] ??= <RefHunk>[])
            .add(h);
      });
    }
  }

  final CommitGraph graph;

  /// 号 → 现有的同号文档。
  final Map<int, List<DocOrigin>> docs;

  /// 一行里出现的号（一处一个，可重复）。
  final Iterable<int> Function(String line) numbersIn;

  final Map<String, Map<String, List<RefHunk>>> _writers =
      <String, Map<String, List<RefHunk>>>{};

  /// (提交, 号) → 那个提交的树里这个号的全部文档路径，**含后来改走 / 删掉的**。
  final Map<(String, int), Set<String>> visible =
      <(String, int), Set<String>>{};

  /// 写下 [path] 里 [text] 这一行的候选提交；空 = 取到的历史里没有（合并时手改出来的行等）。
  Set<String> writersOf(String path, String text) => <String>{
    for (final h in _writers[path]?[text] ?? const <RefHunk>[]) h.commit,
  };

  /// [path] 里 [text] 这一行的 [number] 归哪几份。[writer] 给定时只认那个提交（blame 的结果）。
  Set<String> ownersOfLine(
    int number,
    String path,
    String text, {
    String? writer,
  }) {
    final result = _follow(number, path, text, writer, const <String>{});
    if (result.isNotEmpty) return result;
    return writer == null ? const <String>{} : ownersOfCommit(number, writer);
  }

  Set<String> _follow(
    int number,
    String path,
    String text,
    String? writer,
    Set<String> seen,
  ) {
    final owners = <String>{};
    for (final h in _writers[path]?[text] ?? const <RefHunk>[]) {
      if (seen.contains(h.commit)) continue;
      if (writer != null && h.commit != writer) continue;
      owners.addAll(_ownersOfHunk(number, h, <String>{...seen, h.commit}));
    }
    return owners;
  }

  Set<String> _ownersOfHunk(int number, RefHunk h, Set<String> seen) {
    int count(Map<String, int> lines) => lines.entries.fold(
      0,
      (int n, MapEntry<String, int> e) =>
          n + e.value * numbersIn(e.key).where((int x) => x == number).length,
    );
    final before = count(h.removed);
    if (before > 0 && count(h.added) <= before) {
      final owners = <String>{
        for (final old in h.removed.keys)
          if (numbersIn(old).contains(number))
            ..._follow(number, h.path, old, null, seen),
      };
      if (owners.length == 1) return owners;
    }
    return ownersOfCommit(number, h.commit);
  }

  Set<String> ownersOfCommit(int number, String commit) {
    final group = docs[number]!;
    Set<String> paths(Iterable<DocOrigin> ds) => <String>{
      for (final d in ds) d.path,
    };
    final added = group.where((DocOrigin d) => d.origins.contains(commit));
    if (added.isNotEmpty) return paths(added);

    final at = graph.introPath(commit);
    final branch = group
        .where(
          (DocOrigin d) =>
              d.introPaths.any((List<IntroStep> p) => onSameBranch(at, p)),
        )
        .toList();
    if (branch.length == 1) return paths(branch);

    final candidates = branch.isEmpty ? group : branch;
    final seen = visible[(commit, number)] ?? const <String>{};
    final present = candidates
        .where((DocOrigin d) => seen.contains(d.path))
        .toList();
    // 那时还有一份后来改走了的同号文档：可能指的是它，「只有一份」不成立。
    final gone = seen.difference(paths(group)).isNotEmpty;
    if (present.length == 1 && !gone) return paths(present);

    var best = 1; // 至少随同一次合并进来才算
    final nearest = <DocOrigin>[];
    for (final d in present.isEmpty ? candidates : present) {
      final shared = d.introPaths
          .map((List<IntroStep> p) => sharedIntro(at, p))
          .fold(0, (int a, int b) => a > b ? a : b);
      if (shared < best) continue;
      if (shared > best) nearest.clear();
      best = shared;
      nearest.add(d);
    }
    return paths(nearest.isEmpty ? candidates : nearest);
  }
}
