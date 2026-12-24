/// 阅读器「字数进度」的**单一可监听源**：全书已读 / 总字数、每章字数与累计前缀、
/// 本章页码读数。
///
/// 从 `_ReaderFushiPageState` 抽出（页面保留同名转发 getter/setter），把「本章已读 /
/// 本章总数 / 剩余字数」这类派生量收进一处，状态行、统计浮层、预计读完共用同一套
/// 算法，不再各自从四个裸字段里拼。
///
/// 滚动时每次采样都会写这里：画进度的部件各自监听它重建，页面不 `setState`。写入
/// 只在值真的变了时通知一次（[update] 一次写齐分子与分母，监听者看不到半新半旧）。
library;

import 'package:flutter/foundation.dart';

/// 分页引擎回报的本章页码（1 起）；[section] 是它所属的章，换章后旧读数不再画。
typedef ReaderChapterPageInfo = ({int section, int page, int total});

class ReaderProgressState extends ChangeNotifier {
  int? _currentChars;
  int? _totalChars;
  List<int> _chapterCharCounts = const <int>[];
  List<int> _chapterCumulativeChars = const <int>[];
  ReaderChapterPageInfo? _pageInfo;
  bool _disposed = false;

  /// 全书已读字数（进度条分子）；未测得时 null。
  int? get currentChars => _currentChars;
  set currentChars(int? value) =>
      update(currentChars: value, totalChars: _totalChars);

  /// 全书总字数（进度条分母）；未测得时 null。
  int? get totalChars => _totalChars;

  /// 每章字数（TODO-131，开书后可能被后台重算覆盖）。
  List<int> get chapterCharCounts => _chapterCharCounts;

  /// 每章之前的累计字数前缀（`cumulative[i]` = 第 i 章之前所有章字数之和）。
  List<int> get chapterCumulativeChars => _chapterCumulativeChars;

  /// 最近一次本章页码回报。
  ReaderChapterPageInfo? get pageInfo => _pageInfo;
  set pageInfo(ReaderChapterPageInfo? value) {
    if (value == _pageInfo) return;
    _pageInfo = value;
    _notify();
  }

  /// 一次写齐分子与分母；两者都没变时不通知。
  void update({required int? currentChars, required int? totalChars}) {
    if (currentChars == _currentChars && totalChars == _totalChars) return;
    _currentChars = currentChars;
    _totalChars = totalChars;
    _notify();
  }

  /// 落定每章字数：重建累计前缀，全书总字数随之更新。全为零（占位计数）时保留
  /// 已有的总数，等重算落定再补。
  void applyChapterCharCounts(List<int> counts) {
    int cumulative = 0;
    final List<int> prefix = <int>[];
    for (final int count in counts) {
      prefix.add(cumulative);
      cumulative += count;
    }
    _chapterCharCounts = counts;
    _chapterCumulativeChars = prefix;
    if (cumulative > 0) _totalChars = cumulative;
    _notify();
  }

  void _notify() {
    // 晚到的后台重算 / 采样可能落在页面销毁之后：状态照写，没有人要通知。
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 某章总字数；下标越界 / 未落定时 null。
  int? chapterTotal(int section) =>
      section >= 0 && section < chapterCharCounts.length
      ? chapterCharCounts[section]
      : null;

  /// 某章已读字数 = 全书已读 − 该章前累计，夹到 [0, 本章总数]；未知时 null。
  int? chapterCurrent(int section) {
    final int? current = currentChars;
    final int? total = chapterTotal(section);
    if (current == null ||
        total == null ||
        section >= chapterCumulativeChars.length) {
      return null;
    }
    return (current - chapterCumulativeChars[section]).clamp(0, total);
  }

  /// 本章剩余字数；未知时 null。
  int? remainingChapterChars(int section) {
    final int? total = chapterTotal(section);
    final int? current = chapterCurrent(section);
    return total == null || current == null ? null : total - current;
  }

  /// 全书剩余字数；未知时 null。
  int? get remainingBookChars {
    final int? total = totalChars;
    final int? current = currentChars;
    return total == null || current == null ? null : total - current;
  }
}
