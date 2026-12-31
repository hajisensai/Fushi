import 'package:fushi_audio/fushi_audio.dart';

import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/utils/misc/serial_task_queue.dart';

/// 小说阅读器「制卡与收藏」子域（G6 从阅读器 State 拆出）。
///
/// 页面只做编排（构造制卡上下文、跑 JS 画高亮、弹 toast），这一子域的状态全在这里：
///
/// - **多句制卡草稿**（[draft]，TODO-270 F/G）：会话级缓冲，弹窗「+句」/「上 N 句 / 下
///   N 句」写进来，制卡成功、换词查词或整条弹窗栈关闭时清空。
/// - **制卡串行队列**（[enqueueMining]，TODO-644 / BUG-357）：制卡与覆盖共用同一条队列
///   尾，同一时刻只跑一张卡的 prepare→mine，杜绝两次 prepare 在音频裁剪的 await 处交错。
/// - **本书收藏句缓存**（[favoritesForBook] / [favoritesForSection] /
///   [invalidateFavorites]）：一次读库、并发请求共用同一个在飞 Future，写收藏后作废。
/// - **当前句是否已收藏**（[currentSentenceFavorited]）：查词弹窗顶栏 ★ 的状态。
/// - **卡片来源回看会话**（[review] / [reviewActive] / 横幅高度，BUG-4103）：从卡片回看
///   原文时由 [SourceReviewScope] 提供；回看期间不落阅读进度，回看结束（用户转为继续
///   阅读）时页面经 `onChanged(ended: true)` 恢复正常记录。
///
/// 三种 view mode（paginated / continuous / vn）共用这一套，没有 mode 分支。
class ReaderMiningController {
  ReaderMiningController({
    required Future<List<FavoriteSentence>> Function() loadFavorites,
  }) : _loadFavorites = loadFavorites;

  /// 读本书全部收藏句（已按书过滤）。
  final Future<List<FavoriteSentence>> Function() _loadFavorites;

  // ── 制卡草稿与串行队列 ─────────────────────────────────────────────

  /// 会话级多句制卡草稿（书籍 + 有声书共用同一 reader 页 / currentSentence 链路，区别只
  /// 在裁句子音频）。
  final MiningSentenceDraft draft = MiningSentenceDraft();

  final SerialTaskQueue _miningQueue = SerialTaskQueue();

  /// 把一张卡的制卡 / 覆盖序列挂到串行队列尾；第二张排队等第一张完成（不丢弃请求）。
  /// [onAccepted] 只给已经冻结全部输入、不再需要用户选择的任务。入队即通知，
  /// [task] 仍要等上一张结束；返回值只报告真正的落地结果。
  Future<T> enqueueMining<T>(
    Future<T> Function() task, {
    void Function()? onAccepted,
  }) {
    final Future<T> pending = _miningQueue.enqueue(task);
    onAccepted?.call();
    return pending;
  }

  // ── 收藏句 ─────────────────────────────────────────────────────────

  List<FavoriteSentence>? _favoritesCache;
  Future<List<FavoriteSentence>>? _favoritesFuture;

  /// 当前查到的句子是否已收藏（查词弹窗顶栏 ★）。页面写完负责重建。
  bool currentSentenceFavorited = false;

  /// 本书全部收藏句：有缓存直接给，否则共用同一个在飞读库。
  Future<List<FavoriteSentence>> favoritesForBook() {
    final List<FavoriteSentence>? cached = _favoritesCache;
    if (cached != null) {
      return Future<List<FavoriteSentence>>.value(cached);
    }
    return _favoritesFuture ??= _loadFavoritesOnce();
  }

  Future<List<FavoriteSentence>> _loadFavoritesOnce() async {
    try {
      final List<FavoriteSentence> favorites = await _loadFavorites();
      _favoritesCache = favorites;
      return favorites;
    } finally {
      _favoritesFuture = null;
    }
  }

  /// 本书第 [section] 章的收藏句。
  Future<List<FavoriteSentence>> favoritesForSection(int section) async {
    final List<FavoriteSentence> favorites = await favoritesForBook();
    return favorites
        .where((FavoriteSentence s) => s.sectionIndex == section)
        .toList(growable: false);
  }

  /// 收藏增删后作废缓存（下次读库重取）。
  void invalidateFavorites() {
    _favoritesCache = null;
    _favoritesFuture = null;
  }

  // ── 卡片来源回看会话 ───────────────────────────────────────────────

  SourceReviewSession? _review;
  void Function(bool ended)? _onReviewChanged;
  bool _reviewWasActive = false;
  bool _reviewClosed = false;
  double _reviewBannerHeight = SourceReviewBanner.regularContentHeight;

  /// 回看会话（从卡片回看原文时非 null）；制卡在回看里是覆盖原卡。
  SourceReviewSession? get review => _review;

  /// 回看此刻是否生效：会话仍是回看态，或页面已关闭时关闭那一刻是回看态（关页后
  /// 迟到的进度写回仍按回看处理，不落库）。
  bool get reviewActive => _reviewClosed || (_review?.isReview ?? false);

  /// 回看横幅在顶部占的内容高（不含系统顶 inset）；没有回看会话时为 0。
  double get reviewBannerInset => _review != null ? _reviewBannerHeight : 0;

  /// 开页时接上回看会话（可为 null）。会话变化时调 [onChanged]，`ended` 为 true 表示
  /// 回看刚结束（之前生效、现在不生效）。
  void attachReview(
    SourceReviewSession? session, {
    required void Function(bool ended) onChanged,
  }) {
    _review = session;
    _onReviewChanged = onChanged;
    _reviewWasActive = reviewActive;
    session?.addListener(_handleReviewChanged);
  }

  void _handleReviewChanged() {
    final bool active = reviewActive;
    final bool ended = _reviewWasActive && !active;
    _reviewWasActive = active;
    _onReviewChanged?.call(ended);
  }

  /// 横幅内容高按窗口尺寸维护（矮窗口并成单行，BUG-4733）；返回是否变了（变了要与系统
  /// inset 一样回喂 WebView）。
  bool adoptReviewBannerHeight(double height) {
    if (height == _reviewBannerHeight) return false;
    _reviewBannerHeight = height;
    return true;
  }

  /// 关页：定格关闭那一刻的回看态（见 [reviewActive]），脱开会话监听。
  void dispose() {
    _reviewClosed = reviewActive;
    _review?.removeListener(_handleReviewChanged);
    _onReviewChanged = null;
  }
}
